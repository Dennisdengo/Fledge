import Foundation
import CoreGraphics

/// A single command line written by the planner model.
/// Grammar (one command per line, compatible with the original line protocol):
///   click "搜索框" | doubleclick "…" | rightclick "…"
///   click 640 360 | doubleclick 640 360 | rightclick 640 360   (screen points)
///   move 640 360  | drag 300 400 700 520 | drag "文件" to "目标"
///   type "你好"   | press cmd+return  | scroll down 3
///   open "Safari" | wait 1            | say "回答…"
///   done "说明"   | ask "问题？"
enum CommandKind: String {
    case click, doubleclick, rightclick, type, press, scroll, open, wait, say, done, ask, move, drag, unknown
}

struct ParsedCommand: Equatable {
    var kind: CommandKind
    var arg: String
    var amount: Int = 0
    var raw: String

    var isTerminal: Bool { kind == .done || kind == .say || kind == .ask }
    var needsTarget: Bool { kind == .click || kind == .doubleclick || kind == .rightclick }
}

enum CommandParser {

    static func kindTitle(_ kind: CommandKind) -> String {
        switch kind {
        case .click: return L("点击", "Click")
        case .doubleclick: return L("双击", "Double-click")
        case .rightclick: return L("右键", "Right-click")
        case .type: return L("输入", "Type")
        case .press: return L("按键", "Press")
        case .scroll: return L("滚动", "Scroll")
        case .move: return L("移动鼠标", "Move pointer")
        case .drag: return L("拖拽", "Drag")
        case .open: return L("打开", "Open")
        case .wait: return L("等待", "Wait")
        case .say: return L("回答", "Reply")
        case .done: return L("完成", "Done")
        case .ask: return L("询问", "Ask")
        case .unknown: return L("文本", "Text")
        }
    }

    /// Aliases: English verbs plus Chinese verbs, case-insensitive.
    private static let aliases: [(String, CommandKind)] = [
        ("doubleclickat", .doubleclick), ("doubleclick_at", .doubleclick),
        ("double-click-at", .doubleclick), ("double-click", .doubleclick),
        ("doubleclick", .doubleclick), ("double_click", .doubleclick),
        ("rightclickat", .rightclick), ("rightclick_at", .rightclick),
        ("right-click-at", .rightclick), ("right-click", .rightclick), ("rightclick", .rightclick), ("right_click", .rightclick),
        ("clickat", .click), ("click_at", .click), ("click-at", .click), ("click", .click),
        ("dragto", .drag), ("drag", .drag), ("type", .type), ("press", .press), ("scroll", .scroll),
        ("move", .move), ("open", .open), ("wait", .wait), ("say", .say), ("done", .done), ("ask", .ask),
        ("双击坐标", .doubleclick), ("右键坐标", .rightclick), ("点击坐标", .click), ("单击坐标", .click),
        ("双击", .doubleclick), ("右键", .rightclick), ("点击", .click), ("单击", .click),
        ("拖拽到", .drag), ("拖拽", .drag), ("拖动", .drag),
        ("移动鼠标到", .move), ("移动鼠标", .move), ("移动", .move), ("移到", .move),
        ("输入", .type), ("按键", .press), ("滚动", .scroll), ("打开", .open),
        ("等待", .wait), ("回答", .say), ("完成", .done), ("询问", .ask)
    ]

    /// Parse one line. Returns nil for blank lines, code fences and chatter.
    static func parse(_ rawLine: String) -> ParsedCommand? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        // Ignore markdown fences and pure punctuation.
        if line.hasPrefix("```") { return nil }
        // Strip list bullets: "- ", "* ", "1. ", "1) "
        line = stripBullet(line)
        guard !line.isEmpty else { return nil }

        let lower = line.lowercased()
        var matched: (String, CommandKind)?
        for (alias, kind) in aliases {
            if lower.hasPrefix(alias) {
                // Require a separator after the verb: whitespace, ":", "：" or open quote.
                let rest = line.dropFirst(alias.count)
                if rest.isEmpty {
                    matched = (alias, kind); break
                }
                let first = rest.first!
                if first == " " || first == "\t" || first == ":" || first == "：" || first == "\"" || first == "“" {
                    // Prefer the longest alias that matches (doubleclick before click), already ordered.
                    matched = (alias, kind); break
                }
            }
        }

