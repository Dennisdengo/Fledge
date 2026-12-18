#!/usr/bin/env python3
"""Local, offline speech runtime for Fledge (初羽).

Runs as a long-lived child process of the app and speaks a tiny JSON-lines
protocol on stdin/stdout.  Nothing here touches the network or any cloud
speech service: recognition is a streaming Zipformer (Chinese + English) and
synthesis is Kokoro-82M v1.1-zh (Chinese + English voices), both on-device via
sherpa-onnx.

Requests (one JSON object per line on stdin):
  {"id":1,"cmd":"tts","text":"...","sid":3,"speed":1.0}
  {"id":2,"cmd":"tts_cancel"}
  {"id":3,"cmd":"asr_start","locale":"zh-CN"}
  {"id":3,"cmd":"asr_audio","pcm":"<base64 int16 LE mono 16 kHz>"}
  {"id":3,"cmd":"asr_stop"}
  {"id":3,"cmd":"asr_cancel"}
  {"cmd":"ping"}
  {"cmd":"shutdown"}

Responses (one JSON object per line on stdout):
  {"type":"ready","asr":true,"tts":true,"tts_sr":24000,"load_ms":812}
  {"type":"tts_audio","id":1,"pcm":"<base64 int16 LE mono>","sr":24000,"progress":0.4}
  {"type":"tts_done","id":1,"sr":24000,"samples":48000,"ms":120,"first_ms":45}
  {"type":"tts_cancelled","id":1}
  {"type":"asr_partial","id":3,"text":"你好"}
  {"type":"asr_final","id":3,"text":"你好世界","reason":"endpoint"}
  {"type":"error","id":3,"stage":"tts","message":"..."}

Self-test:  voice_service.py --selftest [--locale zh-CN|en-US]
"""
import argparse
import base64
import json
import os
import queue
import sys
import threading
import time

import numpy as np

ASR_DIR_NAME = "sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20"
TTS_DIR_NAME = "kokoro-int8-multi-lang-v1_1"
ASR_SR = 16000

# Speaker IDs for Kokoro-82M-v1.1-zh (see sherpa-onnx kokoro docs):
#   0-2 English (af_maple, af_sol, bf_vale), 3-57 Chinese female (zf_*),
#   58-102 Chinese male (zm_*).
VOICE_ZH = 3      # zf_001 — clear Mandarin female
VOICE_ZH_ALT = 8  # zf_006
VOICE_EN = 0      # af_maple — warm English female


def default_voice_dir():
    return os.environ.get(
        "FLEDGE_VOICE_DIR",
        os.path.expanduser("~/Library/Application Support/Fledge/Voice"),
    )


def is_installed(voice_dir):
    models = os.path.join(voice_dir, "models")
    asr = os.path.join(models, ASR_DIR_NAME)
    tts = os.path.join(models, TTS_DIR_NAME)
    need = [
        os.path.join(voice_dir, "venv", "bin", "python"),
        os.path.join(asr, "tokens.txt"),
        os.path.join(asr, "encoder-epoch-99-avg-1.int8.onnx"),
        os.path.join(asr, "decoder-epoch-99-avg-1.int8.onnx"),
        os.path.join(asr, "joiner-epoch-99-avg-1.int8.onnx"),
        os.path.join(tts, "model.int8.onnx"),
        os.path.join(tts, "voices.bin"),
        os.path.join(tts, "tokens.txt"),
        os.path.join(tts, "lexicon-us-en.txt"),
        os.path.join(tts, "lexicon-zh.txt"),
    ]
    return all(os.path.exists(p) for p in need)


def pick_speaker(locale, text=""):
    loc = (locale or "").lower()
    if loc.startswith("en"):
        return VOICE_EN
    if loc.startswith("zh"):
        # Mixed text still uses the Chinese voice; Kokoro speaks embedded
        # English words with the same timbre.
        return VOICE_ZH
    # Auto: English-only text uses the English voice, otherwise Chinese.
    ascii_only = all(ord(c) < 128 for c in text)
    return VOICE_EN if ascii_only and text.strip() else VOICE_ZH


