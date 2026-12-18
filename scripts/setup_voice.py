#!/usr/bin/env python3
"""Installs the local, offline speech runtime for Fledge (初羽).

Everything runs on this Mac — no cloud service is used for speech:

  * Recognition : sherpa-onnx streaming Zipformer, bilingual Chinese + English
                  (csukuangfj/sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20, int8)
  * Synthesis   : Kokoro-82M v1.1 multi-lang (Chinese + English voices), int8
                  (csukuangfj/kokoro-int8-multi-lang-v1_1)
  * Runtime     : sherpa-onnx Python wheel + onnxruntime in a private venv

Files are kept in:
  ~/Library/Application Support/Fledge/Voice/
    venv/      Python environment with sherpa-onnx
    models/    downloaded ONNX models (about 420 MB)

The app discovers this directory automatically. Override with FLEDGE_VOICE_DIR.
Usage:  python3 scripts/setup_voice.py [--force-download] [--no-models]
"""
import concurrent.futures
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.parse
import urllib.request

VOICE_DIR = os.environ.get(
    "FLEDGE_VOICE_DIR",
    os.path.expanduser("~/Library/Application Support/Fledge/Voice"),
)
MODELS_DIR = os.path.join(VOICE_DIR, "models")
MIRROR = os.environ.get("FLEDGE_HF_MIRROR", "https://hf-mirror.com").rstrip("/")
PIP_INDEX = os.environ.get("FLEDGE_PIP_INDEX", "https://mirrors.aliyun.com/pypi/simple/")
PIP_HOST = urllib.parse.urlparse(PIP_INDEX).hostname or ""

ASR_REPO = "csukuangfj/sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20"
ASR_DIR_NAME = ASR_REPO.split("/")[-1]
ASR_FILES = {
    "tokens.txt",
    "encoder-epoch-99-avg-1.int8.onnx",
    "decoder-epoch-99-avg-1.int8.onnx",
    "joiner-epoch-99-avg-1.int8.onnx",
}

TTS_REPO = "csukuangfj/kokoro-int8-multi-lang-v1_1"
TTS_DIR_NAME = TTS_REPO.split("/")[-1]
# Everything except the per-character espeak junk that is not needed at runtime
# (all of espeak-ng-data is small and needed for fallback pronunciation).
TTS_SKIP = {".gitattributes", "README.md", "LICENSE"}

OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def log(*a):
    print(*a, flush=True)


def run(cmd, env=None, check=True):
    log("  $", " ".join(cmd))
    return subprocess.run(cmd, env=env, check=check)


def install_venv():
    venv = os.path.join(VOICE_DIR, "venv")
    py = os.path.join(venv, "bin", "python")
    if not os.path.exists(py):
        log("==> creating Python venv at", venv)
        os.makedirs(VOICE_DIR, exist_ok=True)
        run([sys.executable, "-m", "venv", venv])
    probe = subprocess.run([py, "-c", "import numpy, sherpa_onnx"], capture_output=True)
    if probe.returncode == 0:
        log("==> sherpa-onnx already installed in venv")
        return py
    log("==> installing sherpa-onnx into venv (index: %s)" % PIP_INDEX)
    cmd = [py, "-m", "pip", "install", "--disable-pip-version-check", "-i", PIP_INDEX]
    if PIP_HOST:
        cmd += ["--trusted-host", PIP_HOST]
    cmd.append("numpy")
    cmd.append("sherpa-onnx")
    run(cmd)
    return py


def fetch_json(url):
    req = urllib.request.Request(url, headers={"User-Agent": "FledgeVoiceSetup/1.0"})
    with OPENER.open(req, timeout=30) as r:
        return json.loads(r.read().decode("utf-8"))


def list_repo_files(repo, want=None):
    url = f"{MIRROR}/api/models/{repo}/tree/main?recursive=true"
    entries = fetch_json(url)
    out = []
    for e in entries:
        if e.get("type") != "file":
            continue
        path = e["path"]
        size = e.get("size", 0)
        if want is not None and not want(path):
            continue
        out.append((path, size))
    return out


