import Foundation
import AVFoundation
import AppKit
import CoreImage
import CoreGraphics

// MARK: - State

/// Lifecycle of an on-demand camera snapshot.
///
/// Fledge never keeps the camera running: it starts a capture session only for
/// the moment needed to grab one still frame, then stops the session and
/// releases the device before the picture is handed to the model. There is no
/// persistent "camera on" state and no live preview.
enum CameraState: Equatable {
    case idle
    case requestingPermission
    case capturing
    case denied
    case unavailable(String)
    case failed(String)

    var isBusy: Bool { self == .requestingPermission || self == .capturing }
    var isCapturing: Bool { self == .capturing }
    var isDenied: Bool { self == .denied }

    /// Error text for the states that failed.
    var problemText: String? {
        switch self {
        case .unavailable(let s), .failed(let s): return s
        default: return nil
        }
    }
}

/// Result of one on-demand snapshot. `.snapshot` carries the single still
/// frame as JPEG; by the time it is returned the capture session has already
/// been stopped and the camera released.
enum CameraSnapshotOutcome: Equatable {
    case snapshot(jpeg: Data)
    case denied
    case unavailable(String)
    case failed(String)
    case cancelled

    var jpeg: Data? {
        if case .snapshot(let data) = self { return data }
        return nil
    }
}

// MARK: - Device selection

/// Picks which video device the snapshot uses. Pure selection logic is
/// separated so it can be verified without touching real hardware.
enum CameraDeviceSelection {
    struct Candidate: Equatable {
        var uniqueID: String
        var isBuiltIn: Bool
        var isVirtual: Bool
    }

    /// Heuristic for virtual cameras (OBS, screen-capture dummies …) that
    /// should only be used when no real camera is present.
    static func isVirtualName(_ name: String) -> Bool {
        let l = name.lowercased()
        return l.contains("obs") || l.contains("virtual") || l.contains("dummy") || l.contains("虚拟")
    }

    /// Prefer a real built-in camera, then any non-virtual device, then
    /// whatever is available (including virtual cameras as a last resort).
    static func pick(_ candidates: [Candidate]) -> Candidate? {
        if let builtIn = candidates.first(where: { $0.isBuiltIn && !$0.isVirtual }) { return builtIn }
        if let real = candidates.first(where: { !$0.isVirtual }) { return real }
        return candidates.first
    }

    static func candidates(from devices: [AVCaptureDevice]) -> [Candidate] {
        devices.map { d in
            Candidate(uniqueID: d.uniqueID,
                      isBuiltIn: d.deviceType == .builtInWideAngleCamera,
                      isVirtual: isVirtualName(d.localizedName + " " + d.modelID))
        }
    }

    /// Best available camera device, or nil when the Mac has none.
    static func bestDevice() -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        let devices = discovery.devices
        if let chosen = pick(candidates(from: devices)) {
            return devices.first(where: { $0.uniqueID == chosen.uniqueID })
        }
        return AVCaptureDevice.default(for: .video)
    }
}

// MARK: - Frame processing

/// Converts a camera pixel buffer into a bounded CGImage + JPEG for the
/// single snapshot attached to an analysis request. Pure helpers are exercised
/// by the self-test.
enum CameraFrameProcessor {
    /// Downscale a CGImage so its longest edge is at most `maxEdge` (never upscale).
    static func scaledImage(from cgImage: CGImage, maxEdge: CGFloat) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        let dims = ScreenCaptureService.scaledDimensions(width: CGFloat(w), height: CGFloat(h), maxEdge: maxEdge)
        if dims.width == w && dims.height == h { return cgImage }
        guard let ctx = CGContext(data: nil,
                                  width: dims.width, height: dims.height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dims.width, height: dims.height))
        return ctx.makeImage()
    }

    /// Scale + JPEG-encode one camera pixel buffer. Runs on the capture queue.
    static func process(pixelBuffer: CVPixelBuffer,
                        maxEdge: CGFloat,
                        quality: CGFloat,
                        context: CIContext) -> (image: CGImage, jpeg: Data?)? {
        let base = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = base.extent
        guard extent.width >= 1, extent.height >= 1 else { return nil }
        let dims = ScreenCaptureService.scaledDimensions(width: extent.width, height: extent.height, maxEdge: maxEdge)
        var ci = base
        let sx = CGFloat(dims.width) / extent.width
        let sy = CGFloat(dims.height) / extent.height
        if abs(sx - 1) > 0.001 || abs(sy - 1) > 0.001 {
            ci = ci.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        let rect = CGRect(x: 0, y: 0, width: dims.width, height: dims.height)
        guard let cg = context.createCGImage(ci, from: rect) else { return nil }
        let jpeg = ScreenCaptureService.jpegData(from: cg, quality: min(1, max(0.1, quality)))
        return (cg, jpeg)
    }
}

