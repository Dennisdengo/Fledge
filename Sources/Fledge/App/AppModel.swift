import Foundation
import AppKit
import Combine
import SwiftUI
import AVFoundation

struct PendingConfirm: Identifiable, Equatable {
    let id: UUID
    let step: StepRecord
    let category: SafetyCategory
    let reason: String
    let deadline: Date

    var allowsSession: Bool { category.sessionAllowable }
}

enum ConnectionState: Equatable {
    case idle
    case testing
    case ok(String)
    case failed(String)
}

/// Unified API entry: models discovered from `GET /models` for the entered
/// endpoint + API key. All discovered models feed one dropdown.
enum ModelDiscoveryState: Equatable {
    case idle
    case discovering
    case found([ModelOption], duplicates: Int, filtered: Int)
    case empty(filtered: Int)
    case failed(String)
}

/// Semantic run state so the status label follows the interface language.
enum RunState: Equatable {
    case ready, thinking, running, waitingConfirm, stopped, failed

    var title: String {
        switch self {
        case .ready: return L("就绪", "Ready")
        case .thinking: return L("思考中", "Thinking")
        case .running: return L("执行中", "Running")
        case .waitingConfirm: return L("等待你确认", "Waiting for you")
        case .stopped: return L("已停止", "Stopped")
        case .failed: return L("出错", "Error")
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // Persisted settings & sessions
    @Published var settings: AppSettings {
        didSet {
            Loc.apply(settings.language)
            if settings != oldValue { SettingsStore.save(settings) }
            if settings.locale != oldValue.locale || settings.language != oldValue.language {
                refreshVoiceState()
            }
            // Entering Private mode or turning the privacy switch off must
            // never leave a snapshot capture running.
            enforceCameraSettings()
        }
    }
    @Published var sessions: [TaskRecord] = []
    @Published var keyRevision: Int = 0

    // Live task state
    @Published var draft: String = ""
    @Published var steps: [StepRecord] = []
    @Published var answer: String = ""
    /// Raw streamed output of the model for the current/last task (shown in a
    /// collapsible section in the console).
    @Published var rawModelOutput: String = ""
    /// Estimated prompt tokens (text + attached image) for the latest request.
    @Published var estimatedTokens: Int = 0
    @Published var thinkingNote: String = ""
    @Published var isRunning: Bool = false
    @Published var runState: RunState = .ready
    @Published var lastError: String?
    @Published var activeSessionID: UUID?
    /// Same-session context memory: recent dialogue, last task state and user
    /// preferences carried across instructions. Local-only; see ConversationMemory.
    @Published var memory: ConversationMemory?

    // Confirmation / unlock
    @Published var pendingConfirm: PendingConfirm?
    @Published var pendingDriveUnlock: Bool = false

    // Speech
    @Published var listening: Bool = false
    @Published var transcript: String = ""
    @Published var speechError: String?
    /// Non-nil when speech input is blocked by missing Microphone / Speech
    /// Recognition permission; the UI shows a "Open Settings" button.
    @Published var speechPermissionIssue: SpeechPermissionIssue?
    @Published var speaking: Bool = false
    /// Whether system speech recognition is available for the current locale.
    @Published var voiceReady: Bool = true
    /// True while the Shortcuts pane is recording a new shortcut; the global
    /// hotkey monitor pauses so the recorded keys aren't triggered.
    @Published var hotkeyRecording: Bool = false

    // Model connection test
    @Published var connection: ConnectionState = .idle
    // Unified API entry: models automatically detected for the entered API.
    @Published var modelDiscovery: ModelDiscoveryState = .idle

    // On-demand camera snapshot (never kept on; in-memory only, never persisted)
    /// True while a snapshot is being requested or captured, so the composer
    /// can show a non-interactive "taking a snapshot…" hint.
    @Published private(set) var cameraBusy: Bool = false
    /// User-visible note about the camera snapshot (blocked by Private mode or
    /// the Privacy switch, permission denied, no camera, capture failure …).
    @Published var cameraNotice: String?
    /// Set to ask the Settings window to show a specific pane (e.g. Privacy
    /// from a camera notice); consumed once by SettingsView.
    @Published var settingsPaneRequest: SettingsPane?

    let permissions = PermissionManager()
    let overlay = OverlayCenter.shared
    let speech = SpeechManager()
    let engine = AgentEngine()
    let camera = CameraManager()

    private let llm = LLMClient()
    private let speaker = VoiceSpeaker()
    private let inputMonitor = HumanInputMonitor()
    private var confirmContinuation: CheckedContinuation<ConfirmChoice, Never>?
    private var confirmTimeoutTask: Task<Void, Never>?
    private var runTask: Task<Void, Never>?
    private var activeRunID = UUID()
    private var realtimeResumeWork: DispatchWorkItem?
    private var speechSerial = 0
    /// Reply text currently being played by TTS — used to tell our own
    /// speaker echo from the user talking over playback (barge-in).
    private var spokenTextForBargeIn: String = ""
    /// Human mouse/keyboard input is ignored while a confirmation panel is up
    /// and for a short grace period after it closes (reaching for / clicking
    /// its buttons must never count as “taking over” the task).
    private var humanInputGraceUntil: Date = .distantPast
    private var currentStartedAt: Date?
    private var currentMode: AgentMode = .dryRun
    private var currentModelLabel: String = ""
    private var currentRequestTitle: String = ""
    private var currentEngineStarted = false
    /// Camera snapshot request state, all in memory only:
    /// - whether a snapshot request is currently capturing / answering (its
    ///   streamed raw chunks are kept here until the task finishes).
    private var cameraSnapshotRun = false
    private var liveRawChunks: [String] = []
    private var discoveryTask: Task<Void, Never>?
    private var discoveryGeneration = 0
    private var discoverySignature = ""
    private var bag = Set<AnyCancellable>()

    init() {
        self.settings = SettingsStore.load()
        self.sessions = SettingsStore.loadHistory()
        self.memory = MemoryStore.load()
        Loc.apply(self.settings.language)
        wire()
        // Permission changes arrive on a timer / when returning from System
        // Settings; forward them so every window observing the model re-renders
        // immediately instead of showing a stale "not allowed".
        permissions.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &bag)
        // The permission guide only relaunches on its own while no task runs.
        permissions.taskRunning = isRunning
        $isRunning
            .sink { [weak self] running in self?.permissions.taskRunning = running }
            .store(in: &bag)
        // Text typed before an automatic permission relaunch comes back here.
        if let carried = PermissionManager.consumeCarriedDraft(), draft.isEmpty {
            draft = carried
        }
        refreshVoiceState()
    }

    private func wire() {
        engine.onEvent = { [weak self] event in
            self?.handle(event)
        }
        inputMonitor.onHumanInput = { [weak self] in
            self?.handleHumanInput()
        }
        engine.confirmHandler = { [weak self] step, category, reason in
            await self?.requestConfirm(step: step, category: category, reason: reason) ?? .deny
        }

        speech.onUpdate = { [weak self] text in
            guard let self else { return }
            if self.speaking {
                // A reply is being read aloud. Ignore our own speaker echo; any
                // other speech means the user started talking over it → stop
                // playback at once so both never speak at the same time.
                if self.isLikelyOwnSpeechEcho(text) { return }
                self.stopSpeaking()
            }
            self.transcript = text
            self.draft = text
        }
        speech.onFinish = { [weak self] text in
            guard let self else { return }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if self.speaking && self.isLikelyOwnSpeechEcho(t) {
                // The microphone only picked up the reply being spoken.
                self.draft = ""
                self.transcript = ""
                return
            }
            if self.speaking || self.speaker.speaking { self.stopSpeaking() }
            self.draft = ""
            self.transcript = ""
            if !t.isEmpty { self.ask(t) }
        }
        speech.onIdle = { [weak self] in
            guard let self else { return }
            self.draft = ""
            self.transcript = ""
            self.continueRealtimeIfNeeded()
        }
        speech.$listening
            .receive(on: RunLoop.main)
            .sink { [weak self] value in self?.listening = value }
            .store(in: &bag)
        speech.$errorText
            .receive(on: RunLoop.main)
            .sink { [weak self] value in self?.speechError = value }
            .store(in: &bag)
        speech.$permissionIssue
            .receive(on: RunLoop.main)
            .sink { [weak self] issue in self?.speechPermissionIssue = issue }
            .store(in: &bag)

        // On-demand camera snapshot lifecycle (state only; capture is one-shot
        // and releases the camera before the frame is sent).
        camera.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in self?.cameraStateChanged(state) }
            .store(in: &bag)
    }

