import Foundation
import Security

// MARK: - Voice engine selection

/// Which speech engine handles voice input and spoken replies.
/// `local` (default) uses the bundled open-source on-device runtime
/// (Kokoro-82M TTS + streaming Zipformer bilingual ASR, no network).
/// `system` is the explicit macOS Speech / AVSpeechSynthesizer fallback.
enum VoiceEngineKind: String, CaseIterable, Equatable {
    case local
    case system

    /// Missing / unknown values (including older settings JSON) default to
    /// the local open-source models.
    static func effective(_ raw: String?) -> VoiceEngineKind {
        raw == VoiceEngineKind.system.rawValue ? .system : .local
    }

    var title: String {
        switch self {
        case .local: return L("本地开源模型", "Local open-source models")
        case .system: return L("系统语音（回退）", "System speech (fallback)")
        }
    }
}

// MARK: - App settings (persisted in UserDefaults, no secrets)

struct AppSettings: Codable, Equatable {
    var providerId: String = "deepseek"
    var modelId: String = "deepseek-chat"
    /// Last non-demo provider / model chosen through the unified API entry,
    /// so returning from the offline demo model restores the real API setup.
    var apiProviderId: String? = nil
    var apiModelId: String? = nil
    /// Per-provider custom model id / base URL overrides.
    var baseURLOverrides: [String: String] = [:]
    var customVision: Bool = true
    var temperature: Double = 0.2
    /// Interface language: follow system, 简体中文, or English.
    var language: AppLanguage = .system

    // Onboarding
    var onboarded: Bool = false
    var onboardResumeStep: String?
    var disclosureAccepted: Bool = true

    // Behaviour
    var mode: AgentMode = .dryRun
    var allowDrive: Bool = false
    var confirmRisky: Bool = true
    var confirmCountdown: Int = 20
    var pointerPause: Bool = true
    /// Legacy setting kept only so older settings JSON keeps decoding.
    /// Step limits are no longer enforced: a task runs until it finishes,
    /// asks the user, or is stopped (see AgentEngine).
    var maxSteps: Int = 0
    var captureVision: Bool = true
    /// Screenshot sent to vision models: longest edge in pixels (640…2560,
    /// default 1280) and JPEG quality 30…95 % (default 62 %). Optional so
    /// settings saved by older versions still decode.
    var screenshotMaxEdge: Int? = nil
    var screenshotQuality: Double? = nil
    var speakReplies: Bool = false
    var voiceInput: Bool = true
    /// Optional so settings saved by older versions still decode.
    /// Hands-free conversation: keep listening after each reply (text-first;
    /// spoken replies are controlled independently by `speakReplies`).
    var voiceRealtime: Bool? = nil
    /// Marker for the one-time migration that stops hands-free mode from
    /// forcing `speakReplies = true` (older versions turned spoken replies on
    /// automatically when realtime voice chat was enabled).
    var voiceRealtimeTextOnlyVersion: Int? = nil
    /// Playback speed of the local voice (0.7 … 1.4).
    var voiceSpeed: Double? = nil
    /// Speech engine: "local" (default, open-source on-device models) or
    /// "system" (macOS fallback). Optional so older settings JSON decodes and
    /// defaults to local.
    var voiceEngine: String? = nil
    var hotkeyId: String = "ctrlSpace"
    /// Custom captured shortcuts (preferred over the legacy `hotkeyId` preset
    /// for talk, and over the default Esc for emergency stop). Optional so
    /// settings written by older versions still decode.
    var talkKey: HotkeyCombo? = nil
    var stopKey: HotkeyCombo? = nil
    /// Speech recognition language: "auto" follows the interface language;
    /// otherwise a BCP-47 code such as "zh-CN" or "en-US".
    var locale: String = "auto"
    /// Marker for the "auto follows interface language" behaviour. Older
    /// versions always stored an explicit locale (default "zh-CN"); a one-time
    /// migration maps that untouched default to "auto".
    var localeVersion: Int? = 1
    var saveHistory: Bool = true
    var privateMode: Bool = false
    /// Same-session context memory (recent dialogue, last task state and user
    /// preferences sent to the planner). Optional so settings saved by older
    /// versions still decode; nil means on (the default).
    var contextMemory: Bool? = nil
    /// On-demand camera snapshots (Settings › Privacy). Optional so settings
    /// saved by older versions still decode; nil means off — the capability
    /// stays off until the user explicitly turns it on. Even then the camera
    /// itself stays off and only opens for one still frame per explicit visual
    /// request (see AppModel / CameraManager).
    var cameraOnDemand: Bool? = nil
    /// Append-only audit log switch. Optional so settings saved by older
    /// versions still decode; nil means enabled (the default).
    var auditEnabled: Bool? = nil

