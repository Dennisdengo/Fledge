import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Target app tracking (the app user was in before us)

final class TargetTracker {
    static let shared = TargetTracker()

    private(set) var pid: pid_t?
    private(set) var appName: String = ""
    private var observer: NSObjectProtocol?

    init() {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != selfPID {
            pid = app.processIdentifier
            appName = app.localizedName ?? ""
        }
        observeActivation()
    }

    private func observeActivation() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let p = app.processIdentifier
            guard p != ProcessInfo.processInfo.processIdentifier else { return }
            self?.pid = p
            self?.appName = app.localizedName ?? ""
        }
    }

    /// The app the user was working in before invoking Fledge. Falls back to
    /// the frontmost app, but never returns Fledge itself. A stale pid (target
    /// app quit) is ignored.
    func targetPID() -> pid_t? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let pid, pid != selfPID {
            if let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                if appName.isEmpty { appName = app.localizedName ?? "" }
                return pid
            }
        }
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != selfPID {
            return app.processIdentifier
        }
        return nil
    }

    func targetName() -> String { appName.isEmpty ? L("前台应用", "the frontmost app") : appName }
}

// MARK: - Accessibility lookup

struct AXMatch {
    var element: AXUIElement
    var frame: CGRect
    var label: String
    var role: String
    var pressable: Bool
    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}

@MainActor
enum AccessibilityLocator {

    static func attribute(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(el, key as CFString, &value)
        return err == .success ? value : nil
    }

