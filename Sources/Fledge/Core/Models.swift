import Foundation
import SwiftUI

// MARK: - Agent modes (mirrors the reference app's four modes)

enum AgentMode: String, Codable, CaseIterable, Identifiable, Hashable {
    case dryRun, background, drive, guide

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dryRun: return L("预演", "Dry run")
        case .background: return L("后台", "Background")
        case .drive: return L("驱动", "Drive")
        case .guide: return L("引导", "Guide")
        }
    }

    var detail: String {
        switch self {
        case .dryRun:
            return L("只演示要做什么，在你的屏幕上标出位置，不真正点击。最安全，默认模式。",
                     "Shows what it would do and marks the spot on your screen — no real clicks. Safest, and the default.")
        case .background:
            return L("通过系统辅助功能在后台操作目标应用，不移动你的鼠标指针。",
                     "Works inside the target app through Accessibility without moving your pointer.")
        case .drive:
            return L("直接接管真实鼠标和键盘。需在设置里单独开启，连按两次 Esc 随时急停。",
                     "Takes over the real mouse and keyboard. Must be enabled in Settings first; double-press Esc to stop instantly.")
        case .guide:
            return L("只解释、指给你看，从不执行任何操作。",
                     "Only explains and points things out — never performs any action.")
        }
    }

    var icon: String {
        switch self {
        case .dryRun: return "eye"
        case .background: return "square.on.square"
        case .drive: return "cursorarrow.rays"
        case .guide: return "sparkles"
        }
    }

    var tint: Color {
        switch self {
        case .dryRun: return Palette.blue
        case .background: return Palette.violet
        case .drive: return Palette.amber
        case .guide: return Palette.mint
        }
    }

    /// Whether this mode may move the real pointer / post system-wide input.
    var sendsInput: Bool { self == .drive }
    /// Whether this mode may press buttons or type at all.
    var acts: Bool { self == .background || self == .drive }
}

// MARK: - Providers & models

struct ModelOption: Identifiable, Codable, Hashable {
    var id: String
    var nameBi: Bi
    var vision: Bool = false
    var noteBi: Bi = Bi("", "")

    init(id: String, name: Bi, vision: Bool = false, note: Bi = Bi("", "")) {
        self.id = id
        self.nameBi = name
        self.vision = vision
        self.noteBi = note
    }

    var name: String { nameBi.text }
    var note: String { noteBi.text }
    var display: String { name.isEmpty ? id : "\(name) · \(id)" }
}

struct ProviderPreset: Identifiable, Hashable {
    let id: String
    let nameBi: Bi
    let monogramBi: Bi
    let taglineBi: Bi
    let baseURL: String
    let keyURL: String?
    let keyHintBi: Bi
    let models: [ModelOption]
    let defaultModel: String
    let requiresKey: Bool
    let isDemo: Bool
    let isCustom: Bool
    let regionBi: Bi
    let tint: Color

    init(id: String, name: Bi, monogram: Bi, tagline: Bi, baseURL: String, keyURL: String?,
         keyHint: Bi, models: [ModelOption], defaultModel: String, requiresKey: Bool,
         isDemo: Bool, isCustom: Bool, region: Bi, tint: Color) {
        self.id = id
        self.nameBi = name
        self.monogramBi = monogram
        self.taglineBi = tagline
        self.baseURL = baseURL
        self.keyURL = keyURL
        self.keyHintBi = keyHint
        self.models = models
        self.defaultModel = defaultModel
        self.requiresKey = requiresKey
        self.isDemo = isDemo
        self.isCustom = isCustom
        self.regionBi = region
        self.tint = tint
    }

    var name: String { nameBi.text }
    var monogram: String { monogramBi.text }
    var tagline: String { taglineBi.text }
    var keyHint: String { keyHintBi.text }
    var region: String { regionBi.text }

    var defaultModelOption: ModelOption {
        models.first(where: { $0.id == defaultModel }) ?? models.first ?? ModelOption(id: defaultModel, name: Bi(defaultModel, defaultModel))
    }
}

// MARK: - Activity records

enum StepStatus: String, Codable {
    case running, done, skipped, failed, stopped, waiting
}

enum StepKind: String, Codable {
    case click, type, press, scroll, open, wait, say, done, ask, plan, move, drag
}

