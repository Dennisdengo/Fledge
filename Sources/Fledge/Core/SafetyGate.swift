import Foundation

// MARK: - Categories & decisions

/// Risk category shown in the confirmation dialog. The category is part of
/// the gate decision so the UI can offer "allow this category for this
/// session" without persisting anything.
enum SafetyCategory: String, Codable, Equatable, CaseIterable {
    case payment
    case deletion
    case publishing
    case sharing
    case authorization
    case credentials
    case privacy

    var title: String {
        switch self {
        case .payment: return L("支付与交易", "Payments & purchases")
        case .deletion: return L("删除与重置", "Deletion & reset")
        case .publishing: return L("发送与发布", "Sending & publishing")
        case .sharing: return L("共享与分享", "Sharing")
        case .authorization: return L("授权与同意", "Authorisation & consent")
        case .credentials: return L("凭据与密码", "Credentials & passwords")
        case .privacy: return L("隐私", "Privacy")
        }
    }

    /// Credentials are never session-allowable: secure-field input must be
    /// confirmed every single time.
    var sessionAllowable: Bool { self != .credentials }
}

enum GateDecision: Equatable {
    case allow
    case confirm(category: SafetyCategory, reason: String)
    case deny(reason: String)
}

enum ConfirmChoice: Equatable {
    case deny
    case allowOnce
    case allowSession
}

/// In-memory-only session allowance. Reset when a task starts/ends and when
/// the app quits; never written into settings or history.
struct SafetySession: Equatable {
    private(set) var allowedCategories: Set<SafetyCategory> = []

    mutating func allow(_ category: SafetyCategory) {
        guard category.sessionAllowable else { return }
        allowedCategories.insert(category)
    }

    func allows(_ category: SafetyCategory) -> Bool {
        category.sessionAllowable && allowedCategories.contains(category)
    }

    mutating func reset() {
        allowedCategories.removeAll()
    }
}

// MARK: - Safety gate

enum SafetyGate {

    /// Placeholder used for masked password / secure-field input.
    static let mask = "••••"

    // MARK: Matching helpers

    /// Lowercase + whitespace normalisation applied before every match.
    /// Collapses runs of whitespace/newlines to one space and removes spaces
    /// around shell pipes so `curl | sh`, `curl  |sh` and `curl|sh` are equal.
    static func normalize(_ text: String) -> String {
        let lower = text.lowercased()
        var s = lower.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        while s.contains(" |") { s = s.replacingOccurrences(of: " |", with: "|") }
        while s.contains("| ") { s = s.replacingOccurrences(of: "| ", with: "|") }
        return s
    }

    // MARK: Risky (confirm) rules

    private struct RiskRule {
        let word: String
        let category: SafetyCategory
    }

    /// Existing risky words kept in their original order, each mapped to a
    /// category shown in the confirmation panel.
    private static let riskRules: [RiskRule] = [
        RiskRule(word: "发送", category: .publishing),
        RiskRule(word: "发出", category: .publishing),
        RiskRule(word: "提交", category: .publishing),
        RiskRule(word: "发布", category: .publishing),
        RiskRule(word: "确认支付", category: .payment),
        RiskRule(word: "支付", category: .payment),
        RiskRule(word: "付款", category: .payment),
        RiskRule(word: "转账", category: .payment),
        RiskRule(word: "购买", category: .payment),
        RiskRule(word: "下单", category: .payment),
        RiskRule(word: "结算", category: .payment),
        RiskRule(word: "删除", category: .deletion),
        RiskRule(word: "移除", category: .deletion),
        RiskRule(word: "卸载", category: .deletion),
        RiskRule(word: "清空", category: .deletion),
        RiskRule(word: "注销", category: .deletion),
        RiskRule(word: "退出登录", category: .deletion),
        RiskRule(word: "重置", category: .deletion),
        RiskRule(word: "格式化", category: .deletion),
        RiskRule(word: "授权", category: .authorization),
        RiskRule(word: "同意并", category: .authorization),
        RiskRule(word: "密码", category: .credentials),
        RiskRule(word: "验证码", category: .credentials),
        RiskRule(word: "隐私", category: .privacy),
        RiskRule(word: "共享", category: .sharing),
        RiskRule(word: "分享", category: .sharing),
        RiskRule(word: "send", category: .publishing),
        RiskRule(word: "submit", category: .publishing),
        RiskRule(word: "publish", category: .publishing),
        RiskRule(word: "pay", category: .payment),
        RiskRule(word: "purchase", category: .payment),
        RiskRule(word: "buy", category: .payment),
        RiskRule(word: "checkout", category: .payment),
        RiskRule(word: "delete", category: .deletion),
        RiskRule(word: "remove", category: .deletion),
        RiskRule(word: "uninstall", category: .deletion),
        RiskRule(word: "erase", category: .deletion),
        RiskRule(word: "format", category: .deletion),
        RiskRule(word: "reset", category: .deletion),
        RiskRule(word: "logout", category: .deletion),
        RiskRule(word: "password", category: .credentials),
        RiskRule(word: "token", category: .credentials)
    ]

    /// Backwards-compatible flat list of risky words.
    static let riskyWords: [String] = riskRules.map(\.word)

    // MARK: Dangerous (deny) rules

