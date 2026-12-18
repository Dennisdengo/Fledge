import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

// MARK: - Interactive element summary (pure model + renderer)

/// Interactive roles we surface in the text summary so a model (including a
/// non-vision one) can address controls by their real on-screen label.
enum AXInteractiveRole: String, CaseIterable, Sendable {
    case button, link, field, popup, checkbox, radio, menu

    func label(english: Bool) -> String {
        switch self {
        case .button: return english ? "button" : "按钮"
        case .link: return english ? "link" : "链接"
        case .field: return english ? "field" : "输入框"
        case .popup: return english ? "popup" : "下拉框"
        case .checkbox: return english ? "checkbox" : "复选框"
        case .radio: return english ? "radio" : "单选框"
        case .menu: return english ? "menu item" : "菜单项"
        }
    }

    static func from(role: String) -> AXInteractiveRole? {
        switch role {
        case "AXButton", "AXMenuButton": return .button
        case "AXLink": return .link
        case "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox": return .field
        case "AXPopUpButton": return .popup
        case "AXCheckBox": return .checkbox
        case "AXRadioButton": return .radio
        case "AXMenuItem": return .menu
        default: return nil
        }
    }
}

/// One interactive element captured from the foreground app's AX tree.
struct AXElementInfo: Equatable, Sendable {
    var role: AXInteractiveRole
    var text: String
    var frame: CGRect?
}

/// Pure, testable summary builder: visual order → dedupe → cap by item count
/// and character budget.
enum AXSummaryBuilder {
    static let defaultMaxItems = 50      // within the requested 40–60 range
    static let defaultMaxChars = 1500    // ~1.5k characters
    static let maxItemTextLength = 48

