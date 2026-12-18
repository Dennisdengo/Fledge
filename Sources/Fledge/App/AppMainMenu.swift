import AppKit

/// Application main menu.
///
/// Fledge is a menu-bar (`.accessory`) app built entirely in code, so AppKit
/// starts with `NSApp.mainMenu == nil`. Standard editing shortcuts such as
/// ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z are key equivalents of the main menu's Edit items:
/// AppKit dispatches them through the responder chain (`copy:`, `paste:`, …)
/// to whichever editable control owns focus (SwiftUI `TextField` field
/// editor, `SecureField`, search fields, text views). Without the menu those
/// keystrokes reach the text view as plain key events, so copy/paste looks
/// broken in every input box.
///
/// Installing the standard App + Edit menus restores native first-responder
/// routing. Edit items keep `target == nil` so validation (enabled/disabled)
/// and clipboard access stay with the focused text control and its field
/// editor — we never read or write `NSPasteboard` here ourselves.
@MainActor
enum AppMainMenu {
    static let editMenuIdentifier = NSUserInterfaceItemIdentifier("Fledge.Edit")

    /// Install (or rebuild) the application main menu with localized titles.
    static func install(settingsTarget: AnyObject?, settingsAction: Selector?) {
        NSApp.mainMenu = build(settingsTarget: settingsTarget, settingsAction: settingsAction)
    }

    /// Pure-ish builder used both at launch/language switch and by self-tests.
    static func build(settingsTarget: AnyObject?, settingsAction: Selector?) -> NSMenu {
        let main = NSMenu()
        main.autoenablesItems = true

        let appItem = NSMenuItem(title: L("初羽", "Fledge"), action: nil, keyEquivalent: "")
        let appMenu = appMenu(settingsTarget: settingsTarget, settingsAction: settingsAction)
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem(title: L("编辑", "Edit"), action: nil, keyEquivalent: "")
        let edit = editMenu()
        editItem.submenu = edit
        main.addItem(editItem)

        return main
    }

    // MARK: App menu