    var auditOn: Bool { auditEnabled ?? true }

    /// Effective context-memory switch (default on).
    var contextMemoryOn: Bool { contextMemory ?? true }

    /// Effective privacy switch for on-demand camera snapshots (default off).
    var allowsCameraSnapshots: Bool { cameraOnDemand ?? false }

    /// Effective speech engine; default is the local open-source runtime.
    var voiceEngineKind: VoiceEngineKind { VoiceEngineKind.effective(voiceEngine) }

    var screenshotMaxEdgePixels: Int {
        get { min(2560, max(640, screenshotMaxEdge ?? 1280)) }
        set { screenshotMaxEdge = min(2560, max(640, newValue)) }
    }

    var screenshotQualityPercent: Int {
        get {
            let q = screenshotQuality ?? 0.62
            return min(95, max(30, Int((q * 100).rounded())))
        }
        set {
            let pct = min(95, max(30, newValue))
            screenshotQuality = Double(pct) / 100.0
        }
    }

    /// Effective JPEG quality in the 0.30…0.95 range.
    var screenshotJPEGQuality: Double { Double(screenshotQualityPercent) / 100.0 }

    /// Effective push-to-talk shortcut (legacy preset when no custom key saved).
    var effectiveTalkCombo: HotkeyCombo {
        get { talkKey ?? HotkeyOption(rawValue: hotkeyId)?.combo ?? .ctrlSpace }
        set {
            talkKey = newValue
            if let preset = HotkeyOption.allCases.first(where: { $0.combo.sameKey(as: newValue) }) {
                hotkeyId = preset.rawValue
            } else {
                hotkeyId = ""
            }
        }
    }

    /// Effective emergency-stop shortcut (double-press; default Esc).
    var effectiveStopCombo: HotkeyCombo {
        get { stopKey ?? .escape }
        set { stopKey = newValue }
    }
}

/// Serial background writer for the UserDefaults blobs (settings + history).
/// Encoding and the UserDefaults write run off the main thread; bursts of
/// changes (e.g. dragging a slider) are coalesced with a short debounce, and
/// `flush()` commits any pending snapshot synchronously (on quit, or before a
/// caller needs to read the persisted value back).
final class PersistenceWriter {
    static let shared = PersistenceWriter()
    private let queue = DispatchQueue(label: "app.fledge.persistence", qos: .utility)

    private var settingsGeneration = 0
    private var historyGeneration = 0
    private var pendingSettings: (value: AppSettings, defaults: UserDefaults)?
    private var pendingHistory: (value: [TaskRecord], defaults: UserDefaults)?
    private var settingsWork: DispatchWorkItem?
    private var historyWork: DispatchWorkItem?

