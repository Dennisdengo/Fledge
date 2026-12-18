import AVFoundation
import Foundation

/// Speaks replies with the selected speech engine.
///
/// Default: **local open-source Kokoro-82M** via `LocalVoice` (on-device,
/// offline, natural Chinese/English voices). PCM chunks stream from the
/// local runtime and are scheduled immediately on an `AVAudioPlayerNode`, so
/// playback starts as soon as the first chunk arrives. Long replies are split
/// into sentence-sized segments and played in order.
///
/// Fallback: macOS `AVSpeechSynthesizer`, used only when the user explicitly
/// selects `VoiceEngineKind.system` in Settings › Voice.
///
/// `stop()` (or a new `speak`) immediately interrupts playback and drops the
/// queue; pending callbacks from an interrupted run are ignored.
final class VoiceSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    /// Kept for API compatibility with older call sites.
    static var deviceNameHint: String?
    /// Optional output device filter (used by `--voicecheck` so local playback
    /// loops back through the built-in speakers).
    static var outputDeviceNameHint: String?

    // MARK: Shared state

    private let synthesizer = AVSpeechSynthesizer()
    private var active = false
    private var finishHandler: (() -> Void)?
    private var failureHandler: ((String) -> Void)?
    private var lastFailure: String?
    private(set) var lastUsedEngine: VoiceEngineKind?
    /// Time from `speak` call to the first PCM audio chunk (local engine).
    private(set) var lastFirstChunkMs: Double = 0

    // System engine (explicit fallback)
    private var systemActive = false
    private var pendingCount = 0
    private var activeUtterances = Set<ObjectIdentifier>()

    // Local engine (default)
    private var localActive = false
    private var localToken = 0
    private var localChunks: [String] = []
    private var localIndex = 0
    private var localLocale = "zh-CN"
    private var localSpeed = 1.0
    private var localStartTime = Date()
    private var localFirstAudioAt: Date?
    private var localSynthesisDone = false
    /// Incremented for every segment so buffer completion callbacks from a
    /// previous segment cannot be counted against the next one.
    private var localSegment = 0
    private var buffersScheduled = 0
    private var buffersPlayed = 0
    private var localAudioEngine: AVAudioEngine?
    private var localPlayer: AVAudioPlayerNode?
    private var localSampleRate: Double = 0

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var speaking: Bool { active }
    var lastStartFailure: String? { lastFailure }

    // MARK: Segmentation

    /// Split `text` into chunks of at most `maxLength` characters, preferring
    /// sentence / line boundaries so each utterance is a natural phrase.
    static func segments(of text: String, maxLength: Int = 180) -> [String] {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, maxLength > 0 else { return [] }
        let enders: Set<Character> = ["。", "！", "？", "；", "!", "?", ";", ".", "\n", "…"]

        var pieces: [String] = []
        var current = ""
        for ch in clean {
            current.append(ch)
            if enders.contains(ch) {
                let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { pieces.append(t) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { pieces.append(tail) }

        var out: [String] = []
        var buf = ""
        func flush() {
            let t = buf.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(t) }
            buf = ""
        }
        func needsSpace(_ a: String, _ b: String) -> Bool {
            guard let l = a.unicodeScalars.last, let f = b.unicodeScalars.first else { return false }
            let latinA = l.value < 128 && CharacterSet.alphanumerics.contains(l)
            let latinB = f.value < 128 && CharacterSet.alphanumerics.contains(f)
            return latinA && latinB
        }
        for piece in pieces {
            if piece.count > maxLength {
                flush()
                var chunk = ""
                for ch in piece {
                    chunk.append(ch)
                    if chunk.count >= maxLength {
                        out.append(chunk)
                        chunk = ""
                    }
                }
                if !chunk.isEmpty { buf = chunk }
                continue
            }
            let extra = buf.isEmpty ? 0 : (needsSpace(buf, piece) ? 1 : 0)
            if buf.count + extra + piece.count > maxLength { flush() }
            if !buf.isEmpty && needsSpace(buf, piece) { buf += " " }
            buf += piece
        }
        flush()
        return out
    }

    /// Map the user's speech-speed multiplier (0.7×–1.4×) onto
    /// `AVSpeechUtterance.rate` (0.0–1.0, default 0.5).
    static func utteranceRate(forSpeed speed: Double) -> Float {
        let factor = max(0.5, min(2.0, speed))
        let rate = Double(AVSpeechUtteranceDefaultSpeechRate) * factor
        return Float(max(Double(AVSpeechUtteranceMinimumSpeechRate),
                         min(Double(AVSpeechUtteranceMaximumSpeechRate), rate)))
    }

    // MARK: Public control

    /// Starts speaking `text`, interrupting any previous playback.
    /// `onFinished` fires once when the last segment finishes naturally.
    func speak(text: String, locale: String, speed: Double = 1.0,
               engine: VoiceEngineKind = .local,
               onFinished: @escaping () -> Void,
               onFailure: ((String) -> Void)? = nil) {
        stop()
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            onFinished()
            return
        }
        lastFailure = nil
        finishHandler = onFinished
        failureHandler = onFailure
        switch engine {
        case .local:
            startLocal(text: clean, locale: locale, speed: speed)
        case .system:
            startSystem(text: clean, locale: locale, speed: speed)
        }
    }

    /// Immediately stops playback and drops the pending queue. Completion
    /// handlers are not called.
    func stop() {
        localToken += 1
        let wasLocal = localActive
        localActive = false
        if wasLocal {
            LocalVoice.shared.stopSpeaking()
            clearLocalCallbacks()
            stopLocalOutput()
        }
        systemActive = false
        pendingCount = 0
        activeUtterances.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        active = false
        finishHandler = nil
        failureHandler = nil
    }

    // MARK: Local engine (default)

    private func startLocal(text: String, locale: String, speed: Double) {
        lastUsedEngine = .local
        guard LocalVoice.installed else {
            failActive(L("本地语音模型尚未安装：请在终端运行 python3 scripts/setup_voice.py 下载开源模型（Kokoro + Zipformer），或在「设置 › 语音」切换为系统语音回退。",
                         "Local speech models aren't installed: run python3 scripts/setup_voice.py in Terminal to download Kokoro + Zipformer, or switch to the system-speech fallback in Settings › Voice."))
            return
        }
        let chunks = VoiceSpeaker.segments(of: text, maxLength: 800)
        guard !chunks.isEmpty else {
            completeWithFinish()
            return
        }
        localToken += 1
        localActive = true
        active = true
        localChunks = chunks
        localIndex = 0
        localLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (Loc.isEnglish ? "en-US" : "zh-CN") : locale
        localSpeed = max(0.7, min(1.4, speed))
        localStartTime = Date()
        localFirstAudioAt = nil
        lastFirstChunkMs = 0
        localSynthesisDone = false
        buffersScheduled = 0
        buffersPlayed = 0
        localSegment += 1
        installLocalCallbacks(token: localToken)
        requestLocalSegment(token: localToken)
    }

    private func installLocalCallbacks(token: Int) {
        let voice = LocalVoice.shared
        voice.onTTSAudio = { [weak self] _, pcm, sr, _ in
            self?.handleLocalAudio(token: token, pcm: pcm, sampleRate: sr)
        }
        voice.onTTSDone = { [weak self] _, _, _, _ in
            self?.handleLocalDone(token: token)
        }
        voice.onTTSCancelled = { [weak self] _ in
            self?.handleLocalFailure(token: token,
                                     message: L("本地语音合成被取消", "Local speech synthesis was cancelled"))
        }
        voice.onTTSFailure = { [weak self] _, msg in
            self?.handleLocalFailure(token: token, message: msg)
        }
    }

    private func clearLocalCallbacks() {
        let voice = LocalVoice.shared
        voice.onTTSAudio = nil
        voice.onTTSDone = nil
        voice.onTTSCancelled = nil
        voice.onTTSFailure = nil
    }

    private func requestLocalSegment(token: Int) {
        guard localActive, token == localToken, localIndex < localChunks.count else { return }
        localSegment += 1
        localSynthesisDone = false
        buffersScheduled = 0
        buffersPlayed = 0
        let id = LocalVoice.shared.speak(text: localChunks[localIndex], locale: localLocale, speed: localSpeed)
        if id == nil && localActive && token == localToken {
            failActive(L("无法启动本地语音合成，请检查本地语音运行时", "Couldn't start local speech synthesis; check the local voice runtime"))
        }
    }

    private func handleLocalAudio(token: Int, pcm: Data, sampleRate: Double) {
        guard localActive, token == localToken else { return }
        guard sampleRate > 0, pcm.count >= 2 else { return }
        do {
            let player = try ensureLocalOutput(sampleRate: sampleRate)
            let frames = pcm.count / 2
            guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                             channels: 1, interleaved: false),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
                failActive(L("无法创建音频缓冲区", "Couldn't create an audio buffer"))
                return
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            pcm.withUnsafeBytes { raw in
                guard let dst = buffer.floatChannelData?[0] else { return }
                for i in 0..<frames {
                    let s = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                    dst[i] = Float(s) / 32768.0
                }
            }
            if localFirstAudioAt == nil {
                localFirstAudioAt = Date()
                lastFirstChunkMs = Date().timeIntervalSince(localStartTime) * 1000
            }
            let segment = localSegment
            buffersScheduled += 1
            player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.localBufferPlayed(token: token, segment: segment)
                }
            }
        } catch {
            failActive(L("本地语音播放失败：\(error.localizedDescription)", "Local speech playback failed: \(error.localizedDescription)"))
        }
    }

    private func handleLocalDone(token: Int) {
        guard localActive, token == localToken else { return }
        localSynthesisDone = true
        checkSegmentComplete(token: token)
    }

    private func localBufferPlayed(token: Int, segment: Int) {
        guard localActive, token == localToken, segment == localSegment else { return }
        buffersPlayed += 1
        checkSegmentComplete(token: token)
    }

    private func checkSegmentComplete(token: Int) {
        guard localActive, token == localToken else { return }
        guard localSynthesisDone, buffersPlayed >= buffersScheduled else { return }
        if localIndex + 1 < localChunks.count {
            localIndex += 1
            requestLocalSegment(token: token)
        } else {
            finishLocal(token: token)
        }
    }

    private func finishLocal(token: Int) {
        guard localActive, token == localToken else { return }
        localActive = false
        active = false
        clearLocalCallbacks()
        stopLocalOutput()
        let cb = finishHandler
        failureHandler = nil
        finishHandler = nil
        cb?()
    }

    private func handleLocalFailure(token: Int, message: String) {
        guard localActive, token == localToken else { return }
        failActive(message)
    }

    private func failActive(_ message: String) {
        lastFailure = message
        active = false
        localActive = false
        localToken += 1
        clearLocalCallbacks()
        stopLocalOutput()
        systemActive = false
        pendingCount = 0
        activeUtterances.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
        let fail = failureHandler
        failureHandler = nil
        finishHandler = nil
        fail?(message)
    }

    private func completeWithFinish() {
        active = false
        let cb = finishHandler
        finishHandler = nil
        failureHandler = nil
        cb?()
    }

    private func ensureLocalOutput(sampleRate: Double) throws -> AVAudioPlayerNode {
        if let engine = localAudioEngine, let player = localPlayer, abs(localSampleRate - sampleRate) < 0.5 {
            if !engine.isRunning { try engine.start() }
            if !player.isPlaying { player.play() }
            return player
        }
        stopLocalOutput()
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: 1, interleaved: false) else {
            throw NSError(domain: "FledgeVoice", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L("不支持的音频格式", "Unsupported audio format")])
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        if let hint = VoiceSpeaker.outputDeviceNameHint,
           let dev = AudioDeviceUtil.deviceID(namedContains: hint, input: false),
           dev != AudioDeviceUtil.defaultDeviceID(input: false),
           let unit = engine.outputNode.audioUnit {
            AudioDeviceUtil.setCurrentDevice(dev, on: unit)
        }
        engine.prepare()
        try engine.start()
        player.play()
        localAudioEngine = engine
        localPlayer = player
        localSampleRate = sampleRate
        return player
    }

    private func stopLocalOutput() {
        localPlayer?.stop()
        if let engine = localAudioEngine, engine.isRunning { engine.stop() }
        localPlayer = nil
        localAudioEngine = nil
        localSampleRate = 0
    }

    // MARK: System engine (explicit fallback)

    private func startSystem(text: String, locale: String, speed: Double) {
        lastUsedEngine = .system
        let chunks = VoiceSpeaker.segments(of: text)
        guard !chunks.isEmpty else { completeWithFinish(); return }
        let lang = locale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (Loc.isEnglish ? "en-US" : "zh-CN")
            : locale
        lastFailure = nil
        pendingCount = chunks.count
        systemActive = true
        active = true
        let voice = AVSpeechSynthesisVoice(language: lang)
        if voice == nil {
            lastFailure = "system voice unavailable for \(lang)"
        }
        let fallbackVoice = voice ?? AVSpeechSynthesisVoice(language: lang.hasPrefix("zh") ? "zh-CN" : "en-US")
        let rate = VoiceSpeaker.utteranceRate(forSpeed: speed)
        for chunk in chunks {
            let utterance = AVSpeechUtterance(string: chunk)
            utterance.voice = fallbackVoice
            utterance.rate = rate
            utterance.volume = 1.0
            utterance.postUtteranceDelay = 0
            activeUtterances.insert(ObjectIdentifier(utterance))
            synthesizer.speak(utterance)
        }
    }

    // MARK: AVSpeechSynthesizerDelegate (system fallback)

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async { [weak self] in
            self?.handleFinish(id)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async { [weak self] in
            self?.handleCancel(id)
        }
    }

    private func handleFinish(_ id: ObjectIdentifier) {
        guard systemActive, activeUtterances.remove(id) != nil else { return }
        pendingCount -= 1
        guard pendingCount <= 0 else { return }
        systemActive = false
        active = false
        pendingCount = 0
        let cb = finishHandler
        finishHandler = nil
        failureHandler = nil
        cb?()
    }

    private func handleCancel(_ id: ObjectIdentifier) {
        guard systemActive, activeUtterances.remove(id) != nil else { return }
        systemActive = false
        active = false
        pendingCount = 0
        activeUtterances.removeAll()
        let fail = failureHandler
        finishHandler = nil
        failureHandler = nil
        fail?("speech playback was interrupted")
    }
}