def download(repo, relpath, size, dest, force=False):
    if size is None:
        size = 0
    if os.path.exists(dest) and (not force) and (size == 0 or os.path.getsize(dest) == size):
        return dest, True
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    quoted = urllib.parse.quote(relpath)
    url = f"{MIRROR}/{repo}/resolve/main/{quoted}"
    tmp = dest + ".part"
    attempt = 0
    while attempt < 6:
        attempt += 1
        try:
            have = os.path.getsize(tmp) if os.path.exists(tmp) else 0
            if have and size and have >= size:
                os.replace(tmp, dest)
                return dest, False
            headers = {"User-Agent": "FledgeVoiceSetup/1.0"}
            if have:
                headers["Range"] = f"bytes={have}-"
            req = urllib.request.Request(url, headers=headers)
            with OPENER.open(req, timeout=60) as r, open(tmp, "ab" if have else "wb") as f:
                while True:
                    chunk = r.read(1 << 20)
                    if not chunk:
                        break
                    f.write(chunk)
            if size and os.path.getsize(tmp) != size:
                # Server ignored Range or truncated: retry from scratch.
                if os.path.exists(tmp):
                    os.remove(tmp)
                raise IOError(f"size mismatch got {os.path.getsize(tmp)} want {size}")
            os.replace(tmp, dest)
            return dest, False
        except Exception as exc:  # noqa: BLE001
            log(f"  retry {attempt} {relpath}: {exc}")
            time.sleep(min(8, attempt * 1.5))
    raise RuntimeError(f"failed to download {relpath}")


def download_many(repo, files, dest_dir, workers=4, force=False):
    todo = []
    for path, size in files:
        todo.append((path, size))
    total = sum(s or 0 for _, s in todo)
    done_bytes = 0
    t0 = time.time()
    log(f"==> {repo}: {len(todo)} files, {total / 1e6:.1f} MB")

    def work(item):
        rel, size = item
        dest = os.path.join(dest_dir, rel)
        ok = False
        try:
            _, ok = download(repo, rel, size, dest, force=force)
            return rel, size or 0, True, ""
        except Exception as exc:  # noqa: BLE001
            return rel, size or 0, False, str(exc)

    failed = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        for i, (rel, size, ok, err) in enumerate(pool.map(work, todo), 1):
            done_bytes += size
            if not ok:
                failed.append((rel, err))
                log(f"  FAIL {rel}: {err}")
            if i % 25 == 0 or i == len(todo):
                dt = max(0.01, time.time() - t0)
                log(f"  {i}/{len(todo)} files, {done_bytes / 1e6:.1f} MB, {done_bytes / 1e6 / dt:.1f} MB/s")
    if failed:
        raise RuntimeError(f"{len(failed)} files failed; rerun the script to resume")
    return True


def verify(models_dir):
    asr = os.path.join(models_dir, ASR_DIR_NAME)
    tts = os.path.join(models_dir, TTS_DIR_NAME)
    need = [
        os.path.join(asr, "tokens.txt"),
        os.path.join(asr, "encoder-epoch-99-avg-1.int8.onnx"),
        os.path.join(asr, "decoder-epoch-99-avg-1.int8.onnx"),
        os.path.join(asr, "joiner-epoch-99-avg-1.int8.onnx"),
        os.path.join(tts, "model.int8.onnx"),
        os.path.join(tts, "voices.bin"),
        os.path.join(tts, "tokens.txt"),
        os.path.join(tts, "lexicon-us-en.txt"),
        os.path.join(tts, "lexicon-zh.txt"),
        os.path.join(tts, "espeak-ng-data", "phondata"),
    ]
    missing = [p for p in need if not os.path.exists(p)]
    if missing:
        raise RuntimeError("missing model files:\n  " + "\n  ".join(missing))


def main():
    args = set(sys.argv[1:])
    force = "--force-download" in args
    log("==> Voice runtime directory:", VOICE_DIR)
    os.makedirs(MODELS_DIR, exist_ok=True)

    py = install_venv()
    if "--no-models" in args:
        return 0

    asr_files = list_repo_files(ASR_REPO, want=lambda p: p in ASR_FILES)
    missing_asr = any(
        not os.path.exists(os.path.join(MODELS_DIR, ASR_DIR_NAME, p)) for p, _ in asr_files
    )
    if force or missing_asr:
        download_many(ASR_REPO, asr_files, os.path.join(MODELS_DIR, ASR_DIR_NAME), workers=4, force=force)
    else:
        log("==> ASR model already present")

    tts_files = list_repo_files(
        TTS_REPO,
        want=lambda p: p not in TTS_SKIP and not p.startswith("test_wavs/"),
    )
    missing_tts = any(
        not os.path.exists(os.path.join(MODELS_DIR, TTS_DIR_NAME, p)) for p, _ in tts_files
    )
    if force or missing_tts:
        download_many(TTS_REPO, tts_files, os.path.join(MODELS_DIR, TTS_DIR_NAME), workers=6, force=force)
    else:
        log("==> TTS model already present")

    verify(MODELS_DIR)
    with open(os.path.join(MODELS_DIR, "READY"), "w", encoding="utf-8") as f:
        f.write("sherpa-onnx local voice models ready\n")
    log("==> Voice runtime ready:", VOICE_DIR)
    log("    python:", py)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:  # noqa: BLE001
        log("ERROR:", e)
        sys.exit(1)
