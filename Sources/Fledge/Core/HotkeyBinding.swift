import AppKit
import Combine

// MARK: - Key combo model

/// A keyboard shortcut captured from an `NSEvent`: key code plus modifier
/// flags. Equality and hashing compare only key code + modifiers (the
/// recorded label is for display only), so conflict detection is independent
/// of how the shortcut was recorded.
struct HotkeyCombo: Codable, Equatable, Hashable {
    var keyCode: UInt16
    var modifiers: UInt
    var keyLabel: String?

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], keyLabel: String? = nil) {
        self.keyCode = keyCode
        self.modifiers = HotkeyCombo.masked(modifiers).rawValue
        self.keyLabel = keyLabel
    }

    static func masked(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        flags.intersection([.control, .option, .shift, .command])
    }

    var flags: NSEvent.ModifierFlags { HotkeyCombo.masked(NSEvent.ModifierFlags(rawValue: modifiers)) }
    var hasModifier: Bool { !flags.isEmpty }

    var modifierSymbol: String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s
    }

    var keyName: String { keyLabel ?? HotkeyCombo.defaultKeyName(for: keyCode) }

    /// e.g. "⌃ Space", "⌥⌘ Esc", "Esc".
    var label: String { flags.isEmpty ? keyName : modifierSymbol + " " + keyName }

    func sameKey(as other: HotkeyCombo) -> Bool {
        keyCode == other.keyCode && HotkeyCombo.masked(flags) == HotkeyCombo.masked(other.flags)
    }

    static func == (lhs: HotkeyCombo, rhs: HotkeyCombo) -> Bool { lhs.sameKey(as: rhs) }

    func hash(into hasher: inout Hasher) {
        hasher.combine(keyCode)
        hasher.combine(HotkeyCombo.masked(flags).rawValue)
    }

    static let escape = HotkeyCombo(keyCode: 53, modifiers: [], keyLabel: "Esc")
    static let ctrlSpace = HotkeyCombo(keyCode: 49, modifiers: [.control], keyLabel: "Space")
    static let optionSpace = HotkeyCombo(keyCode: 49, modifiers: [.option], keyLabel: "Space")
    static let ctrlOptionSpace = HotkeyCombo(keyCode: 49, modifiers: [.control, .option], keyLabel: "Space")

    static let specialKeyNames: [UInt16: String] = [
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc",
        117: "Forward Delete", 76: "Enter", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"
    ]

    static func defaultKeyName(for keyCode: UInt16) -> String {
        specialKeyNames[keyCode] ?? "Key \(keyCode)"
    }

    static func keyLabel(for event: NSEvent) -> String? {
        if let name = specialKeyNames[event.keyCode] { return name }
        guard let chars = event.charactersIgnoringModifiers, let first = chars.first else { return nil }
        return String(first).uppercased()
    }

    static func capture(from event: NSEvent) -> HotkeyCombo {
        HotkeyCombo(keyCode: event.keyCode, modifiers: event.modifierFlags,
                    keyLabel: keyLabel(for: event))
    }
}

extension HotkeyOption {
    var combo: HotkeyCombo {
        switch self {
        case .ctrlSpace: return .ctrlSpace
        case .optionSpace: return .optionSpace
        case .ctrlOptionSpace: return .ctrlOptionSpace
        }
    }
}

// MARK: - Conflict detection

enum HotkeyRole: Equatable {
    case talk
    case stop
}

enum HotkeyConflict: Equatable {
    case sameAsOther
    case talkNeedsModifier
    case stopNeedsModifierOrEscape
    case reservedSystem(zh: String, en: String)

