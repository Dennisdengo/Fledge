import Foundation
import AppKit
import AVFoundation

/// Live voice verification: `Fledge --voicecheck [--mock http://...]`
/// 1. Local Kokoro TTS → real audio playback (streaming first chunk latency)
/// 2. Microphone capture → local streaming Zipformer ASR → text with partials
/// 3. Real-time hands-free conversation through AppModel: local spoken reply →
///    auto re-listen → recognized speech sent to the (mock) model → answer
///    spoken aloud by the local voice → listen again.
/// Reads / writes the system output volume for the live voice check.
enum VoiceTestVolume {
    static func currentOutput() -> Int? {
        guard let out = run("output volume of (get volume settings)") else { return nil }
        return Int(out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func setOutput(_ volume: Int) {
        _ = run("set volume output volume \(max(0, min(100, volume)))")
    }

    private static func run(_ script: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}

@MainActor
enum VoiceCheck {
    private static var failures = 0

    private static func check(_ ok: Bool, _ name: String, _ info: String = "") {
        if ok {
            print("  PASS  \(name)")
        } else {
            failures += 1
            print("  FAIL  \(name)\(info.isEmpty ? "" : " — \(info)")")
        }
    }

    private static func sleep(_ s: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1_000_000_000))
    }

    private static func waitUntil(_ timeout: Double, _ cond: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if cond() { return true }
            await sleep(0.05)
        }
        return cond()
    }

