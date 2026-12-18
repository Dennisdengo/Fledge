import AppKit
import AVFoundation
import Combine
import ApplicationServices
import CoreGraphics
import Speech

// MARK: - Permission kinds

/// One grantable system permission.
enum PermissionKind: String, CaseIterable, Identifiable {
    case accessibility
    case eventPosting
    case screenRecording
    case microphone
    case speechRecognition
    /// Optional, on-demand only: never required for core tasks and never
    /// listed in the required-permission sidebar.
    case camera

    var id: String { rawValue }

    /// macOS 27 moved the Accessibility grant into the “System & App
    /// Protection Override” pane (two-step: click ⓘ → allow). Older systems
    /// still show a plain Accessibility list.
    static var usesProtectionOverridePane: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    /// Live system check (never a cached @Published value).
    var isGrantedNow: Bool {
        switch self {
        case .accessibility:
            return AXIsProcessTrusted()
        case .eventPosting:
            return AXIsProcessTrusted() && CGPreflightPostEventAccess()
        case .screenRecording:
            return CGPreflightScreenCaptureAccess()
        case .microphone:
            return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .speechRecognition:
            return SFSpeechRecognizer.authorizationStatus() == .authorized
        case .camera:
            return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        }
    }

    /// macOS 27 (and screen capture on recent systems) only hands a freshly
    /// granted permission to a newly launched process: an already running
    /// instance keeps reporting "not allowed" even after the user allowed it.
    var needsFreshProcess: Bool {
        switch self {
        case .accessibility, .eventPosting, .screenRecording: return true
        case .microphone, .speechRecognition, .camera: return false
        }
    }

    /// Anchor for `x-apple.systempreferences:com.apple.preference.security?…`.
    var settingsAnchor: String {
        switch self {
        case .accessibility, .eventPosting: return "Privacy_Accessibility"
        case .screenRecording: return "Privacy_ScreenCapture"
        case .microphone: return "Privacy_Microphone"
        case .speechRecognition: return "Privacy_SpeechRecognition"
        case .camera: return "Privacy_Camera"
        }
    }
}

// MARK: - Manager

/// Tracks the permissions the app needs (Accessibility, Screen Recording,
/// Microphone, Speech Recognition, plus event posting for Drive mode) and
/// drives the floating "one click to the right pane" authorization guide.
@MainActor
final class PermissionManager: ObservableObject {
    @Published var screenRecording = false
    @Published var accessibility = false
    @Published var microphone = false
    /// System Speech Recognition (used for speech-to-text input).
    @Published var speechRecognition = false
    /// Ability to post synthetic mouse/keyboard events (Drive mode).
    @Published var eventPosting = false
    /// Camera access — optional, only used when the user turns the camera on.
    @Published var camera = false

    /// Non-nil while the floating authorization walkthrough is active.
    @Published var guide: PermissionKind?
    /// Last permission that the guide saw granted (drives the ✓ panel for a
    /// few seconds before it hides itself).
    @Published var lastGrantedKind: PermissionKind?
    /// True for a few seconds after the guided permission was detected, so the
    /// guide panel can show its ✓ state before closing.
    @Published var guideJustGranted = false
    /// True once the guide has been open long enough that the "already
    /// allowed but still reported missing? relaunch" hint helps.
    @Published var guideWaitedLong = false

    /// The instance used by the running app, so core execution code can bring
    /// up the guided flow when a step is blocked.
    static weak var active: PermissionManager?

    /// Set by AppModel while a task is executing — auto-relaunch waits until idle.
    var taskRunning = false

    private var timer: Timer?
    private var fastTimer: Timer?
    private var guideOpenedAt: Date?
    private var activateObserver: NSObjectProtocol?
    private var workspaceObserver: NSObjectProtocol?
    private var settingsActivatedAt: Date?
    private var relaunching = false
    private let defaults = UserDefaults.standard

    /// Pending guide survives a permission-driven relaunch so the fresh
    /// process can either confirm the grant or resume the walkthrough.
    private static let pendingGuideKey = "fledge.pendingPermissionGuide"
    private static let lastRelaunchKey = "fledge.permissionRelaunchAt"
    private static let draftKey = "fledge.relaunchDraft"

    /// Draft text carried over a permission relaunch by `performRelaunch`.
    static func consumeCarriedDraft() -> String? {
        guard let s = UserDefaults.standard.string(forKey: draftKey), !s.isEmpty else { return nil }
        UserDefaults.standard.removeObject(forKey: draftKey)
        return s
    }