    /// Collapse whitespace (incl. newlines) to single spaces and trim.
    static func cleanText(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Normalised key for deduplication: case-folded, compatibility-folded
    /// (full-width → half-width), whitespace collapsed.
    static func normalizeText(_ text: String) -> String {
        cleanText(text).precomposedStringWithCompatibilityMapping.lowercased()
    }

    /// Top-to-bottom, left-to-right. Elements whose vertical positions are
    /// within 8 pt are treated as one row and ordered by x; elements without
    /// a frame keep their capture order at the end.
    static func visualOrder(_ items: [AXElementInfo]) -> [AXElementInfo] {
        var framed: [(offset: Int, item: AXElementInfo)] = []
        var unframed: [(offset: Int, item: AXElementInfo)] = []
        for (i, item) in items.enumerated() {
            if item.frame == nil { unframed.append((i, item)) } else { framed.append((i, item)) }
        }
        let sorted = framed.sorted { a, b in
            let fa = a.item.frame!, fb = b.item.frame!
            if fa.minY != fb.minY { return fa.minY < fb.minY }
            if fa.minX != fb.minX { return fa.minX < fb.minX }
            return a.offset < b.offset
        }
        var rows: [[(offset: Int, item: AXElementInfo)]] = []
        for entry in sorted {
            let y = entry.item.frame!.minY
            if let last = rows.last, let lastY = last.first?.item.frame?.minY, abs(y - lastY) <= 8 {
                rows[rows.count - 1].append(entry)
            } else {
                rows.append([entry])
            }
        }
        var ordered: [AXElementInfo] = []
        for row in rows {
            let sortedRow = row.sorted { a, b in
                let xa = a.item.frame!.minX, xb = b.item.frame!.minX
                if xa != xb { return xa < xb }
                return a.offset < b.offset
            }
            ordered.append(contentsOf: sortedRow.map(\.item))
        }
        ordered.append(contentsOf: unframed.map(\.item))
        return ordered
    }

    /// Keep the first occurrence (in visual order) of each normalised text.
    static func dedupe(_ items: [AXElementInfo]) -> [AXElementInfo] {
        var seen = Set<String>()
        var out: [AXElementInfo] = []
        for item in items {
            let cleaned = cleanText(item.text)
            guard !cleaned.isEmpty else { continue }
            let key = normalizeText(cleaned)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            var copy = item
            copy.text = cleaned
            out.append(copy)
        }
        return out
    }

    static func truncateText(_ text: String, _ max: Int) -> String {
        text.count <= max ? text : String(text.prefix(max)) + "…"
    }

    /// Render bullet lines such as `- 按钮「保存」` / `- button “Save”`,
    /// capped at `maxItems` lines and `maxChars` characters in total.
    static func render(items: [AXElementInfo],
                       maxItems: Int = AXSummaryBuilder.defaultMaxItems,
                       maxChars: Int = AXSummaryBuilder.defaultMaxChars,
                       english: Bool? = nil) -> String {
        guard maxItems > 0, maxChars > 0 else { return "" }
        let en = english ?? Loc.isEnglish
        let ordered = dedupe(visualOrder(items))
        guard !ordered.isEmpty else { return "" }
        var lines: [String] = []
        var used = 0
        for item in ordered {
            if lines.count >= maxItems { break }
            let text = truncateText(cleanText(item.text), maxItemTextLength)
            guard !text.isEmpty else { continue }
            let line = en
                ? "- \(item.role.label(english: true)) “\(text)”"
                : "- \(item.role.label(english: false))「\(text)」"
            if lines.isEmpty && line.count > maxChars {
                lines.append(String(line.prefix(maxChars)))
                break
            }
            let additional = line.count + (lines.isEmpty ? 0 : 1)
            if used + additional > maxChars { break }
            lines.append(line)
            used += additional
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Foreground AX extraction (background thread, timeout-safe)

/// Walks the foreground application's Accessibility tree off the main thread
/// and returns a compact interactive-element summary. Never reads `AXValue`
/// (typed text / passwords) and never throws: missing permission, a timeout
/// or an unresponsive app simply yield an empty (or partial) summary.
enum AXContextExtractor {
    static let defaultTimeout: Double = 0.8
    static let maxNodes = 1200
    static let maxDepth = 14

    /// Race an operation against a timeout; returns `fallback` when the
    /// deadline passes first. The operation is cancelled so it can unwind.
    static func runWithTimeout<T: Sendable>(seconds: Double,
                                            fallback: T,
                                            operation: @escaping @Sendable () async -> T) async -> T {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                let ns = UInt64(max(0.01, seconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? fallback
        }
    }

    /// Summary for the foreground application (excluding Fledge itself).
    /// Returns "" without Accessibility permission or when extraction times out.
    static func foregroundSummary(timeout: Double = AXContextExtractor.defaultTimeout,
                                  maxItems: Int = AXSummaryBuilder.defaultMaxItems,
                                  maxChars: Int = AXSummaryBuilder.defaultMaxChars) async -> String {
        guard AXIsProcessTrusted() else { return "" }
        let lookup: (pid: pid_t?, english: Bool) = await MainActor.run {
            let english = Loc.isEnglish
            guard let app = NSWorkspace.shared.frontmostApplication else { return (nil, english) }
            let selfPID = ProcessInfo.processInfo.processIdentifier
            return (app.processIdentifier == selfPID ? nil : app.processIdentifier, english)
        }
        guard let pid = lookup.pid else { return "" }
        let deadline = Date().addingTimeInterval(max(0.05, timeout - 0.08))
        let items: [AXElementInfo] = await runWithTimeout(seconds: timeout, fallback: []) {
            collect(pid: pid, deadline: deadline, maxNodes: maxNodes, maxDepth: maxDepth)
        }
        return AXSummaryBuilder.render(items: items, maxItems: maxItems, maxChars: maxChars, english: lookup.english)
    }

    // MARK: AX primitives (nonisolated; safe to run on any thread)

    private static func attr(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success ? value : nil
    }

    private static func str(_ el: AXUIElement, _ key: String) -> String {
        guard let v = attr(el, key) else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    private static func frame(of el: AXUIElement) -> CGRect? {
        guard let pv = attr(el, kAXPositionAttribute as String),
              let sv = attr(el, kAXSizeAttribute as String),
              CFGetTypeID(pv) == AXValueGetTypeID(),
              CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &point)
        AXValueGetValue(sv as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    private static func isHidden(_ el: AXUIElement) -> Bool {
        if let n = attr(el, "AXHidden") as? NSNumber { return n.boolValue }
        return false
    }

    /// Label for an interactive element. Text fields use placeholder/title/
    /// description only — never the entered value.
    static func labelText(_ el: AXUIElement, interactive: AXInteractiveRole) -> String {
        let raw: [String]
        if interactive == .field {
            raw = [str(el, "AXPlaceholderValue"), str(el, kAXTitleAttribute as String), str(el, kAXDescriptionAttribute as String)]
        } else {
            raw = [str(el, kAXTitleAttribute as String), str(el, kAXDescriptionAttribute as String)]
        }
        for candidate in raw {
            let cleaned = AXSummaryBuilder.cleanText(candidate)
            if !cleaned.isEmpty { return cleaned }
        }
        return ""
    }

    /// Depth-first walk of the focused window (or first two windows) with a
    /// node cap and a wall-clock deadline so it always terminates quickly.
    static func collect(pid: pid_t, deadline: Date, maxNodes: Int, maxDepth: Int) -> [AXElementInfo] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var roots: [AXUIElement] = []
        if let v = attr(app, kAXFocusedWindowAttribute as String), CFGetTypeID(v) == AXUIElementGetTypeID() {
            roots.append(v as! AXUIElement)
        }
        if roots.isEmpty, let wins = attr(app, kAXWindowsAttribute as String) as? [AXUIElement] {
            roots.append(contentsOf: wins.prefix(2))
        }
        if roots.isEmpty { roots = [app] }

        var stack: [(AXUIElement, Int)] = roots.reversed().map { ($0, 0) }
        var items: [AXElementInfo] = []
        var visited = 0
        while let (el, depth) = stack.popLast() {
            if visited >= maxNodes || Date() >= deadline || Task.isCancelled { break }
            visited += 1
            if depth > maxDepth { continue }

            let role = str(el, kAXRoleAttribute as String)
            let subrole = str(el, kAXSubroleAttribute as String)
            let secure = SafetyGate.isSecureFieldRole(role: role, subrole: subrole)
            if let interactive = AXInteractiveRole.from(role: role), !secure, !isHidden(el) {
                let text = labelText(el, interactive: interactive)
                if !text.isEmpty {
                    items.append(AXElementInfo(role: interactive, text: text, frame: frame(of: el)))
                }
            }
            if depth < maxDepth, stack.count < maxNodes * 2 {
                let children = (attr(el, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
                for child in children.reversed() {
                    stack.append((child, depth + 1))
                }
            }
        }
        return items
    }
}