    func scheduleSettings(_ value: AppSettings, defaults: UserDefaults, debounce: TimeInterval = 0.25) {
        queue.async {
            self.settingsGeneration += 1
            let gen = self.settingsGeneration
            self.pendingSettings = (value, defaults)
            self.settingsWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, gen == self.settingsGeneration else { return }
                self.commitSettingsLocked()
            }
            self.settingsWork = work
            self.queue.asyncAfter(deadline: .now() + debounce, execute: work)
        }
    }

    func scheduleHistory(_ value: [TaskRecord], defaults: UserDefaults, debounce: TimeInterval = 0.2) {
        queue.async {
            self.historyGeneration += 1
            let gen = self.historyGeneration
            self.pendingHistory = (value, defaults)
            self.historyWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, gen == self.historyGeneration else { return }
                self.commitHistoryLocked()
            }
            self.historyWork = work
            self.queue.asyncAfter(deadline: .now() + debounce, execute: work)
        }
    }

    private func commitSettingsLocked() {
        guard let entry = pendingSettings else { return }
        pendingSettings = nil
        settingsWork = nil
        if let data = try? JSONEncoder().encode(entry.value) {
            entry.defaults.set(data, forKey: SettingsStore.settingsKey)
        }
    }

    private func commitHistoryLocked() {
        guard let entry = pendingHistory else { return }
        pendingHistory = nil
        historyWork = nil
        if let data = try? JSONEncoder().encode(entry.value) {
            entry.defaults.set(data, forKey: SettingsStore.historyKey)
        }
    }

    /// Commit any pending settings/history snapshot immediately (blocks until
    /// the background queue is idle).
    func flush() {
        queue.sync {
            settingsGeneration += 1
            historyGeneration += 1
            commitSettingsLocked()
            commitHistoryLocked()
        }
    }

    /// Drop pending settings + history writes without committing them.
    func discardPending() {
        queue.sync {
            settingsGeneration += 1
            historyGeneration += 1
            pendingSettings = nil
            pendingHistory = nil
            settingsWork?.cancel()
            settingsWork = nil
            historyWork?.cancel()
            historyWork = nil
        }
    }

    /// Drop only a pending history write (used by clearHistory so cleared
    /// history cannot be resurrected by an in-flight debounce).
    func discardPendingHistory() {
        queue.sync {
            historyGeneration += 1
            pendingHistory = nil
            historyWork?.cancel()
            historyWork = nil
        }
    }
}

enum SettingsStore {
    static let settingsKey = "fledge.settings.v1"
    static let historyKey = "fledge.history.v1"

    /// Suite used by load/save. Defaults to `.standard`; tests/benchmarks can
    /// point it at an isolated suite so they never touch real user data.
    static var defaults: UserDefaults = .standard

    static func load() -> AppSettings {
        guard let data = defaults.data(forKey: settingsKey),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return migrated(s)
    }

    /// One-time migration: settings written before `localeVersion` existed
    /// always stored the recognition language explicitly (old default
    /// "zh-CN"). Switch that default to "auto" (follow interface language)
    /// while keeping an explicit "en-US" choice intact.
    static func migrated(_ s: AppSettings) -> AppSettings {
        var out = s
        if out.localeVersion == nil {
            if out.locale == "zh-CN" || out.locale.isEmpty { out.locale = SpeechLocale.auto }
            out.localeVersion = 1
        }
        if out.voiceRealtimeTextOnlyVersion == nil {
            // Hands-free used to force spoken replies on. Keep existing
            // realtime users text-first by default; they can opt back into
            // "Speak answers aloud" at any time.
            if out.voiceRealtime == true { out.speakReplies = false }
            out.voiceRealtimeTextOnlyVersion = 1
        }
        return out
    }

    /// Persist settings off the main thread (debounced, coalescing bursts).
    static func save(_ s: AppSettings) {
        PersistenceWriter.shared.scheduleSettings(s, defaults: defaults)
    }

    static func loadHistory() -> [TaskRecord] {
        guard let data = defaults.data(forKey: historyKey),
              let h = try? JSONDecoder().decode([TaskRecord].self, from: data) else { return [] }
        return h
    }

