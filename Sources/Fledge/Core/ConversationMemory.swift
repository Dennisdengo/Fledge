import Foundation

// MARK: - Same-session context memory

/// One executed step kept in memory so a follow-up instruction can refer to
/// what the previous task actually did (human-readable summary, status and
/// short result). Raw command syntax is intentionally not kept so the memory
/// block never looks like something to execute again.
struct MemoryStep: Codable, Equatable {
    var summary: String
    var status: StepStatus
    var detail: String
}

/// A completed exchange in the current session: the user's instruction, the
/// assistant's final reply, the outcome/mode and the key steps executed.
struct MemoryTurn: Codable, Equatable {
    var prompt: String
    var reply: String
    var outcome: TaskOutcome
    var mode: AgentMode
    var at: Date
    var steps: [MemoryStep]
}

/// What the user prefers: derived from the live settings (interface language,
/// default mode, spoken replies) plus explicit preference statements made in
/// the conversation (e.g. “以后回答简短一点” / “from now on keep it short”).
struct MemoryPreferences: Codable, Equatable {
    /// Interface/response language: "zh" or "en".
    var language: String = "zh"
    var preferredMode: AgentMode = .dryRun
    var speakReplies: Bool = false
    /// Explicit preference notes stated by the user, oldest first (bounded).
    var notes: [String] = []
}

/// Everything carried across instructions within the same session: recent
/// dialogue, the last task's key state and the user's preferences. Bounded in
/// size so the injected context stays small, deterministic and token-cheap.
struct ConversationMemory: Codable, Equatable {
    static let maxTurns = 8
    static let maxNotes = 5
    static let maxStepsPerTask = 6
    static let maxPromptChars = 400
    static let maxReplyChars = 500
    static let maxStepChars = 120
    static let maxNoteChars = 140

    var sessionID: UUID = UUID()
    var startedAt: Date = Date()
    var updatedAt: Date = Date()
    /// Chronological (oldest first), trimmed to `maxTurns`.
    var turns: [MemoryTurn] = []
    /// Key state of the latest task (kept even after `turns` rolls over).
    var lastTask: MemoryTurn? = nil
    var preferences: MemoryPreferences = MemoryPreferences()

    /// Nothing worth injecting yet (default preferences alone don't count).
    var isEmpty: Bool {
        turns.isEmpty && lastTask == nil && preferences.notes.isEmpty
    }
}

/// Local-only persistence for the context memory blob (`fledge.memory.v1`).
/// Uses the same injectable defaults suite as `SettingsStore` so self-tests
/// stay isolated from the user's real data.
enum MemoryStore {
    static let key = "fledge.memory.v1"

    static var defaults: UserDefaults { SettingsStore.defaults }

    static func load() -> ConversationMemory? {
        guard let data = defaults.data(forKey: key),
              let memory = try? JSONDecoder().decode(ConversationMemory.self, from: data) else {
            return nil
        }
        return memory
    }

    static func save(_ memory: ConversationMemory?) {
        guard let memory else {
            defaults.removeObject(forKey: key)
            return
        }
        if let data = try? JSONEncoder().encode(memory) {
            defaults.set(data, forKey: key)
        }
    }

    static func clear() {
        defaults.removeObject(forKey: key)
    }
}

/// Pure, testable rules for updating the context memory after a task.
enum MemoryRecorder {

    static func truncated(_ text: String, _ limit: Int) -> String {
        let clean = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > limit else { return clean }
        return String(clean.prefix(max(1, limit - 1))) + "…"
    }

    private static let zhPreferenceCues = [
        "以后", "今后", "从现在起", "记住", "我喜欢", "我偏好", "我习惯", "每次都", "尽量简短", "简洁一点"
    ]
    private static let enPreferenceCues = [
        "from now on", "always ", "remember that", "remember:", "i prefer", "i like ",
        "i usually", "keep answers short", "keep it short", "be concise"
    ]

    /// Extracts an explicit preference statement from an instruction, if the
    /// user phrased one (e.g. “以后回答尽量简短”). Returns nil otherwise.
    static func explicitPreference(in prompt: String) -> String? {
        let lower = prompt.lowercased()
        let zhHit = zhPreferenceCues.contains { prompt.contains($0) }
        let enHit = enPreferenceCues.contains { lower.contains($0) }
        guard zhHit || enHit else { return nil }
        let note = truncated(prompt, ConversationMemory.maxNoteChars)
        return note.count >= 4 ? note : nil
    }

    /// Key executed steps of one task: success/failed/skipped actions with
    /// their human-readable summary and a short result, capped in count/size.
    static func steps(from records: [StepRecord]) -> [MemoryStep] {
        let actionable = records.filter { $0.kind != .say && $0.kind != .done && $0.kind != .ask }
        return actionable.suffix(ConversationMemory.maxStepsPerTask).map { record in
            MemoryStep(
                summary: truncated(record.displaySummary, ConversationMemory.maxStepChars),
                status: record.status,
                detail: truncated(record.detail, ConversationMemory.maxStepChars)
            )
        }
    }

    static func replyText(_ answer: String, outcome: TaskOutcome) -> String {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return truncated(trimmed, ConversationMemory.maxReplyChars) }
        return "[\(outcome.title)]"
    }

    /// Returns the memory after recording one finished task: appends the new
    /// exchange (bounded), refreshes the last-task state and updates
    /// preferences (live settings + any explicit preference in the prompt).
    static func updated(_ current: ConversationMemory?,
                        prompt: String,
                        reply: String,
                        outcome: TaskOutcome,
                        mode: AgentMode,
                        steps: [StepRecord],
                        language: String,
                        preferredMode: AgentMode,
                        speakReplies: Bool,
                        now: Date = Date()) -> ConversationMemory {
        var memory = current ?? ConversationMemory(sessionID: UUID(), startedAt: now, updatedAt: now)
        memory.updatedAt = now

        var prefs = memory.preferences
        prefs.language = language
        prefs.preferredMode = preferredMode
        prefs.speakReplies = speakReplies
        if let note = explicitPreference(in: prompt), !prefs.notes.contains(note) {
            prefs.notes.append(note)
            if prefs.notes.count > ConversationMemory.maxNotes {
                prefs.notes = Array(prefs.notes.suffix(ConversationMemory.maxNotes))
            }
        }
        memory.preferences = prefs

        let turn = MemoryTurn(
            prompt: truncated(prompt, ConversationMemory.maxPromptChars),
            reply: truncated(replyText(reply, outcome: outcome), ConversationMemory.maxReplyChars),
            outcome: outcome,
            mode: mode,
            at: now,
            steps: MemoryRecorder.steps(from: steps)
        )
        memory.turns.append(turn)
        if memory.turns.count > ConversationMemory.maxTurns {
            memory.turns = Array(memory.turns.suffix(ConversationMemory.maxTurns))
        }
        memory.lastTask = turn
        return memory
    }
}