// MARK: - Capture pipeline (AVFoundation)

/// Owns the `AVCaptureSession` and the video data output for one snapshot.
/// Nothing is created until `start` is called; `stop` / `stopSynchronously`
/// stop the session, detach the delegate, remove inputs/outputs and release
/// the device.
final class CameraCapturePipeline: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum StartOutcome {
        case started
        case noDevice
        case failed(String)
    }

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "app.fledge.camera.session")
    private let sampleQueue = DispatchQueue(label: "app.fledge.camera.samples", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private let stateLock = NSLock()
    private var accepting = false
    private var lastAccepted: CFTimeInterval = 0
    private var runtimeObserver: NSObjectProtocol?
    /// Created lazily on the serial sample queue (never on the main thread).
    private lazy var ciContext = CIContext(options: nil)

    var uploadMaxEdge: CGFloat = 960
    var jpegQuality: CGFloat = 0.6
    /// Upper bound on how often frames are handed to `onFrame` (the snapshot
    /// manager stops the session on the first delivered frame).
    var framesPerSecond: Double = 15

    /// Called on the main queue for every delivered frame.
    var onFrame: ((NSImage, Data?, Date) -> Void)?
    /// Called on the main queue when the capture session hits a runtime error.
    var onRuntimeError: ((String) -> Void)?

    // MARK: Start / stop

    func start(completion: @escaping (StartOutcome) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard let device = CameraDeviceSelection.bestDevice() else {
                DispatchQueue.main.async { completion(.noDevice) }
                return
            }
            do {
                self.session.beginConfiguration()
                if self.session.canSetSessionPreset(.high) {
                    self.session.sessionPreset = .high
                }
                let input = try AVCaptureDeviceInput(device: device)
                guard self.session.canAddInput(input), self.session.canAddOutput(self.output) else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async {
                        completion(.failed(L("无法添加摄像头输入或输出。", "Couldn't add the camera input or output.")))
                    }
                    return
                }
                self.session.addInput(input)
                self.output.alwaysDiscardsLateVideoFrames = true
                self.output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                self.session.addOutput(self.output)
                self.output.setSampleBufferDelegate(self, queue: self.sampleQueue)
                self.session.commitConfiguration()

                self.stateLock.lock()
                self.accepting = true
                self.lastAccepted = 0
                self.stateLock.unlock()

                self.session.startRunning()
                self.installRuntimeObserver()
                DispatchQueue.main.async { completion(.started) }
            } catch {
                self.session.commitConfiguration()
                DispatchQueue.main.async { completion(.failed(error.localizedDescription)) }
            }
        }
    }

    /// Asynchronous stop: stops capture, detaches the delegate, removes all
    /// inputs and outputs, then calls `completion` on the main queue.
    func stop(completion: (() -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            self?.teardownLocked()
            DispatchQueue.main.async { completion?() }
        }
    }

    /// Blocking stop used on app termination so the camera is released before
    /// the process exits (never called from `sessionQueue`).
    func stopSynchronously() {
        sessionQueue.sync { self.teardownLocked() }
    }

    private func teardownLocked() {
        stateLock.lock()
        accepting = false
        stateLock.unlock()
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for out in session.outputs { session.removeOutput(out) }
        session.commitConfiguration()
        output.setSampleBufferDelegate(nil, queue: nil)
        if let o = runtimeObserver {
            NotificationCenter.default.removeObserver(o)
            runtimeObserver = nil
        }
    }

    private func installRuntimeObserver() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.runtimeObserver == nil else { return }
            self.runtimeObserver = NotificationCenter.default.addObserver(
                forName: .AVCaptureSessionRuntimeError, object: self.session, queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.stateLock.lock()
                    let live = self.accepting
                    self.stateLock.unlock()
                    guard live else { return }
                    let err = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
                    self.onRuntimeError?(err?.localizedDescription ?? L("摄像头采集出现错误。", "The camera capture session reported an error."))
                }
            }
        }
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        stateLock.lock()
        let live = accepting
        let fps = max(1, framesPerSecond)
        let now = CACurrentMediaTime()
        let due = now - lastAccepted >= (1.0 / fps) - 0.004
        if live && due { lastAccepted = now }
        stateLock.unlock()
        guard live, due, let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard let processed = CameraFrameProcessor.process(
            pixelBuffer: pixel, maxEdge: uploadMaxEdge, quality: jpegQuality, context: ciContext
        ) else { return }
        let image = NSImage(cgImage: processed.image, size: NSSize(width: processed.image.width, height: processed.image.height))
        let data = processed.jpeg
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let still = self.accepting
            self.stateLock.unlock()
            guard still else { return }
            self.onFrame?(image, data, Date())
        }
    }
}

