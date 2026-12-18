import AppKit
import SwiftUI
import Combine

final class ConfirmPanel: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate, NSWindowDelegate {
    let model = AppModel.shared

    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var hotkeys: HotkeyMonitor?
    private var windows: [String: NSWindow] = [:]
    private var confirmWindow: NSWindow?
    /// Floating “one click to the right pane” permission walkthrough.
    private var guideWindow: NSWindow?
    private var guideHideWork: DispatchWorkItem?
    private var bag = Set<AnyCancellable>()
    private var statusMenuOpen = false

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // A code-built menu-bar app starts with no main menu; install the
        // standard App + Edit menus so ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z route through
        // the responder chain to the focused editable text field, and add the
        // plain Control+C / Control+V compatibility mapping.
        AppMainMenu.install(settingsTarget: self, settingsAction: #selector(menuSettings))
        TextEditingShortcuts.install()
        setupStatusItem()
        setupPopover()
        setupHotkeys()
        observeModel()
        model.permissions.refresh()

        let args = CommandLine.arguments
        // Bench probes: measure without opening any window and exit quickly.
        if args.contains("--bench-launch") {
            Bench.beginLaunchProbe(statusItem: statusItem)
            return
        }
        if args.contains("--bench-idle") {
            Bench.beginIdleProbe()
            return
        }
        if args.contains("--bench-window") {
            runWindowProbe()
            return
        }
        // Pre-warm the local open-source speech models in the background so
        // the first spoken reply / voice input has low latency.
        if model.voiceEngineKind == .local && LocalVoice.installed {
            LocalVoice.shared.prewarm()
        }
        // Preview helper: --lang zh|en|system overrides the stored interface language.
        if let i = args.firstIndex(of: "--lang"), i + 1 < args.count, let lang = AppLanguage(rawValue: args[i + 1]) {
            var s = model.settings
            s.language = lang
            model.settings = s
        }
        refreshLocalizedChrome()

        if let i = args.firstIndex(of: "--window"), i + 1 < args.count {
            showWindow(args[i + 1])
        } else if !model.settings.onboarded {
            showWindow("onboarding")
        }

        // Preview/test helper: --auto-switch-lang en|zh flips the language shortly
        // after launch to verify the live, whole-app switch in one running process.
        if let i = args.firstIndex(of: "--auto-switch-lang"), i + 1 < args.count,
           let lang = AppLanguage(rawValue: args[i + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                var s = self.model.settings
                s.language = lang
                self.model.settings = s
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWindow("console") }
        return true
    }

    private func activate() {
        NSApp.activate(ignoringOtherApps: true)
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
    }

    // MARK: Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let brand = BrandAssets.statusTemplate {
                button.image = brand
            } else {
                let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
                let img = NSImage(systemSymbolName: "wind", accessibilityDescription: Loc.brand)?.withSymbolConfiguration(config)
                    ?? NSImage(systemSymbolName: "bird.fill", accessibilityDescription: Loc.brand)?.withSymbolConfiguration(config)
                    ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: Loc.brand)
                img?.isTemplate = true
                button.image = img
            }
            button.toolTip = Loc.brand
            button.target = self
            button.action = #selector(statusButtonClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    @objc private func statusButtonClicked(_ sender: Any?) {
        guard let event = NSApp.currentEvent else { togglePopover(); return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            let menu = buildStatusMenu()
            menu.delegate = self
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            return
        }
        togglePopover()
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.menu = nil
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        let items: [(String, Selector, String)] = [
            (L("打开控制台", "Open Console"), #selector(menuConsole), "o"),
            (L("历史记录…", "History…"), #selector(menuHistory), "h"),
            (L("设置…", "Settings…"), #selector(menuSettings), ",")
        ]
        for (title, action, key) in items {
            let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
            mi.target = self
            menu.addItem(mi)
        }
        menu.addItem(.separator())

        // Interface language submenu (instant switch)
        let langItem = NSMenuItem(title: L("界面语言", "Language"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for opt in AppLanguage.allCases {
            let li = NSMenuItem(title: opt.title, action: #selector(menuSetLanguage(_:)), keyEquivalent: "")
            li.target = self
            li.representedObject = opt.rawValue
            li.state = model.settings.language == opt ? .on : .off
            sub.addItem(li)
        }
        langItem.submenu = sub
        menu.addItem(langItem)
        menu.addItem(.separator())

        let rerun = NSMenuItem(title: L("重新运行首次引导…", "Run Onboarding Again…"), action: #selector(menuOnboarding), keyEquivalent: "")
        rerun.target = self
        menu.addItem(rerun)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: L("退出 初羽", "Quit Fledge"), action: #selector(menuQuit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    @objc private func menuSetLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let lang = AppLanguage(rawValue: raw) else { return }
        var s = model.settings
        s.language = lang
        model.settings = s
    }

    @objc private func menuConsole() { showWindow("console") }
    @objc private func menuHistory() { showWindow("history") }
    @objc func menuSettings() { showWindow("settings") }
    @objc private func menuOnboarding() {
        model.rerunOnboarding()
        showWindow("onboarding")
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    // MARK: Popover

    private func setupPopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 360, height: 620)
        popover.delegate = self
    }

    /// Release the popover's SwiftUI view tree once it closes so a dismissed
    /// popover doesn't keep its hosting controller and subscriptions alive.
    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
    }

    private func popoverRoot() -> AnyView {
        AnyView(
            PopoverView(
                model: model,
                openSettings: { [weak self] in self?.showWindow("settings") },
                openPrivacySettings: { [weak self] in self?.openPrivacySettings() },
                openHistory: { [weak self] in self?.showWindow("history") },
                openConsole: { [weak self] in self?.showWindow("console") }
            )
        )
    }

    /// Opens Fledge's own Settings window directly on the Privacy pane — the
    /// place where the on-demand camera switch lives (not macOS System Settings).
    private func openPrivacySettings() {
        model.requestSettingsPane(.privacy)
        showWindow("settings")
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = statusItem.button else { return }
        popover.contentViewController = NSHostingController(rootView: popoverRoot())
        popover.contentSize = NSSize(width: 360, height: 620)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        activate()
    }

    // MARK: Hotkeys & model observation

    private func setupHotkeys() {
        let hk = HotkeyMonitor()
        hk.talkCombo = model.settings.effectiveTalkCombo
        hk.stopCombo = model.settings.effectiveStopCombo
        hk.onTalkStart = { [weak self] in self?.model.startListening() }
        hk.onTalkEnd = { [weak self] in self?.model.stopListening() }
        hk.onEmergencyStop = { [weak self] in self?.model.stop() }
        hk.install()
        hotkeys = hk

        model.$settings
            .map { $0.effectiveTalkCombo }
            .removeDuplicates()
            .sink { [weak self] combo in self?.hotkeys?.talkCombo = combo }
            .store(in: &bag)

        model.$settings
            .map { $0.effectiveStopCombo }
            .removeDuplicates()
            .sink { [weak self] combo in self?.hotkeys?.stopCombo = combo }
            .store(in: &bag)

        model.$hotkeyRecording
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] recording in self?.hotkeys?.isPaused = recording }
            .store(in: &bag)

        model.$settings
            .map { $0.language }
            .removeDuplicates()
            .sink { [weak self] lang in
                // @Published emits in willSet, before the model's didSet runs —
                // apply the language here first so AppKit chrome uses the new one.
                Loc.apply(lang)
                self?.refreshLocalizedChrome()
            }
            .store(in: &bag)
    }

    private func observeModel() {
        model.$pendingConfirm
            .receive(on: RunLoop.main)
            .sink { [weak self] pending in
                guard let self else { return }
                if let p = pending {
                    self.showConfirm(p)
                } else {
                    self.confirmWindow?.orderOut(nil)
                    self.confirmWindow = nil
                }
            }
            .store(in: &bag)

        model.$pendingDriveUnlock
            .receive(on: RunLoop.main)
            .sink { [weak self] want in
                guard let self, want else { return }
                self.askDriveUnlock()
            }
            .store(in: &bag)

        // Floating permission guide: appears as soon as a guide starts and
        // lingers briefly on the green ✓ after the grant is detected.
        model.permissions.$guide
            .receive(on: RunLoop.main)
            .sink { [weak self] kind in
                guard let self else { return }
                if kind != nil {
                    self.showGuideWindow()
                } else {
                    self.hideGuideWindowSoon()
                }
            }
            .store(in: &bag)

        // A grant confirmed at launch after the guide's automatic relaunch:
        // PermissionManager.init consumes the pending marker before this
        // subscription exists, so pick `lastGrantedKind` up explicitly and
        // flash the same ✓ panel the in-process path shows.
        model.permissions.$lastGrantedKind
            .receive(on: RunLoop.main)
            .sink { [weak self] kind in
                guard let self, kind != nil, self.model.permissions.guide == nil,
                      self.model.permissions.guideJustGranted else { return }
                self.showGuideWindow()
                self.hideGuideWindowSoon()
            }
            .store(in: &bag)
    }

    /// Command-line arguments for the fresh instance launched by the
    /// permission guide, restoring whichever window the user had open.
    func relaunchArguments() -> [String] {
        for name in ["onboarding", "console", "settings", "history"] where windows[name] != nil {
            return ["--window", name]
        }
        return []
    }

    // MARK: Permission guide panel

    private func showGuideWindow() {
        guideHideWork?.cancel()
        guideHideWork = nil
        let w: NSWindow
        if let existing = guideWindow {
            w = existing
        } else {
            let view = PermissionGuideView(permissions: model.permissions)
            w = makeWindow(title: L("授权引导", "Permission guide"), size: CGSize(width: 396, height: 616), resizable: false, root: AnyView(view))
            w.level = .floating
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.isMovableByWindowBackground = true
            w.hidesOnDeactivate = false
            guideWindow = w
        }
        w.title = L("授权引导", "Permission guide")
        // Dock the panel on the right edge of the main screen so the steps
        // stay visible right next to System Settings while clicking Allow.
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            let size = w.frame.size
            w.setFrameOrigin(NSPoint(x: f.maxX - size.width - 16, y: f.midY - size.height / 2))
        }
        w.orderFrontRegardless()
    }

    private func hideGuideWindowSoon() {
        guideHideWork?.cancel()
        let hasGranted = model.permissions.lastGrantedKind != nil
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.permissions.guide == nil else { return }
            self.guideWindow?.orderOut(nil)
            self.guideWindow = nil
        }
        guideHideWork = work
        // ✓ panel stays a moment after completion; a dismissed guide hides at once.
        let delay: TimeInterval = hasGranted ? 2.6 : 0.25
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Re-apply language-dependent AppKit chrome (window titles, tooltip).
    private func refreshLocalizedChrome() {
        if NSApp != nil {
            AppMainMenu.install(settingsTarget: self, settingsAction: #selector(menuSettings))
        }
        statusItem?.button?.toolTip = Loc.brand
        if let w = windows["onboarding"] { w.title = Loc.brand }
        if let w = windows["console"] { w.title = "\(Loc.brand) \(L("控制台", "Console"))" }
        if let w = windows["settings"] { w.title = L("设置", "Settings") }
        if let w = windows["history"] { w.title = L("历史记录", "History") }
        if let w = windows["confirm"] { w.title = L("需要确认", "Confirmation") }
    }

    private func askDriveUnlock() {
        let alert = NSAlert()
        alert.messageText = L("启用驱动模式？", "Enable Drive mode?")
        alert.informativeText = L(
            "驱动模式会接管你真实的鼠标和键盘：移动光标、点击、输入文字。\n\n• 发送、删除、支付、输入密码等敏感操作仍会先弹窗确认\n• 连按两次 Esc 随时急停\n• 可在「设置 › 安全」中随时关闭",
            "Drive mode takes over your real mouse and keyboard: it moves the pointer, clicks and types.\n\n• Sensitive actions such as sending, deleting, paying or typing passwords still ask for confirmation first\n• Double-press Esc to stop instantly\n• You can turn it off anytime in Settings › Safety"
        )
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("启用驱动模式", "Enable Drive Mode"))
        alert.addButton(withTitle: L("取消", "Cancel"))
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            model.confirmDriveUnlock()
        } else {
            model.pendingDriveUnlock = false
        }
    }

    private func showConfirm(_ pending: PendingConfirm) {
        confirmWindow?.orderOut(nil)
        let root = ConfirmView(
            pending: pending,
            onAllow: { [weak self] in self?.model.resolveConfirm(.allowOnce) },
            onDeny: { [weak self] in self?.model.denyPendingConfirm() },
            onAllowSession: { [weak self] in self?.model.resolveConfirm(.allowSession) }
        )
        let host = NSHostingView(rootView: root)
        let fitting = host.fittingSize
        let size = fitting.width > 10 && fitting.height > 10 ? fitting : NSSize(width: 400, height: 320)
        host.frame = NSRect(origin: .zero, size: size)
        let w = ConfirmPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.title = L("需要确认", "Confirmation")
        w.level = .floating
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.isReleasedWhenClosed = false
        w.isMovableByWindowBackground = false
        w.hidesOnDeactivate = false
        w.acceptsMouseMovedEvents = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.delegate = self
        w.contentView = host
        w.setContentSize(size)
        w.center()
        confirmWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Windows

    private func makeWindow(title: String, size: CGSize, minSize: CGSize? = nil, resizable: Bool, root: AnyView) -> NSWindow {
        var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { mask.insert(.resizable) }
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: mask, backing: .buffered, defer: false)
        w.title = title
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = true
        w.tabbingMode = .disallowed
        if let minSize { w.contentMinSize = minSize }
        w.contentView = NSHostingView(rootView: root)
        w.setContentSize(size)
        w.center()
        return w
    }

    private func present(_ w: NSWindow) {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        activate()
    }

    func showWindow(_ name: String) {
        switch name {
        case "onboarding":
            if let old = windows["onboarding"] { windows["onboarding"] = nil; old.close() }
            let view = OnboardingView(model: model) { [weak self] in self?.onboardingFinished() }
            let w = makeWindow(title: Loc.brand, size: CGSize(width: 720, height: 700), resizable: false, root: AnyView(view))
            windows["onboarding"] = w
            present(w)

        case "console":
            if let w = windows["console"] { present(w); return }
            let view = ConsoleView(
                model: model,
                openSettings: { [weak self] in self?.showWindow("settings") },
                openPrivacySettings: { [weak self] in self?.openPrivacySettings() },
                openHistory: { [weak self] in self?.showWindow("history") },
                openOnboarding: { [weak self] in self?.showWindow("onboarding") }
            )
            let w = makeWindow(title: "\(Loc.brand) \(L("控制台", "Console"))", size: CGSize(width: 960, height: 660), minSize: CGSize(width: 900, height: 620), resizable: true, root: AnyView(view))
            windows["console"] = w
            present(w)

        case "settings":
            if let w = windows["settings"] { present(w); return }
            let view = SettingsView(model: model) { [weak self] in self?.showWindow("onboarding") }
            let w = makeWindow(title: L("设置", "Settings"), size: CGSize(width: 880, height: 600), resizable: false, root: AnyView(view))
            windows["settings"] = w
            present(w)

        case "history":
            if let w = windows["history"] { present(w); return }
            let view = HistoryView(model: model) { [weak self] in self?.showWindow("console") }
            let w = makeWindow(title: L("历史记录", "History"), size: CGSize(width: 880, height: 580), resizable: false, root: AnyView(view))
            windows["history"] = w
            present(w)

        case "confirm":
            // Preview only: --window confirm
            let step = StepRecord(index: 2, raw: "click \"发送\"", kind: .click, summary: CommandParser.summary(for: ParsedCommand(kind: .click, arg: "发送", raw: "click \"发送\"")), detail: L("命中敏感词：发送", "Matched sensitive word: send"), status: .waiting)
            let pending = PendingConfirm(id: UUID(), step: step, category: .publishing, reason: L("这一步包含敏感操作（发送），需要你确认后才会执行。", "This step contains a sensitive action (send) and needs your confirmation before it runs."), deadline: Date().addingTimeInterval(20))
            let w = makeWindow(title: L("需要确认", "Confirmation"), size: CGSize(width: 440, height: 380), resizable: false, root: AnyView(ConfirmView(pending: pending, onAllow: {}, onDeny: {})))
            windows["confirm"] = w
            present(w)

        default:
            if name == "popover" {
                // Preview/screenshot mode: keep the transient popover open when focus moves away.
                popover.behavior = .applicationDefined
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.togglePopover()
                }
            }
        }
    }

    private func onboardingFinished() {
        windows["onboarding"]?.close()
        windows["onboarding"] = nil
        showWindow("console")
    }

    // MARK: Window lifecycle

    /// Drop our strong reference as soon as a window closes, releasing its
    /// SwiftUI view tree and any tasks/observers owned by it. Re-opening the
    /// same window name then builds a fresh window instead of resurrecting a
    /// closed one.
    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow else { return }
        windows = windows.filter { $0.value !== w }
        if confirmWindow === w { confirmWindow = nil }
        if guideWindow === w {
            guideWindow = nil
            model.permissions.dismissGuide()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        SettingsStore.flush()
        AuditLog.shared.flush()
        hotkeys?.uninstall()
        hotkeys = nil
        TextEditingShortcuts.uninstall()
        // Release the camera synchronously before the process exits.
        model.shutdownCamera()
        LocalVoice.shared.shutdown()
    }

    // MARK: Window close probe (GUI benchmark)

    /// Opens the history window, closes it and checks that the registry drops
    /// it, the window is deallocated, and reopening creates a fresh window.
    private func runWindowProbe() {
        showWindow("history")
        let opened = windows["history"]
        let probe = BenchWeakRef(opened)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { exit(1) }
            let had = self.windows["history"] != nil
            self.windows["history"]?.close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { exit(1) }
                let dropped = self.windows["history"] == nil
                let oldGone = probe.value == nil
                self.showWindow("history")
                // `oldGone` (weak reference cleared) proves the previous window
                // was deallocated, so the re-opened one is a genuinely fresh instance.
                let reopened = self.windows["history"] != nil && oldGone
                self.windows["history"]?.close()
                print("BENCH window_open \(had ? 1 : 0) flag")
                print("BENCH window_close_unregistered \(dropped ? 1 : 0) flag")
                print("BENCH window_deallocated \(oldGone ? 1 : 0) flag")
                print("BENCH window_reopen_fresh \(reopened ? 1 : 0) flag")
                fflush(stdout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    print("BENCH window_reopened_closed \(self.windows["history"] == nil ? 1 : 0) flag")
                    fflush(stdout)
                    exit(0)
                }
            }
        }
    }
}