class VoiceEngine:
    def __init__(self, voice_dir, want_asr=True, want_tts=True, threads=2, log=False):
        import sherpa_onnx

        self.so = sherpa_onnx
        self.voice_dir = voice_dir
        self.log_enabled = log
        self.models = os.path.join(voice_dir, "models")
        self.asr = None
        self.tts = None
        self.tts_sr = 24000
        self.asr_sr = ASR_SR
        self.threads = max(1, int(threads))
        self._load_lock = threading.Lock()
        if want_tts:
            self.tts = self._build_tts()
            self.tts_sr = int(self.tts.sample_rate)
        if want_asr:
            self.asr = self._build_asr()

    def log(self, *a):
        if self.log_enabled:
            sys.stderr.write(" ".join(str(x) for x in a) + "\n")
            sys.stderr.flush()

    # ---- models -----------------------------------------------------------

    def _build_tts(self):
        so = self.so
        d = os.path.join(self.models, TTS_DIR_NAME)
        lex_en = os.path.join(d, "lexicon-us-en.txt")
        lex_zh = os.path.join(d, "lexicon-zh.txt")
        # Comma-separated lexicons let one engine speak Chinese and English
        # (including mixed sentences) with the same voice.
        lexicon = ",".join([lex_en, lex_zh])
        rules = ",".join(
            p
            for p in (
                os.path.join(d, "phone-zh.fst"),
                os.path.join(d, "number-zh.fst"),
                os.path.join(d, "date-zh.fst"),
            )
            if os.path.exists(p)
        )
        kokoro = so.OfflineTtsKokoroModelConfig(
            model=os.path.join(d, "model.int8.onnx"),
            voices=os.path.join(d, "voices.bin"),
            tokens=os.path.join(d, "tokens.txt"),
            lexicon=lexicon,
        )
        cfg = so.OfflineTtsConfig(
            model=so.OfflineTtsModelConfig(
                kokoro=kokoro,
                num_threads=self.threads,
                provider="cpu",
                debug=False,
            ),
            rule_fsts=rules,
            max_num_sentences=1,
        )
        if not cfg.validate():
            raise RuntimeError("invalid Kokoro TTS config: %s" % cfg)
        return so.OfflineTts(cfg)

    def _build_asr(self):
        so = self.so
        d = os.path.join(self.models, ASR_DIR_NAME)
        return so.OnlineRecognizer.from_transducer(
            tokens=os.path.join(d, "tokens.txt"),
            encoder=os.path.join(d, "encoder-epoch-99-avg-1.int8.onnx"),
            decoder=os.path.join(d, "decoder-epoch-99-avg-1.int8.onnx"),
            joiner=os.path.join(d, "joiner-epoch-99-avg-1.int8.onnx"),
            num_threads=self.threads,
            sample_rate=ASR_SR,
            feature_dim=80,
            decoding_method="greedy_search",
            enable_endpoint_detection=True,
            rule1_min_trailing_silence=1.6,
            rule2_min_trailing_silence=0.7,
            rule3_min_utterance_length=15.0,
        )

    # ---- synthesis --------------------------------------------------------

    def synth(self, text, sid=None, speed=1.0, locale="zh-CN", cancel=None, on_chunk=None):
        """Synthesize text to float32 samples. on_chunk(int16_bytes) streams audio."""
        if self.tts is None:
            raise RuntimeError("TTS engine is not loaded")
        text = (text or "").strip()
        if not text:
            raise RuntimeError("empty text")
        text = text[:1500]
        if sid is None:
            sid = pick_speaker(locale, text)
        sid = max(0, min(int(sid), self.tts.num_speakers - 1))
        speed = max(0.6, min(float(speed or 1.0), 1.6))
        first_at = [None]
        cancelled = [False]
        chunks = []

        def callback(samples, progress):
            if cancel is not None and cancel.is_set():
                cancelled[0] = True
                return 0
            arr = np.asarray(samples, dtype=np.float32)
            pcm = np.clip(arr * 32767.0, -32768, 32767).astype("<i2").tobytes()
            if first_at[0] is None:
                first_at[0] = time.time()
            chunks.append(pcm)
            if on_chunk is not None:
                on_chunk(pcm, float(progress))
            return 1

        audio = self.tts.generate(text, sid=int(sid), speed=float(speed), callback=callback)
        if cancelled[0] and cancel is not None and cancel.is_set():
            return None
        if not chunks and len(audio.samples) > 0:
            arr = np.asarray(audio.samples, dtype=np.float32)
            pcm = np.clip(arr * 32767.0, -32768, 32767).astype("<i2").tobytes()
            chunks.append(pcm)
            if on_chunk is not None:
                on_chunk(pcm, 1.0)
        return b"".join(chunks)

    # ---- recognition ------------------------------------------------------

    def new_asr_stream(self):
        if self.asr is None:
            raise RuntimeError("ASR engine is not loaded")
        return self.asr.create_stream()

    def feed_asr(self, stream, pcm16: bytes):
        if not pcm16:
            return ""
        samples = np.frombuffer(pcm16, dtype="<i2").astype(np.float32) / 32768.0
        stream.accept_waveform(self.asr_sr, samples)
        self._decode_ready(stream)
        return self.asr.get_result(stream).strip()

    def finish_asr(self, stream, pcm16: bytes = b""):
        if pcm16:
            samples = np.frombuffer(pcm16, dtype="<i2").astype(np.float32) / 32768.0
            stream.accept_waveform(self.asr_sr, samples)
        stream.input_finished()
        self._decode_ready(stream)
        return self.asr.get_result(stream).strip()

    def _decode_ready(self, stream):
        while self.asr.is_ready(stream):
            self.asr.decode_stream(stream)

    def asr_endpoint(self, stream):
        return bool(self.asr.is_endpoint(stream))