// MARK: - CameraManager (one-shot snapshotter)

/// On-demand camera snapshotter.
///
/// The camera is **never** kept on: `captureSnapshot()` asks for macOS camera
/// permission when it has never been asked, starts capture, waits for exactly
/// one frame, stops the session and releases the device — then returns that
/// single still frame as JPEG. Nothing is streamed to the model, nothing is
/// previewed continuously, and nothing is written to disk. There is no idle
/// timer because there is no persistent session to time out.
@MainActor
final class CameraManager: ObservableObject {
    static let defaultSnapshotMaxEdge: CGFloat = 960
    static let defaultSnapshotQuality: CGFloat = 0.6
    static let defaultWaitSeconds: TimeInterval = 3.0

    @Published private(set) var state: CameraState = .idle
    /// Last problem (denied / no camera / failure); cleared on a new capture
    /// or a successful snapshot.
    @Published private(set) var lastProblem: String?

    /// Longest edge and JPEG quality of the snapshot attached to the request.
    var snapshotMaxEdge: CGFloat = CameraManager.defaultSnapshotMaxEdge
    var snapshotQuality: CGFloat = CameraManager.defaultSnapshotQuality
    /// How long to wait for the camera's first frame before giving up.
    var waitSeconds: TimeInterval = CameraManager.defaultWaitSeconds

    /// Test seam: when true no AVFoundation session is created and no real
    /// camera or permission dialog is touched. `testSnapshotJPEG` is returned
    /// as the captured still and `testAuthStatus` simulates the authorization.
    var testMode = false
    var testSnapshotJPEG: Data?
    var testAuthStatus: AVAuthorizationStatus = .authorized

    private var pipeline: CameraCapturePipeline?
    private var continuation: CheckedContinuation<CameraSnapshotOutcome, Never>?
    private var timeoutWork: DispatchWorkItem?
    private var generation: UInt64 = 0

    var isBusy: Bool { state.isBusy }
    var isCapturing: Bool { state.isCapturing }

    /// User-facing text for a refused/denied camera permission.
    static var deniedText: String {
        L("系统还没有允许初羽使用摄像头。请点「请求权限」触发系统「允许」弹窗，或到「系统设置 › 隐私与安全性 › 摄像头」打开「初羽」的开关（该列表只列出请求过权限的应用，没有手动“+”添加入口），然后再试一次。",
          "macOS hasn't allowed Fledge to use the camera yet. Click “Request permission” for the system Allow dialog, or turn on Fledge in System Settings › Privacy & Security › Camera (the list only shows apps that have asked, with no “+” button), then try again.")
    }

    // MARK: Snapshot

