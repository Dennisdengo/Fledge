import Foundation

// MARK: - Audit entry

/// One line in `~/Library/Application Support/Fledge/audit.jsonl`.
/// Every action step (and every policy decision) appends one JSON object:
/// timestamp, mode, command kind, masked argument, decision, reason, elapsed
/// time and result. API keys are never passed to this type.
struct AuditEntry: Codable, Equatable {
    /// ISO-8601 timestamp with milliseconds (UTC), e.g. 2026-12-16T15:04:05.123Z.
    var ts: String
    /// Agent mode raw value: dryRun / background / drive / guide.
    var mode: String
    /// Command kind raw value: click / type / press / open / say / done / ...
    var kind: String
    /// Command argument, already masked by `AuditMask`.
    var arg: String
    /// Policy decision: allow / confirm / deny.
    var decision: String
    /// Why: confirmation/deny reason, or empty for a plain allow.
    var reason: String
    var elapsedMs: Int
    /// Final result: done / failed / skipped / stopped / denied / ok.
    var result: String
    /// Safety category for confirm / deny (payment, deletion, credentials, ...).
    var category: String? = nil
}

enum AuditTime {
    /// Stable UTC timestamp with milliseconds, e.g. `2026-12-16T15:04:05.123Z`.
    static func stamp(_ date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.string(from: date)
    }
}

// MARK: - Masking rules (pure, testable)

/// Masking shared by the audit log and the diagnostics export.
///
/// Rules:
/// 1. Typing into an AXSecureTextField, or any credential-like `type` text
///    (password / passwd / token / secret / 密码 / 验证码 / 密钥 …), or a value
///    that looks like an API key (`sk-…`, `Bearer …`), is masked as `••••`.
/// 2. URL query / form parameters named key, token, secret, password, code,
///    signature, auth, credential have their values replaced by `••••`.
/// 3. In Private mode every non-empty argument is masked as `••••`.
/// 4. Arguments are truncated to 240 characters.
enum AuditMask {
    static let bullet = SafetyGate.mask // "••••"

    private static let credentialWords: [String] = [
        "password", "passwd", "pwd", "passcode", "secret", "token",
        "api key", "api_key", "api-key", "apikey", "authorization",
        "credential", "cookie", "session id", "sessionid",
        "密码", "口令", "验证码", "密钥", "秘钥", "令牌", "授权码", "支付密码", "登录凭证"
    ]

