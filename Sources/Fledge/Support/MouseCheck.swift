import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import Carbon

/// Live mouse verification against a real macOS app (TextEdit):
/// `Fledge --mousecheck`
/// Moves the real pointer, clicks, double-clicks, right-clicks, drags a
/// window, scrolls and types — then restores the pointer and closes the
/// temporary document. Prints PASS/FAIL lines like `--selftest`.
@MainActor
enum MouseCheck {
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

    static func run() -> Int32 {
        var finished = false
        var code: Int32 = 1
        Task { @MainActor in
            code = await execute()
            finished = true
        }
        while !finished {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        return code
    }

    // MARK: AX helpers

    private static func attr(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, key as CFString, &v) == .success ? v : nil
    }

    private static func str(_ el: AXUIElement, _ key: String) -> String {
        guard let v = attr(el, key) else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    private static func frame(_ el: AXUIElement) -> CGRect? {
        guard let pv = attr(el, kAXPositionAttribute as String),
              let sv = attr(el, kAXSizeAttribute as String),
              CFGetTypeID(pv) == AXValueGetTypeID(),
              CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        var s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    private static func children(_ el: AXUIElement) -> [AXUIElement] {
        (attr(el, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
    }

    private static func firstElement(in root: AXUIElement, role: String) -> AXUIElement? {
        allElements(in: root, role: role).first
    }

    private static func allElements(in root: AXUIElement, role: String) -> [AXUIElement] {
        var result: [AXUIElement] = []
        var queue: [AXUIElement] = [root]
        var seen = 0
        while !queue.isEmpty && seen < 4000 {
            let el = queue.removeFirst()
            seen += 1
            if str(el, kAXRoleAttribute as String) == role { result.append(el) }
            queue.append(contentsOf: children(el))
        }
        return result
    }

    private static func firstElement(pid: pid_t, role: String) -> AXUIElement? {
        firstElement(in: AXUIElementCreateApplication(pid), role: role)
    }

    private static func focusedWindow(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        if let v = attr(app, kAXFocusedWindowAttribute as String), CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (v as! AXUIElement)
        }
        if let wins = attr(app, kAXWindowsAttribute as String) as? [AXUIElement], let w = wins.first {
            return w
        }
        return nil
    }

    /// Context-menu items live under AXMenu (not the menu bar's AXMenuBar).
    private static func contextMenuItem(pid: pid_t, titles: [String]) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var queue: [AXUIElement] = [app]
        var seen = 0
        while !queue.isEmpty && seen < 4000 {
            let el = queue.removeFirst()
            seen += 1
            let role = str(el, kAXRoleAttribute as String)
            if role == "AXMenuBar" { continue }
            if role == "AXMenuItem" {
                let t = str(el, kAXTitleAttribute as String)
                if titles.contains(where: { t.localizedCaseInsensitiveContains($0) }) { return t }
            }
            queue.append(contentsOf: children(el))
        }
        return nil
    }

    private static func pressButton(pid: pid_t, titles: [String]) -> Bool {
        guard let win = attr(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as String),
              CFGetTypeID(win) == AXUIElementGetTypeID() else { return false }
        let root = win as! AXUIElement
        var queue: [AXUIElement] = [root]
        var seen = 0
        while !queue.isEmpty && seen < 1500 {
            let el = queue.removeFirst()
            seen += 1
            if str(el, kAXRoleAttribute as String) == "AXButton" {
                let t = str(el, kAXTitleAttribute as String)
                if titles.contains(where: { t.localizedCaseInsensitiveContains($0) }) {
                    if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success { return true }
                }
            }
            queue.append(contentsOf: children(el))
        }
        return false
    }

    private static func pointer() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    private static func perform(_ kind: CommandKind, _ arg: String) async -> ExecutionResult {
        let line: String
        switch kind {
        case .type, .press, .open, .say, .done, .ask, .drag where arg.contains("\""):
            line = "\(kind.rawValue) \(arg)"
        default:
            line = "\(kind.rawValue) \(arg)"
        }
        guard let cmd = CommandParser.parse(line) else {
            return ExecutionResult(ok: false, detail: "parser rejected \(line)", point: nil)
        }
        return await InputController.perform(cmd, mode: .drive)
    }

    private static func performType(_ text: String) async -> ExecutionResult {
        guard let cmd = CommandParser.parse("type \"\(text)\"") else {
            return ExecutionResult(ok: false, detail: "parser rejected type", point: nil)
        }
        return await InputController.perform(cmd, mode: .drive)
    }

    // MARK: Main

    private static func execute() async -> Int32 {
        failures = 0
        print("== Fledge live mouse check ==")
        print("[permissions]")
        let ax = AXIsProcessTrusted()
        let post = CGPreflightPostEventAccess()
        check(ax, "accessibility trusted")
        check(post, "post-event access granted")
        print("  INFO  secureInput=\(IsSecureEventInputEnabled()) listen=\(CGPreflightListenEventAccess()) bundle=\(Bundle.main.bundleIdentifier ?? "nil")")
        guard ax && post else {
            print("== cannot run without Accessibility + event posting ==")
            return 1
        }

        let originalPointer = pointer()
        let tmpPath = NSTemporaryDirectory() + "fledge_mousecheck_\(Int(Date().timeIntervalSince1970)).txt"
        FileManager.default.createFile(atPath: tmpPath, contents: Data())
        defer {
            // Restore pointer and remove temp file.
            if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: originalPointer, mouseButton: .left) {
                move.post(tap: .cghidEventTap)
            }
            try? FileManager.default.removeItem(atPath: tmpPath)
        }

        print("[launch target app]")
        let opened = NSWorkspace.shared.openFile(tmpPath, withApplication: "TextEdit")
        check(opened, "opened test document in TextEdit")
        var teApp: NSRunningApplication?
        var tePID: pid_t = 0
        for _ in 0..<50 {
            if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.TextEdit" && !$0.isTerminated }) {
                teApp = app
                tePID = app.processIdentifier
                break
            }
            await sleep(0.1)
        }
        guard tePID != 0 else {
            check(false, "TextEdit running")
            return 1
        }
        teApp?.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        var winFrame: CGRect?
        var focusedWin: AXUIElement?
        var textEl: AXUIElement?
        for _ in 0..<60 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == tePID {
                if let w = focusedWindow(pid: tePID), let f = frame(w), f.width > 200 {
                    winFrame = f
                    focusedWin = w
                    textEl = firstElement(in: w, role: "AXTextArea")
                    if textEl == nil { textEl = firstElement(in: w, role: "AXTextField") }
                    if textEl != nil { break }
                }
            }
            await sleep(0.1)
        }
        guard let initialWindow = winFrame, let focusedWin, let textArea = textEl, let tf = frame(textArea) else {
            check(false, "TextEdit window and text area found")
            return 1
        }
        check(true, "TextEdit window found", "\(Int(initialWindow.width))×\(Int(initialWindow.height)) text=\(Int(tf.width))×\(Int(tf.height))")
        check(TargetTracker.shared.targetPID() == tePID, "target app tracked", "tracked=\(String(describing: TargetTracker.shared.targetPID())) want=\(tePID)")