    // MARK: - Speech (system Speech / AVFoundation)

    /// Effective recognition & synthesis locale: follows the interface
    /// language unless the user picked a specific language in Settings › Voice.
    var speechLocale: String { SpeechLocale.effective(settings.locale) }

    /// Effective speech engine; defaults to the local open-source models.
    var voiceEngineKind: VoiceEngineKind { settings.voiceEngineKind }

    func setVoiceEngine(_ kind: VoiceEngineKind) {
        var s = settings
        s.voiceEngine = kind.rawValue
        settings = s
        stopSpeaking()
        if speech.phase != .idle && speech.phase != .failed { speech.cancel() }
        speechPermissionIssue = nil
        speechError = nil
        refreshVoiceState()
    }

    var realtimeVoiceOn: Bool { settings.voiceRealtime ?? false }
    var voiceSpeed: Double { settings.voiceSpeed ?? 1.0 }

    /// Hands-free voice chat: keep listening continuously after every answer.
    /// Replies stay text-first — spoken replies are a separate opt-in
    /// ("Speak answers aloud"), never forced on by hands-free mode.
    func setRealtimeVoice(_ on: Bool) {
        var s = settings
        s.voiceRealtime = on
        settings = s
        if on {
            refreshVoiceState()
            continueRealtimeIfNeeded()
        } else {
            cancelRealtimeResume()
            stopSpeaking()
            if speech.listening { speech.cancel() }
        }
    }

    func setVoiceSpeed(_ speed: Double) {
        var s = settings
        s.voiceSpeed = max(0.7, min(1.4, speed))
        settings = s
    }

    /// Called when the queued reply finished playing naturally.
    private func handleSpeechFinished() {
        speaking = false
        spokenTextForBargeIn = ""
        continueRealtimeIfNeeded()
    }

    private func cancelRealtimeResume() {
        realtimeResumeWork?.cancel()
        realtimeResumeWork = nil
    }

    /// Hands-free loop: keep listening after every answer — text replies
    /// resume listening right away; with spoken replies the microphone starts
    /// listening during playback too, so the user's first words stop the voice
    /// (barge-in) and become the next request. A newer request cancels the
    /// previously scheduled resume so callbacks never stack into duplicates.
    private func continueRealtimeIfNeeded() {
        guard realtimeVoiceOn, settings.voiceInput, voiceReady else { return }
        guard !isRunning, pendingConfirm == nil, lastError == nil else { return }
        guard speech.phase == .idle || speech.phase == .failed else { return }
        cancelRealtimeResume()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.realtimeVoiceOn, self.settings.voiceInput, self.voiceReady else { return }
            guard !self.isRunning, self.pendingConfirm == nil, self.lastError == nil else { return }
            guard self.speech.phase == .idle || self.speech.phase == .failed else { return }
            self.realtimeResumeWork = nil
            self.speechError = nil
            // Start listening WITHOUT stopping playback: if the reply is still
            // being spoken, the barge-in check in speech.onUpdate stops it as
            // soon as the user actually says something.
            self.speech.start(locale: self.settings.locale, engine: self.voiceEngineKind)
        }
        realtimeResumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Compare what the microphone picked up while TTS is playing with the
    /// reply being spoken: a prefix/substring (or near match, tolerating
    /// small ASR slips) is our own speaker echo rather than the user.
    static func isOwnSpeechEcho(_ partial: String, against spoken: String) -> Bool {
        let p = Array(comparableSpeech(partial))
        let s = Array(comparableSpeech(spoken))
        guard !p.isEmpty, !s.isEmpty else { return false }
        if String(s).contains(String(p)) { return true }
        let n = min(p.count, s.count)
        guard n >= 4 else { return false }
        var same = 0
        for i in 0..<n where p[i] == s[i] { same += 1 }
        return Double(same) / Double(n) >= 0.6
    }

    private func isLikelyOwnSpeechEcho(_ text: String) -> Bool {
        Self.isOwnSpeechEcho(text, against: spokenTextForBargeIn)
    }

