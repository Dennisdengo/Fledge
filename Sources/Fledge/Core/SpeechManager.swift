import Foundation
import AVFoundation
import AudioToolbox
import Speech

// MARK: - Speech language

enum SpeechLocale {
    static let auto = "auto"

    /// Choices offered in Settings. "auto" follows the interface language.
    static let supported: [(code: String, zh: String, en: String)] = [
        (auto, "跟随界面语言", "Follow interface language"),
        ("zh-CN", "中文（普通话）", "Chinese (Mandarin)"),
        ("en-US", "English", "English")
    ]

    static func isAuto(_ setting: String) -> Bool {
        let code = setting.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return code.isEmpty || code == auto
    }

    /// Resolve the effective BCP-47 recognition locale: "auto" follows
    /// `Loc.isEnglish`, anything else is used verbatim.
    static func effective(_ setting: String) -> String {
        if isAuto(setting) { return Loc.isEnglish ? "en-US" : "zh-CN" }
        return setting.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func displayName(for code: String) -> String {
        if isAuto(code) { return Loc.isEnglish ? supported[0].en : supported[0].zh }
        if let hit = supported.first(where: { $0.code == code }) {
            return Loc.isEnglish ? hit.en : hit.zh
        }
        return code
    }
}

// MARK: - Permissions & failures

enum SpeechPermissionIssue: Equatable {
    case microphone
    case speechRecognition
    case both

    /// Localized at access time so it follows `Loc.lang` immediately.
    var message: String {
        switch self {
        case .microphone:
            return L("缺少麦克风权限：请到「系统设置 › 隐私与安全性 › 麦克风」允许初羽访问。",
                     "Microphone access is missing: allow Fledge in System Settings › Privacy & Security › Microphone.")
        case .speechRecognition:
            return L("缺少语音识别权限：请到「系统设置 › 隐私与安全性 › 语音识别」允许初羽访问。",
                     "Speech Recognition access is missing: allow Fledge in System Settings › Privacy & Security › Speech Recognition.")
        case .both:
            return L("缺少麦克风与语音识别权限：请到「系统设置 › 隐私与安全性」允许初羽访问这两项。",
                     "Microphone and Speech Recognition access are missing: allow Fledge both in System Settings › Privacy & Security.")
        }
    }

    /// System Settings privacy anchor.
    var settingsAnchor: String {
        switch self {
        case .microphone: return "Privacy_Microphone"
        case .speechRecognition: return "Privacy_SpeechRecognition"
        case .both: return "Privacy"
        }
    }
}

// MARK: - Timing policy

enum SpeechTiming {
    /// Auto-finish after 2 seconds without speech activity (audio level or partial text).
    static let silenceTimeout: TimeInterval = 2.0
    /// Safety cap for a single utterance / hands-free listening turn.
    static let maxDuration: TimeInterval = 45.0
    /// How long to wait for the final recognition result after stopping capture.
    static let finalFallback: TimeInterval = 1.2
    static let monitorInterval: TimeInterval = 0.15
    /// Normalized RMS level above which audio counts as speech activity.
    /// Kept low enough that quiet speech (low input gain, low speaker volume
    /// during loopback tests) still refreshes the silence timer, while typical
    /// microphone noise floor stays below it.
    static let levelThreshold: Double = 0.02
}

// MARK: - Pure speech-input state machine (self-testable)

enum SpeechInputPhase: String, Equatable {
    case idle
    case requestingPermission
    case starting
    case listening
    case finishing
    case failed
}

enum SpeechInputEvent: Equatable {
    case start
    case permissionGranted
    case permissionDenied(SpeechPermissionIssue)
    case failure(String)
    case captureStarted
    case partial(String)
    case release
    case silenceTimeout
    case maxDuration
    case final(String)
    case cancel
}

enum SpeechInputEffect: Equatable {
    case none
    case requestPermissions
    case startCapture
    case stopCapture
    case deliver(String)
    case idle
    case discard
    case resetAudio
    case fail(SpeechPermissionIssue)
    case failMessage(String)
}

struct SpeechStateMachine: Equatable {
    private(set) var phase: SpeechInputPhase = .idle
    private(set) var partial: String = ""
    private(set) var discard: Bool = false