        guard let (alias, kind) = matched else {
            // Not a command line. the reference app treats stray prose as noise; we keep a "unknown"
            // only when the line looks like a command attempt, otherwise ignore it.
            return nil
        }

        var arg = String(line.dropFirst(alias.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        if arg.hasPrefix(":") || arg.hasPrefix("：") { arg = String(arg.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if kind == .drag {
            // Only unwrap when the whole argument is one quoted string; for
            // `drag "A" to "B"` the two quotes belong to the two loci.
            let straight = arg.filter { $0 == "\"" }.count
            let curly = arg.filter { $0 == "“" || $0 == "”" }.count
            if (straight == 2 && arg.hasPrefix("\"")) || (curly == 2 && arg.hasPrefix("“")) {
                arg = stripQuotes(arg)
            }
        } else {
            arg = stripQuotes(arg)
        }

        switch kind {
        case .scroll:
            let parts = arg.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
            var direction = arg.lowercased()
            var amount = 1
            if let first = parts.first, ["up", "down", "left", "right", "上", "下", "左", "右"].contains(first) {
                direction = first
            }
            if let num = parts.compactMap({ Int($0) }).first { amount = max(1, num) }
            if direction.hasPrefix("up") || direction == "上" { direction = "up" }
            else if direction.hasPrefix("down") || direction == "下" { direction = "down" }
            else if direction.hasPrefix("left") || direction == "左" { direction = "left" }
            else if direction.hasPrefix("right") || direction == "右" { direction = "right" }
            else { direction = "down" }
            return ParsedCommand(kind: .scroll, arg: direction, amount: amount, raw: rawLine)

        case .wait:
            let num = Double(arg.trimmingCharacters(in: CharacterSet(charactersIn: "s秒"))) ?? 1
            return ParsedCommand(kind: .wait, arg: arg, amount: Int(max(0.1, min(num, 30)) * 1000), raw: rawLine)

        default:
            return ParsedCommand(kind: kind, arg: arg, raw: rawLine)
        }
    }

    static func stripBullet(_ s: String) -> String {
        let patterns = ["- ", "* ", "• "]
        for p in patterns where s.hasPrefix(p) { return String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespaces) }
        // "1. " / "1) " / "1、"
        let chars = Array(s)
        var i = 0
        while i < chars.count && chars[i].isNumber { i += 1 }
        if i > 0 && i < chars.count {
            let c = chars[i]
            if c == "." || c == ")" || c == "、" || c == "．" {
                var j = i + 1
                if j < chars.count && chars[j] == " " { j += 1 }
                if j < chars.count { return String(chars[j...]).trimmingCharacters(in: .whitespaces) }
            }
        }
        return s
    }

    static func stripQuotes(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // Remove one trailing semicolon models like to add.
        if t.hasSuffix(";") { t = String(t.dropLast()).trimmingCharacters(in: .whitespaces) }
        let pairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("'", "'"), ("‘", "’"), ("`", "`")]
        for (open, close) in pairs {
            if t.count >= 2 && t.first == open && t.last == close {
                t = String(t.dropFirst().dropLast())
                return t
            }
        }
        return t
    }

    /// Pull all complete lines out of a streaming buffer, leaving any unfinished tail.
    /// Returns the complete lines in order.
    static func drainLines(from buffer: inout String) -> [String] {
        var lines: [String] = []
        while let nl = buffer.firstIndex(of: "\n") {
            let line = String(buffer[buffer.startIndex..<nl]).replacingOccurrences(of: "\r", with: "")
            lines.append(line)
            buffer = String(buffer[buffer.index(after: nl)...])
        }
        return lines
    }

    // MARK: Incremental stream scanner

    /// Incremental line splitter for streamed deltas.
    ///
    /// Appending a delta scans only that delta's bytes and joins the pieces of
    /// a line once, when its newline arrives — O(total bytes) for the whole
    /// response instead of rescanning/copying the accumulated buffer on every
    /// delta (the old `buffer += delta` + `drainLines(from: &buffer)` path was
    /// quadratic). Line semantics are identical to `drainLines`: lines end at
    /// `\n`, every `\r` is removed, and the unfinished tail stays buffered.
    struct StreamingLineBuffer {
        private var pending: [String] = []
        private var pendingEndsWithCR = false

        /// Append one delta and return every line completed inside it (may be
        /// empty). Complete lines are returned in order, including empty lines.
        mutating func append(_ delta: String) -> [String] {
            guard !delta.isEmpty else { return [] }
            var lines: [String] = []
            let utf8 = delta.utf8
            var pieceStart = utf8.startIndex
            var previousByte: UInt8? = nil
            var i = utf8.startIndex
            while i < utf8.endIndex {
                let b = utf8[i]
                if b == 0x0A {
                    // Swift treats "\r\n" as a single Character, so the
                    // original `drainLines` never split on that LF (and then
                    // removed the CR, leaving the LF inside the line). Keep
                    // exactly that behaviour, including when the CR ended a
                    // previous delta.
                    let precededByCR = (i == utf8.startIndex) ? pendingEndsWithCR : (previousByte == 0x0D)
                    if !precededByCR {
                        let piece = String(decoding: utf8[pieceStart..<i], as: UTF8.self)
                        lines.append(completeLine(with: piece))
                        pendingEndsWithCR = false
                        i = utf8.index(after: i)
                        pieceStart = i
                        previousByte = nil
                        continue
                    }
                }
                previousByte = b
                i = utf8.index(after: i)
            }
            if pieceStart < utf8.endIndex {
                let piece = String(decoding: utf8[pieceStart..<utf8.endIndex], as: UTF8.self)
                pending.append(piece)
                pendingEndsWithCR = piece.utf8.last == 0x0D
            }
            return lines
        }

        private mutating func completeLine(with lastPiece: String) -> String {
            let line: String
            if pending.isEmpty {
                line = lastPiece
            } else {
                pending.append(lastPiece)
                line = pending.joined()
                pending.removeAll(keepingCapacity: true)
            }
            return line.utf8.contains(0x0D) ? line.replacingOccurrences(of: "\r", with: "") : line
        }

        /// Unfinished tail (everything after the last completed newline).
        var tail: String { pending.joined() }

        var isEmpty: Bool { pending.isEmpty }

        mutating func reset() {
            pending.removeAll(keepingCapacity: false)
            pendingEndsWithCR = false
        }
    }

    // MARK: Geometry helpers (screen-point coordinates)

    /// All decimal numbers found in `text` (including negative values and decimals).
    static func numbers(in text: String) -> [Double] {
        guard let re = try? NSRegularExpression(pattern: "-?\\d+(?:\\.\\d+)?") else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            Double(ns.substring(with: $0.range))
        }
    }