    private static func comparableSpeech(_ text: String) -> String {
        let scalars = text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    // MARK: - Model resolution

    var currentProvider: ProviderPreset { ProviderCatalog.provider(settings.providerId) }

    /// Provider the unified API entry edits. While the offline demo model is
    /// active this keeps the last real API provider so its endpoint and key
    /// stay visible and editable.
    var apiProvider: ProviderPreset {
        if currentProvider.isDemo {
            return ProviderCatalog.provider(settings.apiProviderId ?? "deepseek")
        }
        return currentProvider
    }

    /// Endpoint shown in the single unified API input.
    var unifiedEndpoint: String { effectiveBaseURL(for: apiProvider) }

    func effectiveBaseURL(for provider: ProviderPreset) -> String {
        if let o = settings.baseURLOverrides[provider.id], !o.isEmpty { return o }
        return provider.baseURL
    }

    func effectiveVision(for provider: ProviderPreset, modelId: String) -> Bool {
        // Models discovered from the unified API carry merged metadata
        // (catalog names/flags or the vision heuristic).
        if case .found(let list, _, _) = modelDiscovery,
           let option = list.first(where: { $0.id == modelId }) {
            return option.vision
        }
        if let known = ModelCatalog.knownOption(for: modelId) { return known.vision }
        if let option = provider.models.first(where: { $0.id == modelId }) { return option.vision }
        if provider.isCustom { return settings.customVision }
        if modelId.isEmpty { return provider.defaultModelOption.vision }
        return ModelCatalog.looksLikeVision(modelId)
    }

    func resolveModel() -> ResolvedModel {
        let p = currentProvider
        let mid = settings.modelId.trimmingCharacters(in: .whitespaces).isEmpty ? p.defaultModel : settings.modelId
        let option = p.models.first(where: { $0.id == mid })
        return ResolvedModel(
            provider: p,
            modelId: mid,
            modelName: option?.name ?? mid,
            baseURL: effectiveBaseURL(for: p),
            apiKey: key(for: p.id),
            vision: effectiveVision(for: p, modelId: mid),
            isDemo: p.isDemo
        )
    }

    var modelLabel: String {
        let r = resolveModel()
        return "\(r.provider.name) · \(r.modelId.isEmpty ? L("未选择模型", "No model") : r.modelId)"
    }

    /// Demo never needs a key. Ollama/local & custom are allowed without one.
    var isConfigured: Bool {
        let p = currentProvider
        if p.isDemo || p.id == "ollama" || p.isCustom { return true }
        return hasKey(for: p.id)
    }

    // MARK: - Keychain

    func key(for providerId: String) -> String {
        KeychainStore.get(account: KeychainStore.account(for: providerId))
    }

    func hasKey(for providerId: String) -> Bool {
        !key(for: providerId).isEmpty
    }

    func saveKey(_ value: String, for providerId: String) {
        KeychainStore.set(value, account: KeychainStore.account(for: providerId))
        keyRevision += 1
        connection = .idle
        resetModelDiscovery()
    }

    func clearKey(for providerId: String) {
        KeychainStore.delete(KeychainStore.account(for: providerId))
        keyRevision += 1
        connection = .idle
        resetModelDiscovery()
        enforceCameraSettings()
    }

    // MARK: - Settings mutations

    func setBaseURL(_ value: String, for providerId: String) {
        let p = ProviderCatalog.provider(providerId)
        var s = settings
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == p.baseURL {
            s.baseURLOverrides[providerId] = nil
        } else {
            s.baseURLOverrides[providerId] = trimmed
        }
        settings = s
        connection = .idle
        resetModelDiscovery()
    }

    func switchModel(providerId: String, modelId: String) {
        var s = settings
        s.providerId = providerId
        s.modelId = modelId
        if providerId != "demo" {
            s.apiProviderId = providerId
            s.apiModelId = modelId
        }
        settings = s
        connection = .idle
        resetModelDiscovery()
        enforceCameraSettings()
    }

    func setModelId(_ modelId: String, providerId: String? = nil) {
        var s = settings
        if let pid = providerId {
            s.providerId = pid
            if pid != "demo" {
                s.apiProviderId = pid
                s.apiModelId = modelId
            }
        }
        s.modelId = modelId
        let providerChanged = s.providerId != settings.providerId
        settings = s
        connection = .idle
        if providerChanged { resetModelDiscovery() }
        enforceCameraSettings()
    }

    func setMode(_ mode: AgentMode) {
        if mode == .drive && !settings.allowDrive {
            pendingDriveUnlock = true
            return
        }
        var s = settings
        s.mode = mode
        settings = s
    }

    func confirmDriveUnlock() {
        var s = settings
        s.allowDrive = true
        s.mode = .drive
        settings = s
        pendingDriveUnlock = false
    }

    // MARK: - Connection test

    func testConnection() async {
        let p = currentProvider
        let mid = settings.modelId.trimmingCharacters(in: .whitespaces).isEmpty ? p.defaultModel : settings.modelId
        connection = .testing
        if p.isDemo {
            connection = .ok(L("演示模型无需联网，直接可用", "The demo model works offline — ready to use"))
            return
        }
        if mid.isEmpty {
            connection = .failed(L("请先填写模型 ID", "Enter a model ID first"))
            return
        }
        if p.requiresKey && key(for: p.id).isEmpty {
            connection = .failed(L("还没有填写 API Key", "No API key yet"))
            return
        }
        do {
            let cfg = LLMClient.Config(baseURL: effectiveBaseURL(for: p), apiKey: key(for: p.id), model: mid, temperature: 0, maxTokens: 24)
            let reply = try await llm.ping(config: cfg)
            connection = .ok(L("模型已响应：\(Fmt.truncate(reply.replacingOccurrences(of: "\n", with: " "), 24))", "Model replied: \(Fmt.truncate(reply.replacingOccurrences(of: "\n", with: " "), 24))"))
        } catch {
            connection = .failed(error.localizedDescription)
        }
    }

    // MARK: - Unified API entry & model discovery

    /// Options shown in the single model dropdown: discovered models when
    /// available, otherwise the provider's built-in list plus the current
    /// selection so a saved model always stays visible.
    var modelPickerOptions: [ModelOption] {
        let p = apiProvider
        var items: [ModelOption]
        switch modelDiscovery {
        case .found(let list, _, _):
            items = list
        default:
            items = p.models
        }
        let current = settings.modelId
        if !current.isEmpty && !items.contains(where: { $0.id == current }) {
            let known = ModelCatalog.knownOption(for: current)
                ?? ModelOption(id: current, name: Bi(current, current),
                               vision: effectiveVision(for: p, modelId: current),
                               note: Bi("当前选择", "Current"))
            items.insert(known, at: 0)
        }
        return items
    }

    /// The single unified API action: save the endpoint + key once, switch to
    /// the detected provider and (optionally) detect its available models.
    @discardableResult
    func applyUnifiedAPI(endpoint rawEndpoint: String, key rawKey: String, discover: Bool = true) -> Bool {
        let endpoint = rawEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: endpoint),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host, !host.isEmpty else { return false }
        let target = ProviderCatalog.detectAPIProvider(endpoint) ?? ProviderCatalog.custom
        let oldProviderId = settings.providerId
        let oldApiId = apiProvider.id
        var s = settings
        if target.isCustom {
            s.baseURLOverrides["custom"] = endpoint
        } else if endpoint == target.baseURL {
            s.baseURLOverrides[target.id] = nil
        } else {
            s.baseURLOverrides[target.id] = endpoint
        }
        if s.providerId != target.id {
            s.providerId = target.id
            if !target.models.contains(where: { $0.id == s.modelId }) {
                s.modelId = target.defaultModel
            }
        }
        if !target.isDemo {
            s.apiProviderId = target.id
            s.apiModelId = s.modelId
        }
        let trimmedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingKey = key(for: target.id)
        let keyChanged = !trimmedKey.isEmpty && trimmedKey != existingKey
        if keyChanged {
            KeychainStore.set(trimmedKey, account: KeychainStore.account(for: target.id))
            keyRevision += 1
        }
        settings = s
        let providerChanged = oldProviderId != target.id || oldApiId != target.id
        if providerChanged || keyChanged {
            resetModelDiscovery()
            connection = .idle
            enforceCameraSettings()
        }
        if discover {
            discoverModels(manual: false)
        }
        return true
    }

    /// Remove the stored key for whichever API provider the unified entry is
    /// currently showing.
    func clearUnifiedKey() {
        let p = apiProvider
        clearKey(for: p.id)
        modelDiscovery = .idle
    }

    /// Switch to the offline demo model without forgetting the real API setup.
    func useDemoModel() {
        var s = settings
        if !currentProvider.isDemo {
            s.apiProviderId = currentProvider.id
            s.apiModelId = settings.modelId
        }
        s.providerId = "demo"
        s.modelId = ProviderCatalog.demo.defaultModel
        settings = s
        connection = .idle
        resetModelDiscovery()
        enforceCameraSettings()
    }