# ---- JSON-lines server ------------------------------------------------------


class Server:
    def __init__(self, engine: VoiceEngine):
        self.engine = engine
        self.out_lock = threading.Lock()
        self.tts_queue = queue.Queue()
        self.tts_id = None
        self.tts_cancel = threading.Event()
        self.tts_busy = False
        self.asr_stream = None
        self.asr_id = None
        self.asr_text = ""
        self.stopping = False
        self.worker = threading.Thread(target=self._tts_loop, name="tts-worker", daemon=True)
        self.worker.start()

    def send(self, obj):
        line = json.dumps(obj, ensure_ascii=False, separators=(",", ":"))
        with self.out_lock:
            try:
                sys.stdout.write(line + "\n")
                sys.stdout.flush()
            except (BrokenPipeError, ValueError):
                self.stopping = True

    def error(self, stage, message, req_id=None):
        obj = {"type": "error", "stage": stage, "message": str(message)}
        if req_id is not None:
            obj["id"] = req_id
        self.send(obj)

    # TTS worker ------------------------------------------------------------

    def _tts_loop(self):
        while not self.stopping:
            job = self.tts_queue.get()
            if job is None:
                return
            req_id, text, sid, speed, locale = job
            cancel = threading.Event()
            self.tts_cancel = cancel
            t0 = time.time()
            first = [None]
            state = {"ms": 0}

            def on_chunk(pcm, progress):
                if cancel.is_set():
                    return
                if first[0] is None:
                    first[0] = (time.time() - t0) * 1000.0
                self.send({
                    "type": "tts_audio",
                    "id": req_id,
                    "pcm": base64.b64encode(pcm).decode("ascii"),
                    "sr": self.engine.tts_sr,
                    "progress": round(progress, 4),
                })

            try:
                audio = self.engine.synth(
                    text, sid=sid, speed=speed, locale=locale, cancel=cancel, on_chunk=on_chunk
                )
                if audio is None or cancel.is_set():
                    self.send({"type": "tts_cancelled", "id": req_id})
                else:
                    state["ms"] = int((time.time() - t0) * 1000.0)
                    self.send({
                        "type": "tts_done",
                        "id": req_id,
                        "sr": self.engine.tts_sr,
                        "samples": len(audio) // 2,
                        "ms": state["ms"],
                        "first_ms": int(first[0] or 0),
                    })
            except Exception as exc:  # noqa: BLE001
                self.error("tts", exc, req_id)
            finally:
                if self.tts_id == req_id and self.tts_queue.empty():
                    self.tts_busy = False

    # ASR helpers -----------------------------------------------------------

    def _asr_reset(self):
        self.asr_stream = None
        self.asr_id = None
        self.asr_text = ""

    def handle(self, msg):
        cmd = msg.get("cmd")
        req_id = msg.get("id")

        if cmd == "ping":
            self.send({"type": "pong"})
            return
        if cmd == "shutdown":
            self.stopping = True
            return
        if cmd == "info":
            self.send({
                "type": "info",
                "tts": self.engine.tts is not None,
                "asr": self.engine.asr is not None,
                "tts_sr": self.engine.tts_sr,
                "num_speakers": int(self.engine.tts.num_speakers) if self.engine.tts else 0,
                "sample_rate": self.engine.asr_sr,
            })
            return

        if cmd == "tts":
            text = (msg.get("text") or "").strip()
            if not text:
                self.error("tts", "empty text", req_id)
                return
            # A new utterance always interrupts the previous one.
            self.tts_cancel.set()
            while not self.tts_queue.empty():
                try:
                    self.tts_queue.get_nowait()
                except queue.Empty:
                    break
            self.tts_id = req_id
            self.tts_queue.put((
                req_id,
                text,
                msg.get("sid"),
                msg.get("speed", 1.0),
                msg.get("locale", "zh-CN"),
            ))
            return

        if cmd == "tts_cancel":
            self.tts_cancel.set()
            while not self.tts_queue.empty():
                try:
                    self.tts_queue.get_nowait()
                except queue.Empty:
                    break
            return

        if cmd == "asr_start":
            try:
                self._asr_reset()
                self.asr_stream = self.engine.new_asr_stream()
                self.asr_id = req_id
                self.asr_text = ""
            except Exception as exc:  # noqa: BLE001
                self.error("asr", exc, req_id)
            return

        if cmd == "asr_audio":
            if self.asr_stream is None or self.asr_id != req_id:
                return
            try:
                raw = base64.b64decode(msg.get("pcm") or "")
                text = self.engine.feed_asr(self.asr_stream, raw)
                if text and text != self.asr_text:
                    self.asr_text = text
                    self.send({"type": "asr_partial", "id": req_id, "text": text})
                if self.engine.asr_endpoint(self.asr_stream):
                    final = self.engine.asr.get_result(self.asr_stream).strip()
                    if final:
                        self.send({"type": "asr_final", "id": req_id, "text": final, "reason": "endpoint"})
                        self.engine.asr.reset(self.asr_stream)
                        self.asr_text = ""
                    # else: the streaming model's endpoint window elapsed on
                    # pure leading/ambient silence before any words were
                    # decoded. Keep the stream alive instead of resetting or
                    # emitting asr_silence: speech that starts around the 2 s
                    # mark must still be recognized, and the client's own
                    # silence timer decides when an idle session ends.
            except Exception as exc:  # noqa: BLE001
                self.error("asr", exc, req_id)
            return

        if cmd in ("asr_stop", "asr_cancel"):
            if self.asr_stream is None or self.asr_id != req_id:
                return
            try:
                if cmd == "asr_stop":
                    raw = base64.b64decode(msg.get("pcm") or "")
                    final = self.engine.finish_asr(self.asr_stream, raw)
                    if not final:
                        final = self.asr_text
                    if final:
                        self.send({"type": "asr_final", "id": req_id, "text": final, "reason": "stop"})
                    else:
                        self.send({"type": "asr_silence", "id": req_id})
            except Exception as exc:  # noqa: BLE001
                self.error("asr", exc, req_id)
            finally:
                self._asr_reset()
            return

        self.error("protocol", "unknown cmd: %r" % (cmd,), req_id)

    def serve(self):
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except Exception as exc:  # noqa: BLE001
                self.error("protocol", exc)
                continue
            if not isinstance(msg, dict):
                continue
            self.handle(msg)
            if self.stopping:
                break
        self.stopping = True
        self.tts_cancel.set()
        self.tts_queue.put(None)