    /// A screen point encoded as two numbers, e.g. `640 360`, `(640, 360)` or `到 640 360`.
    /// Quoted strings are never treated as coordinates so labels like "2024 报告" stay text.
    static func coordinatePoint(from arg: String) -> CGPoint? {
        let t = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.contains("\"") || t.contains("“") || t.contains("”") || t.contains("'") || t.contains("‘") || t.contains("’") {
            return nil
        }
        let allowed = CharacterSet(charactersIn: "0123456789.,+-()[] ，、到至toatmovergpincl ").union(.init(charactersIn: "move to drag from at 移动到 "))
        guard t.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let n = numbers(in: t)
        guard n.count >= 2 else { return nil }
        return CGPoint(x: n[0], y: n[1])
    }

    /// Four numbers describing a drag from (x1, y1) to (x2, y2).
    static func dragPoints(from arg: String) -> (CGPoint, CGPoint)? {
        let t = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.contains("\"") || t.contains("“") || t.contains("'") { return nil }
        let n = numbers(in: t)
        guard n.count >= 4 else { return nil }
        let allowed = CharacterSet(charactersIn: "0123456789.,+-()[] ，、到至tomvefragnincl ")
        guard t.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return (CGPoint(x: n[0], y: n[1]), CGPoint(x: n[2], y: n[3]))
    }