    private static let queryPattern = regex(
        #"(?i)\b(api[_-]?key|access[_-]?key|key|token|secret|password|passwd|pwd|signature|auth|credential|code)=([^&\s"'<>#]+)"#
    )
    private static let bearerPattern = regex(#"(?i)\b(bearer)\s+[A-Za-z0-9._\-]+"#)
    private static let tokenPattern = regex(
        #"\b(?:sk|rk|pk|ghp|gho|ghu|ghs|ghr|xox[baprs])[-_][A-Za-z0-9_\-]{8,}"#
    )
    private static let cloudPattern = regex(#"\b(?:AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_\-]{20,})\b"#)

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Patterns are compile-time constants; a failure here is a programmer error.
        try! NSRegularExpression(pattern: pattern, options: [])
    }

    static func isCredentialLike(_ text: String) -> Bool {
        let lower = text.lowercased()
        return credentialWords.contains { lower.contains($0) }
    }

    static func looksLikeSecret(_ text: String) -> Bool {
        for re in [tokenPattern, cloudPattern, bearerPattern] {
            let range = NSRange(text.startIndex..., in: text)
            if re.firstMatch(in: text, options: [], range: range) != nil { return true }
        }
        return false
    }

    private static func replaceAll(_ re: NSRegularExpression, in text: String, template: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return re.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    /// Scrub secret-looking substrings (URL parameters, Bearer tokens, `sk-…`
    /// keys) out of free-form text.
    static func scrub(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = text
        out = replaceAll(queryPattern, in: out, template: "$1=" + bullet)
        out = replaceAll(bearerPattern, in: out, template: "$1 " + bullet)
        out = replaceAll(tokenPattern, in: out, template: bullet)
        out = replaceAll(cloudPattern, in: out, template: bullet)
        return out
    }

    static func truncate(_ text: String, _ max: Int) -> String {
        text.count <= max ? text : String(text.prefix(max)) + "…"
    }

    /// Mask a command argument according to the rules above.
    static func argument(kind: CommandKind, arg: String, isSecure: Bool = false, privateMode: Bool = false) -> String {
        let raw = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        if isSecure || privateMode { return bullet }
        if kind == .type, isCredentialLike(raw) || looksLikeSecret(raw) { return bullet }
        return truncate(scrub(raw), 240)
    }

    /// Mask free-form reason text (never expected to hold secrets, scrubbed anyway).
    static func reason(_ text: String) -> String {
        truncate(scrub(text), 200)
    }
}

// MARK: - Append-only JSONL log with 2 MB × 5 rotation

/// Serial background writer for one audit directory.
///
/// All file operations for a log go through `queue`. The writer keeps the
/// active file's `FileHandle` open and tracks its size in memory, so appending
/// an entry needs a single `write(2)` instead of opening/closing the file,
/// stat'ing it and resetting permissions on every call.
final class AuditSink {
    let directory: URL
    let maxBytes: Int
    let maxFiles: Int
    private let queue = DispatchQueue(label: "app.fledge.audit", qos: .utility)
    private var handle: FileHandle?
    private var knownSize: Int?

    init(directory: URL, maxBytes: Int, maxFiles: Int) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.maxFiles = maxFiles
    }

    var fileURL: URL { directory.appendingPathComponent("audit.jsonl") }

    func archiveURL(_ index: Int) -> URL {
        directory.appendingPathComponent("audit.jsonl.\(index)")
    }

    var maxArchiveIndex: Int { max(0, maxFiles - 1) }

    // MARK: Queue primitives

    /// Synchronous append (used by `record`/`write` and self-tests).
    func writeSync(_ data: Data) -> Bool {
        queue.sync { self.appendLocked(data) }
    }

    /// Background append: `makeData` (masking + JSON encoding) also runs on the
    /// writer queue so the main thread only hands over captured values.
    func writeAsync(_ makeData: @escaping () -> Data?) {
        queue.async {
            guard let data = makeData() else { return }
            _ = self.appendLocked(data)
        }
    }

    /// Block until every previously queued append has finished.
    func flush() {
        queue.sync {}
    }

    // MARK: File handling (queue-only)

    private func openHandleLocked() throws {
        let fm = FileManager.default
        let url = fileURL
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        if knownSize == nil {
            knownSize = fileSize(url) ?? 0
        }
        let h = try FileHandle(forWritingTo: url)
        _ = try h.seekToEnd()
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        handle = h
    }

    private func appendLocked(_ data: Data) -> Bool {
        let fm = FileManager.default
        do {
            if handle == nil { try openHandleLocked() }
            let size = knownSize ?? 0
            if size > 0, size + data.count > maxBytes {
                try? handle?.close()
                handle = nil
                knownSize = 0
                try rotate(fm)
                try openHandleLocked()
            }
            guard let h = handle else { return false }
            try h.write(contentsOf: data)
            knownSize = (knownSize ?? 0) + data.count
            return true
        } catch {
            try? handle?.close()
            handle = nil
            knownSize = nil
            return false
        }
    }

    private func fileSize(_ url: URL) -> Int? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return nil }
        return n.intValue
    }

    private func rotate(_ fm: FileManager) throws {
        let top = maxArchiveIndex
        if top <= 0 {
            try? fm.removeItem(at: fileURL)
            return
        }
        try? fm.removeItem(at: archiveURL(top))
        if top > 1 {
            for i in stride(from: top - 1, through: 1, by: -1) {
                let src = archiveURL(i)
                guard fm.fileExists(atPath: src.path) else { continue }
                let dst = archiveURL(i + 1)
                try? fm.removeItem(at: dst)
                try fm.moveItem(at: src, to: dst)
            }
        }
        if fm.fileExists(atPath: fileURL.path) {
            let dst = archiveURL(1)
            try? fm.removeItem(at: dst)
            try fm.moveItem(at: fileURL, to: dst)
        }
    }

    func readRecent(maxBytes limit: Int) -> String {
        guard limit > 0 else { return "" }
        return queue.sync {
            let fm = FileManager.default
            var all = Data()
            let top = maxArchiveIndex
            if top >= 1 {
                for i in stride(from: top, through: 1, by: -1) {
                    if let d = fm.contents(atPath: archiveURL(i).path), !d.isEmpty { all.append(d) }
                }
            }
            if let d = fm.contents(atPath: fileURL.path), !d.isEmpty { all.append(d) }
            if all.count > limit {
                var tail = Data(all.suffix(limit))
                if let nl = tail.firstIndex(of: 0x0A) {
                    tail = Data(tail[tail.index(after: nl)...])
                }
                all = tail
            }
            return String(data: all, encoding: .utf8) ?? ""
        }
    }

    func clearAll() {
        queue.sync {
            try? handle?.close()
            handle = nil
            knownSize = nil
            let fm = FileManager.default
            if let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                for url in items where url.lastPathComponent.hasPrefix("audit.jsonl") {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }
}

/// Writes `audit.jsonl` (append-only, mode 0600) under the given directory,
/// rotating to `audit.jsonl.1 … audit.jsonl.4` when a file reaches `maxBytes`.
/// A total of `maxFiles` files are kept (the active file plus `maxFiles - 1`
/// archives), so with the defaults at most 5 files × 2 MB are retained.
struct AuditLog {
    let directory: URL
    let maxBytes: Int
    let maxFiles: Int
    private let sink: AuditSink

    static let defaultDirectory = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("Library/Application Support/Fledge", isDirectory: true)
    static let defaultMaxBytes = 2 * 1024 * 1024
    static let defaultMaxFiles = 5
    /// The application-wide log at the default location.
    static let shared = AuditLog()

    init(directory: URL = AuditLog.defaultDirectory,
         maxBytes: Int = AuditLog.defaultMaxBytes,
         maxFiles: Int = AuditLog.defaultMaxFiles) {
        let dir = directory
        let bytes = max(64, maxBytes)
        let files = max(1, maxFiles)
        self.directory = dir
        self.maxBytes = bytes
        self.maxFiles = files
        self.sink = AuditSink(directory: dir, maxBytes: bytes, maxFiles: files)
    }

    var fileURL: URL { directory.appendingPathComponent("audit.jsonl") }

    func archiveURL(_ index: Int) -> URL {
        directory.appendingPathComponent("audit.jsonl.\(index)")
    }

    /// Number of rotated archives kept next to the active file.
    var maxArchiveIndex: Int { max(0, maxFiles - 1) }

    // MARK: Writing

    /// Append one entry. `enabled == false` (the settings switch) writes nothing.
    @discardableResult
    func record(mode: AgentMode,
                kind: CommandKind,
                arg: String,
                decision: String,
                reason: String = "",
                elapsedMs: Int = 0,
                result: String,
                category: SafetyCategory? = nil,
                isSecure: Bool = false,
                privateMode: Bool = false,
                enabled: Bool = true,
                now: Date = Date()) -> Bool {
        guard enabled else { return false }
        let entry = AuditEntry(
            ts: AuditTime.stamp(now),
            mode: mode.rawValue,
            kind: kind.rawValue,
            arg: AuditMask.argument(kind: kind, arg: arg, isSecure: isSecure, privateMode: privateMode),
            decision: decision,
            reason: AuditMask.reason(reason),
            elapsedMs: max(0, elapsedMs),
            result: result,
            category: category?.rawValue
        )
        return write(entry)
    }

    @discardableResult
    func write(_ entry: AuditEntry) -> Bool {
        guard let encoded = try? JSONEncoder().encode(entry) else { return false }
        var data = encoded
        data.append(0x0A) // newline
        return sink.writeSync(data)
    }

    /// Append one entry without blocking the caller: masking, encoding and the
    /// file write all happen on the audit writer's background queue.
    func recordAsync(mode: AgentMode,
                     kind: CommandKind,
                     arg: String,
                     decision: String,
                     reason: String = "",
                     elapsedMs: Int = 0,
                     result: String,
                     category: SafetyCategory? = nil,
                     isSecure: Bool = false,
                     privateMode: Bool = false,
                     enabled: Bool = true,
                     now: Date = Date()) {
        guard enabled else { return }
        let when = now
        let modeRaw = mode.rawValue
        let kindRaw = kind.rawValue
        let elapsed = max(0, elapsedMs)
        let categoryRaw = category?.rawValue
        sink.writeAsync {
            let entry = AuditEntry(
                ts: AuditTime.stamp(when),
                mode: modeRaw,
                kind: kindRaw,
                arg: AuditMask.argument(kind: kind, arg: arg, isSecure: isSecure, privateMode: privateMode),
                decision: decision,
                reason: AuditMask.reason(reason),
                elapsedMs: elapsed,
                result: result,
                category: categoryRaw
            )
            guard let encoded = try? JSONEncoder().encode(entry) else { return nil }
            var data = encoded
            data.append(0x0A)
            return data
        }
    }

    /// Wait for every queued asynchronous append to finish.
    func flush() {
        sink.flush()
    }

    // MARK: Reading / clearing

    /// Tail of the log (oldest archive → active file), at most `maxBytes`.
    /// When truncated, the leading partial line is dropped so every returned
    /// line is a complete JSON object. Waits for queued async appends first.
    func recentText(maxBytes: Int = 64 * 1024) -> String {
        sink.readRecent(maxBytes: maxBytes)
    }

    /// Delete the active file and every rotation archive.
    func clear() {
        sink.clearAll()
    }
}