    /// Capture exactly one still frame and release the camera before
    /// returning. Requests camera permission when it was never asked; never
    /// leaves the camera on. Only one capture runs at a time (a concurrent
    /// call is answered with `.cancelled`).
    func captureSnapshot(waitingUpTo timeout: TimeInterval? = nil) async -> CameraSnapshotOutcome {
        guard !state.isBusy, continuation == nil else { return .cancelled }
        lastProblem = nil

        if testMode {
            switch testAuthStatus {
            case .authorized:
                state = .capturing
                guard let jpeg = testSnapshotJPEG else {
                    let msg = L("测试模式没有可用的测试画面。", "No test frame is available in test mode.")
                    state = .failed(msg)
                    lastProblem = msg
                    return .failed(msg)
                }
                state = .idle
                return .snapshot(jpeg: jpeg)
            default:
                state = .denied
                lastProblem = Self.deniedText
                return .denied
            }
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return await captureAuthorized(waitingUpTo: timeout ?? waitSeconds)
        case .notDetermined:
            state = .requestingPermission
            let gen = generation
            let granted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                AVCaptureDevice.requestAccess(for: .video) { ok in cont.resume(returning: ok) }
            }
            guard generation == gen, state == .requestingPermission else { return .cancelled }
            guard granted else {
                state = .denied
                lastProblem = Self.deniedText
                return .denied
            }
            return await captureAuthorized(waitingUpTo: timeout ?? waitSeconds)
        case .denied, .restricted:
            state = .denied
            lastProblem = Self.deniedText
            return .denied
        @unknown default:
            let msg = L("无法访问摄像头权限。", "Camera access is unavailable.")
            state = .failed(msg)
            lastProblem = msg
            return .failed(msg)
        }
    }

    private func captureAuthorized(waitingUpTo timeout: TimeInterval) async -> CameraSnapshotOutcome {
        guard state != .capturing, continuation == nil else { return .cancelled }
        generation &+= 1
        let gen = generation
        state = .capturing
        let limit = max(0.2, timeout)
        return await withCheckedContinuation { (cont: CheckedContinuation<CameraSnapshotOutcome, Never>) in
            continuation = cont
            let p = CameraCapturePipeline()
            p.uploadMaxEdge = snapshotMaxEdge
            p.jpegQuality = snapshotQuality
            p.framesPerSecond = 15
            p.onFrame = { [weak self] _, jpeg, _ in
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen, self.state == .capturing else { return }
                    if let jpeg {
                        self.finishSnapshot(.snapshot(jpeg: jpeg), generation: gen)
                    } else {
                        self.finishSnapshot(.failed(L("无法把摄像头画面压缩为 JPEG。", "Couldn't compress the camera frame as JPEG.")), generation: gen)
                    }
                }
            }
            p.onRuntimeError = { [weak self] message in
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen, self.state == .capturing else { return }
                    self.finishSnapshot(.failed(message), generation: gen)
                }
            }
            pipeline = p
            p.start { [weak self] outcome in
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen, self.state == .capturing else { return }
                    switch outcome {
                    case .started:
                        break
                    case .noDevice:
                        self.finishSnapshot(.unavailable(L("未检测到可用的摄像头。", "No available camera was found.")), generation: gen)
                    case .failed(let message):
                        self.finishSnapshot(.failed(message), generation: gen)
                    }
                }
            }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen, self.state == .capturing else { return }
                    self.finishSnapshot(.failed(L("摄像头没有在限定时间内返回画面，请确认摄像头未被其他应用占用后再试。",
                                                  "The camera didn't return a frame in time — make sure no other app is using it and try again.")), generation: gen)
                }
            }
            timeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: work)
        }
    }

    /// Releases the camera first, then resolves the awaiting caller.
    private func finishSnapshot(_ outcome: CameraSnapshotOutcome, generation gen: UInt64) {
        guard gen == generation else { return }
        timeoutWork?.cancel()
        timeoutWork = nil
        let p = pipeline
        pipeline = nil
        let finalize: () -> Void = { [weak self] in
            guard let self else { return }
            switch outcome {
            case .snapshot:
                self.state = .idle
                self.lastProblem = nil
            case .denied:
                self.state = .denied
                self.lastProblem = Self.deniedText
            case .unavailable(let message), .failed(let message):
                self.state = .failed(message)
                self.lastProblem = message
            case .cancelled:
                self.state = .idle
            }
            let cont = self.continuation
            self.continuation = nil
            cont?.resume(returning: outcome)
        }
        if let p {
            p.stop(completion: finalize)
        } else {
            finalize()
        }
    }

    // MARK: Cancel / shutdown

    /// Abort an in-flight permission request or capture (Stop button, privacy
    /// switch turned off, settings change). Releases the camera and resolves
    /// the awaiting caller with `.cancelled`.
    func cancel() {
        generation &+= 1
        timeoutWork?.cancel()
        timeoutWork = nil
        let p = pipeline
        pipeline = nil
        let cont = continuation
        continuation = nil
        let finish: () -> Void = { [weak self] in
            self?.state = .idle
            cont?.resume(returning: .cancelled)
        }
        if let p {
            p.stop(completion: finish)
        } else {
            state = .idle
            finish()
        }
    }

    /// Blocking shutdown on app termination so the camera is released before
    /// the process exits.
    func shutdownSynchronously() {
        generation &+= 1
        timeoutWork?.cancel()
        timeoutWork = nil
        let p = pipeline
        pipeline = nil
        p?.stopSynchronously()
        state = .idle
        let cont = continuation
        continuation = nil
        cont?.resume(returning: .cancelled)
    }

    /// Clear a denied/failed badge (e.g. after the user changed the privacy
    /// switch or permission). Ignored while a capture is in flight.
    func clearProblem() {
        guard !state.isBusy else { return }
        state = .idle
        lastProblem = nil
    }
}