    mutating func handle(_ event: SpeechInputEvent) -> SpeechInputEffect {
        switch event {
        case .start:
            guard phase == .idle || phase == .failed else { return .none }
            phase = .requestingPermission
            partial = ""
            discard = false
            return .requestPermissions

        case .permissionGranted:
            guard phase == .requestingPermission else { return .none }
            phase = .starting
            return .startCapture

        case .permissionDenied(let issue):
            guard phase == .requestingPermission || phase == .starting else { return .none }
            phase = .failed
            partial = ""
            discard = false
            return .fail(issue)

        case .failure(let message):
            guard phase != .idle, phase != .failed else { return .none }
            phase = .failed
            partial = ""
            discard = false
            return .failMessage(message)

        case .captureStarted:
            guard phase == .starting else { return .none }
            phase = .listening
            return .none

        case .partial(let text):
            guard phase == .listening else { return .none }
            if !discard { partial = text }
            return .none

        case .release, .silenceTimeout, .maxDuration:
            guard phase == .listening else { return .none }
            phase = .finishing
            return .stopCapture

        case .final(let text):
            guard phase == .finishing else { return .none }
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosen = clean.isEmpty ? fallback : clean
            let wasDiscard = discard
            phase = .idle
            partial = ""
            discard = false
            if wasDiscard { return .discard }
            return chosen.isEmpty ? .idle : .deliver(chosen)

        case .cancel:
            switch phase {
            case .idle, .failed:
                return .none
            default:
                phase = .idle
                partial = ""
                discard = false
                return .resetAudio
            }
        }
    }
}

// MARK: - Local ASR audio bridge

/// Thread-safe bridge that buffers microphone audio into 100 ms chunks of
/// 16 kHz mono Int16 PCM for the local streaming ASR service. The tap runs on
/// the audio thread; JSON encoding and pipe writes happen on a private queue.
final class LocalASRFeeder {
    private let queue = DispatchQueue(label: "app.fledge.speech.asr")
    private let voice: LocalVoice
    private let flushBytes = 3200 // 100 ms at 16 kHz mono Int16
    private var asrID: Int?
    private var pending = Data()

    init(voice: LocalVoice = .shared) {
        self.voice = voice
    }

    func start(id: Int) {
        queue.sync {
            asrID = id
            pending.removeAll(keepingCapacity: true)
        }
    }

    func feed(_ pcm: Data) {
        guard !pcm.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, let id = self.asrID else { return }
            self.pending.append(pcm)
            if self.pending.count >= self.flushBytes {
                let chunk = self.pending
                self.pending.removeAll(keepingCapacity: true)
                self.voice.sendAudio(chunk, id: id)
            }
        }
    }

    /// Stops feeding and returns any buffered trailing audio for `asr_stop`.
    func stop(id: Int) -> Data {
        queue.sync {
            guard asrID == id else { return Data() }
            asrID = nil
            let rest = pending
            pending.removeAll(keepingCapacity: true)
            return rest
        }
    }

    func clear() {
        queue.sync {
            asrID = nil
            pending.removeAll(keepingCapacity: true)
        }
    }
}

// MARK: - SpeechManager (local ASR default / system Speech fallback)

/// Push-to-talk / hands-free speech input.
///
/// Default engine: the local open-source streaming Zipformer ASR provided by
/// `LocalVoice` (offline, low latency, live partial results). Only Microphone
/// permission is required. The explicit fallback `VoiceEngineKind.system`
/// uses Apple's Speech framework and also requires Speech Recognition.
///
/// Partial transcripts stream into the input box while the user speaks;
/// releasing the hotkey (or 2 seconds of silence / 45 seconds max) finalizes
/// and sends the transcript.
@MainActor
final class SpeechManager: ObservableObject {
    /// Optional device name filter for input; nil uses the system default.
    static var inputDeviceNameHint: String?

    @Published var listening = false
    @Published var transcript = ""
    @Published var errorText: String?
    @Published var permissionIssue: SpeechPermissionIssue?
    @Published var phase: SpeechInputPhase = .idle
    /// Normalized input level (0…1) for visual feedback while listening.
    @Published var level: Double = 0