    /// Persist history off the main thread (debounced, capped at 200 entries).
    static func saveHistory(_ h: [TaskRecord]) {
        let capped = Array(h.prefix(200))
        PersistenceWriter.shared.scheduleHistory(capped, defaults: defaults)
    }

    static func clearHistory() {
        PersistenceWriter.shared.discardPendingHistory()
        defaults.removeObject(forKey: historyKey)
    }

    /// Commit any pending debounced writes right now.
    static func flush() {
        PersistenceWriter.shared.flush()
    }

    /// Clear every persisted trace of the app: settings, session history,
    /// audit log (including rotation archives) and every API key in the
    /// Keychain (plus its in-memory cache). Parameterised so self-tests can
    /// verify the wipe against an isolated defaults suite / directory.
    static func wipeAll(defaults: UserDefaults = .standard,
                        audit: AuditLog = .shared,
                        deleteKeys: () -> Void = { KeychainStore.deleteAll() }) {
        // Drop pending debounced writes first so a late background write can
        // not resurrect wiped data.
        PersistenceWriter.shared.discardPending()
        defaults.removeObject(forKey: settingsKey)
        defaults.removeObject(forKey: historyKey)
        defaults.removeObject(forKey: MemoryStore.key)
        audit.clear()
        deleteKeys()
    }
}

// MARK: - Keychain (API keys)

enum KeychainStore {
    static let service = "com.fledge.app"

    /// In-memory cache so the planner loop doesn't touch the system keychain
    /// on every step (each access can block while macOS verifies the item).
    private static var cache: [String: String] = [:]
    private static let cacheLock = NSLock()

    private static func cached(_ account: String) -> String? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cache[account]
    }

    private static func store(_ value: String, for account: String) {
        cacheLock.lock(); cache[account] = value; cacheLock.unlock()
    }

    private static func evict(_ account: String) {
        cacheLock.lock(); cache.removeValue(forKey: account); cacheLock.unlock()
    }

    @discardableResult
    static func set(_ value: String, account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return delete(account) }
        if cached(account) == trimmed { return true }
        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Fledge API Key (\(account))"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let ok = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
            if ok { store(trimmed, for: account) }
            return ok
        }
        if status == errSecSuccess {
            store(trimmed, for: account)
            return true
        }
        evict(account)
        return false
    }

    /// Test/benchmark hook: when set, `get` answers from this closure instead
    /// of the system Keychain, so headless runs never block on keychain access
    /// or touch the user's stored keys.
    static var lookupOverride: ((String) -> String?)?

    static func get(account: String) -> String {
        if let override = lookupOverride { return override(account) ?? "" }
        if let hit = cached(account) { return hit }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        let value: String
        if status == errSecSuccess, let data = item as? Data {
            value = String(data: data, encoding: .utf8) ?? ""
        } else {
            value = ""
        }
        store(value, for: account)
        return value
    }

    @discardableResult
    static func delete(_ account: String) -> Bool {
        evict(account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Delete every API key item belonging to this app's Keychain service and
    /// drop the in-memory cache.
    @discardableResult
    static func deleteAll() -> Bool {
        cacheLock.lock(); cache.removeAll(); cacheLock.unlock()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func account(for providerId: String) -> String { "apikey.\(providerId)" }
}

// MARK: - Hotkey options

enum HotkeyOption: String, CaseIterable, Identifiable {
    case ctrlSpace, optionSpace, ctrlOptionSpace
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ctrlSpace: return "⌃ Space"
        case .optionSpace: return "⌥ Space"
        case .ctrlOptionSpace: return "⌃⌥ Space"
        }
    }
    var detail: String {
        switch self {
        case .ctrlSpace: return L("默认，与参考应用一致", "Default, same as the reference app")
        case .optionSpace: return L("如果与输入法切换冲突可选这个", "Pick this if it conflicts with input-source switching")
        case .ctrlOptionSpace: return L("组合更不易冲突", "Modifier combo — least likely to conflict")
        }
    }
}