    static func string(_ el: AXUIElement, _ key: String) -> String {
        guard let v = attribute(el, key) else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    static func frame(of el: AXUIElement) -> CGRect? {
        guard let pv = attribute(el, kAXPositionAttribute as String),
              let sv = attribute(el, kAXSizeAttribute as String),
              CFGetTypeID(pv) == AXValueGetTypeID(),
              CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &point)
        AXValueGetValue(sv as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    static func children(of el: AXUIElement) -> [AXUIElement] {
        guard let v = attribute(el, kAXChildrenAttribute as String) else { return [] }
        return v as? [AXUIElement] ?? []
    }

    static func actions(of el: AXUIElement) -> [String] {
        var names: CFArray?
        if AXUIElementCopyActionNames(el, &names) == .success, let arr = names as? [String] { return arr }
        return []
    }

    private struct ScoredMatch {
        var match: AXMatch
        var kind: TextMatchKind
        var score: Double
    }

    /// Layered accessibility lookup (layers ①–③):
    /// exact text → normalised equality (case/whitespace/full-width) →
    /// prefix/contains. Stronger match kinds always win over lower kinds even
    /// when the lower-kind element has a bigger role/size bonus.
    static func findDetailed(text: String, in pid: pid_t) -> (match: AXMatch, tier: LocateTier)? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let app = AXUIElementCreateApplication(pid)
        let actionableRoles: Set<String> = [
            "AXButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXLink", "AXTextField",
            "AXTextArea", "AXCheckBox", "AXRadioButton", "AXTab", "AXComboBox", "AXSearchField",
            "AXRow", "AXCell", "AXStaticText", "AXImage"
        ]

        var queue: [(AXUIElement, Int)] = [(app, 0)]
        var visited = 0
        var best: ScoredMatch?

        while !queue.isEmpty && visited < 2200 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            if depth > 14 { continue }

            let role = string(el, kAXRoleAttribute as String)
            let title = string(el, kAXTitleAttribute as String)
            let desc = string(el, kAXDescriptionAttribute as String)
            let value = string(el, kAXValueAttribute as String)
            let help = string(el, kAXHelpAttribute as String)
            let placeholder = string(el, "AXPlaceholderValue")
            let roleDesc = string(el, kAXRoleDescriptionAttribute as String)

            let hit = TextMatcher.strongestMatch(query: query, weightedTexts: [
                (title, 50), (desc, 40), (placeholder, 38), (value, 22), (help, 20), (roleDesc, 4)
            ])

            if let hit, let f = frame(of: el), f.width > 2, f.height > 2, f.width < 5000, f.height < 4000 {
                let bonus: Double = actionableRoles.contains(role) ? 15 : 0
                let area = max(f.width * f.height, 1)
                let sizeBonus: Double = area < 60_000 ? 8 : (area < 300_000 ? 3 : 0)
                let total = hit.score + bonus + sizeBonus - Double(depth) * 0.2
                let candidate = ScoredMatch(
                    match: AXMatch(
                        element: el, frame: f,
                        label: hit.label.isEmpty ? query : hit.label,
                        role: role,
                        pressable: actions(of: el).contains(kAXPressAction as String)
                            || ["AXButton", "AXMenuItem", "AXLink", "AXCheckBox", "AXRadioButton", "AXTab"].contains(role)
                    ),
                    kind: hit.kind,
                    score: total
                )
                if let current = best {
                    if candidate.kind < current.kind || (candidate.kind == current.kind && candidate.score > current.score) {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
            }
            for c in children(of: el) { queue.append((c, depth + 1)) }
        }
        guard let best else { return nil }
        return (best.match, best.kind.tier)
    }

    /// Best matching UI element whose visible text matches `text`.
    static func find(text: String, in pid: pid_t) -> AXMatch? {
        findDetailed(text: text, in: pid)?.match
    }

    /// Whether the currently focused element (system-wide or in the target
    /// app) is an AXSecureTextField. Reads attributes only — never types.
    static func focusedElementIsSecureTextField(pid: pid_t?) -> Bool {
        var elements: [AXUIElement] = []
        let systemWide = AXUIElementCreateSystemWide()
        if let v = attribute(systemWide, kAXFocusedUIElementAttribute as String),
           CFGetTypeID(v) == AXUIElementGetTypeID() {
            elements.append(v as! AXUIElement)
        }
        if let pid {
            let app = AXUIElementCreateApplication(pid)
            if let v = attribute(app, kAXFocusedUIElementAttribute as String),
               CFGetTypeID(v) == AXUIElementGetTypeID() {
                elements.append(v as! AXUIElement)
            }
        }
        for el in elements {
            let role = string(el, kAXRoleAttribute as String)
            let subrole = string(el, kAXSubroleAttribute as String)
            if SafetyGate.isSecureFieldRole(role: role, subrole: subrole) { return true }
        }
        return false
    }

    /// Frame of the focused (or first) window of an app, in top-left global
    /// display coordinates (the same space as CGEvent mouse locations).
    static func focusedWindowFrame(pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        if let v = attribute(app, kAXFocusedWindowAttribute as String),
           CFGetTypeID(v) == AXUIElementGetTypeID() {
            return frame(of: v as! AXUIElement)
        }
        if let v = attribute(app, kAXWindowsAttribute as String) as? [AXUIElement], let w = v.first {
            return frame(of: w)
        }
        return nil
    }
}

// MARK: - Layered locate result

struct OCRMatchResult {
    var text: String
    var point: CGPoint
    var confidence: Float
    var kind: TextMatchKind
}

enum ResolvedLocation {
    case accessibility(AXMatch, LocateTier)
    case ocr(OCRMatchResult)

    var point: CGPoint {
        switch self {
        case .accessibility(let match, _): return match.center
        case .ocr(let m): return m.point
        }
    }

    var label: String {
        switch self {
        case .accessibility(let match, _): return match.label
        case .ocr(let m): return m.text
        }
    }

    var element: AXUIElement? {
        if case .accessibility(let match, _) = self { return match.element }
        return nil
    }

    var pressable: Bool {
        if case .accessibility(let match, _) = self { return match.pressable }
        return false
    }

    var tier: LocateTier {
        switch self {
        case .accessibility(_, let tier): return tier
        case .ocr: return .visionOCR
        }
    }
}

enum LocateOutcome {
    case located(ResolvedLocation)
    case failed(LocateFailure)
}

/// Layered locate flow: ① exact accessibility text, ② normalised
/// (case/whitespace/full-width) accessibility text, ③ prefix/contains
/// accessibility text, ④ Vision OCR on the main display screenshot, ⑤ explicit
/// failure with a bilingual reason (never a blind click). OCR only runs when
/// accessibility layers return nothing, so the normal path pays no OCR cost.
@MainActor
enum LayeredLocator {

    private enum OCRStageOutcome {
        case matched(OCRMatchResult)
        case failed(LocateFailure)
    }

    static func locate(_ rawTarget: String) async -> LocateOutcome {
        let query = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return .failed(LocateFailure.make(.emptyTarget, query: rawTarget))
        }
        let pid = TargetTracker.shared.targetPID()
        let axTrusted = AXIsProcessTrusted()
        let axStatus: AXStageStatus
        if !axTrusted {
            axStatus = .notTrusted
        } else if pid == nil {
            axStatus = .noTargetApp
        } else {
            axStatus = .noMatch
        }

        let axLookup: () -> (AXMatch, LocateTier)? = {
            guard axTrusted, let pid else { return nil }
            return AccessibilityLocator.findDetailed(text: query, in: pid)
        }
        let ocrFallback: () async -> OCRStageOutcome? = {
            await ocrStage(query: query, axStatus: axStatus)
        }

        switch await LayeredFallback.resolve(ax: axLookup, fallback: ocrFallback) {
        case .first(let hit):
            return .located(.accessibility(hit.0, hit.1))
        case .fallback(.matched(let match)):
            return .located(.ocr(match))
        case .fallback(.failed(let failure)):
            return .failed(failure)
        case .none:
            if !axTrusted { InputController.requestGuidedPermission(.accessibility) }
            return .failed(LocateFailure.make(.accessibilitySkipped, query: query, axStatus: axStatus))
        }
    }

    private static func ocrStage(query: String, axStatus: AXStageStatus) async -> OCRStageOutcome? {
        // OCR reads the main display screenshot, so only use it when the target
        // app is actually visible (or Fledge itself owns the foreground panel).
        if let targetPID = TargetTracker.shared.targetPID(),
           let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           frontPID != targetPID,
           frontPID != ProcessInfo.processInfo.processIdentifier {
            return .failed(LocateFailure.make(.targetNotForeground, query: query, axStatus: axStatus))
        }
        guard ScreenCaptureService.hasPermission() else {
            InputController.requestGuidedPermission(.screenRecording)
            return .failed(LocateFailure.make(.screenRecordingDenied, query: query, axStatus: axStatus))
        }
        guard let snapshot = await ScreenCaptureService.captureMainDisplayForOCR() else {
            return .failed(LocateFailure.make(.captureFailed, query: query, axStatus: axStatus))
        }
        let imageSize = CGSize(width: snapshot.image.width, height: snapshot.image.height)
        guard let items = await VisionOCR.recognizeText(in: snapshot.image) else {
            return .failed(LocateFailure.make(.captureFailed, query: query, axStatus: axStatus))
        }
        guard !items.isEmpty else {
            return .failed(LocateFailure.make(.noRecognizableText, query: query, ocrCount: 0, axStatus: axStatus))
        }
        guard let pick = OCRMatcher.bestMatch(query: query, items: items),
              let point = OCRCoordinateMapper.displayPoint(
                visionBox: items[pick.index].boundingBox,
                imageSize: imageSize,
                displayFrame: snapshot.displayFrame
              ) else {
            return .failed(LocateFailure.make(.ocrMiss, query: query, ocrCount: items.count, axStatus: axStatus))
        }
        let item = items[pick.index]
        return .matched(OCRMatchResult(
            text: item.text,
            point: point,
            confidence: item.confidence,
            kind: pick.kind
        ))
    }
}

// MARK: - Execution

struct ExecutionResult {
    var ok: Bool
    var detail: String
    var point: CGPoint?
    var markerLabel: String?
}

/// Marks events generated by Fledge so the human-input monitor can ignore them.
let fledgeSyntheticEventTag: Int64 = 0x464C4544 // "FLED"

@MainActor
enum InputController {