    /// Canonical patterns are matched against `normalize(text)`, so rules are
    /// written lowercase with single spaces and compact pipes (`|sh`).
    /// Existing entries keep their original reach (plus the new rules).
    static let forbiddenPatterns: [String] = [
        // Existing hard-deny rules (never relaxed).
        "sudo ", "rm -rf", "mkfs", "diskutil erase", "curl ", "|sh", "|bash",
        "| sh", "| bash", "chmod -r 777", "defaults delete", "killall ",
        "shutdown", "reboot",
        // Recursive force delete variants & filesystem / disk wipes.
        "rm -fr", "rm -r -f", "rm -f -r", "rm --recursive --force", "rm --force --recursive",
        "dd of=/dev/", "of=/dev/disk", "of=/dev/rdisk",
        // Recursive permission changes.
        "chmod -r", "chmod --recursive",
        // Decode-and-pipe-to-shell.
        "|zsh", "base64 -d|sh", "base64 -d|bash", "base64 -d|zsh",
        "base64 --decode|sh", "base64 --decode|bash", "base64 --decode|zsh",
        // Firewall / SIP / Gatekeeper tampering.
        "socketfilterfw --setglobalstate off", "socketfilterfw --setstealthmode off",
        "pfctl -d", "pfctl -f", "csrutil disable", "csrutil authenticated-root disable",
        "csr-active-config", "spctl --master-disable", "spctl --global-disable",
        "关闭防火墙", "停用防火墙", "关闭系统完整性保护", "关闭sip", "关闭 sip",
        "停用sip", "停用 sip", "disable firewall", "turn off firewall", "disable sip",
        // Explicit combined rules (also matched by helper below).
        "osascript + system events"
    ]

    static func riskWord(in text: String) -> String? {
        riskMatch(in: text)?.word
    }

    static func riskMatch(in text: String) -> (word: String, category: SafetyCategory)? {
        let norm = normalize(text)
        guard !norm.isEmpty else { return nil }
        for rule in riskRules where norm.contains(rule.word) {
            return (rule.word, rule.category)
        }
        return nil
    }

    static func forbiddenWord(in text: String) -> String? {
        let norm = normalize(text)
        guard !norm.isEmpty else { return nil }
        for p in forbiddenPatterns where norm.contains(p) {
            return p.trimmingCharacters(in: .whitespaces)
        }
        // Combination rules: both tokens must be present.
        if norm.contains("osascript") && norm.contains("system events") {
            return "osascript + System Events"
        }
        if norm.contains("socketfilterfw") && norm.contains(" off") {
            return "socketfilterfw off"
        }
        if norm.contains("csrutil") && norm.contains("disable") {
            return "csrutil disable"
        }
        return nil
    }

    // MARK: Secure field

    /// Pure role/subrole test for AXSecureTextField (password fields may be
    /// reported either as the role or as the subrole depending on the app).
    static func isSecureFieldRole(role: String, subrole: String) -> Bool {
        let r = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let s = subrole.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return r == "axsecuretextfield" || s == "axsecuretextfield"
    }

    // MARK: Masking

    /// Mask the argument inside a stored/raw command line as `••••`.
    static func maskedRaw(_ rawLine: String, argument: String) -> String {
        guard !argument.isEmpty else { return rawLine }
        guard let range = rawLine.range(of: argument, options: .backwards) else {
            return "type \"\(mask)\""
        }
        var masked = rawLine
        masked.replaceSubrange(range, with: mask)
        return masked
    }

    /// Mask any occurrence of `secret` in free-form detail/text.
    static func maskedText(_ text: String, secret: String) -> String {
        guard !secret.isEmpty, !text.isEmpty else { return text }
        return text.replacingOccurrences(of: secret, with: mask)
    }

    // MARK: Evaluate

    /// Evaluate a command for a given mode and settings.
    /// - Parameters:
    ///   - sessionAllowed: in-memory categories allowed earlier in this task.
    ///   - isSecureField: focused element is an AXSecureTextField (for `.type`).
    static func evaluate(
        _ cmd: ParsedCommand,
        mode: AgentMode,
        allowDrive: Bool,
        confirmRisky: Bool,
        sessionAllowed: Set<SafetyCategory> = [],
        isSecureField: Bool = false
    ) -> GateDecision {
        // Non-acting modes never touch anything, so nothing can go wrong.
        if mode == .dryRun || mode == .guide {
            return .allow
        }
        if mode == .drive && !allowDrive {
            return .deny(reason: L("驱动模式未开启（需在「设置 › 安全」中允许）", "Drive mode is off — enable it in Settings › Safety"))
        }

        // Hard deny: something that can erase or hand control to a shell.
        let text = cmd.kind == .open ? "" : cmd.arg
        if let bad = forbiddenWord(in: text) {
            return .deny(reason: L("检测到高风险内容「\(bad)」，已阻止", "Blocked: high-risk content “\(bad)” detected"))
        }

        // Typing into an AXSecureTextField always confirms, even when
        // confirmRisky is off and even if a session allowance exists.
        if cmd.kind == .type, isSecureField {
            return .confirm(
                category: .credentials,
                reason: L("目标输入框是系统安全输入框（AXSecureTextField），内容会被隐藏；本次输入必须由你确认（密码类不会会话放行）。",
                          "The focused field is a system secure text field (AXSecureTextField); its content will be hidden. This entry always needs your confirmation (credentials are never session-allowed).")
            )
        }

        // Everything that looks irreversible asks first (when confirmations are on).
        if confirmRisky, let match = riskMatch(in: text) {
            if sessionAllowed.contains(match.category), match.category.sessionAllowable {
                return .allow
            }
            return .confirm(
                category: match.category,
                reason: L("该操作属于「\(match.category.title)」类别，涉及「\(match.word)」，可能是不可撤销的",
                          "This action is in the “\(match.category.title)” category and involves “\(match.word)”; it may be irreversible")
            )
        }
        return .allow
    }

    /// Whether the mode requires an explicit opt-in before it can touch the Mac.
    static func requiresDriveOptIn(_ mode: AgentMode) -> Bool { mode == .drive }
}