// MARK: - Natural-language camera intent

/// Recognizes when the user's message explicitly needs a camera snapshot:
/// questions about the physical world such as "我手里拿的是什么" or
/// "打开摄像头看看这是什么" (and explicit requests to stop).
/// Pure and self-tested.
enum CameraIntent: Equatable {
    case open
    case close
    case none

    static func detect(_ prompt: String) -> CameraIntent {
        let raw = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return .none }
        let s = raw.lowercased()

        // Explicit negation never triggers a snapshot.
        let negations = ["不要打开摄像头", "别打开摄像头", "不要开摄像头", "别开摄像头", "不用摄像头", "不需要摄像头",
                         "不要拍照", "别拍照", "不用拍", "先别拍", "不要拍摄",
                         "don't open the camera", "do not open the camera", "don't turn on the camera",
                         "no camera", "don't take a photo", "do not take a photo",
                         "don't take a picture", "do not take a picture", "without the camera"]
        if negations.contains(where: { s.contains($0) }) { return .none }

        let closeZh = ["关闭摄像头", "关掉摄像头", "关摄像头", "停掉摄像头", "停止摄像头", "关闭相机", "关掉相机", "关相机",
                       "关掉摄像", "关闭摄像", "取消拍照", "取消拍摄", "停止拍摄", "别拍了"]
        let closeEn = ["turn off the camera", "turn the camera off", "close the camera", "camera off", "stop the camera",
                       "disable the camera", "shut the camera", "cancel the snapshot", "cancel the camera", "stop taking pictures"]
        if closeZh.contains(where: { s.contains($0) }) || closeEn.contains(where: { s.contains($0) }) {
            return .close
        }

        // Physical / "look at what I'm holding" questions and explicit camera
        // requests. Screen-only tasks ("summarize this page") never match.
        let openZh = ["打开摄像头", "开启摄像头", "开摄像头", "启动摄像头", "打开相机", "开启相机", "打开摄像",
                      "用摄像头", "摄像头看", "摄像头拍", "摄像头帮我", "摄像头帮我看", "看摄像头", "摄像头画面", "摄像头的画面",
                      "拍照看看", "拍张照", "拍一张", "拍个照", "拍一下", "拍给我看",
                      "我手里", "我手上", "手里拿的", "手里拿着", "手上拿着", "手里是什么", "手上是什么",
                      "看看我拿", "看看我现在", "看看我的手里", "看看我展示", "看看我展示的东西", "看看现场", "看看实时", "看下现场"]
        let openEn = ["open the camera", "turn on the camera", "start the camera", "camera on", "use the camera",
                      "through the camera", "look at me", "look at what i", "what am i holding", "what's in my hand",
                      "what is in my hand", "what do i have in my hand", "see what i'm holding", "see what i am holding",
                      "in my hand", "show you something", "what am i showing", "live camera", "camera view",
                      "turn the camera on", "take a photo", "take a picture", "camera snapshot", "look at this thing"]
        if openZh.contains(where: { s.contains($0) }) || openEn.contains(where: { s.contains($0) }) {
            return .open
        }
        return .none
    }

    static func isOpenRequest(_ prompt: String) -> Bool { detect(prompt) == .open }
    static func isCloseRequest(_ prompt: String) -> Bool { detect(prompt) == .close }
}