    /// Leave the offline demo model and restore the last real API provider.
    func leaveDemoModel() {
        guard currentProvider.isDemo else { return }
        let p = ProviderCatalog.provider(settings.apiProviderId ?? "deepseek")
        var s = settings
        s.providerId = p.id
        if let saved = s.apiModelId, !saved.isEmpty, saved != ProviderCatalog.demo.defaultModel {
            s.modelId = saved
        } else if !p.models.contains(where: { $0.id == s.modelId }) {
            s.modelId = p.defaultModel
        }
        s.apiProviderId = p.id
        settings = s
        connection = .idle
        resetModelDiscovery()
        enforceCameraSettings()
        discoverModels(manual: false)
    }

    /// Cancel any in-flight model discovery and drop its results / errors.
    func resetModelDiscovery() {
        discoveryTask?.cancel()
        discoveryTask = nil
        discoveryGeneration += 1
        discoverySignature = ""
        if modelDiscovery != .idle { modelDiscovery = .idle }
    }

    /// Detect every chat model this endpoint + key can call via GET /models.
    /// `manual == false` is the silent auto path (missing key / unchanged
    /// signature do nothing); `manual == true` surfaces clear errors instead.
    func discoverModels(manual: Bool = true) {
        if currentProvider.isDemo { return }
        let p = apiProvider
        let endpoint = unifiedEndpoint
        guard let comps = URLComponents(string: endpoint),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host?.lowercased(), !host.isEmpty else {
            if manual {
                modelDiscovery = .failed(L("接口地址无效：请填写以 http:// 或 https:// 开头的完整接口地址（例如 https://api.deepseek.com/v1）。",
                                           "Invalid endpoint: enter a full URL starting with http:// or https:// (e.g. https://api.deepseek.com/v1)."))
            }
            return
        }
        let apiKey = key(for: p.id).trimmingCharacters(in: .whitespacesAndNewlines)
        let isLocal = host == "127.0.0.1" || host == "localhost" || host == "::1" || p.id == "ollama"
        if apiKey.isEmpty && !isLocal {
            if manual {
                modelDiscovery = .failed(L("请先填写 API Key，再识别可用模型。", "Enter an API key first, then detect models."))
            }
            return
        }
        let signature = "\(p.id)|\(endpoint)|\(apiKey)"
        if !manual && signature == discoverySignature {
            switch modelDiscovery {
            case .found, .discovering, .empty: return
            default: break
            }
        }
        discoverySignature = signature
        discoveryGeneration += 1
        let gen = discoveryGeneration
        discoveryTask?.cancel()
        modelDiscovery = .discovering
        discoveryTask = Task { [weak self] in
            guard let self else { return }
            do {
                let raw = try await LLMClient().listModels(baseURL: endpoint, apiKey: apiKey)
                guard !Task.isCancelled, self.discoveryGeneration == gen else { return }
                let agg = ModelCatalog.aggregate(rawIDs: raw, customVision: self.settings.customVision)
                if agg.models.isEmpty {
                    self.modelDiscovery = .empty(filtered: agg.filtered)
                } else {
                    self.modelDiscovery = .found(agg.models, duplicates: agg.duplicates, filtered: agg.filtered)
                    let current = self.settings.modelId
                    if !agg.models.contains(where: { $0.id == current }) {
                        let preferred = agg.models.first(where: { $0.id == p.defaultModel }) ?? agg.models[0]
                        self.setModelId(preferred.id)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled || (error as NSError).code == NSURLErrorCancelled { return }
                guard self.discoveryGeneration == gen else { return }
                self.modelDiscovery = .failed(Self.friendlyDiscoveryError(error))
            }
        }
    }

    static func friendlyDiscoveryError(_ error: Error) -> String {
        if let e = error as? LLMError {
            switch e {
            case .http(let status, let message):
                if status == 401 || status == 403 {
                    return L("API Key 无效或没有权限（\(status)）：\(message)。请检查是否复制完整、是否与当前接口地址匹配。",
                             "API key rejected (\(status)): \(message). Check that the key is complete and matches this endpoint.")
                }
                if status == 404 {
                    return L("该接口不支持自动识别模型（404）：请确认接口地址是 OpenAI 兼容地址（通常以 /v1 结尾），且支持 GET /models。",
                             "This endpoint does not support model discovery (404): make sure it is an OpenAI-compatible URL (usually ending in /v1) with GET /models.")
                }
                if status == 429 {
                    return L("识别请求过于频繁（429）：\(message)。请稍后重试。",
                             "Too many requests (429): \(message). Try again shortly.")
                }
                return L("识别模型失败（\(status)）：\(message)", "Model discovery failed (\(status)): \(message)")
            case .transport(let msg):
                return L("无法连接接口：\(msg)。请检查网络或接口地址后重试。",
                         "Couldn't reach the endpoint: \(msg). Check your network or the URL and retry.")
            case .invalidModelList:
                return e.errorDescription ?? L("接口没有返回可识别的模型列表", "The endpoint did not return a model list")
            case .badURL(let s):
                return L("接口地址无效：\(s)", "Invalid endpoint URL: \(s)")
            default:
                return e.errorDescription ?? error.localizedDescription
            }
        }
        return error.localizedDescription
    }

    // MARK: - On-demand camera snapshot

    /// Why a camera snapshot cannot be used right now, in the user's language.
    /// The capability is a privacy switch (off unless enabled in Settings ›
    /// Privacy); Private mode always wins. The selected model is deliberately
    /// NOT checked for "vision" here — the snapshot is attached as a normal
    /// image input, exactly like a screenshot, and the model's own answer or
    /// provider error is surfaced instead of a misleading "no vision" wall.
    var cameraBlockReason: String? {
        if settings.privateMode {
            return L("隐私模式已开启：摄像头不会启用，画面也不会发送。请先在「设置 › 隐私」关闭隐私模式。",
                     "Private mode is on: the camera won't start and no image is sent. Turn off Private mode in Settings › Privacy first.")
        }
        if !settings.allowsCameraSnapshots {
            return L("按需拍摄摄像头画面未开启：请先点「去隐私设置」，在初羽自己的「设置 › 隐私」里打开「按需拍摄摄像头画面」（不是 macOS 系统设置）。开启后摄像头平时仍保持关闭，只在你明确提问（如“我手里拿的是什么”）时临时拍一张，拍完立即关闭。",
                     "On-demand camera snapshots are off: click “Open Privacy Settings” and turn on “On-demand camera snapshots” in Fledge's own Settings › Privacy (not in macOS System Settings). Even then the camera stays off — it only opens briefly to take one still when you explicitly ask (e.g. “What am I holding?”) and closes right after.")
        }
        let r = resolveModel()
        if r.isDemo {
            return L("当前是离线演示模型，无法分析拍到的画面。请在「设置 › 模型与接口」选择已配置的模型后再问。",
                     "The offline demo model can't analyze a snapshot. Pick a configured model in Settings › Models & API and ask again.")
        }
        if r.provider.requiresKey && r.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return L("还没有填写 API Key，无法分析拍到的画面。请先在「设置 › 模型与接口」完成配置。",
                     "No API key yet, so the snapshot can't be analyzed. Finish setup in Settings › Models & API first.")
        }
        return nil
    }

    /// True while the visible notice is the "snapshot switch is off" hint, so
    /// the console can offer a one-click jump to Fledge's Privacy pane.
    var cameraSwitchOffNotice: Bool {
        guard let note = cameraNotice, !note.isEmpty else { return false }
        return !settings.allowsCameraSnapshots && note == cameraBlockReason
    }

    /// Ask the Settings window to show a pane (opened/raised by the caller).
    func requestSettingsPane(_ pane: SettingsPane) {
        settingsPaneRequest = pane
    }

    /// Consumed once by SettingsView on appear or when a request arrives.
    @discardableResult
    func consumeSettingsPaneRequest() -> SettingsPane? {
        guard let pane = settingsPaneRequest else { return nil }
        settingsPaneRequest = nil
        return pane
    }

    /// Privacy switch (Settings › Privacy): allow on-demand camera snapshots.
    /// Off by default; even when on, the camera stays off until an explicit
    /// visual request, and macOS camera permission is requested before the
    /// capability is ever used.
    func setCameraSnapshotsAllowed(_ on: Bool) {
        var s = settings
        s.cameraOnDemand = on
        if s != settings { settings = s }
        cameraNotice = nil
        if on {
            // Ask for the system camera permission before the capability is used.
            if !PermissionManager.isHeadless { permissions.requestCamera() }
        } else {
            camera.cancel()
            camera.clearProblem()
            _ = cancelInFlightSnapshot(notice: L("已关闭按需摄像头拍摄：摄像头已释放，本次没有保留或发送任何画面。",
                                                 "On-demand camera snapshots are off — the camera was released; no image was kept or sent."))
        }
    }

    /// Ask macOS for camera permission (system dialog when it was never
    /// asked; otherwise the guided walkthrough to Privacy & Security › Camera).
    /// Only requests authorization — never starts a capture.
    func requestCameraPermission() {
        cameraNotice = nil
        if !PermissionManager.isHeadless { permissions.requestCamera() }
    }

    /// Synchronous shutdown on app termination so the camera is released
    /// before the process exits.
    func shutdownCamera() {
        camera.shutdownSynchronously()
        cameraNotice = nil
    }

    private func cameraStateChanged(_ state: CameraState) {
        let busy = state.isBusy
        if cameraBusy != busy { cameraBusy = busy }
        if state.isDenied, cameraNotice == nil {
            cameraNotice = CameraManager.deniedText
        }
    }

    /// Aborts an in-flight snapshot request/answer (Stop, privacy switch off,
    /// Private mode on). Returns true when a running snapshot task was cancelled.
    @discardableResult
    private func cancelInFlightSnapshot(notice: String? = nil) -> Bool {
        guard cameraSnapshotRun else { return false }
        cameraSnapshotRun = false
        activeRunID = UUID()
        runTask?.cancel()
        runTask = nil
        liveRawChunks = []
        let wasRunning = isRunning
        if isRunning {
            isRunning = false
            runState = .stopped
            thinkingNote = ""
            currentStartedAt = nil
        }
        if wasRunning, let notice {
            answer = notice
            cameraNotice = notice
        }
        return wasRunning
    }

    /// If Private mode or the privacy switch makes snapshots unusable while a
    /// capture is running, cancel it (releasing the camera) at once.
    private func enforceCameraSettings() {
        guard cameraSnapshotRun || camera.isBusy else { return }
        guard let reason = cameraBlockReason else { return }
        cameraNotice = reason
        camera.cancel()
        if cancelInFlightSnapshot() {
            lastError = reason
            answer = reason
        }
    }

    /// Turns a provider error from a snapshot request into actionable text.
    /// A model that rejects image input is reported with the provider's own
    /// message and a suggestion — never as a pre-emptive "no vision" block.
    private func cameraRequestFailureText(_ error: Error) -> String {
        let detail = error.localizedDescription
        return L("模型没有完成对这张图片的分析：\(detail)\n如果提示不支持图片输入，请在「设置 › 模型与接口」的下拉菜单换成支持视觉的模型（如 Qwen-VL-Max、Kimi 视觉、豆包视觉 Pro、GLM-4V-Plus）。",
                 "The model didn't finish analyzing the snapshot: \(detail)\nIf it says image input isn't supported, switch to a vision-capable model from the dropdown in Settings › Models & API (e.g. Qwen-VL-Max, Kimi Vision, Doubao Vision Pro, GLM-4V-Plus).")
    }

    /// Explicit visual request ("我手里拿的是什么" / "打开摄像头看看…"):
    /// 1. respects the Privacy switch, Private mode and key configuration;
    /// 2. asks macOS camera permission when needed;
    /// 3. captures exactly one still frame and releases the camera;
    /// 4. sends that still as an image input to the current model, the same
    ///    way a screenshot is attached — no live feed and no "vision model
    ///    only" pre-check;
    /// 5. finishes as a text-only guide record (the image is never stored).
    private func startCameraSnapshotRequest(prompt: String) {
        draft = ""
        answer = ""
        steps = []
        rawModelOutput = ""
        estimatedTokens = 0
        lastError = nil
        if let reason = cameraBlockReason {
            cameraNotice = reason
            answer = reason
            thinkingNote = ""
            runState = .ready
            activeSessionID = UUID()
            if settings.speakReplies { speak(answer) }
            continueRealtimeIfNeeded()
            return
        }
        let resolved = resolveModel()
        cameraNotice = nil
        currentEngineStarted = false
        cameraSnapshotRun = true
        liveRawChunks = []
        thinkingNote = L("正在临时拍摄一张当前画面…（拍完立即关闭摄像头）", "Taking one snapshot… (the camera is released right after)")
        activeSessionID = UUID()
        currentStartedAt = Date()
        // Snapshot Q&A only looks and explains — never operates the computer.
        currentMode = .guide
        currentModelLabel = resolved.label
        currentRequestTitle = prompt
        isRunning = true
        runState = .thinking
        speechError = nil
        inputMonitor.stop()
        InputController.beginDriveSession()
        cancelRealtimeResume()
        runTask?.cancel()
        runTask = nil
        let runID = UUID()
        activeRunID = runID
        let cfg = LLMClient.Config(
            baseURL: resolved.baseURL,
            apiKey: resolved.apiKey,
            model: resolved.modelId,
            temperature: settings.temperature,
            maxTokens: 1200
        )
        runTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.camera.captureSnapshot()
            guard !Task.isCancelled, self.activeRunID == runID else { return }
            switch outcome {
            case .snapshot(let jpeg):
                self.thinkingNote = L("正在查看拍到的画面…", "Looking at the snapshot…")
                let messages: [ChatTurn] = [
                    ChatTurn(role: "system", text: PromptBuilder.cameraSystem(), imageDataURL: nil),
                    ChatTurn(role: "user", text: PromptBuilder.cameraUserText(question: prompt),
                             imageDataURL: "data:image/jpeg;base64," + jpeg.base64EncodedString())
                ]
                self.estimatedTokens = TokenEstimator.estimate(messages: messages)
                do {
                    for try await delta in self.llm.stream(messages: messages, config: cfg) {
                        if Task.isCancelled || self.activeRunID != runID { return }
                        self.liveRawChunks.append(delta)
                        self.answer = self.liveRawChunks.joined()
                    }
                } catch {
                    if Task.isCancelled || self.activeRunID != runID { return }
                    self.lastError = self.cameraRequestFailureText(error)
                    self.finish(outcome: .failed)
                    return
                }
                guard !Task.isCancelled, self.activeRunID == runID else { return }
                self.finish(outcome: .done)
            case .denied:
                let msg = CameraManager.deniedText
                self.cameraNotice = msg
                self.answer = msg
                self.lastError = msg
                if !PermissionManager.isHeadless { self.permissions.beginGuide(for: .camera) }
                self.finish(outcome: .failed)
            case .unavailable(let msg), .failed(let msg):
                self.cameraNotice = msg
                self.answer = msg
                self.lastError = msg
                self.finish(outcome: .failed)
            case .cancelled:
                self.finish(outcome: .stopped)
            }
        }
    }

