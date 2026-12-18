import Foundation

/// Client for the bundled local speech runtime (`scripts/voice_service.py`),
/// which runs as a long-lived child process using the private Python venv and
/// on-device sherpa-onnx models (Kokoro TTS + streaming Zipformer ASR).
/// No cloud service and no system speech APIs are involved.
final class LocalVoice {
    static let shared = LocalVoice()

    private let lock = NSLock()
    private let ioLock = NSLock()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var nextID = 1
    private var ttsID: Int?
    private var asrID: Int?
    private var stopping = false

    // Callbacks — always invoked on the main queue.
    var onTTSAudio: ((Int, Data, Double, Float) -> Void)?
    var onTTSDone: ((Int, Double, Int, Double) -> Void)?
    var onTTSCancelled: ((Int) -> Void)?
    var onASRPartial: ((Int, String) -> Void)?
    var onASRFinal: ((Int, String, String) -> Void)?
    var onASRSilence: ((Int) -> Void)?
    var onTTSFailure: ((Int, String) -> Void)?
    var onASRFailure: ((Int, String) -> Void)?

    // MARK: - Locations

    static var voiceDir: String {
        if let env = ProcessInfo.processInfo.environment["FLEDGE_VOICE_DIR"], !env.isEmpty {
            return env
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Fledge/Voice")
    }

    static var pythonPath: String { voiceDir + "/venv/bin/python" }
    static var modelsDir: String { voiceDir + "/models" }

    static var scriptPath: String? {
        if let env = ProcessInfo.processInfo.environment["FLEDGE_VOICE_SCRIPT"], FileManager.default.isExecutableFile(atPath: env) {
            return env
        }
        if let res = Bundle.main.resourceURL?.appendingPathComponent("voice_service.py").path,
           FileManager.default.fileExists(atPath: res) {
            return res
        }
        let candidates = [
            FileManager.default.currentDirectoryPath + "/scripts/voice_service.py",
            ((#filePath as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                .appending("/../../scripts/voice_service.py")
        ]
        for c in candidates {
            let p = (c as NSString).standardizingPath
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return nil
    }

    static var setupScriptPath: String? {
        if let res = Bundle.main.resourceURL?.appendingPathComponent("setup_voice.py").path,
           FileManager.default.fileExists(atPath: res) {
            return res
        }
        let p = FileManager.default.currentDirectoryPath + "/scripts/setup_voice.py"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    /// True when the Python venv and both model directories are present.
    static var installed: Bool {
        let fm = FileManager.default
        let asr = modelsDir + "/sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20"
        let tts = modelsDir + "/kokoro-int8-multi-lang-v1_1"
        let need = [
            pythonPath,
            scriptPath ?? "",
            asr + "/tokens.txt",
            asr + "/encoder-epoch-99-avg-1.int8.onnx",
            asr + "/decoder-epoch-99-avg-1.int8.onnx",
            asr + "/joiner-epoch-99-avg-1.int8.onnx",
            tts + "/model.int8.onnx",
            tts + "/voices.bin",
            tts + "/tokens.txt",
            tts + "/lexicon-us-en.txt",
            tts + "/lexicon-zh.txt"
        ]
        return !need.contains { $0.isEmpty || !fm.fileExists(atPath: $0) }
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return process?.isRunning ?? false
    }

    // MARK: - Process lifecycle

    /// Starts the runtime if needed. Returns false with a reason when unavailable.
    @discardableResult
    func ensureStarted() -> (ok: Bool, message: String) {
        lock.lock()
        defer { lock.unlock() }
        if let p = process, p.isRunning { return (true, "") }
        guard LocalVoice.installed, let script = LocalVoice.scriptPath else {
            return (false, L("本地语音模型尚未安装", "Local voice models are not installed"))
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: LocalVoice.pythonPath)
        p.arguments = ["-u", script, "--voice-dir", LocalVoice.voiceDir]
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        p.environment = env

        stdoutBuffer = Data()
        stopping = false
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.consumeOutput(data)
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { return }
            if let s = String(data: data, encoding: .utf8), !s.isEmpty {
                FileHandle.standardError.write(("[voice] " + s).data(using: .utf8) ?? Data())
            }
        }
        p.terminationHandler = { [weak self] proc in
            guard let self else { return }
            let status = proc.terminationStatus
            self.lock.lock()
            let wasStopping = self.stopping
            self.process = nil
            self.stdinHandle = nil
            self.lock.unlock()
            if !wasStopping && status != 0 {
                DispatchQueue.main.async {
                    let msg = L("本地语音进程意外退出（代码 \(status)）", "The local voice process exited unexpectedly (code \(status))")
                    if let id = self.asrID { self.onASRFailure?(id, msg); self.asrID = nil }
                    if let id = self.ttsID { self.onTTSFailure?(id, msg); self.ttsID = nil }
                }
            }
        }
        do {
            try p.run()
        } catch {
            return (false, L("无法启动本地语音进程：\(error.localizedDescription)", "Couldn't start the local voice process: \(error.localizedDescription)"))
        }
        process = p
        stdinHandle = inPipe.fileHandleForWriting
        return (true, "")
    }

    /// Starts loading the models ahead of the first request (best effort).
    func prewarm() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = self?.ensureStarted()
        }
    }

    func shutdown() {
        lock.lock()
        stopping = true
        let p = process
        let handle = stdinHandle
        process = nil
        stdinHandle = nil
        lock.unlock()
        if let d = "{\"cmd\":\"shutdown\"}\n".data(using: .utf8) { try? handle?.write(contentsOf: d) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
            if let p, p.isRunning { p.terminate() }
        }
    }

    // MARK: - Messaging

    private func nextRequestID() -> Int {
        lock.lock(); defer { lock.unlock() }
        let id = nextID
        nextID += 1
        return id
    }

    @discardableResult
    private func send(_ obj: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
              var line = String(data: data, encoding: .utf8) else { return false }
        line += "\n"
        guard let payload = line.data(using: .utf8) else { return false }
        ioLock.lock()
        defer { ioLock.unlock() }
        lock.lock()
        let handle = stdinHandle
        let running = process?.isRunning ?? false
        lock.unlock()
        guard running, let handle else { return false }
        do {
            try handle.write(contentsOf: payload)
            return true
        } catch {
            return false
        }
    }

    private func consumeOutput(_ data: Data) {
        lock.lock()
        stdoutBuffer.append(data)
        var lines: [Data] = []
        while let idx = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<idx)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...idx)
            if !line.isEmpty { lines.append(line) }
        }
        lock.unlock()
        for line in lines { handleLine(line) }
    }

    private func handleLine(_ line: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = obj["type"] as? String else { return }
        let id = (obj["id"] as? NSNumber)?.intValue
        // Stale messages from an interrupted request are dropped based on the
        // active id at receive time (never re-check the mutable id after an
        // async hop, or a chunk arriving just before tts_done would be lost).
        lock.lock()
        let ttsActive = (id != nil && ttsID == id)
        let asrActive = (id != nil && asrID == id)
        lock.unlock()

        switch type {
        case "ready":
            // Models are loaded and warm.
            break
        case "tts_audio":
            guard ttsActive, let id, let b64 = obj["pcm"] as? String, let pcm = Data(base64Encoded: b64) else { return }
            let sr = (obj["sr"] as? NSNumber)?.doubleValue ?? 24000
            let progress = (obj["progress"] as? NSNumber)?.floatValue ?? 0
            DispatchQueue.main.async { [weak self] in
                self?.onTTSAudio?(id, pcm, sr, progress)
            }
        case "tts_done":
            guard ttsActive, let id else { return }
            let sr = (obj["sr"] as? NSNumber)?.doubleValue ?? 24000
            let ms = (obj["ms"] as? NSNumber)?.intValue ?? 0
            let firstMs = (obj["first_ms"] as? NSNumber)?.doubleValue ?? 0
            lock.lock()
            if ttsID == id { ttsID = nil }
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                self?.onTTSDone?(id, sr, ms, firstMs)
            }
        case "tts_cancelled":
            guard ttsActive, let id else { return }
            lock.lock()
            if ttsID == id { ttsID = nil }
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                self?.onTTSCancelled?(id)
            }
        case "asr_partial":
            guard asrActive, let id, let text = obj["text"] as? String else { return }
            DispatchQueue.main.async { [weak self] in
                self?.onASRPartial?(id, text)
            }
        case "asr_final":
            guard asrActive, let id else { return }
            let text = (obj["text"] as? String) ?? ""
            let reason = (obj["reason"] as? String) ?? "stop"
            lock.lock()
            if asrID == id { asrID = nil }
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                self?.onASRFinal?(id, text, reason)
            }
        case "asr_silence":
            guard asrActive, let id else { return }
            DispatchQueue.main.async { [weak self] in
                self?.onASRSilence?(id)
            }
        case "error":
            let stage = (obj["stage"] as? String) ?? ""
            let msg = (obj["message"] as? String) ?? "unknown"
            if stage == "tts", let id, ttsActive {
                lock.lock()
                if ttsID == id { ttsID = nil }
                lock.unlock()
                DispatchQueue.main.async { [weak self] in self?.onTTSFailure?(id, msg) }
            } else if stage == "asr", let id, asrActive {
                lock.lock()
                if asrID == id { asrID = nil }
                lock.unlock()
                DispatchQueue.main.async { [weak self] in self?.onASRFailure?(id, msg) }
            }
        default:
            break
        }
    }

    // MARK: - TTS

    /// Starts speaking `text`. Any previous utterance is interrupted first.
    @discardableResult
    func speak(text: String, locale: String, speed: Double = 1.0, sid: Int? = nil) -> Int? {
        let res = ensureStarted()
        guard res.ok else {
            onTTSFailure?(-1, res.message)
            return nil
        }
        let id = nextRequestID()
        lock.lock()
        ttsID = id
        lock.unlock()
        var obj: [String: Any] = [
            "cmd": "tts",
            "id": id,
            "text": text,
            "locale": locale,
            "speed": speed
        ]
        if let sid { obj["sid"] = sid }
        if !send(obj) {
            lock.lock(); if ttsID == id { ttsID = nil }; lock.unlock()
            onTTSFailure?(id, L("无法写入本地语音进程", "Couldn't write to the local voice process"))
            return nil
        }
        return id
    }

    func stopSpeaking() {
        lock.lock()
        let had = ttsID != nil
        ttsID = nil
        lock.unlock()
        if had { send(["cmd": "tts_cancel"]) }
    }

    // MARK: - ASR

    @discardableResult
    func startASR(locale: String) -> Int? {
        let res = ensureStarted()
        guard res.ok else {
            onASRFailure?(-1, res.message)
            return nil
        }
        let id = nextRequestID()
        lock.lock()
        asrID = id
        lock.unlock()
        if !send(["cmd": "asr_start", "id": id, "locale": locale]) {
            lock.lock(); if asrID == id { asrID = nil }; lock.unlock()
            onASRFailure?(id, L("无法写入本地语音进程", "Couldn't write to the local voice process"))
            return nil
        }
        return id
    }

    func sendAudio(_ pcm: Data, id: Int) {
        guard !pcm.isEmpty else { return }
        let obj: [String: Any] = [
            "cmd": "asr_audio",
            "id": id,
            "pcm": pcm.base64EncodedString()
        ]
        send(obj)
    }

    func stopASR(id: Int, trailing: Data? = nil) {
        var obj: [String: Any] = ["cmd": "asr_stop", "id": id]
        if let trailing, !trailing.isEmpty { obj["pcm"] = trailing.base64EncodedString() }
        send(obj)
    }

    func cancelASR(id: Int) {
        lock.lock()
        if asrID == id { asrID = nil }
        lock.unlock()
        send(["cmd": "asr_cancel", "id": id])
    }

    var activeASRID: Int? {
        lock.lock(); defer { lock.unlock() }
        return asrID
    }
}