    var onUpdate: ((String) -> Void)?
    var onFinish: ((String) -> Void)?
    /// Called when listening ends without any recognized text.
    var onIdle: (() -> Void)?

    private var machine = SpeechStateMachine()
    /// A fresh engine is created for every capture session: reusing one after
    /// a stop / output-device change can leave its cached input format stale,
    /// which makes the next `installTap` throw a format-mismatch exception.
    private var audioEngine = AVAudioEngine()
    /// Previous system default input device when a device hint switched it.
    private var hintSwitchedFromDevice: AudioDeviceID?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var activeEngine: VoiceEngineKind = .local
    private var localASRID: Int?
    private let localFeeder = LocalASRFeeder()
    private var requestedLocale = "zh-CN"
    private var finalFallback: DispatchWorkItem?
    private var monitorTimer: Timer?
    private var tapInstalled = false
    private var startedAt = Date()
    private var lastActivity = Date()

    // MARK: Availability

    static func isRecognizerAvailable(locale: String) -> Bool {
        let resolved = SpeechLocale.effective(locale)
        return SFSpeechRecognizer(locale: Locale(identifier: resolved))?.isAvailable ?? false
    }

    // MARK: Public control

    func toggle(locale: String, engine: VoiceEngineKind = .local) {
        switch machine.phase {
        case .idle, .failed:
            start(locale: locale, engine: engine)
        case .listening:
            stop()
        default:
            cancel()
        }
    }

    func start(locale: String = "", engine: VoiceEngineKind = .local) {
        guard machine.phase == .idle || machine.phase == .failed else { return }
        activeEngine = engine
        requestedLocale = SpeechLocale.effective(locale.isEmpty ? SpeechLocale.auto : locale)
        errorText = nil
        permissionIssue = nil
        transcript = ""
        level = 0
        apply(machine.handle(.start))
    }

    /// User released the hotkey or clicked the mic again: finish now.
    func stop() {
        switch machine.phase {
        case .requestingPermission, .starting:
            apply(machine.handle(.cancel))
        case .listening:
            apply(machine.handle(.release))
        default:
            break
        }
    }

    /// Abort without sending (e.g. Esc / task stop).
    func cancel() {
        apply(machine.handle(.cancel))
    }

    // MARK: Permission flow

    private func requestPermissionsThenStart() {
        checkPermissions { [weak self] issue in
            guard let self else { return }
            if let issue {
                self.apply(self.machine.handle(.permissionDenied(issue)))
            } else {
                self.apply(self.machine.handle(.permissionGranted))
            }
        }
    }