    /// Natural-language "关闭摄像头 / 取消拍照": there is no persistent session
    /// any more, so this cancels an in-flight snapshot and explains the policy.
    private func performCameraCloseRequest() {
        draft = ""
        lastError = nil
        steps = []
        rawModelOutput = ""
        estimatedTokens = 0
        camera.cancel()
        let cancelled = cancelInFlightSnapshot()
        cameraNotice = nil
        answer = cancelled
            ? L("已取消本次拍摄：摄像头已关闭并释放，没有保留或发送任何画面。",
                "Snapshot cancelled — the camera was turned off and released; no image was kept or sent.")
            : L("摄像头已关闭：摄像头平时保持关闭，只在你明确需要时（如问“我手里拿的是什么”）临时拍一张并立即释放。",
                "The camera is off — it stays off and only opens briefly to take one still when you explicitly ask (e.g. “What am I holding?”), then releases right away.")
        runState = .ready
        thinkingNote = ""
        activeSessionID = UUID()
        if settings.speakReplies { speak(answer) }
        continueRealtimeIfNeeded()
    }

    // MARK: - Context memory (same session)

    /// Context memory is used only when enabled and outside Private mode.
    var memoryActive: Bool { settings.contextMemoryOn && !settings.privateMode }

    var memoryTurnCount: Int { memory?.turns.count ?? 0 }