    /// Timed operations such as automated tests run without a UI session;
    /// never pop System Settings or floating windows from them.
    static var isHeadless: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("--selftest") || args.contains("--bench") || args.contains("--voicecheck")
            || args.contains("--mousecheck") || args.contains("--permcheck")
    }

    init() {
        if PermissionManager.active == nil { PermissionManager.active = self }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        if let t = timer { RunLoop.main.add(t, forMode: .common) }
        // Coming back from System Settings should update the status at once.
        activateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleAppBecameActive() }
        }
        // Remember when the user is over in System Settings so returning to
        // Fledge can apply a fresh grant (macOS 27 applies overrides only to
        // freshly launched processes).
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.guide != nil else { return }
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   app.bundleIdentifier == "com.apple.systempreferences" {
                    if self.settingsActivatedAt == nil { self.settingsActivatedAt = Date() }
                }
            }
        }
        restorePendingGuide()
    }

    deinit {
        timer?.invalidate()
        fastTimer?.invalidate()
        if let o = activateObserver { NotificationCenter.default.removeObserver(o) }
        if let o = workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
    }

    var grantedCount: Int {
        [screenRecording, accessibility, eventPosting, microphone, speechRecognition].filter { $0 }.count
    }

    /// Which of the control permissions blocks execution right now (live).
    var missingControlPermission: PermissionKind? {
        if !AXIsProcessTrusted() { return .accessibility }
        if !CGPreflightPostEventAccess() { return .eventPosting }
        return nil
    }

    func isGranted(_ kind: PermissionKind) -> Bool {
        switch kind {
        case .screenRecording: return screenRecording
        case .accessibility: return accessibility
        case .eventPosting: return eventPosting
        case .microphone: return microphone
        case .speechRecognition: return speechRecognition
        case .camera: return camera
        }
    }

    func refresh() {
        let screen = CGPreflightScreenCaptureAccess()
        if screen != screenRecording { screenRecording = screen }
        let ax = AXIsProcessTrusted()
        if ax != accessibility { accessibility = ax }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if mic != microphone { microphone = mic }
        let speech = SFSpeechRecognizer.authorizationStatus() == .authorized
        if speech != speechRecognition { speechRecognition = speech }
        let post = CGPreflightPostEventAccess()
        if post != eventPosting { eventPosting = post }
        let cam = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if cam != camera { camera = cam }
        if let kind = guide {
            if kind.isGrantedNow {
                if kind == .accessibility, !CGPreflightPostEventAccess() {
                    // Accessibility is in, but clicks/typing also need event
                    // posting. Keep the same pane and guide that part too.
                    guide = .eventPosting
                    guideOpenedAt = Date()
                    guideWaitedLong = true
                    defaults.set(PermissionKind.eventPosting.rawValue, forKey: Self.pendingGuideKey)
                } else {
                    finishGuideGranted(kind)
                }
            } else if !guideWaitedLong, let opened = guideOpenedAt, Date().timeIntervalSince(opened) > 8 {
                guideWaitedLong = true
            }
        }
    }

    // MARK: - Guided authorization (one click to the right pane)

    /// Opens the exact System Settings pane for `kind` and brings up the
    /// floating walkthrough. Returning from System Settings relaunches Fledge
    /// so the new grant takes effect; the fresh process then confirms it.
    func beginGuide(for kind: PermissionKind, openPane: Bool = true) {
        if PermissionManager.isHeadless { return }
        refresh()
        if kind.isGrantedNow {
            guide = nil
            return
        }
        let same = guide == kind
        if !same {
            lastGrantedKind = nil
            settingsActivatedAt = nil
        }
        guideJustGranted = false
        guideOpenedAt = Date()
        if !same {
            guideWaitedLong = false
            guide = kind
            defaults.set(kind.rawValue, forKey: Self.pendingGuideKey)
        }
        startFastPolling()
        guard openPane, !same else { return }
        switch kind {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                    Task { @MainActor in self?.refresh() }
                }
            } else {
                openSettings(for: kind)
            }
        case .speechRecognition:
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                    Task { @MainActor in self?.refresh() }
                }
            } else {
                openSettings(for: kind)
            }
        case .camera:
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                    Task { @MainActor in self?.refresh() }
                }
            } else {
                openSettings(for: kind)
            }
        case .accessibility, .eventPosting, .screenRecording:
            openSettings(for: kind)
        }
    }

    func dismissGuide() {
        guide = nil
        lastGrantedKind = nil
        guideJustGranted = false
        guideOpenedAt = nil
        guideWaitedLong = false
        settingsActivatedAt = nil
        // Closing windows during the relaunch must not forget what the fresh
        // process still has to confirm.
        if !relaunching { defaults.removeObject(forKey: Self.pendingGuideKey) }
        stopFastPolling()
    }

    /// Re-reads the live state (the “重新检查” button).
    func recheckGuide() {
        refresh()
    }

    private func finishGuideGranted(_ kind: PermissionKind) {
        guide = nil
        guideOpenedAt = nil
        settingsActivatedAt = nil
        stopFastPolling()
        defaults.removeObject(forKey: Self.pendingGuideKey)
        lastGrantedKind = kind
        guideJustGranted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.guide == nil else { return }
                self.guideJustGranted = false
                self.lastGrantedKind = nil
            }
        }
    }

    private func startFastPolling() {
        stopFastPolling()
        let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        fastTimer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func stopFastPolling() {
        fastTimer?.invalidate()
        fastTimer = nil
    }

    /// Relaunches the app — macOS 27 applies a freshly granted Accessibility
    /// override only to a newly launched process, so this is what makes the
    /// grant take effect (no reinstall, no re-grant needed).
    func relaunch() {
        performRelaunch()
    }

    private func performRelaunch() {
        if PermissionManager.isHeadless { return }
        relaunching = true
        if let kind = guide {
            defaults.set(kind.rawValue, forKey: Self.pendingGuideKey)
        }
        defaults.set(Date().timeIntervalSince1970, forKey: Self.lastRelaunchKey)
        // Carry an unsent command over the relaunch so nothing typed is lost.
        let model = AppModel.shared
        if !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaults.set(model.draft, forKey: Self.draftKey)
        }
        var args: [String] = []
        if let delegate = NSApp.delegate as? AppDelegate {
            args = delegate.relaunchArguments()
        }
        defaults.synchronize()
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        if !args.isEmpty { config.arguments = args }
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            Task { @MainActor in
                if error == nil {
                    NSApp.terminate(nil)
                } else {
                    PermissionManager.active?.relaunching = false
                }
            }
        }
    }

    /// Returning to Fledge after a stay in System Settings while a guide that
    /// needs a fresh process (macOS 27 Accessibility override, event posting,
    /// screen recording) is still not in effect: relaunch automatically so the
    /// grant the user just set takes effect in this very return, and the fresh
    /// process shows the green ✓ (no manual “Relaunch” click, no reinstall).
    private func handleAppBecameActive() {
        refresh()
        guard !PermissionManager.isHeadless, let kind = guide, kind.needsFreshProcess else {
            settingsActivatedAt = nil
            return
        }
        let visitedAt = settingsActivatedAt
        settingsActivatedAt = nil
        guard !kind.isGrantedNow, !taskRunning, let visitedAt,
              Date().timeIntervalSince(visitedAt) > 1.2 else { return }
        let last = defaults.double(forKey: Self.lastRelaunchKey)
        guard Date().timeIntervalSince1970 - last > 4 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.guide == kind, !kind.isGrantedNow, !self.taskRunning,
                      self.settingsActivatedAt == nil else { return }
                self.performRelaunch()
            }
        }
    }

    /// Called from `init`: a relaunch may have been triggered by the guide.
    /// If the permission is now in effect, flash the ✓ panel; otherwise
    /// resume the walkthrough without stealing focus to System Settings again.
    /// A pending marker is only honoured right after a relaunch, so a normal
    /// cold start never resurrects an old guide.
    private func restorePendingGuide() {
        guard !PermissionManager.isHeadless,
              let raw = defaults.string(forKey: Self.pendingGuideKey),
              let kind = PermissionKind(rawValue: raw) else { return }
        let last = defaults.double(forKey: Self.lastRelaunchKey)
        guard Date().timeIntervalSince1970 - last < 20 else {
            defaults.removeObject(forKey: Self.pendingGuideKey)
            return
        }
        if kind.isGrantedNow {
            defaults.removeObject(forKey: Self.pendingGuideKey)
            lastGrantedKind = kind
            guideJustGranted = true
            // Accessibility is in but event posting isn't yet: after the ✓
            // fades, continue with that second switch on the same pane.
            let needsEventPosting = kind == .accessibility && !CGPreflightPostEventAccess()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.guide == nil else { return }
                    self.guideJustGranted = false
                    self.lastGrantedKind = nil
                    if needsEventPosting, self.guide == nil {
                        self.beginGuide(for: .eventPosting, openPane: false)
                        self.guideWaitedLong = true
                    }
                }
            }
        } else {
            guide = kind
            guideOpenedAt = Date()
            guideWaitedLong = true
            startFastPolling()
        }
    }

    // MARK: - Request entry points (all route through the guide)

    func requestScreen() { beginGuide(for: .screenRecording) }

    func requestAccessibility() { beginGuide(for: .accessibility) }

    func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func requestSpeechRecognition() {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        case .denied, .restricted:
            openSettings("Privacy_SpeechRecognition")
        default:
            break
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            refresh()
        }
    }

    func requestEventPosting() { beginGuide(for: .eventPosting) }

    /// Ask for camera access (system dialog when not determined, otherwise
    /// route to the guided Settings walkthrough).
    func requestCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        case .denied, .restricted:
            beginGuide(for: .camera)
        default:
            refresh()
        }
    }

    /// Reveals the running app bundle in Finder so it can be dragged into a
    /// Privacy & Security list when macOS hasn't added it yet.
    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func openSettings(for kind: PermissionKind) {
        openSettings(kind.settingsAnchor)
    }

    func openSettings(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        // Remember that we sent the user over — coming back then applies a
        // freshly granted permission (see handleAppBecameActive).
        if guide?.needsFreshProcess == true, settingsActivatedAt == nil {
            settingsActivatedAt = Date()
        }
        NSWorkspace.shared.open(url)
        // Accessory apps don't come to the front by themselves; make sure
        // System Settings is actually visible after the scene switch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.apple.systempreferences" {
                app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            }
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }
}