    static let syntheticEventTag: Int64 = fledgeSyntheticEventTag

    @discardableResult
    private static func tag(_ ev: CGEvent?) -> CGEvent? {
        ev?.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        return ev
    }

    // MARK: Human takeover

    private static var driveCancelled = false

    /// Call when a Drive task starts so earlier interruptions don't leak in.
    static func beginDriveSession() { driveCancelled = false }

    /// Abort the running Drive action (called by the human-input monitor and
    /// by emergency stop). Long pointer moves / drags poll this flag between
    /// steps and release any held mouse button.
    static func requestHumanTakeover() { driveCancelled = true }

    static var isDriveCancelled: Bool { driveCancelled }

    private static func cancelledResult() -> ExecutionResult {
        ExecutionResult(
            ok: false,
            detail: L("检测到你接管了键鼠，当前动作已暂停", "You took over the mouse or keyboard — the current action was paused"),
            point: nil
        )
    }

    private static func pause(_ microseconds: UInt32) async {
        try? await Task.sleep(nanoseconds: UInt64(max(1, microseconds)) * 1_000)
    }

    // MARK: Permissions

    static var hasAccessibility: Bool { AXIsProcessTrusted() }
    /// Real mouse / keyboard injection needs both Accessibility and post-event access.
    static var hasEventPosting: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }

    /// Live check of which control permission blocks execution right now —
    /// Accessibility first, then event posting (they are distinct grants even
    /// though both are allowed on the same System Settings pane).
    static func missingControlPermission() -> PermissionKind? {
        if !AXIsProcessTrusted() { return .accessibility }
        if !CGPreflightPostEventAccess() { return .eventPosting }
        return nil
    }

    /// Brings up the guided walkthrough: jumps straight to the exact System
    /// Settings pane and watches for the grant. No-op in headless test runs.
    static func requestGuidedPermission(_ kind: PermissionKind) {
        PermissionManager.active?.beginGuide(for: kind)
    }

    private static func permissionFailure() -> ExecutionResult {
        let kind = missingControlPermission() ?? .accessibility
        requestGuidedPermission(kind)
        let detail: String
        switch kind {
        case .eventPosting:
            detail = L("辅助功能已允许，但「事件注入」（模拟键鼠）还没生效：按屏幕右侧引导窗口点「重启初羽」，重启后重新发送指令即可，不用重新授权。",
                       "Accessibility is allowed, but event posting (synthetic mouse/keyboard) hasn't taken effect yet: click “Relaunch Fledge” in the guide panel on the right, then resend the command — no re-grant needed.")
        default:
            detail = L("缺少辅助功能 / 事件注入权限：已直接打开「系统设置 › 隐私与安全性 › 系统与 App 保护覆盖」（旧版系统是「辅助功能 / 无障碍」），按屏幕右侧引导窗口操作——点「初羽」右侧的 ⓘ，把「允许系统与 App 保护覆盖」和「控制整台 Mac 和所有 App」设为允许即可；授权后引导窗口自动打勾，再重新发送指令。若已设为允许仍提示，点引导窗口里的「重启初羽」。",
                       "Accessibility / event-posting permission is missing: System Settings › Privacy & Security › System & App Protection Override (called Accessibility on older macOS) has been opened for you — follow the guide panel on the right: click ⓘ next to Fledge and allow “Allow System & App Protection Override” and “Control this Mac and all apps”. The guide ticks by itself once granted; if it is already allowed but still reported missing, click “Relaunch Fledge” in the guide, then resend the command.")
        }
        return ExecutionResult(ok: false, detail: detail, point: nil)
    }

    private static func requireEventPermission() -> ExecutionResult? {
        if AXIsProcessTrusted() && CGPreflightPostEventAccess() { return nil }
        return permissionFailure()
    }

    // MARK: Locate

    /// Layered locate: accessibility exact/normalised/partial → Vision OCR →
    /// explicit bilingual failure. Never performs any click itself.
    static func locateDetailed(_ target: String) async -> LocateOutcome {
        await LayeredLocator.locate(target)
    }