    /// One-line status shown in the console's session card.
    var memoryStatusText: String {
        if settings.privateMode { return L("隐私模式暂停", "Paused (Private mode)") }
        if !settings.contextMemoryOn { return L("已关闭", "Off") }
        return L("已记住 \(memoryTurnCount) 轮", "\(memoryTurnCount) turns remembered")
    }

    /// Records one finished task into the same-session memory. Camera
    /// snapshots and empty prompts are never recorded. Persistence follows
    /// `saveHistory`: with it off the memory lives in this process only.
    private func remember(prompt: String, outcome: TaskOutcome) {
        guard memoryActive, !prompt.isEmpty else { return }
        let updated = MemoryRecorder.updated(
            memory,
            prompt: prompt,
            reply: answer,
            outcome: outcome,
            mode: currentMode,
            steps: steps,
            language: Loc.isEnglish ? "en" : "zh",
            preferredMode: settings.mode,
            speakReplies: settings.speakReplies
        )
        memory = updated
        if settings.saveHistory {
            MemoryStore.save(updated)
        } else {
            MemoryStore.clear()
        }
    }

    /// Starts a fresh context: clears the remembered dialogue, task state and
    /// stated preferences and resets the console's current-session readout.
    func startNewSession() {
        guard !isRunning else { return }
        MemoryStore.clear()
        memory = nil
        activeSessionID = UUID()
        steps = []
        answer = ""
        rawModelOutput = ""
        estimatedTokens = 0
        thinkingNote = ""
        lastError = nil
        runState = .ready
    }

    // MARK: - Running a task

    func ask(_ text: String? = nil) {
        let prompt = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if isRunning {
            if text == nil { draft = prompt }
            return
        }
        // Natural-language camera controls: "关闭摄像头" cancels an in-flight
        // snapshot; visual requests such as "我手里拿的是什么" take one
        // temporary snapshot (permission → capture one frame → release →
        // attach the still as image input) and answer from it.
        let intent = CameraIntent.detect(prompt)
        if intent == .close {
            performCameraCloseRequest()
            return
        }
        if intent == .open {
            startCameraSnapshotRequest(prompt: prompt)
            return
        }
        draft = ""
        lastError = nil
        answer = ""
        steps = []
        rawModelOutput = ""
        estimatedTokens = 0
        currentEngineStarted = false
        thinkingNote = L("正在连接模型…", "Connecting to model…")
        activeSessionID = UUID()
        let resolved = resolveModel()
        // Demo always runs safely in dry-run; Drive falls back to dry-run until allowed.
        let mode: AgentMode
        if resolved.isDemo {
            mode = .dryRun
        } else if settings.mode == .drive && !settings.allowDrive {
            mode = .dryRun
        } else {
            mode = settings.mode
        }

        currentStartedAt = Date()
        currentMode = mode
        currentModelLabel = resolved.label
        currentRequestTitle = prompt
        isRunning = true
        runState = .thinking
        speechError = nil

        let shotEdge = CGFloat(settings.screenshotMaxEdgePixels)
        let shotQuality = CGFloat(settings.screenshotJPEGQuality)
        var req = EngineRequest(
            prompt: prompt,
            resolved: resolved,
            mode: mode,
            settings: settings,
            screenshotData: nil,
            screenSummary: ScreenCaptureService.screenSummary(maxEdge: shotEdge),
            screenshotProvider: {
                await ScreenCaptureService.captureMainDisplayJPEG(maxEdge: shotEdge, quality: shotQuality)
            },
            axSummaryProvider: {
                await AXContextExtractor.foregroundSummary()
            },
            memory: memoryActive ? memory : nil
        )

        // In Drive mode, watch for real user mouse / keyboard activity so the
        // task pauses the moment the user takes over.
        inputMonitor.stop()
        InputController.beginDriveSession()
        if mode == .drive && settings.pointerPause {
            _ = inputMonitor.start()
        }

        runTask?.cancel()
        runTask = nil
        cancelRealtimeResume()
        let runID = UUID()
        activeRunID = runID
        runTask = Task { [weak self] in
            guard let self else { return }
            if resolved.vision && self.settings.captureVision && !self.settings.privateMode {
                req.screenshotData = await ScreenCaptureService.captureMainDisplayJPEG(
                    maxEdge: CGFloat(self.settings.screenshotMaxEdgePixels),
                    quality: CGFloat(self.settings.screenshotJPEGQuality)
                )
            }
            if Task.isCancelled || self.activeRunID != runID { return }
            self.engine.run(req)
            if self.activeRunID == runID { self.runTask = nil }
        }
    }

