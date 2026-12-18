import Foundation

/// Point-in-time permission snapshot (decoupled from `PermissionManager` so
/// the diagnostics report can be built headlessly and tested).
struct PermissionSnapshot: Equatable {
    var screenRecording: Bool = false
    var accessibility: Bool = false
    var eventPosting: Bool = false
    var microphone: Bool = false
    var speechRecognition: Bool = false
    /// Optional on-demand camera permission (never needed for core tasks).
    var camera: Bool = false
}

/// Builds the text diagnostics bundle exported from Settings › Privacy.
/// Contains app version, macOS version/architecture, permission states,
/// settings (never API keys — keys live only in the Keychain and are never
/// serialized here), and the tail of the audit log. In Private mode every
/// audit argument is masked and URL query values are redacted.
enum Diagnostics {
    /// Compiled from scripts/version.sh by scripts/build_app.sh (single source).
    static let fallbackVersion = FledgeBuildInfo.version

    static var appVersion: String {
        if let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return v
        }
        return fallbackVersion
    }

    /// Display label used by the console/settings/about UI.
    static var versionLabel: String { "v\(appVersion)" }

    static var arch: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    static var systemDescription: String {
        let p = ProcessInfo.processInfo
        let v = p.operatingSystemVersion
        let version = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        return "macOS \(version) (\(arch))"
    }

    /// All non-empty API keys currently stored in the Keychain (read-only,
    /// used exclusively as a final redaction pass before export).
    static func storedSecrets() -> [String] {
        var out: [String] = []
        for p in ProviderCatalog.all {
            let k = KeychainStore.get(account: KeychainStore.account(for: p.id))
            if !k.isEmpty { out.append(k) }
        }
        return out
    }

    static func defaultFileName(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "Fledge-Diagnostics-\(f.string(from: now)).txt"
    }

    /// Remove userinfo / secret query parameters from a URL; in Private mode
    /// mask every query value.
    static func sanitizedURL(_ raw: String, privateMode: Bool) -> String {
        var s = AuditMask.scrub(raw)
        guard var comps = URLComponents(string: s) else { return s }
        if comps.user != nil || comps.password != nil {
            comps.user = nil
            comps.password = nil
        }
        if privateMode, let items = comps.queryItems, !items.isEmpty {
            comps.queryItems = items.map { item in
                URLQueryItem(name: item.name, value: item.value == nil ? nil : AuditMask.bullet)
            }
        }
        if let out = comps.string { s = out }
        return AuditMask.scrub(s)
    }

    /// Redact `arg` in every audit line of the supplied JSONL text.
    static func redactAuditArgs(_ text: String) -> String {
        var out: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            guard let data = line.data(using: .utf8),
                  let entry = try? JSONDecoder().decode(AuditEntry.self, from: data) else {
                out.append(AuditMask.scrub(line))
                continue
            }
            var masked = entry
            if !masked.arg.isEmpty { masked.arg = AuditMask.bullet }
            if let encoded = try? JSONEncoder().encode(masked),
               let str = String(data: encoded, encoding: .utf8) {
                out.append(str)
            }
        }
        return out.joined(separator: "\n")
    }

    static func sanitizedSettings(_ settings: AppSettings) -> AppSettings {
        var safe = settings
        safe.baseURLOverrides = safe.baseURLOverrides.mapValues {
            sanitizedURL($0, privateMode: settings.privateMode)
        }
        safe.modelId = AuditMask.scrub(safe.modelId)
        safe.providerId = AuditMask.scrub(safe.providerId)
        return safe
    }

    /// Build the full diagnostics text bundle.
    static func build(settings: AppSettings,
                      permissions: PermissionSnapshot,
                      audit: AuditLog = .shared,
                      localVoiceInstalled: Bool = LocalVoice.installed,
                      secrets: [String] = Diagnostics.storedSecrets(),
                      now: Date = Date(),
                      auditMaxBytes: Int = 64 * 1024) -> String {
        let safeSettings = sanitizedSettings(settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let settingsJSON = (try? encoder.encode(safeSettings))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        var auditText = audit.recentText(maxBytes: auditMaxBytes)
        if settings.privateMode { auditText = redactAuditArgs(auditText) }
        auditText = AuditMask.scrub(auditText)
        if auditText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            auditText = L("（暂无审计记录）", "(no audit entries)")
        }

        let langName = Loc.isEnglish ? "en" : "zh"
        var lines: [String] = []
        lines.append("\(Loc.brand) \(L("诊断包", "Diagnostics"))")
        lines.append("\(L("生成时间", "Generated")): \(AuditTime.stamp(now))")
        lines.append("\(L("应用版本", "App version")): v\(appVersion)")
        lines.append("\(L("系统", "System")): \(systemDescription)")
        lines.append("\(L("界面语言", "Interface language")): \(langName)")
        lines.append("\(L("本地语音", "Local voice")): \(localVoiceInstalled ? L("已安装", "installed") : L("未安装", "not installed"))")
        lines.append("")
        lines.append("## \(L("权限状态", "Permissions"))")
        lines.append("screenRecording: \(permissions.screenRecording)")
        lines.append("accessibility: \(permissions.accessibility)")
        lines.append("eventPosting: \(permissions.eventPosting)")
        lines.append("microphone: \(permissions.microphone)")
        lines.append("speechRecognition: \(permissions.speechRecognition)")
        lines.append("camera: \(permissions.camera)")
        lines.append("localVoice: \(localVoiceInstalled)")
        lines.append("")
        lines.append("## \(L("设置（已脱敏，不含 API Key）", "Settings (redacted, API keys excluded)"))")
        if settings.privateMode {
            lines.append(L("隐私模式已开启：设置中的 URL 查询参数与审计参数已自动脱敏。",
                           "Private mode is on: URL query parameters and audit arguments have been redacted."))
        }
        lines.append(settingsJSON)
        lines.append("")
        lines.append("## \(L("最近审计日志", "Recent audit log"))")
        lines.append(auditText)

        var text = lines.joined(separator: "\n")
        if !text.hasSuffix("\n") { text += "\n" }

        // Final safety net: the configured API key values must never appear.
        for secret in secrets.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            text = text.replacingOccurrences(of: secret, with: AuditMask.bullet)
        }
        return AuditMask.scrub(text)
    }
}