    private func checkPermissions(_ completion: @escaping (SpeechPermissionIssue?) -> Void) {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        // The local open-source ASR engine never touches the system Speech
        // recognizer, so it only needs Microphone access.
        if activeEngine == .local {
            if micStatus == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                    Task { @MainActor in self?.checkPermissions(completion) }
                }
                return
            }
            completion(micStatus == .authorized ? nil : .microphone)
            return
        }

        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        if micStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in self?.checkPermissions(completion) }
            }
            return
        }
        if speechStatus == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                Task { @MainActor in self?.checkPermissions(completion) }
            }
            return
        }
        let micDenied = micStatus != .authorized
        let speechDenied = speechStatus != .authorized
        if micDenied && speechDenied {
            completion(.both)
        } else if micDenied {
            completion(.microphone)
        } else if speechDenied {
            completion(.speechRecognition)
        } else {
            completion(nil)
        }
    }

    // MARK: Capture

    private func beginCapture(locale: String) {
        switch activeEngine {
        case .local: beginLocalCapture(locale: locale)
        case .system: beginSystemCapture(locale: locale)
        }
    }

    /// Default: local streaming Zipformer ASR (offline, partial results).
    private func beginLocalCapture(locale: String) {
        guard LocalVoice.installed else {
            apply(machine.handle(.failure(L("本地语音模型尚未安装：请运行 python3 scripts/setup_voice.py 下载 Kokoro + Zipformer 开源模型，或在「设置 › 语音」切换为系统语音回退。",
                                            "Local speech models aren't installed: run python3 scripts/setup_voice.py to download Kokoro + Zipformer, or switch to the system-speech fallback in Settings › Voice."))))
            return
        }
        let voice = LocalVoice.shared
        voice.onASRPartial = { [weak self] id, text in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.localASRID == id else { return }
                    self.notePartial(text)
                }
            }
        }
        voice.onASRFinal = { [weak self] id, text, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.localASRID == id else { return }
                    self.handleLocalFinal(text)
                }
            }
        }
        voice.onASRSilence = { [weak self] id in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.localASRID == id else { return }
                    // The streaming model reports an endpoint after ~2 s of
                    // pure silence even with no words decoded; the daemon has
                    // already reset its stream, so while still listening we
                    // simply keep going (our own 2 s activity timeout ends a
                    // session when the user really stops). Only honour the
                    // silence once capture is finishing (talk key released /
                    // stopASR with nothing heard).
                    if self.machine.phase == .finishing {
                        self.handleLocalFinal(self.transcript)
                    }
                }
            }
        }
        voice.onASRFailure = { [weak self] id, msg in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.localASRID == id || id == -1 else { return }
                    self.apply(self.machine.handle(.failure(
                        L("本地语音识别失败：\(msg)", "Local speech recognition failed: \(msg)"))))
                }
            }
        }

        let input = prepareFreshInputEngine()
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            apply(machine.handle(.failure(L("没有检测到可用的麦克风输入设备", "No microphone input device was found"))))
            return
        }
        guard let asrId = voice.startASR(locale: locale) else {
            apply(machine.handle(.failure(L("无法启动本地语音识别，请检查本地语音运行时",
                                            "Couldn't start local speech recognition; check the local voice runtime"))))
            return
        }
        localASRID = asrId
        localFeeder.start(id: asrId)
        let feeder = localFeeder
        // format: nil lets AVAudioEngine pick the node's live output format,
        // so a hardware rate / channel change can never mismatch the tap.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            if let lvl = SpeechManager.level(from: buffer) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.noteLevel(lvl) }
                }
            }
            if let pcm = SpeechManager.pcm16kMono(from: buffer) {
                feeder.feed(pcm)
            }
        }
        tapInstalled = true
        apply(machine.handle(.captureStarted))
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            apply(machine.handle(.failure(L("无法启动麦克风：\(error.localizedDescription)",
                                            "Couldn't start the microphone: \(error.localizedDescription)"))))
            return
        }
        startedAt = Date()
        lastActivity = Date()
        startMonitor()
    }

    private func handleLocalFinal(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch machine.phase {
        case .listening:
            if !clean.isEmpty { notePartial(clean) }
            _ = machine.handle(.release)
            syncState()
            stopAudioCapture()
            apply(machine.handle(.final(clean)))
        case .finishing:
            apply(machine.handle(.final(clean)))
        default:
            break
        }
    }

    /// Explicit fallback: Apple's Speech framework recognizer.
    private func beginSystemCapture(locale: String) {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: locale)) else {
            apply(machine.handle(.failure(L("系统语音识别不支持语言「\(locale)」。",
                                            "System speech recognition doesn't support “\(locale)”."))))
            return
        }
        guard rec.isAvailable else {
            apply(machine.handle(.failure(L("系统语音识别当前不可用（\(locale)）：请检查网络或「系统设置 › 键盘 › 听写」是否开启。",
                                            "System speech recognition is unavailable (\(locale)): check your network or Dictation in System Settings › Keyboard."))))
            return
        }
        recognizer = rec

        let input = prepareFreshInputEngine()
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            apply(machine.handle(.failure(L("没有检测到可用的麦克风输入设备", "No microphone input device was found"))))
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if #available(macOS 13.0, *) { request.addsPunctuation = true }
        if rec.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        recognitionRequest = request

        removeTapIfNeeded()
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            request.append(buffer)
            if let lvl = SpeechManager.level(from: buffer) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.noteLevel(lvl) }
                }
            }
        }
        tapInstalled = true

        apply(machine.handle(.captureStarted))
        recognitionTask = rec.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleRecognition(result: result, error: error) }
            }
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            apply(machine.handle(.failure(L("无法启动麦克风：\(error.localizedDescription)",
                                            "Couldn't start the microphone: \(error.localizedDescription)"))))
            return
        }
        startedAt = Date()
        lastActivity = Date()
        startMonitor()
    }

    private func handleRecognition(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result {
            let text = result.bestTranscription.formattedString
            if result.isFinal {
                if machine.phase == .listening {
                    if !text.isEmpty { notePartial(text) }
                    _ = machine.handle(.release)
                    syncState()
                    stopAudioCapture()
                    apply(machine.handle(.final(text)))
                } else if machine.phase == .finishing {
                    apply(machine.handle(.final(text)))
                }
            } else if machine.phase == .listening {
                notePartial(text)
            }
            return
        }
        guard machine.phase != .idle, machine.phase != .failed else { return }
        if let error {
            if machine.phase == .finishing {
                // The final callback failed after we stopped capture — use the
                // partial transcript collected so far.
                finishWithFallback()
            } else {
                let msg = error.localizedDescription
                apply(machine.handle(.failure(L("语音识别出错：\(msg)", "Speech recognition failed: \(msg)"))))
            }
        }
    }

    private func notePartial(_ text: String) {
        guard machine.phase == .listening else { return }
        lastActivity = Date()
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = machine.handle(.partial(clean))
        syncState()
        if !clean.isEmpty {
            transcript = clean
            onUpdate?(clean)
        }
    }

    private func noteLevel(_ value: Double) {
        guard machine.phase == .listening else { return }
        level = value
        if value >= SpeechTiming.levelThreshold { lastActivity = Date() }
    }

    // MARK: Timers

    private func startMonitor() {
        monitorTimer?.invalidate()
        let timer = Timer(timeInterval: SpeechTiming.monitorInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        monitorTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick() {
        guard machine.phase == .listening else { return }
        let now = Date()
        if now.timeIntervalSince(startedAt) >= SpeechTiming.maxDuration {
            apply(machine.handle(.maxDuration))
            return
        }
        if now.timeIntervalSince(lastActivity) >= SpeechTiming.silenceTimeout {
            apply(machine.handle(.silenceTimeout))
        }
    }

    // MARK: Effects

    private func apply(_ effect: SpeechInputEffect) {
        switch effect {
        case .none:
            syncState()

        case .requestPermissions:
            syncState()
            requestPermissionsThenStart()

        case .startCapture:
            syncState()
            beginCapture(locale: requestedLocale)

        case .stopCapture:
            syncState()
            finishCapture()

        case .deliver(let text):
            syncState()
            cleanupAll()
            transcript = text
            level = 0
            listening = false
            onUpdate?(text)
            onFinish?(text)

        case .idle:
            syncState()
            cleanupAll()
            transcript = ""
            level = 0
            listening = false
            onIdle?()

        case .discard:
            syncState()
            cleanupAll()
            transcript = ""
            level = 0
            listening = false

        case .resetAudio:
            syncState()
            cleanupAll()
            transcript = ""
            level = 0
            listening = false

        case .fail(let issue):
            syncState()
            cleanupAll()
            permissionIssue = issue
            errorText = issue.message
            transcript = ""
            level = 0
            listening = false

        case .failMessage(let message):
            syncState()
            cleanupAll()
            permissionIssue = nil
            errorText = message
            transcript = ""
            level = 0
            listening = false
        }
        phase = machine.phase
    }

    private func syncState() {
        phase = machine.phase
        let active = machine.phase == .listening
        if listening != active { listening = active }
    }

    private func finishCapture() {
        stopAudioCapture()
        if activeEngine == .local, let id = localASRID {
            let trailing = localFeeder.stop(id: id)
            LocalVoice.shared.stopASR(id: id, trailing: trailing.isEmpty ? nil : trailing)
        }
        finalFallback?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.finishWithFallback() }
        }
        finalFallback = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SpeechTiming.finalFallback, execute: work)
    }

    private func finishWithFallback() {
        finalFallback?.cancel()
        finalFallback = nil
        guard machine.phase == .finishing else { return }
        apply(machine.handle(.final(transcript)))
    }

    private func stopAudioCapture() {
        if audioEngine.isRunning { audioEngine.stop() }
        removeTapIfNeeded()
        recognitionRequest?.endAudio()
    }

    /// Stop the previous session and return a brand-new engine's input node,
    /// optionally switching the system default input device first (test hint).
    private func prepareFreshInputEngine() -> AVAudioInputNode {
        if audioEngine.isRunning { audioEngine.stop() }
        removeTapIfNeeded()
        if let hint = SpeechManager.inputDeviceNameHint,
           let dev = AudioDeviceUtil.deviceID(namedContains: hint, input: true) {
            if let previous = AudioDeviceUtil.switchDefaultInputDevice(to: dev) {
                hintSwitchedFromDevice = previous
            }
        }
        audioEngine = AVAudioEngine()
        return audioEngine.inputNode
    }

    private func restoreHintDeviceIfNeeded() {
        if let previous = hintSwitchedFromDevice {
            hintSwitchedFromDevice = nil
            AudioDeviceUtil.restoreDefaultInputDevice(previous)
        }
    }

    private func removeTapIfNeeded() {
        guard tapInstalled else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        tapInstalled = false
    }

    private func cleanupAll() {
        finalFallback?.cancel()
        finalFallback = nil
        monitorTimer?.invalidate()
        monitorTimer = nil
        if audioEngine.isRunning { audioEngine.stop() }
        removeTapIfNeeded()
        restoreHintDeviceIfNeeded()
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        recognizer = nil
        if let id = localASRID {
            localASRID = nil
            localFeeder.clear()
            LocalVoice.shared.cancelASR(id: id)
            let voice = LocalVoice.shared
            voice.onASRPartial = nil
            voice.onASRFinal = nil
            voice.onASRSilence = nil
            voice.onASRFailure = nil
        }
        level = 0
    }

    // MARK: Local PCM conversion

    /// Convert an `AVAudioPCMBuffer` (any hardware rate / channel count) into
    /// 16 kHz mono Int16 LE PCM for the local streaming ASR model.
    static func pcm16kMono(from buffer: AVAudioPCMBuffer) -> Data? {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return nil }
        let srcRate = buffer.format.sampleRate
        let channels = Int(buffer.format.channelCount)
        guard srcRate > 0, channels > 0 else { return nil }
        var mono = [Float](repeating: 0, count: frames)
        if let ch = buffer.floatChannelData {
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels { sum += ch[c][i] }
                mono[i] = sum / Float(channels)
            }
        } else if let ch = buffer.int16ChannelData {
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels { sum += Float(ch[c][i]) / 32768.0 }
                mono[i] = sum / Float(channels)
            }
        } else {
            return nil
        }
        let dstRate = 16000.0
        let outCount: Int
        if abs(srcRate - dstRate) < 0.5 {
            outCount = frames
        } else {
            outCount = max(1, Int((Double(frames) * dstRate / srcRate).rounded()))
        }
        var out = [Int16](repeating: 0, count: outCount)
        if abs(srcRate - dstRate) < 0.5 {
            for i in 0..<min(frames, outCount) {
                out[i] = Int16(max(-32768, min(32767, (mono[i] * 32767).rounded())))
            }
        } else {
            let step = srcRate / dstRate
            for i in 0..<outCount {
                let pos = Double(i) * step
                let i0 = min(frames - 1, Int(pos))
                let i1 = min(frames - 1, i0 + 1)
                let frac = Float(pos - Double(i0))
                let s = mono[i0] + (mono[i1] - mono[i0]) * frac
                out[i] = Int16(max(-32768, min(32767, (s * 32767).rounded())))
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    // MARK: Audio level

    static func level(from buffer: AVAudioPCMBuffer) -> Double? {
        let n = Int(buffer.frameLength)
        guard n > 0 else { return nil }
        var sum: Double = 0
        var count = 0
        if let data = buffer.floatChannelData?[0] {
            let step = max(1, n / 512)
            var i = 0
            while i < n {
                let v = Double(data[i])
                sum += v * v
                count += 1
                i += step
            }
        } else if let data = buffer.int16ChannelData?[0] {
            let step = max(1, n / 512)
            var i = 0
            while i < n {
                let v = Double(data[i]) / 32768.0
                sum += v * v
                count += 1
                i += step
            }
        } else {
            return nil
        }
        let rms = (sum / Double(max(1, count))).squareRoot()
        return min(1.0, rms * 6.0)
    }
}