    func stop() {
        InputController.requestHumanTakeover()
        inputMonitor.stop()
        cancelRealtimeResume()
        cancelConfirmTimeout()
        if pendingConfirm != nil { resolveConfirm(.deny) }
        overlay.clear()
        stopSpeaking()
        if speech.phase != .idle && speech.phase != .failed { speech.cancel() }
        // Stopping (button or emergency double-Esc) also cancels any in-flight
        // snapshot so the camera is released at once.
        camera.cancel()
        if engine.running {
            engine.stop()
        } else if isRunning {
            runTask?.cancel()
            runTask = nil
            finish(outcome: .stopped)
        }
    }

    private func handle(_ event: EngineEvent) {
        switch event {
        case .started:
            currentEngineStarted = true
            runState = .thinking
        case .status(let s):
            if !s.isEmpty { thinkingNote = s }
        case .thinking(let s):
            thinkingNote = s
        case .step(let s):
            if let i = steps.firstIndex(where: { $0.id == s.id }) { steps[i] = s } else { steps.append(s) }
            runState = s.status == .waiting ? .waitingConfirm : .running
        case .stepUpdated(let s):
            if let i = steps.firstIndex(where: { $0.id == s.id }) { steps[i] = s }
        case .answer(let a):
            answer = a
        case .tokens(let n):
            estimatedTokens = n
        case .error(let msg):
            lastError = msg
            runState = .failed
        case .finished(let outcome):
            finish(outcome: outcome)
        }
    }

    /// Whether genuine human input should pause the running Drive task now.
    /// Pointer/keyboard activity must be ignored while the confirmation panel
    /// is open (moving the mouse to its buttons is expected) and for a short
    /// grace window after it closes (the click itself and trailing moves).
    static func humanInputShouldPause(isRunning: Bool, mode: AgentMode,
                                      pointerPause: Bool, inputSuppressed: Bool) -> Bool {
        isRunning && mode == .drive && pointerPause && !inputSuppressed
    }

    private var humanInputWouldPause: Bool {
        Self.humanInputShouldPause(isRunning: isRunning, mode: currentMode,
                                   pointerPause: settings.pointerPause,
                                   inputSuppressed: isHumanInputSuppressed)
    }

    /// Exposed for self-tests: human activity is suppressed around confirmation.
    var isHumanInputSuppressed: Bool {
        pendingConfirm != nil || Date() < humanInputGraceUntil
    }

    /// Real mouse / keyboard activity while a Drive task is running: stop at
    /// once, release any held mouse button and tell the user why.
    private func handleHumanInput() {
        guard humanInputWouldPause else { return }
        lastError = L("检测到你接管了键盘或鼠标，当前任务已暂停。", "You took over the keyboard or mouse, so the task was paused.")
        stop()
    }

    private func finish(outcome: TaskOutcome) {
        inputMonitor.stop()
        InputController.beginDriveSession()
        cancelRealtimeResume()
        cancelConfirmTimeout()
        guard isRunning || currentStartedAt != nil else { return }
        runTask = nil
        activeRunID = UUID()
        isRunning = false
        thinkingNote = ""
        if pendingConfirm != nil { resolveConfirm(.deny) }
        let started = currentStartedAt ?? Date()
        let duration = Date().timeIntervalSince(started)
        let wasCameraSnapshot = cameraSnapshotRun
        cameraSnapshotRun = false
        let raw: String
        if currentEngineStarted {
            raw = engine.rawOutput
        } else if wasCameraSnapshot {
            raw = liveRawChunks.joined()
        } else {
            raw = ""
        }
        if wasCameraSnapshot {
            answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            liveRawChunks = []
        }
        currentEngineStarted = false
        rawModelOutput = raw
        let record = TaskRecord(
            title: currentRequestTitle,
            startedAt: started,
            duration: duration,
            mode: currentMode,
            modelLabel: currentModelLabel,
            answer: answer,
            outcome: outcome,
            steps: steps,
            rawModelOutput: raw.isEmpty ? nil : raw
        )
        if settings.saveHistory && !currentRequestTitle.isEmpty {
            sessions.insert(record, at: 0)
            if sessions.count > 200 { sessions = Array(sessions.prefix(200)) }
            SettingsStore.saveHistory(sessions)
        }
        // Context memory spans instructions in the same session (camera
        // snapshots are one-off Q&A and never recorded).
        if !wasCameraSnapshot {
            remember(prompt: currentRequestTitle, outcome: outcome)
        }
        switch outcome {
        case .failed:
            runState = .failed
            lastError = lastError ?? L("任务执行失败", "The task failed")
        case .done:
            runState = .ready
        case .stopped:
            runState = .stopped
        }
        // The camera for a snapshot request is already released before the
        // image is sent, and the answer is stored as text only.
        if settings.speakReplies && !answer.isEmpty {
            speak(answer)
        }
        // Hands-free listening is independent of playback: text-only replies
        // resume listening at once, spoken replies resume during playback so
        // the user can interrupt just by talking. An explicit stop does not
        // auto-resume.
        if outcome == .done {
            continueRealtimeIfNeeded()
        }
        currentStartedAt = nil
    }

    // MARK: - Confirmation

    private func cancelConfirmTimeout() {
        confirmTimeoutTask?.cancel()
        confirmTimeoutTask = nil
    }