    /// Localized dynamically so the message follows `Loc.lang` immediately.
    func message(comboLabel: String) -> String {
        switch self {
        case .sameAsOther:
            return L("「\(comboLabel)」与另一个快捷键相同：说话键和急停键不能冲突，请换一个组合。",
                     "“\(comboLabel)” is already used by the other shortcut: the talk key and emergency-stop key must differ.")
        case .talkNeedsModifier:
            return L("说话键需要包含修饰键（⌃ ⌥ ⇧ ⌘），否则会误触发普通输入。",
                     "The talk key needs a modifier (⌃ ⌥ ⇧ ⌘) so normal typing isn't captured.")
        case .stopNeedsModifierOrEscape:
            return L("急停键只能是 Esc，或包含修饰键的组合（如 ⌃⌥ Esc），且不能占用系统快捷键。",
                     "The emergency-stop key must be Esc or include a modifier (e.g. ⌃⌥ Esc) and must not use a system shortcut.")
        case .reservedSystem(let zh, let en):
            return L("「\(comboLabel)」通常被系统占用（\(zh)），请换一个组合。",
                     "“\(comboLabel)” is usually reserved by macOS (\(en)); pick another combo.")
        }
    }
}

struct HotkeyRecordIssue: Equatable {
    var conflict: HotkeyConflict
    var comboLabel: String
    var message: String { conflict.message(comboLabel: comboLabel) }
}

enum HotkeyValidator {
    /// macOS shortcuts that should not be hijacked by push-to-talk / stop.
    static let reserved: [(combo: HotkeyCombo, zh: String, en: String)] = [
        (HotkeyCombo(keyCode: 49, modifiers: [.command], keyLabel: "Space"), "聚焦搜索 Spotlight", "Spotlight search"),
        (HotkeyCombo(keyCode: 48, modifiers: [.command], keyLabel: "Tab"), "切换应用", "App switcher"),
        (HotkeyCombo(keyCode: 12, modifiers: [.command], keyLabel: "Q"), "退出应用", "Quit app"),
        (HotkeyCombo(keyCode: 4, modifiers: [.command], keyLabel: "H"), "隐藏应用", "Hide app"),
        (HotkeyCombo(keyCode: 46, modifiers: [.command], keyLabel: "M"), "最小化窗口", "Minimize window"),
        (HotkeyCombo(keyCode: 13, modifiers: [.command], keyLabel: "W"), "关闭窗口", "Close window"),
        (HotkeyCombo(keyCode: 53, modifiers: [.option, .command], keyLabel: "Esc"), "强制退出", "Force Quit"),
        (HotkeyCombo(keyCode: 12, modifiers: [.control, .command], keyLabel: "Q"), "锁定屏幕", "Lock Screen"),
        // Standard text-editing shortcuts must stay available to editable
        // fields: never let push-to-talk / emergency stop steal clipboard keys.
        (HotkeyCombo(keyCode: 8, modifiers: [.command], keyLabel: "C"), "复制", "Copy"),
        (HotkeyCombo(keyCode: 9, modifiers: [.command], keyLabel: "V"), "粘贴", "Paste"),
        (HotkeyCombo(keyCode: 7, modifiers: [.command], keyLabel: "X"), "剪切", "Cut"),
        (HotkeyCombo(keyCode: 0, modifiers: [.command], keyLabel: "A"), "全选", "Select All"),
        (HotkeyCombo(keyCode: 6, modifiers: [.command], keyLabel: "Z"), "撤销", "Undo"),
        (HotkeyCombo(keyCode: 6, modifiers: [.command, .shift], keyLabel: "Z"), "重做", "Redo"),
        // Plain Control+C / Control+V are mapped to copy/paste inside
        // editable text fields (see TextEditingShortcuts).
        (HotkeyCombo(keyCode: 8, modifiers: [.control], keyLabel: "C"), "复制", "Copy"),
        (HotkeyCombo(keyCode: 9, modifiers: [.control], keyLabel: "V"), "粘贴", "Paste")
    ]