    /// Text targets of `drag "A" to "B"` / `drag "A" 到 "B"` / `drag "A" -> "B"`.
    static func dragLocators(from arg: String) -> (String, String)? {
        let separators = [" to ", " 到 ", " 拖到 ", " -> ", "→", " ->", "→ "]
        let lower = arg
        for sep in separators {
            let parts: [String]
            if sep == "→" || sep == "->" {
                parts = lower.components(separatedBy: sep)
            } else {
                guard let r = lower.range(of: sep, options: [.caseInsensitive]) else { continue }
                parts = [String(lower[..<r.lowerBound]), String(lower[r.upperBound...])]
            }
            if parts.count == 2 {
                let quotes = CharacterSet(charactersIn: "\"“”'‘’` ")
                let a = stripQuotes(parts[0]).trimmingCharacters(in: quotes)
                let b = stripQuotes(parts[1]).trimmingCharacters(in: quotes)
                if !a.isEmpty && !b.isEmpty { return (a, b) }
            }
        }
        // Fallback: exactly two quoted tokens.
        let pairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("'", "'")]
        for (open, close) in pairs {
            let parts = lower.split(separator: open).compactMap { chunk -> String? in
                guard let idx = chunk.firstIndex(of: close) else { return nil }
                let s = String(chunk[..<idx]).trimmingCharacters(in: .whitespaces)
                return s.isEmpty ? nil : s
            }
            if parts.count >= 2 { return (parts[0], parts[1]) }
        }
        return nil
    }

    static func summary(for cmd: ParsedCommand) -> String {
        let title = kindTitle(cmd.kind)
        switch cmd.kind {
        case .click, .doubleclick, .rightclick:
            if let p = coordinatePoint(from: cmd.arg) {
                return L("\(title) (\(Int(p.x)), \(Int(p.y)))", "\(title) at (\(Int(p.x)), \(Int(p.y)))")
            }
            let arg = Fmt.truncate(cmd.arg, 34)
            return L("\(title)「\(arg)」", "\(title) “\(arg)”")
        case .move:
            if let p = coordinatePoint(from: cmd.arg) {
                return L("移动鼠标到 (\(Int(p.x)), \(Int(p.y)))", "Move pointer to (\(Int(p.x)), \(Int(p.y)))")
            }
            return L("移动鼠标：\(Fmt.truncate(cmd.arg, 30))", "Move pointer: \(Fmt.truncate(cmd.arg, 30))")
        case .drag:
            if let (a, b) = dragPoints(from: cmd.arg) {
                return L("拖拽 (\(Int(a.x)), \(Int(a.y))) → (\(Int(b.x)), \(Int(b.y)))",
                         "Drag (\(Int(a.x)), \(Int(a.y))) → (\(Int(b.x)), \(Int(b.y)))")
            }
            if let (a, b) = dragLocators(from: cmd.arg) {
                return L("拖拽「\(Fmt.truncate(a, 18))」到「\(Fmt.truncate(b, 18))」",
                         "Drag “\(Fmt.truncate(a, 18))” to “\(Fmt.truncate(b, 18))”")
            }
            return L("拖拽：\(Fmt.truncate(cmd.arg, 32))", "Drag: \(Fmt.truncate(cmd.arg, 32))")
        case .type, .open, .press:
            let arg = Fmt.truncate(cmd.arg, 34)
            return L("\(title)「\(arg)」", "\(title) “\(arg)”")
        case .scroll:
            let zh: String
            let en: String
            switch cmd.arg {
            case "up": zh = "向上"; en = "up"
            case "down": zh = "向下"; en = "down"
            case "left": zh = "向左"; en = "left"
            case "right": zh = "向右"; en = "right"
            default: zh = cmd.arg; en = cmd.arg
            }
            return L("\(title)\(zh) \(cmd.amount)", "\(title) \(en) \(cmd.amount)")
        case .wait:
            let secs = Double(cmd.amount) / 1000.0
            return L(String(format: "%@ %.1f 秒", title, secs), String(format: "%@ %.1f s", title, secs))
        case .say:
            let arg = Fmt.truncate(cmd.arg, 34)
            return L("回答：\(arg)", "Reply: \(arg)")
        case .done:
            let arg = Fmt.truncate(cmd.arg, 34)
            return L("完成：\(arg)", "Done: \(arg)")
        case .ask:
            let arg = Fmt.truncate(cmd.arg, 34)
            return L("询问：\(arg)", "Ask: \(arg)")
        case .unknown:
            return Fmt.truncate(cmd.raw, 40)
        }
    }

    static func kind(for cmd: ParsedCommand) -> StepKind {
        switch cmd.kind {
        case .click, .doubleclick, .rightclick: return .click
        case .type: return .type
        case .press: return .press
        case .scroll: return .scroll
        case .open: return .open
        case .wait: return .wait
        case .say: return .say
        case .done: return .done
        case .ask: return .ask
        case .move: return .move
        case .drag: return .drag
        case .unknown: return .plan
        }
    }
}