# ---- self test --------------------------------------------------------------


def resample_to_16k(samples: np.ndarray, sr: int) -> np.ndarray:
    if sr == ASR_SR:
        return samples.astype(np.float32)
    n_out = int(round(len(samples) * ASR_SR / float(sr)))
    x_old = np.arange(len(samples), dtype=np.float64) * (sr / float(ASR_SR))
    return np.interp(x_old, np.arange(len(samples), dtype=np.float64), samples).astype(np.float32)


def run_selftest(voice_dir, locale, speed=1.0, wav_out=None):
    t0 = time.time()
    eng = VoiceEngine(voice_dir, want_asr=True, want_tts=True, threads=2)
    load_ms = int((time.time() - t0) * 1000.0)
    if locale.lower().startswith("en"):
        text = "Hello, I am Fledge. Local speech works with natural voices and low latency."
    else:
        text = "你好，我是初羽。本地语音合成和识别已经可以正常工作，延迟很低。"
    result = {
        "locale": locale,
        "text": text,
        "load_ms": load_ms,
        "tts_sr": eng.tts_sr,
        "num_speakers": int(eng.tts.num_speakers),
    }

    # 1. synthesis (streaming chunks; measure first chunk + total)
    chunks = []
    first = [None]

    def on_chunk(pcm, progress):
        if first[0] is None:
            first[0] = (time.time()) * 1000.0
        chunks.append(pcm)

    t_tts = time.time()
    audio = eng.synth(text, locale=locale, speed=speed, on_chunk=on_chunk)
    tts_ms = int((time.time() - t_tts) * 1000.0)
    dur = len(audio) / 2.0 / eng.tts_sr
    result["tts_ms"] = tts_ms
    result["tts_first_ms"] = int(first[0] - t_tts * 1000.0) if first[0] else tts_ms
    result["tts_duration_s"] = round(dur, 2)
    result["rtf"] = round((tts_ms / 1000.0) / max(0.01, dur), 3)

    # 2. loopback recognition of the synthesized audio
    f32 = np.frombuffer(audio, dtype="<i2").astype(np.float32) / 32768.0
    f32_16k = resample_to_16k(f32, eng.tts_sr)
    pcm16 = np.clip(f32_16k * 32767.0, -32768, 32767).astype("<i2").tobytes()

    stream = eng.new_asr_stream()
    partials = []
    t_asr = time.time()
    step = 3200  # 200 ms of 16 kHz audio
    for i in range(0, len(pcm16), step):
        text_now = eng.feed_asr(stream, pcm16[i:i + step])
        if text_now and (not partials or partials[-1] != text_now):
            partials.append(text_now)
    final = eng.finish_asr(stream)
    asr_ms = int((time.time() - t_asr) * 1000.0)
    result["partials"] = len(partials)
    result["first_partial"] = partials[0] if partials else ""
    result["recognized"] = final
    result["asr_ms"] = asr_ms
    result["asr_rtf"] = round((asr_ms / 1000.0) / max(0.01, len(pcm16) / 2.0 / ASR_SR), 3)

    def norm(s):
        keep = [c for c in s.lower() if c.isalnum() or "\u4e00" <= c <= "\u9fff"]
        return "".join(keep)

    a, b = norm(text), norm(final)
    # Accept a good overlap in either direction (ASR may drop punctuation).
    common = 0
    if a and b:
        sm = b
        matched = [c for c in sm if c in a]
        common = len(matched) / max(1, min(len(a), len(b)))
    result["match_ratio"] = round(common, 3)
    result["passed"] = bool(final and common >= 0.7 and dur > 0.8)

    if wav_out:
        try:
            import wave

            with wave.open(wav_out, "wb") as w:
                w.setnchannels(1)
                w.setsampwidth(2)
                w.setframerate(eng.tts_sr)
                w.writeframes(audio)
            result["wav"] = wav_out
        except Exception as exc:  # noqa: BLE001
            result["wav_error"] = str(exc)
    return result