    /// Returns the first conflict for `combo` given the other shortcut, or nil.
    static func conflict(for combo: HotkeyCombo, role: HotkeyRole, other: HotkeyCombo) -> HotkeyConflict? {
        if combo.sameKey(as: other) { return .sameAsOther }
        switch role {
        case .talk:
            if !combo.hasModifier { return .talkNeedsModifier }
        case .stop:
            if !combo.hasModifier && combo.keyCode != HotkeyCombo.escape.keyCode {
                return .stopNeedsModifierOrEscape
            }
        }
        if let hit = reserved.first(where: { $0.combo.sameKey(as: combo) }) {
            return .reservedSystem(zh: hit.zh, en: hit.en)
        }
        return nil
    }

    static func talkConflict(_ combo: HotkeyCombo, stop: HotkeyCombo) -> HotkeyConflict? {
        conflict(for: combo, role: .talk, other: stop)
    }

    static func stopConflict(_ combo: HotkeyCombo, talk: HotkeyCombo) -> HotkeyConflict? {
        conflict(for: combo, role: .stop, other: talk)
    }
}

/// Pure event matching used by `HotkeyMonitor` (self-testable without AppKit events).
enum HotkeyMatcher {
    static func matches(_ combo: HotkeyCombo, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        combo.keyCode == keyCode && HotkeyCombo.masked(modifiers) == combo.flags
    }

    /// While holding the talk key, releasing any of its modifiers ends the talk.
    static func shouldEndTalk(talk: HotkeyCombo, currentModifiers: NSEvent.ModifierFlags) -> Bool {
        !talk.flags.isSubset(of: HotkeyCombo.masked(currentModifiers))
    }
}

// MARK: - Shortcut recorder (Settings › Shortcuts)

/// Captures the next key press in the Shortcuts pane, validates it against
/// `HotkeyValidator` (same combo, missing modifier, reserved system shortcut)
/// and reports the conflict message instead of saving. Esc cancels recording
/// of the talk key; for the emergency-stop key Esc is a valid capture.
@MainActor
final class HotkeyRecorder: ObservableObject {
    @Published private(set) var role: HotkeyRole?
    @Published private(set) var issue: HotkeyRecordIssue?

    // Created/called from the main thread (SwiftUI actions + NSEvent local monitor).
    nonisolated init() {}

    private var monitor: Any?
    private var onSave: ((HotkeyRole, HotkeyCombo) -> Void)?
    private var talkCombo: HotkeyCombo = .ctrlSpace
    private var stopCombo: HotkeyCombo = .escape

    func begin(_ role: HotkeyRole, talk: HotkeyCombo, stop: HotkeyCombo,
               onSave: @escaping (HotkeyRole, HotkeyCombo) -> Void) {
        self.role = role
        self.issue = nil
        self.onSave = onSave
        self.talkCombo = talk
        self.stopCombo = stop
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, let active = self.role else { return event }
            if event.type != .keyDown { return event }
            if event.isARepeat { return nil }
            let combo = HotkeyCombo.capture(from: event)
            // Esc (without modifiers) cancels recording the talk key; for the
            // stop key Esc itself is the default capture.
            if active == .talk, combo.keyCode == HotkeyCombo.escape.keyCode, !combo.hasModifier {
                self.cancel()
                return nil
            }
            let conflict: HotkeyConflict?
            switch active {
            case .talk: conflict = HotkeyValidator.talkConflict(combo, stop: self.stopCombo)
            case .stop: conflict = HotkeyValidator.stopConflict(combo, talk: self.talkCombo)
            }
            if let conflict {
                self.issue = HotkeyRecordIssue(conflict: conflict, comboLabel: combo.label)
                return nil
            }
            self.finish(active, combo)
            return nil
        }
    }

    func cancel() {
        role = nil
        issue = nil
        onSave = nil
        removeMonitor()
    }

    private func finish(_ role: HotkeyRole, _ combo: HotkeyCombo) {
        let save = onSave
        self.role = nil
        self.issue = nil
        self.onSave = nil
        removeMonitor()
        save?(role, combo)
    }

    private func removeMonitor() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }
}