/// Final result of a task. Stored semantically so history can be re-rendered
/// in the newly selected interface language at any time.
enum TaskOutcome: String, Codable {
    case done, stopped, failed

    var title: String {
        switch self {
        case .done: return L("完成", "Completed")
        case .stopped: return L("已停止", "Stopped")
        case .failed: return L("失败", "Failed")
        }
    }
}

struct StepRecord: Identifiable, Codable, Hashable {
    var id = UUID()
    var index: Int
    var raw: String
    var kind: StepKind
    var summary: String
    var detail: String = ""
    var status: StepStatus = .running
    var elapsedMs: Int = 0

    enum CodingKeys: String, CodingKey {
        case id, index, raw, kind, summary, detail, status, elapsedMs
    }

    init(id: UUID = UUID(), index: Int, raw: String, kind: StepKind, summary: String,
         detail: String = "", status: StepStatus = .running, elapsedMs: Int = 0) {
        self.id = id
        self.index = index
        self.raw = raw
        self.kind = kind
        self.summary = summary
        self.detail = detail
        self.status = status
        self.elapsedMs = elapsedMs
    }

    /// Tolerant decoding: steps saved by older versions may lack `detail`,
    /// `elapsedMs`, `status` or even `id`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
        raw = try c.decodeIfPresent(String.self, forKey: .raw) ?? ""
        kind = try c.decodeIfPresent(StepKind.self, forKey: .kind) ?? .plan
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        status = try c.decodeIfPresent(StepStatus.self, forKey: .status) ?? .done
        elapsedMs = try c.decodeIfPresent(Int.self, forKey: .elapsedMs) ?? 0
    }

    /// Summary re-derived from `raw` in the current language, so old steps
    /// switch language together with the rest of the interface.
    var displaySummary: String {
        if let cmd = CommandParser.parse(raw), cmd.kind != .unknown {
            return CommandParser.summary(for: cmd)
        }
        return summary
    }
}

struct TaskRecord: Identifiable, Codable {
    var id = UUID()
    var title: String
    var startedAt: Date
    var duration: TimeInterval
    var mode: AgentMode
    var modelLabel: String
    var answer: String
    var outcome: TaskOutcome
    var steps: [StepRecord]
    /// Full raw model output for this task, optionally shown folded in the
    /// console and history detail. Optional so older history JSON decodes.
    var rawModelOutput: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, startedAt, duration, mode, modelLabel, answer, outcome, steps, rawModelOutput
    }

    init(id: UUID = UUID(), title: String, startedAt: Date, duration: TimeInterval,
         mode: AgentMode, modelLabel: String, answer: String, outcome: TaskOutcome,
         steps: [StepRecord], rawModelOutput: String? = nil) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.duration = duration
        self.mode = mode
        self.modelLabel = modelLabel
        self.answer = answer
        self.outcome = outcome
        self.steps = steps
        self.rawModelOutput = rawModelOutput
    }

    /// Tolerant decoding: history saved before `rawModelOutput` existed (or
    /// with older step fields) still decodes.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date()
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        mode = try c.decodeIfPresent(AgentMode.self, forKey: .mode) ?? .dryRun
        modelLabel = try c.decodeIfPresent(String.self, forKey: .modelLabel) ?? ""
        answer = try c.decodeIfPresent(String.self, forKey: .answer) ?? ""
        outcome = try c.decodeIfPresent(TaskOutcome.self, forKey: .outcome) ?? .done
        steps = try c.decodeIfPresent([StepRecord].self, forKey: .steps) ?? []
        rawModelOutput = try c.decodeIfPresent(String.self, forKey: .rawModelOutput)
    }
}

// MARK: - Screen marker (companion overlay)

struct ScreenMarker: Identifiable, Equatable {
    let id = UUID()
    var point: CGPoint
    var label: String
    var style: Style

    enum Style { case dryRun, guide, confirm, done }
}

// MARK: - Chat

struct ChatTurn {
    var role: String
    var text: String
    var imageDataURL: String?
}

// MARK: - Resolved (effective) model configuration

struct ResolvedModel {
    var provider: ProviderPreset
    var modelId: String
    var modelName: String
    var baseURL: String
    var apiKey: String
    var vision: Bool
    var isDemo: Bool

    var label: String { "\(provider.name) · \(modelId)" }
    var endpointHost: String {
        URL(string: baseURL)?.host ?? baseURL
    }
}
