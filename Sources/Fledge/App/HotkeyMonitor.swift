import AppKit

/// Global hotkeys: hold-to-talk and double-press emergency stop. Both combos
/// are user-recordable; matching logic lives in `HotkeyMatcher` and
/// `HotkeyValidator` (pure, self-testable). While the Shortcuts pane is
/// recording a new shortcut `isPaused` is set so recorded keys are ignored.
final class HotkeyMonitor {
    var onTalkStart: (@MainActor () -> Void)?
    var onTalkEnd: (@MainActor () -> Void)?
    var onEmergencyStop: (@MainActor () -> Void)?

    var talkCombo: HotkeyCombo = .ctrlSpace
    var stopCombo: HotkeyCombo = .escape

    /// True while the user is recording a shortcut in Settings: the monitor
    /// ignores all events and lets them through to the recorder.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused && talking {
                talking = false
                talkKeyCode = nil
                Task { @MainActor in self.onTalkEnd?() }
            }
            lastStop = 0
        }
    }

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var lastStop: TimeInterval = 0
    private var talking = false
    private var talkKeyCode: UInt16?

    func install() {
        uninstall()
        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            guard !self.isPaused else { return event }
            let wasTalking = self.talking
            self.handle(event)
            // Swallow the talk hotkey so it does not insert a space or letter
            // into our own text fields while holding to talk.
            let isTalkKey = event.keyCode == self.talkCombo.keyCode
            let matched = event.type == .keyDown
                && HotkeyMatcher.matches(self.talkCombo, keyCode: event.keyCode, modifiers: event.modifierFlags)
            if isTalkKey, (matched || wasTalking || self.talking),
               event.type == .keyDown || event.type == .keyUp {
                return nil
            }
            return event
        }
    }

    func uninstall() {
        if let g = globalMonitor { NSEvent.removeMonitor(g); globalMonitor = nil }
        if let l = localMonitor { NSEvent.removeMonitor(l); localMonitor = nil }
        talking = false
    }

    private func handle(_ event: NSEvent) {
        guard !isPaused else { return }
        switch event.type {
        case .keyDown:
            if event.isARepeat {
                // Swallow repeats of the held talk key but do not re-trigger.
                if talking, event.keyCode == talkCombo.keyCode { return }
                return
            }
            // Emergency stop: double-press the configured stop combo (≤ 0.8 s).
            if HotkeyMatcher.matches(stopCombo, keyCode: event.keyCode, modifiers: event.modifierFlags) {
                let now = Date().timeIntervalSinceReferenceDate
                if now - lastStop <= 0.8 {
                    lastStop = 0
                    Task { @MainActor in self.onEmergencyStop?() }
                } else {
                    lastStop = now
                }
                return
            }
            if !talking, HotkeyMatcher.matches(talkCombo, keyCode: event.keyCode, modifiers: event.modifierFlags) {
                talking = true
                talkKeyCode = event.keyCode
                Task { @MainActor in self.onTalkStart?() }
            }
        case .keyUp:
            if talking, event.keyCode == (talkKeyCode ?? talkCombo.keyCode) {
                talking = false
                talkKeyCode = nil
                Task { @MainActor in self.onTalkEnd?() }
            }
        case .flagsChanged:
            if talking, HotkeyMatcher.shouldEndTalk(talk: talkCombo, currentModifiers: event.modifierFlags) {
                talking = false
                talkKeyCode = nil
                Task { @MainActor in self.onTalkEnd?() }
            }
        default:
            break
        }
    }
}