    // MARK: Preview text

    static func previewText(for cmd: ParsedCommand) -> String {
        switch cmd.kind {
        case .type: return L("将会输入「\(Fmt.truncate(cmd.arg, 28))」", "Will type “\(Fmt.truncate(cmd.arg, 28))”")
        case .press: return L("将会按下 \(cmd.arg)", "Will press \(cmd.arg)")
        case .scroll: return L("将会\(CommandParser.summary(for: cmd))", "Will \(lowerFirst(CommandParser.summary(for: cmd)))")
        case .open: return L("将会打开「\(Fmt.truncate(cmd.arg, 28))」", "Will open “\(Fmt.truncate(cmd.arg, 28))”")
        case .wait: return L("将会等待 \(String(format: "%.1f", Double(cmd.amount) / 1000)) 秒", "Will wait \(String(format: "%.1f", Double(cmd.amount) / 1000)) s")
        case .move, .drag: return L("将会\(CommandParser.summary(for: cmd))", "Will \(lowerFirst(CommandParser.summary(for: cmd)))")
        default: return L("将会执行：\(Fmt.truncate(cmd.raw, 36))", "Will run: \(Fmt.truncate(cmd.raw, 36))")
        }
    }

    private static func lowerFirst(_ s: String) -> String {
        guard let f = s.first else { return s }
        return f.lowercased() + s.dropFirst()
    }

    // MARK: Perform

    static func perform(_ cmd: ParsedCommand, mode: AgentMode) async -> ExecutionResult {
        switch cmd.kind {
        case .click, .doubleclick, .rightclick:
            return await clickLike(cmd, mode: mode)
        case .move:
            return await movePointerCommand(cmd, mode: mode)
        case .drag:
            return await dragCommand(cmd, mode: mode)
        case .type:
            if mode == .dryRun || mode == .guide {
                return ExecutionResult(ok: true, detail: previewText(for: cmd), point: nil)
            }
            if cmd.arg.isEmpty { return ExecutionResult(ok: false, detail: L("要输入的内容为空", "Nothing to type"), point: nil) }
            if mode == .drive {
                if let err = requireEventPermission() { return err }
                if isDriveCancelled { return cancelledResult() }
                _ = await activateTargetIfNeeded()
                if isDriveCancelled { return cancelledResult() }
                await pause(50_000)
            } else if !AXIsProcessTrusted() {
                return permissionFailure()
            }
            if isDriveCancelled && mode == .drive { return cancelledResult() }
            let inserted = pasteText(cmd.arg, pid: mode == .background ? TargetTracker.shared.targetPID() : nil)
            if !inserted { postText(cmd.arg, pid: mode == .background ? TargetTracker.shared.targetPID() : nil) }
            let typed = Fmt.truncate(cmd.arg, 24)
            let detail = mode == .background
                ? L("已在后台输入「\(typed)」", "Typed “\(typed)” in the background")
                : L("已输入「\(typed)」", "Typed “\(typed)”")
            return ExecutionResult(ok: true, detail: detail, point: nil)
        case .press:
            return await pressKeys(cmd, mode: mode)
        case .scroll:
            return await scroll(cmd, mode: mode)
        case .open:
            return openTarget(cmd, mode: mode)
        default:
            return ExecutionResult(ok: true, detail: "", point: nil)
        }
    }

    // MARK: - Mouse & pointer