    static func run(mock: String?) -> Int32 {
        var finished = false
        var code: Int32 = 1
        Task { @MainActor in
            code = await execute(mock: mock)
            finished = true
        }
        while !finished {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return code
    }

    private static func norm(_ s: String) -> String {
        String(s.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func overlap(_ spoken: String, _ heard: String) -> Double {
        let a = norm(spoken)
        let b = norm(heard)
        guard !b.isEmpty else { return 0 }
        let hits = b.filter { a.contains($0) }.count
        return Double(hits) / Double(b.count)
    }

    struct PlayResult {
        var ok: Bool
        var message: String
        var firstChunkMs: Double
        var audioSeconds: Double
    }

    /// Speak `text` through the local voice and wait until playback finishes.
    private static func play(text: String, locale: String, speaker: VoiceSpeaker,
                             engine: VoiceEngineKind = .local) async -> PlayResult {
        var started = false
        var done = false
        var failure: String?
        let t0 = Date()
        speaker.speak(text: text, locale: locale, speed: 1.0, engine: engine, onFinished: {
            done = true
        }, onFailure: { msg in
            failure = msg
            done = true
        })
        started = speaker.speaking
        let finished = await waitUntil(30) { done }
        let ms = Date().timeIntervalSince(t0) * 1000
        print("  INFO  tts engine=\(speaker.lastUsedEngine?.rawValue ?? "-") first_chunk=\(Int(speaker.lastFirstChunkMs))ms chars=\(text.count) elapsed=\(Int(ms))ms started=\(started)")
        if let failure { return PlayResult(ok: false, message: failure, firstChunkMs: 0, audioSeconds: 0) }
        if let startFail = speaker.lastStartFailure { return PlayResult(ok: false, message: "voice: \(startFail)", firstChunkMs: 0, audioSeconds: 0) }
        let ok = finished && text.count > 0 && speaker.lastUsedEngine == .local
        return PlayResult(ok: ok, message: "done=\(finished) ms=\(Int(ms))", firstChunkMs: speaker.lastFirstChunkMs, audioSeconds: ms / 1000)
    }

    private static func execute(mock: String?) async -> Int32 {
        failures = 0
        print("== Fledge live voice check (local open-source models) ==")
        let zh = "zh-CN"

        // The acoustic loopback (speaker → built-in mic) needs a usable
        // playback level: a muted or very low system output volume would make
        // the captured speech too faint to recognize. Raise it for the run
        // and restore the user's setting afterwards.
        let savedVolume = VoiceTestVolume.currentOutput()
        if let savedVolume, savedVolume < 60 { VoiceTestVolume.setOutput(70) }
        defer {
            if let savedVolume, savedVolume < 60 { VoiceTestVolume.setOutput(savedVolume) }
        }

        // Use the built-in microphone / speakers for the acoustic loopback so
        // the test does not depend on external audio devices.
        SpeechManager.inputDeviceNameHint = "MacBook Pro麦克风"
        VoiceSpeaker.outputDeviceNameHint = "MacBook Pro扬声器"
        defer {
            SpeechManager.inputDeviceNameHint = nil
            VoiceSpeaker.outputDeviceNameHint = nil
        }

        // 1. Local Kokoro TTS → real audio output
        print("[local tts playback]")
        let ttsSpeaker = VoiceSpeaker()
        let phrase1 = "你好，我是初羽。这是本地开源语音合成的自然语音。"
        let r1 = await play(text: phrase1, locale: zh, speaker: ttsSpeaker)
        check(r1.ok, "local Kokoro TTS played through audio output", "\(r1.message)")
        print("  INFO  local tts first chunk \(Int(r1.firstChunkMs))ms")
        ttsSpeaker.stop()
        try? await Task.sleep(nanoseconds: 250_000_000)

        // 2. Microphone loopback → local streaming Zipformer ASR
        print("[mic → local streaming ASR loopback]")
        let speech = SpeechManager()
        var heardPartials: [String] = []
        var heardFinal = ""
        speech.onUpdate = { text in
            if heardPartials.last != text { heardPartials.append(text) }
        }
        speech.onFinish = { text in heardFinal = text }

        let phrase2 = "今天天气怎么样，请帮我查一下。"
        let loopSpeaker = VoiceSpeaker()
        var playDone = false
        var playResult = PlayResult(ok: false, message: "", firstChunkMs: 0, audioSeconds: 0)
        let playTask = Task { @MainActor in
            let r = await play(text: phrase2, locale: zh, speaker: loopSpeaker)
            playResult = r
            playDone = true
        }
        // Start capturing once the first audio chunk is actually being played:
        // local TTS cold-start (model warm-up) can take longer than the 2 s
        // silence timeout, so capturing before sound is audible would end the
        // listening session before any speech arrives.
        var captureStarted = false
        var micCheckOK = false
        var micCheckInfo = "capture never started"
        var maxLevel = 0.0
        while !playDone {
            if !captureStarted && loopSpeaker.lastFirstChunkMs > 0 {
                speech.start(locale: zh, engine: .local)
                captureStarted = true
            }
            if captureStarted && !micCheckOK && speech.listening {
                micCheckOK = true
                micCheckInfo = speech.errorText ?? "listening=true"
            }
            if captureStarted && !speech.listening && heardFinal.isEmpty, speech.phase != .failed {
                // Silence timeout ended the session mid-phrase (e.g. a long
                // pause in the spoken phrase): keep listening for the rest.
                speech.start(locale: zh, engine: .local)
            }
            maxLevel = max(maxLevel, speech.level)
            await sleep(0.04)
        }
        await playTask.value
        let r2 = playResult
        check(r2.ok, "loopback phrase played by local TTS", r2.message)
        check(captureStarted && micCheckOK, "microphone capture started", micCheckInfo)
        guard captureStarted && micCheckOK else {
            print("== VOICE CHECK FAILURES: \(failures) ==")
            return 1
        }
        let gotFinal = await waitUntil(6) { !heardFinal.isEmpty }
        if !gotFinal && speech.listening {
            speech.stop()
            _ = await waitUntil(1.5) { !heardFinal.isEmpty || !speech.listening }
        }
        await sleep(0.2)
        let ratio = overlap(phrase2, heardFinal)
        print("  INFO  heard=\(heardFinal) partials=\(heardPartials.count) overlap=\(String(format: "%.2f", ratio)) maxLevel=\(String(format: "%.2f", maxLevel))")
        check(!heardPartials.isEmpty, "streaming partial transcripts arrived while speaking", "partials=\(heardPartials.count)")
        check(!heardFinal.isEmpty && ratio >= 0.45, "microphone loopback transcribed by local streaming ASR", "heard=\(heardFinal) ratio=\(String(format: "%.2f", ratio)) error=\(speech.errorText ?? "-")")
        speech.cancel()
        await sleep(0.3)

        // 3. Real-time hands-free conversation through AppModel
        print("[realtime hands-free loop]")
        guard let mock else {
            print("  SKIP  hands-free loop needs --mock http://127.0.0.1:18089/v1")
            print(failures == 0 ? "== VOICE CHECK ALL PASS ==" : "== VOICE CHECK FAILURES: \(failures) ==")
            return failures == 0 ? 0 : 1
        }
        let model = AppModel.shared
        let original = model.settings
        defer {
            model.stop()
            model.stopSpeaking()
            model.speech.cancel()
            model.settings = original
            OverlayCenter.disabled = false
        }
        OverlayCenter.disabled = true
        var s = original
        s.providerId = "ollama"
        s.modelId = "mock-model"
        s.baseURLOverrides["ollama"] = mock
        s.mode = .dryRun
        s.allowDrive = true
        s.speakReplies = true
        s.voiceInput = true
        s.voiceRealtime = true
        s.voiceSpeed = 1.0
        s.voiceEngine = VoiceEngineKind.local.rawValue
        s.locale = zh
        s.onboarded = true
        s.saveHistory = false
        model.settings = s
        model.refreshVoiceState()

        // 3a. Speak a reply, then verify hands-free auto re-listen.
        model.speak("你好，我是初羽。")
        let spoke = await waitUntil(4) { model.speaking }
        check(spoke, "AppModel started local TTS for a reply", "speaking=\(model.speaking) ready=\(model.voiceReady)")
        let finishedSpeak = await waitUntil(20) { !model.speaking }
        check(finishedSpeak, "spoken reply finished playing")
        let relisten = await waitUntil(8) { model.listening }
        check(relisten, "hands-free mode restarted listening after the reply", "listening=\(model.listening) speechError=\(model.speechError ?? model.speech.errorText ?? "-")")
        if !relisten {
            print("  INFO  speechError=\(model.speechError ?? "-") mic=\(model.speech.errorText ?? "-")")
            print(failures == 0 ? "== VOICE CHECK ALL PASS ==" : "== VOICE CHECK FAILURES: \(failures) ==")
            return failures == 0 ? 0 : 1
        }

        // 3b. While it listens, talk to it: play a request, expect the mock
        //     model's answer and spoken reply.
        let talkSpeaker = VoiceSpeaker()
        var talkDone = false
        var talkResult = PlayResult(ok: false, message: "", firstChunkMs: 0, audioSeconds: 0)
        let talkTask = Task { @MainActor in
            let r = await play(text: "帮我点击搜索框", locale: zh, speaker: talkSpeaker)
            talkResult = r
            talkDone = true
        }
        while !talkDone {
            await sleep(0.05)
        }
        await talkTask.value
        let r3 = talkResult
        check(r3.ok, "user utterance played into the microphone", r3.message)
        let answered = await waitUntil(15) { !model.answer.isEmpty }
        check(answered, "recognized speech reached the model and produced an answer", "answer=\(model.answer.prefix(40)) listening=\(model.listening) transcript=\(model.transcript.prefix(20)) error=\(model.speech.errorText ?? "-")")
        check(model.steps.count > 0, "agent executed streamed steps from the voice request", "steps=\(model.steps.count)")
        if answered {
            let spokeBack = await waitUntil(5) { model.speaking }
            check(spokeBack, "answer was spoken aloud with the local Kokoro voice", "speaking=\(model.speaking)")
            _ = await waitUntil(25) { !model.speaking }
            let loopedAgain = await waitUntil(8) { model.listening }
            check(loopedAgain, "hands-free listened again after speaking the answer", "listening=\(model.listening)")
        }

        model.stop()
        model.stopSpeaking()
        model.speech.cancel()
        await sleep(0.3)

        print(failures == 0 ? "== VOICE CHECK ALL PASS ==" : "== VOICE CHECK FAILURES: \(failures) ==")
        return failures == 0 ? 0 : 1
    }
}