    private func requestConfirm(step: StepRecord, category: SafetyCategory, reason: String) async -> ConfirmChoice {
        let id = UUID()
        let countdown = max(5, settings.confirmCountdown)
        let deadline = Date().addingTimeInterval(Double(countdown))
        return await withCheckedContinuation { (cont: CheckedContinuation<ConfirmChoice, Never>) in
            self.cancelConfirmTimeout()
            self.confirmContinuation = cont
            self.pendingConfirm = PendingConfirm(id: id, step: step, category: category, reason: reason, deadline: deadline)
            // Cancellable countdown: resolving the confirmation early stops the
            // sleeping task right away instead of leaving it parked until the
            // deadline.
            self.confirmTimeoutTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(nanoseconds: UInt64(countdown) * 1_000_000_000)
                } catch {
                    return
                }
                guard let self, self.pendingConfirm?.id == id else { return }
                self.confirmTimeoutTask = nil
                self.lastError = L("确认超时，已自动拒绝这一步，任务已停止。",
                                   "Confirmation timed out — the step was declined automatically and the task stopped.")
                self.resolveConfirm(.deny)
            }
        }
    }

    /// “拒绝” button: stop the task with a clear, explicit reason instead of
    /// leaving the flow waiting or letting the model retry the same step.
    func denyPendingConfirm() {
        guard pendingConfirm != nil else { return }
        lastError = L("已取消：你拒绝了这一步，任务已停止。",
                      "Cancelled — you declined this step, so the task was stopped.")
        resolveConfirm(.deny)
    }

    func resolveConfirm(_ choice: ConfirmChoice) {
        guard pendingConfirm != nil else { return }
        pendingConfirm = nil
        cancelConfirmTimeout()
        // Pointer moves / clicks that dismissed the panel (or clicked Allow /
        // Deny) must not be mistaken for the user taking over the Mac.
        humanInputGraceUntil = Date().addingTimeInterval(1.2)
        if let c = confirmContinuation {
            confirmContinuation = nil
            c.resume(returning: choice)
        }
    }

    // MARK: - Speech

    /// Shows the permission issue that currently blocks speech input.
    /// Local models only need Microphone permission; Speech Recognition is
    /// only relevant when the optional system fallback is selected.
    var speechPermissionIssueForUI: SpeechPermissionIssue? {
        if let issue = speechPermissionIssue { return issue }
        let mic = permissions.microphone
        switch voiceEngineKind {
        case .local:
            return mic ? nil : .microphone
        case .system:
            let speech = permissions.speechRecognition
            if !mic && !speech { return .both }
            if !mic { return .microphone }
            if !speech { return .speechRecognition }
            return nil
        }
    }

    /// "Open Settings" button beside a missing-permission prompt — routes
    /// through the guided flow so the right pane opens with a walkthrough.
    func openSpeechSettings() {
        permissions.refresh()
        switch speechPermissionIssueForUI {
        case .microphone, .both:
            permissions.beginGuide(for: .microphone)
        case .speechRecognition:
            permissions.beginGuide(for: .speechRecognition)
        case .none:
            permissions.openPrivacySettings()
        }
    }

    /// Ask for whichever speech permission is still missing (onboarding /
    /// permission card "Authorize" button).
    func requestSpeechPermissions() {
        permissions.refresh()
        if !permissions.microphone { permissions.requestMicrophone() }
        if voiceEngineKind == .system && !permissions.speechRecognition {
            permissions.requestSpeechRecognition()
        }
        refreshVoiceState()
    }

    /// Re-check whether the selected speech engine is ready: local models
    /// (Kokoro TTS + streaming Zipformer ASR, default) or the system fallback.
    func refreshVoiceState() {
        permissions.refresh()
        let ready: Bool
        switch voiceEngineKind {
        case .local:
            ready = LocalVoice.installed
        case .system:
            ready = SpeechManager.isRecognizerAvailable(locale: SpeechLocale.effective(settings.locale))
        }
        if ready != voiceReady { voiceReady = ready }
    }

    func toggleListening() {
        if speech.listening { speech.stop(); return }
        guard settings.voiceInput else { speechError = L("语音输入已在设置中关闭", "Voice input is turned off in Settings"); return }
        guard !isRunning else { return }
        stopSpeaking()
        speechError = nil
        speech.toggle(locale: settings.locale, engine: voiceEngineKind)
    }

    /// Push-to-talk press. Speaking does not block listening: talking simply
    /// takes over from the current reply playback (they never deadlock).
    func startListening() {
        cancelRealtimeResume()
        guard settings.voiceInput, !speech.listening, !isRunning else { return }
        if speaking || speaker.speaking { stopSpeaking() }
        speechError = nil
        speech.start(locale: settings.locale, engine: voiceEngineKind)
    }

    func stopListening() {
        if speech.listening { speech.stop() }
    }

    /// Stops the current reply playback (if any) without resuming listening.
    func stopSpeaking() {
        speechSerial += 1
        if speaking || speaker.speaking { speaker.stop() }
        speaking = false
        spokenTextForBargeIn = ""
    }

    /// Speaks a reply with the selected engine (local Kokoro by default;
    /// system speech only when explicitly selected). Long replies are split
    /// into sentence-sized segments and queued; a new reply (or
    /// `stopSpeaking()` / pressing the talk key) interrupts playback at once.
    /// Stale callbacks from an interrupted reply are ignored via `speechSerial`.
    func speak(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        stopSpeaking()
        speechSerial += 1
        let serial = speechSerial
        speaking = true
        spokenTextForBargeIn = clean
        speaker.speak(
            text: clean,
            locale: speechLocale,
            speed: voiceSpeed,
            engine: voiceEngineKind,
            onFinished: { [weak self] in
                Task { @MainActor in
                    guard let self, self.speechSerial == serial else { return }
                    self.handleSpeechFinished()
                }
            },
            onFailure: { [weak self] message in
                Task { @MainActor in
                    guard let self, self.speechSerial == serial else { return }
                    self.speaking = false
                    self.spokenTextForBargeIn = ""
                    self.speechError = L("语音播报失败：\(message)", "Speech playback failed: \(message)")
                    // A TTS failure must never break hands-free listening.
                    self.continueRealtimeIfNeeded()
                }
            }
        )
    }

    // MARK: - History

    func clearHistory() {
        sessions = []
        SettingsStore.clearHistory()
        MemoryStore.clear()
        memory = nil
    }

    // MARK: - Diagnostics & data wipe

    /// Build the diagnostics bundle text (version, system, permissions,
    /// settings without API keys, recent audit log; redacted in Private mode).
    func diagnosticsText() -> String {
        permissions.refresh()
        let snap = PermissionSnapshot(
            screenRecording: permissions.screenRecording,
            accessibility: permissions.accessibility,
            eventPosting: permissions.eventPosting,
            microphone: permissions.microphone,
            speechRecognition: permissions.speechRecognition,
            camera: permissions.camera
        )
        return Diagnostics.build(settings: settings, permissions: snap, audit: .shared,
                                 localVoiceInstalled: LocalVoice.installed)
    }

    @discardableResult
    func exportDiagnostics(to url: URL) -> Bool {
        let text = diagnosticsText()
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    /// Clear all local data: history, audit log (with rotation archives),
    /// settings (reset to defaults) and every API key stored in the Keychain.
    func wipeAllData() {
        engine.muteAudit()
        cameraSnapshotRun = false
        cameraNotice = nil
        camera.cancel()
        runTask?.cancel()
        runTask = nil
        activeRunID = UUID()
        cancelRealtimeResume()
        cancelConfirmTimeout()
        InputController.requestHumanTakeover()
        inputMonitor.stop()
        if pendingConfirm != nil { resolveConfirm(.deny) }
        pendingDriveUnlock = false
        overlay.clear()
        stopSpeaking()
        if speech.phase != .idle && speech.phase != .failed { speech.cancel() }
        speechPermissionIssue = nil
        hotkeyRecording = false
        // Silent cancellation: no late `.finished` callback should touch the
        // freshly reset state after a full wipe.
        engine.cancelSilently()

        currentRequestTitle = ""
        currentStartedAt = nil
        currentEngineStarted = false
        cameraSnapshotRun = false
        liveRawChunks = []
        isRunning = false
        rawModelOutput = ""
        estimatedTokens = 0
        steps = []
        answer = ""
        thinkingNote = ""
        lastError = nil
        activeSessionID = nil
        runState = .ready
        connection = .idle
        resetModelDiscovery()
        keyRevision += 1
        sessions = []
        memory = nil
        MemoryStore.clear()

        settings = AppSettings()
        SettingsStore.wipeAll()
        Loc.apply(settings.language)
    }

    func deleteSession(_ id: UUID) {
        sessions.removeAll { $0.id == id }
        SettingsStore.saveHistory(sessions)
    }

    func rerun(_ session: TaskRecord) {
        var s = settings
        if s.mode == .drive && !s.allowDrive { s.mode = .dryRun; settings = s }
        ask(session.title)
    }

    // MARK: - Onboarding

    func completeOnboarding() {
        var s = settings
        s.onboarded = true
        s.onboardResumeStep = nil
        settings = s
    }

    func rerunOnboarding() {
        var s = settings
        s.onboarded = false
        s.onboardResumeStep = nil
        settings = s
    }
}