    private static func pointerLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    private static func postMouseMoved(to p: CGPoint) {
        let source = CGEventSource(stateID: .hidSystemState)
        tag(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))?
            .post(tap: .cghidEventTap)
    }

    /// Smoothly glides the real pointer from its current position to `p`.
    /// Polls the human-takeover flag between steps; returns false when aborted.
    @discardableResult
    private static func movePointer(to p: CGPoint, steps: Int = 10, delayUs: UInt32 = 5_000) async -> Bool {
        if isDriveCancelled { return false }
        let from = pointerLocation()
        let n = max(1, steps)
        if n == 1 {
            postMouseMoved(to: p)
            return true
        }
        for i in 1...n {
            if isDriveCancelled { return false }
            let t = CGFloat(i) / CGFloat(n)
            let e = t * t * (3 - 2 * t)
            let q = CGPoint(x: from.x + (p.x - from.x) * e, y: from.y + (p.y - from.y) * e)
            postMouseMoved(to: q)
            await pause(delayUs)
        }
        if isDriveCancelled { return false }
        postMouseMoved(to: p)
        return true
    }

    /// Brings the remembered target app to the front (so the first click is
    /// delivered to its controls instead of being swallowed as an activation click).
    @discardableResult
    private static func activateTargetIfNeeded() async -> pid_t? {
        guard let pid = TargetTracker.shared.targetPID() else { return nil }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return pid }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            let deadline = Date().addingTimeInterval(0.8)
            while Date() < deadline {
                if isDriveCancelled { break }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { break }
                await pause(25_000)
            }
            // Let the window server settle focus before posting the first event.
            await pause(90_000)
        }
        return pid
    }

    private static func clickLike(_ cmd: ParsedCommand, mode: AgentMode) async -> ExecutionResult {
        let coord = CommandParser.coordinatePoint(from: cmd.arg)
        var p: CGPoint = .zero
        var label = ""
        var element: AXUIElement? = nil
        var pressable = false

        if let c = coord {
            p = c
            label = "(\(Int(c.x)), \(Int(c.y)))"
        } else {
            if mode == .drive {
                if let err = requireEventPermission() { return err }
            } else if mode == .background && !AXIsProcessTrusted() {
                return permissionFailure()
            }
            switch await locateDetailed(cmd.arg) {
            case .failed(let failure):
                return ExecutionResult(ok: false, detail: failure.message, point: nil)
            case .located(let located):
                p = located.point
                label = located.label
                element = located.element
                pressable = located.pressable
            }
        }

        let pointText = "(\(Int(p.x)), \(Int(p.y)))"
        let isCoord = coord != nil
        let name = isCoord
            ? pointText
            : L("「\(Fmt.truncate(label, 22))」", "“\(Fmt.truncate(label, 22))”")
        let atSuffix = isCoord ? "" : (Loc.isEnglish ? " at \(pointText)" : "（\(pointText)）")
        let verbZh: String = cmd.kind == .doubleclick ? "双击" : (cmd.kind == .rightclick ? "右键点击" : "点击")
        let verbEn: String = cmd.kind == .doubleclick ? "double-click" : (cmd.kind == .rightclick ? "right-click" : "click")
        let pastZh: String = cmd.kind == .doubleclick ? "已双击" : (cmd.kind == .rightclick ? "已右键点击" : "已点击")
        let pastEn: String = cmd.kind == .doubleclick ? "Double-clicked" : (cmd.kind == .rightclick ? "Right-clicked" : "Clicked")

        switch mode {
        case .dryRun:
            return ExecutionResult(ok: true, detail: L("预演：将\(verbZh)\(name)\(atSuffix)", "Dry run: would \(verbEn) \(name)\(atSuffix)"), point: p, markerLabel: label)
        case .guide:
            return ExecutionResult(ok: true, detail: L("指向\(name)\(atSuffix)", "Points at \(name)\(atSuffix)"), point: p, markerLabel: label)
        case .background:
            if !AXIsProcessTrusted() { return permissionFailure() }
            if let el = element, cmd.kind == .click, pressable,
               AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                return ExecutionResult(ok: true, detail: L("已在后台按下\(name)", "Pressed \(name) in the background"), point: p, markerLabel: label)
            }
            guard let pid = TargetTracker.shared.targetPID() else {
                return ExecutionResult(ok: false, detail: L("没有可操作的目标应用", "No target app to control"), point: p)
            }
            postMouse(kind: cmd.kind, at: p, pid: pid)
            return ExecutionResult(ok: true, detail: L("已在后台\(pastZh)\(name)\(atSuffix)", "\(pastEn) \(name) in the background\(atSuffix)"), point: p, markerLabel: label)
        case .drive:
            if let err = requireEventPermission() { return err }
            if isDriveCancelled { return cancelledResult() }
            _ = await activateTargetIfNeeded()
            if isDriveCancelled { return cancelledResult() }
            guard await movePointer(to: p, steps: 10, delayUs: 5_000), !isDriveCancelled else { return cancelledResult() }
            await pause(35_000)
            if isDriveCancelled { return cancelledResult() }
            postMouse(kind: cmd.kind, at: p, pid: nil)
            return ExecutionResult(ok: true, detail: L("\(pastZh)\(name)\(atSuffix)", "\(pastEn) \(name)\(atSuffix)"), point: p, markerLabel: label)
        }
    }

    private static func movePointerCommand(_ cmd: ParsedCommand, mode: AgentMode) async -> ExecutionResult {
        guard let p = CommandParser.coordinatePoint(from: cmd.arg) else {
            return ExecutionResult(ok: false, detail: L("移动鼠标需要坐标，例如：move 640 360", "Move needs screen coordinates, e.g. move 640 360"), point: nil)
        }
        let text = "(\(Int(p.x)), \(Int(p.y)))"
        switch mode {
        case .dryRun:
            return ExecutionResult(ok: true, detail: L("预演：将移动鼠标到 \(text)", "Dry run: would move pointer to \(text)"), point: p, markerLabel: text)
        case .guide:
            return ExecutionResult(ok: true, detail: L("指向 \(text)", "Points at \(text)"), point: p, markerLabel: text)
        case .background:
            return ExecutionResult(ok: true, detail: L("后台模式不移动真实鼠标（如需移动请用「驱动」模式）", "Background mode does not move the real pointer (use Drive mode to move it)"), point: nil)
        case .drive:
            if let err = requireEventPermission() { return err }
            if isDriveCancelled { return cancelledResult() }
            _ = await activateTargetIfNeeded()
            if isDriveCancelled { return cancelledResult() }
            guard await movePointer(to: p, steps: 12, delayUs: 5_000), !isDriveCancelled else { return cancelledResult() }
            return ExecutionResult(ok: true, detail: L("已将鼠标移动到 \(text)", "Moved pointer to \(text)"), point: p, markerLabel: text)
        }
    }

    private static func dragCommand(_ cmd: ParsedCommand, mode: AgentMode) async -> ExecutionResult {
        var start: CGPoint = .zero
        var end: CGPoint = .zero
        var startLabel = ""
        var endLabel = ""
        var hasPoints = false

        if let (a, b) = CommandParser.dragPoints(from: cmd.arg) {
            start = a
            end = b
            startLabel = "(\(Int(a.x)), \(Int(a.y)))"
            endLabel = "(\(Int(b.x)), \(Int(b.y)))"
            hasPoints = true
        } else if let (fromText, toText) = CommandParser.dragLocators(from: cmd.arg) {
            if mode == .drive {
                if let err = requireEventPermission() { return err }
            } else if mode == .background && !AXIsProcessTrusted() {
                return permissionFailure()
            }
            let startLocation: ResolvedLocation
            switch await locateDetailed(fromText) {
            case .located(let hit): startLocation = hit
            case .failed(let failure):
                return ExecutionResult(ok: false, detail: failure.message, point: nil)
            }
            let endLocation: ResolvedLocation
            switch await locateDetailed(toText) {
            case .located(let hit): endLocation = hit
            case .failed(let failure):
                return ExecutionResult(ok: false, detail: failure.message, point: nil)
            }
            start = startLocation.point
            end = endLocation.point
            startLabel = startLocation.label
            endLabel = endLocation.label
            hasPoints = true
        }

        guard hasPoints else {
            return ExecutionResult(ok: false, detail: L("无法解析拖拽目标，例如：drag 300 400 700 520 或 drag \"文件\" to \"文件夹\"", "Couldn’t parse the drag target, e.g. drag 300 400 700 520 or drag \"File\" to \"Folder\""), point: nil)
        }
        let path = "(\(Int(start.x)), \(Int(start.y))) → (\(Int(end.x)), \(Int(end.y)))"
        let targetName = L("「\(Fmt.truncate(startLabel, 16))」到「\(Fmt.truncate(endLabel, 16))」", "“\(Fmt.truncate(startLabel, 16))” to “\(Fmt.truncate(endLabel, 16))”")

        switch mode {
        case .dryRun:
            return ExecutionResult(ok: true, detail: L("预演：将拖拽 \(targetName)（\(path)）", "Dry run: would drag \(targetName) (\(path))"), point: start, markerLabel: startLabel)
        case .guide:
            return ExecutionResult(ok: true, detail: L("指向拖拽起点 \(path)", "Points at the drag start \(path)"), point: start, markerLabel: startLabel)
        case .background:
            return ExecutionResult(ok: false, detail: L("后台模式无法模拟拖拽，请切换到「驱动」模式", "Background mode can’t simulate a drag — switch to Drive mode"), point: nil)
        case .drive:
            if let err = requireEventPermission() { return err }
            if isDriveCancelled { return cancelledResult() }
            _ = await activateTargetIfNeeded()
            if isDriveCancelled { return cancelledResult() }
            guard await movePointer(to: start, steps: 8, delayUs: 4_000), !isDriveCancelled else { return cancelledResult() }
            await pause(80_000)
            if isDriveCancelled { return cancelledResult() }
            let completed = await performDrag(from: start, to: end)
            if !completed { return cancelledResult() }
            return ExecutionResult(ok: true, detail: L("已拖拽 \(targetName)（\(path)）", "Dragged \(targetName) (\(path))"), point: start, markerLabel: startLabel)
        }
    }

    /// Drags with the left button held; always releases the button, even when
    /// interrupted by human takeover.
    private static func performDrag(from a: CGPoint, to b: CGPoint) async -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left)
        down?.setIntegerValueField(.mouseEventClickState, value: 1)
        tag(down)?.post(tap: .cghidEventTap)
        await pause(90_000)

        let steps = 24
        var last = a
        if !isDriveCancelled {
            for i in 1...steps {
                if isDriveCancelled { break }
                let t = CGFloat(i) / CGFloat(steps)
                let e = t * t * (3 - 2 * t)
                let p = CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e)
                if let ev = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left) {
                    ev.setIntegerValueField(.mouseEventClickState, value: 1)
                    ev.setIntegerValueField(.mouseEventDeltaX, value: Int64((p.x - last.x).rounded()))
                    ev.setIntegerValueField(.mouseEventDeltaY, value: Int64((p.y - last.y).rounded()))
                    tag(ev)?.post(tap: .cghidEventTap)
                }
                last = p
                await pause(12_000)
            }
        }
        if isDriveCancelled {
            let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: last, mouseButton: .left)
            up?.setIntegerValueField(.mouseEventClickState, value: 1)
            tag(up)?.post(tap: .cghidEventTap)
            return false
        }
        await pause(80_000)
        let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left)
        up?.setIntegerValueField(.mouseEventClickState, value: 1)
        tag(up)?.post(tap: .cghidEventTap)
        return !isDriveCancelled
    }

    /// Posts a click at `p`. `pid == nil` means a real system-wide click on the
    /// real pointer; a non-nil pid posts the events directly to that process.
    private static func postMouse(kind: CommandKind, at p: CGPoint, pid: pid_t?) {
        let source = CGEventSource(stateID: .hidSystemState)
        let isRight = kind == .rightclick
        let isDouble = kind == .doubleclick
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = isRight ? .right : .left

        let clicks = isDouble ? 2 : 1
        for i in 1...clicks {
            let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: p, mouseButton: button)
            let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: p, mouseButton: button)
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            tag(down)
            tag(up)
            if let pid {
                down?.postToPid(pid)
                up?.postToPid(pid)
            } else {
                down?.post(tap: .cghidEventTap)
                usleep(22_000)
                up?.post(tap: .cghidEventTap)
            }
            if clicks > 1 { usleep(55_000) }
        }
    }

    // MARK: - Keyboard

    static let keyCodeMap: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "⏎": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98,
        "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "end": 119, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126, "forwarddelete": 117
    ]

    static func flags(for tokens: [String]) -> CGEventFlags {
        var f: CGEventFlags = []
        for t in tokens {
            switch t {
            case "cmd", "command", "⌘", "meta": f.insert(.maskCommand)
            case "shift", "⇧": f.insert(.maskShift)
            case "alt", "option", "opt", "⌥": f.insert(.maskAlternate)
            case "ctrl", "control", "⌃": f.insert(.maskControl)
            case "fn": f.insert(.maskSecondaryFn)
            default: break
            }
        }
        return f
    }

    static func flagsLabel(_ flags: CGEventFlags) -> String {
        var s = ""
        if flags.contains(.maskControl) { s += "⌃" }
        if flags.contains(.maskAlternate) { s += "⌥" }
        if flags.contains(.maskShift) { s += "⇧" }
        if flags.contains(.maskCommand) { s += "⌘" }
        return s
    }

    private static func postKey(code: CGKeyCode, flags: CGEventFlags, pid: pid_t?) {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        tag(down)
        tag(up)
        if let pid {
            down?.postToPid(pid)
            up?.postToPid(pid)
        } else {
            down?.post(tap: .cghidEventTap)
            usleep(14_000)
            up?.post(tap: .cghidEventTap)
        }
    }

    private static func pressKeys(_ cmd: ParsedCommand, mode: AgentMode) async -> ExecutionResult {
        if mode == .dryRun || mode == .guide {
            return ExecutionResult(ok: true, detail: previewText(for: cmd), point: nil)
        }
        let parts = cmd.arg.lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }).map(String.init)
        guard let keyName = parts.last, let code = keyCodeMap[keyName] ?? keyCodeMap[String(keyName.prefix(1))] else {
            return ExecutionResult(ok: false, detail: L("无法识别的按键「\(Fmt.truncate(cmd.arg, 20))」", "Unknown key “\(Fmt.truncate(cmd.arg, 20))”"), point: nil)
        }
        if mode == .drive {
            if let err = requireEventPermission() { return err }
            if isDriveCancelled { return cancelledResult() }
            _ = await activateTargetIfNeeded()
            if isDriveCancelled { return cancelledResult() }
            await pause(30_000)
        } else if !AXIsProcessTrusted() {
            return permissionFailure()
        }
        let flags = flags(for: Array(parts.dropLast()))
        let pid: pid_t? = mode == .background ? TargetTracker.shared.targetPID() : nil
        postKey(code: code, flags: flags, pid: pid)
        return ExecutionResult(ok: true, detail: L("已按下 \(flagsLabel(flags))\(keyName)", "Pressed \(flagsLabel(flags))\(keyName)"), point: nil)
    }

    /// Inserts arbitrary text (Chinese, English, symbols) through the
    /// pasteboard and a Cmd+V key event. This works regardless of the active
    /// input method — synthetic character key events are swallowed by CJK
    /// IMEs — and in Electron / web / canvas apps alike. The user's clipboard
    /// is restored right after the paste has been consumed.
    private static func pasteText(_ text: String, pid: pid_t?) -> Bool {
        let pb = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).compactMap { item in
            let copy = NSPasteboardItem()
            var any = false
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                    any = true
                }
            }
            return any ? copy : nil
        }
        pb.clearContents()
        let ok = pb.setString(text, forType: .string)
        guard ok else {
            restorePasteboard(pb, saved)
            return false
        }
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        tag(down)
        tag(up)
        if let pid {
            down?.postToPid(pid)
            usleep(25_000)
            up?.postToPid(pid)
        } else {
            down?.post(tap: .cghidEventTap)
            usleep(25_000)
            up?.post(tap: .cghidEventTap)
        }
        // Give the target app time to read the pasteboard before restoring it.
        let waitUs = UInt32(min(650_000, 170_000 + text.utf8.count * 180))
        usleep(waitUs)
        restorePasteboard(pb, saved)
        return true
    }

    private static func restorePasteboard(_ pb: NSPasteboard, _ items: [NSPasteboardItem]) {
        pb.clearContents()
        if !items.isEmpty {
            pb.writeObjects(items)
        }
    }

    /// Fallback: post Unicode key events directly (works when no IME is active).
    private static func postText(_ text: String, pid: pid_t?) {
        let source = CGEventSource(stateID: .hidSystemState)
        for ch in text {
            let units = Array(String(ch).utf16)
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                tag(down)
                if let pid { down.postToPid(pid) } else { down.post(tap: .cghidEventTap) }
            }
            usleep(6_000)
            if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                tag(up)
                if let pid { up.postToPid(pid) } else { up.post(tap: .cghidEventTap) }
            }
            usleep(6_000)
        }
    }

    // MARK: - Scroll

    /// Makes sure wheel events in Drive mode land inside the target app's
    /// window content (below the title bar / toolbar area).
    private static func ensurePointerInsideTargetWindow() async {
        guard !isDriveCancelled, let pid = TargetTracker.shared.targetPID() else { return }
        let loc = pointerLocation()
        guard let frame = AccessibilityLocator.focusedWindowFrame(pid: pid), frame.width > 40, frame.height > 40 else { return }
        let content = CGRect(x: frame.minX + 20, y: frame.minY + 72, width: frame.width - 40, height: frame.height - 92)
        if !content.contains(loc) {
            let p = CGPoint(x: content.midX, y: content.midY)
            _ = await movePointer(to: p, steps: 6, delayUs: 4_000)
            await pause(50_000)
        }
    }

    private static func scroll(_ cmd: ParsedCommand, mode: AgentMode) async -> ExecutionResult {
        if mode == .dryRun || mode == .guide {
            return ExecutionResult(ok: true, detail: previewText(for: cmd), point: nil)
        }
        var targetPID: pid_t? = nil
        if mode == .background {
            if !AXIsProcessTrusted() { return permissionFailure() }
            guard let pid = TargetTracker.shared.targetPID() else {
                return ExecutionResult(ok: false, detail: L("没有可操作的目标应用", "No target app to control"), point: nil)
            }
            targetPID = pid
        } else {
            if let err = requireEventPermission() { return err }
            if isDriveCancelled { return cancelledResult() }
            _ = await activateTargetIfNeeded()
            if isDriveCancelled { return cancelledResult() }
            await ensurePointerInsideTargetWindow()
            if isDriveCancelled { return cancelledResult() }
        }
        let lines = Int32(max(1, cmd.amount)) * 6
        var wheel1: Int32 = 0
        var wheel2: Int32 = 0
        switch cmd.arg {
        case "up": wheel1 = lines
        case "down": wheel1 = -lines
        case "left": wheel2 = -lines
        case "right": wheel2 = lines
        default: wheel1 = -lines
        }
        let source = CGEventSource(stateID: .hidSystemState)
        let loc = pointerLocation()
        if wheel1 != 0 {
            guard let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: wheel1, wheel2: 0, wheel3: 0) else {
                return ExecutionResult(ok: false, detail: L("无法创建滚轮事件", "Couldn’t create a scroll event"), point: nil)
            }
            ev.location = loc
            tag(ev)
            if let pid = targetPID { ev.postToPid(pid) } else { ev.post(tap: .cghidEventTap) }
        }
        if wheel2 != 0 {
            guard let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: 0, wheel2: wheel2, wheel3: 0) else {
                return ExecutionResult(ok: false, detail: L("无法创建滚轮事件", "Couldn’t create a scroll event"), point: nil)
            }
            ev.location = loc
            tag(ev)
            if let pid = targetPID { ev.postToPid(pid) } else { ev.post(tap: .cghidEventTap) }
        }
        let dirZh = ["up": "向上", "down": "向下", "left": "向左", "right": "向右"][cmd.arg] ?? "向下"
        let dirEn = ["up": "up", "down": "down", "left": "left", "right": "right"][cmd.arg] ?? "down"
        return ExecutionResult(ok: true, detail: L("已\(dirZh)滚动 \(cmd.amount) 行", "Scrolled \(dirEn) \(cmd.amount) lines"), point: nil)
    }

    // MARK: - Open

    private static let appAliases: [String: String] = [
        "访达": "Finder", "系统设置": "System Settings", "系统偏好设置": "System Settings",
        "终端": "Terminal", "备忘录": "Notes", "计算器": "Calculator", "邮件": "Mail",
        "日历": "Calendar", "浏览器": "Safari", "设置": "System Settings", "文本编辑": "TextEdit",
        "活动监视器": "Activity Monitor", "预览": "Preview", "提醒事项": "Reminders"
    ]

    private static func openTarget(_ cmd: ParsedCommand, mode: AgentMode) -> ExecutionResult {
        if mode == .dryRun || mode == .guide {
            return ExecutionResult(ok: true, detail: previewText(for: cmd), point: nil)
        }
        let raw = cmd.arg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return ExecutionResult(ok: false, detail: L("打开目标为空", "Nothing to open"), point: nil) }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://"), let url = URL(string: raw) {
            return NSWorkspace.shared.open(url)
                ? ExecutionResult(ok: true, detail: L("已打开链接 \(Fmt.truncate(raw, 32))", "Opened link \(Fmt.truncate(raw, 32))"), point: nil)
                : ExecutionResult(ok: false, detail: L("无法打开链接", "Couldn’t open the link"), point: nil)
        }
        var name = raw
        if name.lowercased().hasSuffix(".app") { name = String(name.dropLast(4)) }
        name = appAliases[name] ?? name
        let fm = FileManager.default
        let candidates = [
            "/Applications/\(name).app",
            "/System/Applications/\(name).app",
            "/System/Applications/Utilities/\(name).app",
            "/Applications/Utilities/\(name).app"
        ]
        for c in candidates where fm.fileExists(atPath: c) {
            let ok = NSWorkspace.shared.open(URL(fileURLWithPath: c))
            if ok { return ExecutionResult(ok: true, detail: L("已打开「\(name)」", "Opened “\(name)”"), point: nil) }
        }
        if NSWorkspace.shared.launchApplication(name) {
            return ExecutionResult(ok: true, detail: L("已打开「\(name)」", "Opened “\(name)”"), point: nil)
        }
        return ExecutionResult(ok: false, detail: L("没有找到应用「\(Fmt.truncate(name, 20))」", "Couldn’t find app “\(Fmt.truncate(name, 20))”"), point: nil)
    }
}