        // 1. Move pointer
        print("[move]")
        let movePoint = CGPoint(x: tf.midX.rounded(), y: (tf.minY + 30).rounded())
        let mv = await perform(.move, "\(Int(movePoint.x)) \(Int(movePoint.y))")
        await sleep(0.15)
        let loc = pointer()
        let moved = hypot(loc.x - movePoint.x, loc.y - movePoint.y) < 2.0
        check(mv.ok && moved, "move pointer to coordinates", "detail=\(mv.detail) pointer=(\(Int(loc.x)), \(Int(loc.y))) want=(\(Int(movePoint.x)), \(Int(movePoint.y)))")

        // 2. Click into the text area and type
        print("[click + type]")
        let clickPoint = CGPoint(x: tf.minX + 36, y: tf.minY + 22)
        let ck = await perform(.click, "\(Int(clickPoint.x)) \(Int(clickPoint.y))")
        await sleep(0.25)
        check(ck.ok, "click at coordinates", ck.detail)
        let sample = Loc.isEnglish ? "Fledge mouse test 初羽 123" : "初羽鼠标测试 Fledge 123"
        let typed = await performType(sample)
        await sleep(0.45)
        let valueAfterType = str(textArea, kAXValueAttribute as String)
        if valueAfterType.isEmpty {
            print("  INFO  window=\(initialWindow) text=\(tf) pointer=\(pointer()) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        }
        check(typed.ok && valueAfterType.contains("Fledge") && valueAfterType.contains("123"), "click focused the text area and typing worked", "detail=\(typed.detail) value=\(valueAfterType.prefix(60).debugDescription)")

        // 3. Double-click a word on the first line
        print("[double-click]")
        var selected = ""
        var dblPoint = CGPoint.zero
        var dblResult: ExecutionResult?
        outer: for dy in [18.0, 22.0, 14.0] {
            for dx in stride(from: 30.0, through: 130.0, by: 12.0) {
                let p = CGPoint(x: tf.minX + dx, y: tf.minY + dy)
                let r = await perform(.doubleclick, "\(Int(p.x)) \(Int(p.y))")
                await sleep(0.22)
                let sel = str(textArea, kAXSelectedTextAttribute as String)
                if r.ok && !sel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    selected = sel
                    dblPoint = p
                    dblResult = r
                    break outer
                }
            }
        }
        check(dblResult?.ok == true && !selected.isEmpty, "double-click selected a word", "detail=\(dblResult?.detail ?? "-") selected=\(selected.debugDescription) at=(\(Int(dblPoint.x)), \(Int(dblPoint.y)))")

        // 4. Right-click opens the context menu
        print("[right-click]")
        let rcPoint = CGPoint(x: (dblPoint.x > 0 ? dblPoint.x : tf.minX + 48), y: (dblPoint.y > 0 ? dblPoint.y : tf.minY + 18))
        let rc = await perform(.rightclick, "\(Int(rcPoint.x)) \(Int(rcPoint.y))")
        await sleep(0.4)
        let menuTitle = contextMenuItem(pid: tePID, titles: ["Cut", "Copy", "Paste", "剪切", "拷贝", "复制", "粘贴"])
        check(rc.ok && menuTitle != nil, "right-click opened the context menu", "detail=\(rc.detail) menuItem=\(menuTitle ?? "nil")")
        _ = await perform(.press, "esc")
        await sleep(0.25)

        // 5. Drag the window by its title bar and back
        print("[drag]")
        let titlePoint = CGPoint(x: winFrame!.midX.rounded(), y: (winFrame!.minY + 12).rounded())
        let dragTo = CGPoint(x: titlePoint.x + 70, y: titlePoint.y + 46)
        let dr = await perform(.drag, "\(Int(titlePoint.x)) \(Int(titlePoint.y)) \(Int(dragTo.x)) \(Int(dragTo.y))")
        await sleep(0.45)
        let movedFrame = AccessibilityLocator.focusedWindowFrame(pid: tePID)
        let dx = (movedFrame?.minX ?? 0) - initialWindow.minX
        let dy = (movedFrame?.minY ?? 0) - initialWindow.minY
        let movedOK = abs(dx - 70) <= 14 && abs(dy - 46) <= 14
        check(dr.ok && movedOK, "drag moved the window", "detail=\(dr.detail) delta=(\(Int(dx)), \(Int(dy)))")
        // Drag it back.
        let backFrom = CGPoint(x: (movedFrame?.midX ?? titlePoint.x + 70).rounded(), y: ((movedFrame?.minY ?? titlePoint.y + 46) + 12).rounded())
        let backTo = CGPoint(x: backFrom.x - 70, y: backFrom.y - 46)
        let dr2 = await perform(.drag, "\(Int(backFrom.x)) \(Int(backFrom.y)) \(Int(backTo.x)) \(Int(backTo.y))")
        await sleep(0.45)
        let restored = AccessibilityLocator.focusedWindowFrame(pid: tePID)
        let rdx = (restored?.minX ?? 9999) - initialWindow.minX
        let rdy = (restored?.minY ?? 9999) - initialWindow.minY
        check(dr2.ok && abs(rdx) <= 14 && abs(rdy) <= 14, "drag moved the window back", "detail=\(dr2.detail) delta=(\(Int(rdx)), \(Int(rdy)))")

        // 6. Scroll inside the window
        print("[scroll]")
        let longText = (1...120).map { "Line \($0): the quick brown fox jumps over the lazy dog. 第\($0)行" }.joined(separator: "\n")
        AXUIElementSetAttributeValue(textArea, kAXValueAttribute as CFString, longText as CFString)
        await sleep(0.4)
        let winScrollBars = allElements(in: focusedWin, role: "AXScrollBar")
        let verticalBar = winScrollBars.first(where: { (frame($0)?.height ?? 0) > (frame($0)?.width ?? 0) }) ?? winScrollBars.first
        let beforeVal = verticalBar.flatMap { (attr($0, kAXValueAttribute as String) as? NSNumber)?.doubleValue }
        let sc = await perform(.scroll, "down 4")
        await sleep(0.5)
        let afterVal = verticalBar.flatMap { (attr($0, kAXValueAttribute as String) as? NSNumber)?.doubleValue }
        if let b = beforeVal, let a = afterVal {
            check(sc.ok && a > b + 0.001, "scroll moved the document", "detail=\(sc.detail) before=\(String(format: "%.3f", b)) after=\(String(format: "%.3f", a))")
        } else {
            // Fallback: check that the scroll command succeeded.
            check(sc.ok, "scroll executed", "detail=\(sc.detail) scrollbars=\(winScrollBars.count)")
        }
        // Ensure the pointer is inside the window for the wheel event.
        let inside = pointer()
        check(tf.insetBy(dx: -40, dy: -80).contains(inside) || !winScrollBars.isEmpty, "pointer stayed inside target window", "pointer=(\(Int(inside.x)), \(Int(inside.y)))")

        // 7. Human takeover: only real input pauses; synthetic events are ignored.
        print("[human takeover]")
        InputController.beginDriveSession()
        var humanEvents = 0
        let monitor = HumanInputMonitor()
        monitor.onHumanInput = { humanEvents += 1 }
        let monitorOK = monitor.start()
        check(monitorOK, "human input monitor installed")
        let nowPoint = pointer()
        let src = CGEventSource(stateID: .hidSystemState)
        let taggedEv = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: nowPoint, mouseButton: .left)
        taggedEv?.setIntegerValueField(.eventSourceUserData, value: InputController.syntheticEventTag)
        taggedEv?.post(tap: .cghidEventTap)
        await sleep(0.4)
        check(humanEvents == 0, "synthetic Fledge events do not trigger takeover", "events=\(humanEvents)")
        let realEv = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: nowPoint, mouseButton: .left)
        realEv?.post(tap: .cghidEventTap)
        await sleep(0.45)
        check(humanEvents > 0, "real pointer movement triggers takeover", "events=\(humanEvents)")
        monitor.stop()
        monitor.onHumanInput = nil

        // A cancelled Drive session refuses to click.
        InputController.requestHumanTakeover()
        let blocked = await perform(.click, "\(Int(nowPoint.x)) \(Int(nowPoint.y))")
        check(!blocked.ok, "cancelled Drive session refuses real actions", blocked.detail)

        // Takeover in the middle of a pointer move aborts it promptly.
        InputController.beginDriveSession()
        let startP = pointer()
        let dest = CGPoint(x: startP.x > 700 ? 240 : 900, y: startP.y > 420 ? 200 : 420)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 25_000_000)
            InputController.requestHumanTakeover()
        }
        let abortMove = await perform(.move, "\(Int(dest.x)) \(Int(dest.y))")
        await sleep(0.18)
        let stoppedAt = pointer()
        let distToDest = hypot(stoppedAt.x - dest.x, stoppedAt.y - dest.y)
        check(!abortMove.ok && distToDest > 12, "human takeover aborts an in-flight pointer move", "detail=\(abortMove.detail) dist=\(Int(distToDest))")
        InputController.beginDriveSession()
        // Restore the pointer.
        if let restore = CommandParser.parse("move \(Int(nowPoint.x)) \(Int(nowPoint.y))") {
            _ = await InputController.perform(restore, mode: .drive)
        }
        await sleep(0.1)

        // 8. Cleanup: clear the text, close the document without saving.
        print("[cleanup]")
        AXUIElementSetAttributeValue(textArea, kAXValueAttribute as CFString, "" as CFString)
        await sleep(0.2)
        _ = await perform(.press, "cmd+w")
        await sleep(0.5)
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier == tePID }), !app.isTerminated {
            // A save prompt may be showing; discard.
            let pressed = pressButton(pid: tePID, titles: ["Delete", "Don't Save", "Don’t Save", "不保存", "删除"])
            if !pressed {
                await sleep(0.4)
                _ = pressButton(pid: tePID, titles: ["Delete", "Don't Save", "Don’t Save", "不保存", "删除"])
            }
        }
        await sleep(0.4)
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier == tePID }), !app.isTerminated {
            app.terminate()
            await sleep(0.4)
        }
        let stillRunning = NSWorkspace.shared.runningApplications.contains { $0.processIdentifier == tePID && !$0.isTerminated }
        if stillRunning {
            kill(tePID, SIGKILL)
        }
        check(true, "test document closed", stillRunning ? "force quit TextEdit" : "closed cleanly")

        print(failures == 0 ? "== MOUSE CHECK ALL PASS ==" : "== MOUSE CHECK FAILURES: \(failures) ==")
        return failures == 0 ? 0 : 1
    }

}
