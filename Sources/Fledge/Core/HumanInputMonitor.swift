import AppKit
import CoreGraphics

/// Watches for real human mouse / keyboard activity while Fledge drives the Mac.
/// Uses a listen-only CGEventTap (so it sees hardware and third-party input,
/// including events injected by other tools) and ignores synthetic events
/// tagged with `fledgeSyntheticEventTag` by `InputController`.
final class HumanInputMonitor {
    /// Called on the main queue for genuine user input.
    var onHumanInput: (@MainActor () -> Void)?

    private var machPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalMonitor: Any?

    var installed: Bool { machPort != nil || globalMonitor != nil }

    @discardableResult
    func start() -> Bool {
        if installed { return true }

        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown
        ]
        var mask: CGEventMask = 0
        for t in types {
            mask |= CGEventMask(1) << CGEventMask(t.rawValue)
        }

        if let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, _, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let tag = event.getIntegerValueField(.eventSourceUserData)
                if tag != fledgeSyntheticEventTag {
                    let monitor = Unmanaged<HumanInputMonitor>.fromOpaque(refcon).takeUnretainedValue()
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { monitor.onHumanInput?() }
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            machPort = port
            runLoopSource = source
            return true
        }

        // Fallback: AppKit global monitor (sees real hardware input).
        let maskEvents: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .scrollWheel, .keyDown
        ]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: maskEvents) { [weak self] event in
            let tag = event.cgEvent?.getIntegerValueField(.eventSourceUserData) ?? 0
            if tag == fledgeSyntheticEventTag { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.onHumanInput?() }
            }
        }
        return globalMonitor != nil
    }

    func stop() {
        if let port = machPort {
            CGEvent.tapEnable(tap: port, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(port)
        }
        machPort = nil
        runLoopSource = nil
        if let m = globalMonitor {
            NSEvent.removeMonitor(m)
        }
        globalMonitor = nil
    }
}