    private static func appMenu(settingsTarget: AnyObject?, settingsAction: Selector?) -> NSMenu {
        let menu = NSMenu(title: L("初羽", "Fledge"))

        let about = NSMenuItem(title: L("关于初羽", "About Fledge"),
                               action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                               keyEquivalent: "")
        menu.addItem(about)
        menu.addItem(.separator())

        let settings = NSMenuItem(title: L("设置…", "Settings…"),
                                  action: settingsAction ?? #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                                  keyEquivalent: ",")
        settings.target = settingsTarget
        menu.addItem(settings)
        menu.addItem(.separator())

        let services = NSMenuItem(title: L("服务", "Services"), action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: L("服务", "Services"))
        services.submenu = servicesMenu
        NSApp?.servicesMenu = servicesMenu
        menu.addItem(services)
        menu.addItem(.separator())

        let hide = NSMenuItem(title: L("隐藏初羽", "Hide Fledge"),
                              action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        menu.addItem(hide)
        let hideOthers = NSMenuItem(title: L("隐藏其他", "Hide Others"),
                                    action: #selector(NSApplication.hideOtherApplications(_:)),
                                    keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(hideOthers)
        let showAll = NSMenuItem(title: L("全部显示", "Show All"),
                                 action: #selector(NSApplication.unhideAllApplications(_:)),
                                 keyEquivalent: "")
        menu.addItem(showAll)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: L("退出初羽", "Quit Fledge"),
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        return menu
    }

    // MARK: Edit menu (standard responder-chain actions)

    static func editMenu() -> NSMenu {
        let menu = NSMenu(title: L("编辑", "Edit"))
        menu.identifier = editMenuIdentifier
        menu.autoenablesItems = true

        menu.addItem(item(L("撤销", "Undo"), Selector(("undo:")), "z", []))
        menu.addItem(item(L("重做", "Redo"), Selector(("redo:")), "z", [.shift]))
        menu.addItem(.separator())
        menu.addItem(item(L("剪切", "Cut"), #selector(NSText.cut(_:)), "x", []))
        menu.addItem(item(L("复制", "Copy"), #selector(NSText.copy(_:)), "c", []))
        menu.addItem(item(L("粘贴", "Paste"), #selector(NSText.paste(_:)), "v", []))
        menu.addItem(item(L("删除", "Delete"), #selector(NSText.delete(_:)), "", []))
        menu.addItem(.separator())
        menu.addItem(item(L("全选", "Select All"), #selector(NSText.selectAll(_:)), "a", []))
        return menu
    }

    /// Edit items always target First Responder (`target == nil`) with ⌘ as
    /// the base modifier; `extra` adds Shift/Options on top.
    private static func item(_ title: String, _ action: Selector, _ key: String,
                             _ extra: NSEvent.ModifierFlags) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
        mi.target = nil
        let cmd = NSEvent.ModifierFlags.command
        mi.keyEquivalentModifierMask = key.isEmpty ? NSEvent.ModifierFlags() : cmd.union(extra)
        return mi
    }
}

/// Text-editing keyboard compatibility and focus guard.
///
/// macOS text fields already handle ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z natively once the
/// main menu exists (see `AppMainMenu`). Many users also press the literal
/// Control+C / Control+V reflexively; those are not macOS editing shortcuts,
/// so we map **plain** Control+C / Control+V to the focused editable text
/// view's own `copy:` / `paste:` only when:
///   - the event is a non-repeat keyDown with exactly Control (no ⌘/⌥/⇧),
///   - focus is an editable `NSTextView` field editor (not a button/list/etc.),
///   - no IME composition (`hasMarkedText()`) is in progress,
///   - for Copy the control is not a secure password field.
/// Every other key event is returned untouched, so system/default shortcuts
/// and ordinary typing behave exactly as before.
@MainActor
enum TextEditingShortcuts {
    enum Action: Equatable {
        case copy
        case paste
    }

    static let copyKeyCode: UInt16 = 8   // C
    static let pasteKeyCode: UInt16 = 9  // V

    private static var monitor: Any?

    /// Maps plain Control+C / Control+V to an editing action; nil otherwise.
    static func action(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Action? {
        let masked = modifiers.intersection([.control, .option, .shift, .command])
        guard masked == [.control] else { return nil }
        switch keyCode {
        case copyKeyCode: return .copy
        case pasteKeyCode: return .paste
        default: return nil
        }
    }

    static func isEditableTextResponder(_ responder: NSResponder?) -> Bool {
        guard let tv = responder as? NSTextView else { return false }
        return tv.isEditable
    }

    /// Password/API-key fields (`NSSecureTextField`) must never copy out.
    static func isSecureTextResponder(_ responder: NSResponder?) -> Bool {
        guard let tv = responder as? NSTextView else { return false }
        // Secure fields use an `NSSecureTextFieldCell`; SwiftUI's `SecureField`
        // may also wrap it in a private field subclass.
        if let field = tv.delegate as? NSTextField {
            if field.cell is NSSecureTextFieldCell { return true }
            if String(describing: type(of: field)).lowercased().contains("secure") { return true }
        }
        return false
    }

    /// Applies the action to the text view itself so AppKit performs the
    /// standard pasteboard read/write, undo registration and selection rules.
    /// Returns true when the event was consumed (including no-op copy in a
    /// secure field or paste with an empty clipboard) and false when the
    /// responder should receive the event normally.
    static func handle(_ action: Action, responder: NSResponder?) -> Bool {
        guard let tv = responder as? NSTextView, tv.isEditable, !tv.hasMarkedText() else { return false }
        switch action {
        case .copy:
            if !isSecureTextResponder(tv), tv.selectedRange().length > 0 {
                tv.copy(nil)
            }
        case .paste:
            tv.paste(nil)
        }
        return true
    }

    /// Installs the local key monitor used by the running app.
    static func install() {
        uninstall()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !event.isARepeat,
                  let action = action(keyCode: event.keyCode, modifiers: event.modifierFlags) else {
                return event
            }
            // Prefer the event's own window (popovers are separate windows);
            // fall back to the key window.
            let window = event.window ?? NSApp.keyWindow
            return handle(action, responder: window?.firstResponder) ? nil : event
        }
    }

    static func uninstall() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }
}