def main():
    ap = argparse.ArgumentParser(description="Fledge local speech service")
    ap.add_argument("--voice-dir", default=default_voice_dir())
    ap.add_argument("--profile", action="store_true", help="print JSON requests to stderr")
    ap.add_argument("--threads", type=int, default=2)
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--locale", default="zh-CN")
    ap.add_argument("--speed", type=float, default=1.0)
    ap.add_argument("--wav", default=None)
    args = ap.parse_args()

    if not is_installed(args.voice_dir):
        sys.stderr.write("voice runtime not installed in %s\n" % args.voice_dir)
        return 3

    if args.selftest:
        try:
            res = run_selftest(args.voice_dir, args.locale, speed=args.speed, wav_out=args.wav)
            print(json.dumps(res, ensure_ascii=False, indent=2))
            return 0 if res.get("passed") else 1
        except Exception as exc:  # noqa: BLE001
            import traceback

            traceback.print_exc()
            print(json.dumps({"passed": False, "error": str(exc)}))
            return 1

    t0 = time.time()
    try:
        engine = VoiceEngine(args.voice_dir, want_asr=True, want_tts=True,
                             threads=args.threads, log=args.profile)
    except Exception as exc:  # noqa: BLE001
        import traceback

        traceback.print_exc()
        sys.stdout.write(json.dumps({"type": "fatal", "message": str(exc)}) + "\n")
        sys.stdout.flush()
        return 1
    load_ms = int((time.time() - t0) * 1000.0)

    # Silent warm-up of both models so the first real request is already fast.
    try:
        s = engine.new_asr_stream()
        engine.feed_asr(s, np.zeros(int(0.2 * ASR_SR), dtype="<i2").tobytes())
        engine.asr.reset(s)
    except Exception:  # noqa: BLE001
        pass

    # Warm the TTS graph once (synchronous, before reporting ready) so the
    # first spoken reply doesn't pay graph-compilation cost. Requests written
    # to stdin meanwhile simply wait in the pipe.
    warm_ms = 0
    try:
        tw = time.time()
        engine.tts.generate("你好", sid=VOICE_ZH, speed=1.0)
        warm_ms = int((time.time() - tw) * 1000.0)
    except Exception:  # noqa: BLE001
        pass

    server = Server(engine)
    server.send({
        "type": "ready",
        "asr": engine.asr is not None,
        "tts": engine.tts is not None,
        "tts_sr": engine.tts_sr,
        "asr_sr": engine.asr_sr,
        "num_speakers": int(engine.tts.num_speakers) if engine.tts else 0,
        "load_ms": load_ms,
        "warm_ms": warm_ms,
    })
    server.serve()
    return 0


if __name__ == "__main__":
    sys.exit(main())
