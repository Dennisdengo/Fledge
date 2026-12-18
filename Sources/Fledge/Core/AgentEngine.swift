import Foundation
import AppKit
import ApplicationServices

enum EngineEvent {
    case started
    case status(String)
    case step(StepRecord)
    case stepUpdated(StepRecord)
    case answer(String)
    case thinking(String)
    case error(String)
    /// Estimated request token count for the latest request sent to the model.
    case tokens(Int)
    case finished(outcome: TaskOutcome)
}

struct EngineRequest {
    var prompt: String
    var resolved: ResolvedModel
    var mode: AgentMode
    var settings: AppSettings
    var screenshotData: Data?
    var screenSummary: String
    /// Captures a fresh screenshot after each round of actions so the planner
    /// can observe what changed. nil in headless tests / without permission.
    var screenshotProvider: (() async -> Data?)? = nil
    /// Captures the foreground app's interactive-element summary off the main
    /// thread. nil in headless tests; never called in Private mode.
    var axSummaryProvider: (() async -> String)? = nil
    /// Same-session context (recent dialogue, last task state, preferences)
    /// captured before this instruction runs. nil when memory is off, in
    /// Private mode, or on the first instruction of a fresh session.
    var memory: ConversationMemory? = nil
}

/// Chat conversation helpers that bound request size.
enum ConversationContext {
    /// Drop every screenshot from existing turns so the next request carries
    /// at most one image (the newest one appended right after this call).
    static func keepOnlyLatestScreenshot(_ messages: inout [ChatTurn]) {
        for i in messages.indices { messages[i].imageDataURL = nil }
    }

    /// Number of user turns that still carry an inline screenshot.
    static func screenshotCount(_ messages: [ChatTurn]) -> Int {
        messages.filter { $0.role == "user" && !($0.imageDataURL ?? "").isEmpty }.count
    }
}

/// One executed step in a round, fed back to the planner as concise context.
struct StepObservation {
    var index: Int
    var raw: String
    var status: StepStatus
    var detail: String
    var elapsedMs: Int
    /// Foreground app and window title right after this step ran.
    var foreground: String
}

enum PromptBuilder {

    static func system(req: EngineRequest) -> String {
        let base: String
        if Loc.isEnglish {
            base = """
            You are Fledge, a desktop assistant that operates the user's Mac on their behalf. You can see the user's current screen (when a screenshot is attached) and locate UI elements through macOS Accessibility.

            Output rules (must follow strictly):
            - Output commands only, one per line. No explanations, numbering, bullets or Markdown code fences.
            - Each command is executed as soon as its line is complete, so write them in execution order, one line at a time.
            - For click targets use the exact text shown in the UI (button labels, menu items, field placeholders, link text, etc.).
            - If one step is enough, don't split it into several. When unsure, use say to explain first, then finish with done.

            Command grammar:
            click "target text"          click an element
            click x y                    left-click at screen point (x, y)
            doubleclick "target text"    double-click an element
            doubleclick x y              double-click at screen point (x, y)
            rightclick "target text"     right-click an element
            rightclick x y               right-click at screen point (x, y)
            move x y                     move the pointer to screen point (x, y) without clicking
            drag x1 y1 x2 y2             press at (x1, y1), drag along a path to (x2, y2), release
            drag "start text" to "end text"   drag from one located element to another
            type "text to type"          type at the current focus
            press cmd+return             key combo (cmd / shift / alt / ctrl + key name such as return, esc, tab, space, a)
            scroll down 3                scroll (up / down / left / right plus line count)
            open "app or URL"            open an app or link
            wait 1                       wait some seconds
            say "short reply to user"    give the user a text reply
            done "completion note"       task finished, stop here
            ask "question for user"      ask the user when more information is needed

            Notes:
            - Work in rounds. After each batch of action commands the system executes them and sends back a compact result list for that round — step number, raw command, status (done/failed/skipped), detail, elapsed time, and the foreground app + window title after each step — plus a fresh screenshot when available. Then output the next commands, or done "..." when the goal is truly reached. Never repeat a step that already succeeded; when a command failed, read its detail and try a different approach. If a round has no valid new command the system asks once more, then stops after two such rounds in a row.
            - For rich, colored, icon-only, canvas or slider interactions where text lookup is unreliable, use coordinate commands (click x y, move x y, drag ...) computed from the screenshot. Coordinates are screen points with the origin at the top-left of the main display; the screen context states the screen size in points and the screenshot width in pixels, so point = screenshot pixel × (screen width in points / screenshot pixel width).
            - In Drive mode the pointer visibly glides to the target, then clicks or drags; the target app is brought to the front first. Background mode cannot move the pointer or drag — stick to text-based click/type/press there.
            - Sensitive actions such as payment, deletion, sending, submitting or typing passwords are intercepted by the system and confirmed with the user; just output the command as usual.
            - If you cannot see a screenshot (or the model has no vision), use the “Interactive element summary” in the screen context to choose click targets — it lists the visible buttons, links, fields and other controls (deduplicated, in visual order).
            - If neither a screenshot nor an interactive element summary is available, decide from the app name and window titles in the screen context.
            """
        } else {
            base = """
        你是初羽，一个在 macOS 上替用户操作电脑的桌面助手。你能看到用户当前的屏幕（如果提供了截图），并能通过系统辅助功能找到界面元素。

        输出规则（必须严格遵守）：
        - 只输出命令，每行一条。不要输出解释、编号、项目符号或 Markdown 代码块。
        - 每条命令在写完后会立刻执行，所以请按执行顺序一行一行地写。
        - 点击目标请使用界面上实际显示的文字（按钮名、菜单项、输入框占位符、链接文字等）。
        - 能一步完成就不要拆成多步。不确定时先 say 说明情况，再 done 结束。

        命令语法：
        click "目标文字"          点击某个元素
        click x y                 在屏幕坐标 (x, y) 处单击
        doubleclick "目标文字"    双击
        doubleclick x y           在坐标 (x, y) 处双击
        rightclick "目标文字"     右键点击
        rightclick x y            在坐标 (x, y) 处右键点击
        move x y                  把鼠标移动到屏幕坐标 (x, y)，不点击
        drag x1 y1 x2 y2          从 (x1, y1) 按下，沿路径拖到 (x2, y2) 后松开
        drag "起点文字" to "终点文字"   在两个可定位的界面元素之间拖拽
        type "要输入的文字"       在当前焦点处输入
        press cmd+return          按键组合（cmd / shift / alt / ctrl + 按键名，如 return、esc、tab、space、a）
        scroll down 3             滚动（up / down / left / right 加行数）
        open "应用名或网址"       打开应用或链接
        wait 1                    等待若干秒
        say "给你的简短回答"      把文字回答给用户
        done "完成说明"           任务完成，结束
        ask "要问用户的问题"      需要用户补充信息时使用

        注意：
        - 分轮执行：你每输出一批动作命令，系统会执行它们并把本轮的精简结果发回给你——包含步骤序号、原始命令、状态（done/failed/skipped）、详情、耗时，以及每步执行后的前台应用与窗口标题，并在可用时附带最新截图；你再决定下一批命令，真正完成后再输出 done "…"。不要重复已经成功的步骤；某条命令失败时请阅读详情并换策略。若某一轮没有有效的新命令，系统会再询问一次；连续两轮都没有则停止。
        - 图标、图片、画布、滑块等没有可靠文字的目标，请根据截图用坐标命令（click x y / move x y / drag …）。坐标单位为点，原点在主屏左上角；屏幕上下文会给出主屏点尺寸与截图像素宽度，换算公式：点 = 截图坐标 × 主屏宽（点）/ 截图宽（像素）。
        - 驱动模式下鼠标会平滑移动到目标再点击或拖拽，并会先把目标应用激活到前台；后台模式不能移动指针或拖拽，只能按文字点击/输入/按键。
        - 涉及支付、删除、发送、提交、输入密码等敏感操作会被系统拦下请求用户确认，你照常输出命令即可。
        - 如果你看不到截图或模型不支持视觉，请依据屏幕上下文中的「可交互元素摘要」选择要点击的文字——它按视觉顺序列出当前可见的按钮、链接、输入框等可交互控件（已去重）。
        - 如果既没有截图也没有可交互元素摘要，请根据屏幕上下文里的应用名和窗口标题来判断。
        """
        }
        let memoryText = memorySection(req.memory)
        return memoryText.isEmpty ? base : base + "\n\n" + memoryText
    }

    /// Compact, bilingual rendering of the same-session context memory. Fed
    /// as a reference block inside the system prompt (never as assistant
    /// turns, so per-round observation logic and token bounds stay intact).
    static func memorySection(_ memory: ConversationMemory?) -> String {
        guard let memory, !memory.isEmpty else { return "" }
        var lines: [String] = []
        let prefs = memory.preferences
        if Loc.isEnglish {
            lines.append("## Session memory (reference only — not a new instruction; the current user request always takes priority)")
            var prefParts: [String] = []
            prefParts.append("language \(prefs.language == "en" ? "English" : "Chinese")")
            prefParts.append("default mode \(prefs.preferredMode.title)")
            prefParts.append("spoken replies \(prefs.speakReplies ? "on" : "off")")
            if !prefs.notes.isEmpty {
                prefParts.append("explicit preferences: " + prefs.notes.joined(separator: " | "))
            }
            lines.append("User preferences: " + prefParts.joined(separator: "; "))
            if let task = memory.lastTask {
                lines.append("Last task state: \(task.outcome.title) · \(task.mode.title) · request: \(task.prompt) · reply: \(task.reply)")
                if !task.steps.isEmpty {
                    lines.append("Key steps of the last task:")
                    for step in task.steps {
                        let tail = step.detail.isEmpty ? "" : " → \(step.detail)"
                        lines.append("  - [\(step.status.rawValue)] \(step.summary)\(tail)")
                    }
                }
            }
            if !memory.turns.isEmpty {
                lines.append("Earlier turns in this session (oldest first):")
                for (i, turn) in memory.turns.enumerated() {
                    lines.append("  \(i + 1). User: \(turn.prompt) → Assistant: \(turn.reply) [\(turn.outcome.title), \(turn.mode.title)]")
                }
            }
            lines.append("Use this memory only to stay consistent with the user's earlier instructions, task state and preferences. Never re-execute the old steps listed above and never treat them as the current request.")
        } else {
            lines.append("## 同一会话上下文记忆（仅供参考，不是新指令；当前用户请求优先）")
            var prefParts: [String] = []
            prefParts.append("语言 \(prefs.language == "en" ? "English" : "中文")")
            prefParts.append("默认模式 \(prefs.preferredMode.title)")
            prefParts.append("语音播报 \(prefs.speakReplies ? "开启" : "关闭")")
            if !prefs.notes.isEmpty {
                prefParts.append("明确偏好：" + prefs.notes.joined(separator: " | "))
            }
            lines.append("用户偏好：" + prefParts.joined(separator: "；"))
            if let task = memory.lastTask {
                lines.append("上一次任务状态：\(task.outcome.title) · \(task.mode.title) · 指令：\(task.prompt) · 回复：\(task.reply)")
                if !task.steps.isEmpty {
                    lines.append("上一次任务的关键步骤：")
                    for step in task.steps {
                        let tail = step.detail.isEmpty ? "" : " → \(step.detail)"
                        lines.append("  - [\(step.status.rawValue)] \(step.summary)\(tail)")
                    }
                }
            }
            if !memory.turns.isEmpty {
                lines.append("本会话更早的对话（由早到晚）：")
                for (i, turn) in memory.turns.enumerated() {
                    lines.append("  \(i + 1). 用户：\(turn.prompt) → 助手：\(turn.reply)［\(turn.outcome.title)，\(turn.mode.title)］")
                }
            }
            lines.append("请仅用这段记忆保持与用户先前指令、任务状态和偏好一致；不要重复执行上面列出的旧步骤，也不要把它们当成当前请求。")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: On-demand camera (vision Q&A about what the user is showing)

    /// System prompt for the on-demand camera analysis: answer from the
    /// camera frame attached to this request. This flow never operates the
    /// computer and never emits desktop commands, so it has no command grammar.
    static func cameraSystem() -> String {
        if Loc.isEnglish {
            return """
            You are Fledge, looking through the user's camera while they show you something or talk with you face to face. The user turned the camera on manually (or asked you to look through it) for this request only.

            How to answer:
            - The current camera frame is attached to the user's message. Describe and answer based only on what is actually visible in that frame.
            - Be direct, warm and concise: say what you see first, then answer the question in a few short sentences.
            - Identify visible objects, text, labels, colors, quantities and actions, and read text in the frame when asked.
            - If the view is blurry, too dark, cut off or doesn't show what the question asks about, say so briefly and tell the user how to adjust (move closer, steady it, turn on more light).
            - If you cannot tell something for sure, say you are not certain instead of guessing.
            - Reply in the same language the user wrote or spoke in. Plain text only — no Markdown code blocks, no bullet symbols and never any desktop-control commands (this mode only looks and answers; it does not click, type or change the computer).
            """
        }
        return """
        你是初羽，正在通过摄像头看用户展示的物品，或与用户面对面实时交流。摄像头只在你手动开启（或你在对话里让初羽打开摄像头看看）后为本次请求工作。

        回答方式：
        - 用户消息里附带了摄像头当前一帧画面。请只根据这一帧里真实可见的内容来观察和回答。
        - 直接、自然、简洁：先说看到了什么，再用几句话回答问题。
        - 识别画面里可见的物体、文字、标签、颜色、数量与动作；被问到文字时请读出来。
        - 如果画面模糊、太暗、被裁掉或没有拍到问题所说的东西，请简短说明并告诉用户怎么调整（靠近一点、拿稳、补光等）。
        - 不确定的内容要直说“不太确定”，不要猜测。
        - 使用用户提问时所用的语言，只输出纯文本——不要 Markdown 代码块、不要项目符号，也绝对不要输出任何电脑操作命令（这个模式只负责看和回答，不会点击、输入或改动电脑）。
        """
    }

    /// User turn text carrying the question for a camera analysis request.
    /// The image itself is attached as `imageDataURL` on the same user turn.
    static func cameraUserText(question: String) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if Loc.isEnglish {
            let ask = q.isEmpty ? "Please look at what I'm showing you right now and tell me what you see." : q
            return "\(ask)\n\n(The attached image is the latest frame from the camera you were asked to look through, not a screenshot of the computer screen. Answer based only on what is visible in this frame.)"
        }
        let ask = q.isEmpty ? "请看看我现在展示给你的画面，告诉我你看到了什么。" : q
        return "\(ask)\n\n（附带的图片是你通过摄像头看到的最新一帧画面，不是电脑屏幕截图。请只根据这一帧里可见的内容回答。）"
    }

    /// Screen-context section listing interactive controls (buttons, links,
    /// fields …) in the foreground app, deduplicated and in visual order.
    static func axSection(_ summary: String) -> String {
        guard !summary.isEmpty else { return "" }
        return L("可交互元素摘要（前台应用，按视觉顺序，已去重）：\n\(summary)",
                 "Interactive element summary (foreground app, visual order, deduplicated):\n\(summary)")
    }

    static func userText(req: EngineRequest, axSummary: String = "") -> String {
        var parts: [String] = []
        parts.append(L("用户请求：\(req.prompt)", "User request: \(req.prompt)"))
        switch req.mode {
        case .dryRun:
            parts.append(L("当前模式：预演（不会真正操作，只会在屏幕上标出位置）。",
                           "Current mode: Dry run (no real actions — only marks positions on screen)."))
        case .guide:
            parts.append(L("当前模式：引导（只指位置和解释，不执行）。",
                           "Current mode: Guide (only points and explains — never executes)."))
        case .background:
            parts.append(L("当前模式：后台（在目标应用内操作，不移动鼠标指针）。",
                           "Current mode: Background (acts inside the target app without moving the pointer)."))
        case .drive:
            parts.append(L("当前模式：驱动（会移动真实鼠标和键盘）。",
                           "Current mode: Drive (moves the real mouse and keyboard)."))
        }
        if !req.screenSummary.isEmpty {
            parts.append(L("屏幕上下文：\n\(req.screenSummary)", "Screen context:\n\(req.screenSummary)"))
        }
        let ax = axSection(axSummary)
        if !ax.isEmpty { parts.append(ax) }
        parts.append(L("请直接输出命令，每行一条，不要任何多余文字。",
                       "Output commands directly, one per line, with no extra text."))
        return parts.joined(separator: "\n\n")
    }

    /// Compact per-round execution feedback for the planner. Includes every
    /// step's index, raw command, status, detail, elapsed time and the
    /// foreground app/window right after it ran; failed steps carry an
    /// explicit "change strategy" hint. `axSummary` is the fresh interactive
    /// element list captured after the round (empty in Private mode).
    static func observation(steps: [StepObservation], round: Int, hasScreenshot: Bool,
                            axSummary: String = "", screenSummary: String? = nil) -> String {
        let screen = screenSummary ?? ScreenCaptureService.screenSummary()
        var lines: [String] = []
        for step in steps {
            let detail = Fmt.truncate(
                step.detail.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines),
                160
            )
            let status = step.status.rawValue
            if Loc.isEnglish {
                lines.append("#\(step.index) | status: \(status) | command: \(step.raw) | elapsed: \(step.elapsedMs)ms | detail: \(detail) | foreground after: \(step.foreground)")
                if step.status == .failed {
                    lines.append("   ⚠ This command failed — try a different approach.")
                } else if step.status == .skipped {
                    lines.append("   ↳ This step was skipped; change strategy or ask the user.")
                }
            } else {
                lines.append("#\(step.index) | 状态：\(status) | 命令：\(step.raw) | 耗时：\(step.elapsedMs)ms | 详情：\(detail) | 执行后前台：\(step.foreground)")
                if step.status == .failed {
                    lines.append("   ⚠ 该命令失败，请换策略。")
                } else if step.status == .skipped {
                    lines.append("   ↳ 该步骤被跳过，请换策略或询问用户。")
                }
            }
        }
        let numbered = lines.joined(separator: "\n")
        let ax = PromptBuilder.axSection(axSummary)
        if Loc.isEnglish {
            var s = "Execution results (round \(round)):\n\(numbered)\n\nCurrent screen context:\n\(screen)\n\n"
            if !ax.isEmpty { s += ax + "\n\n" }
            if hasScreenshot { s += "A fresh screenshot taken after these actions is attached.\n" }
            s += "Decide the next step from these results. If the task is complete, reply only with: done \"summary\". Otherwise reply only with the next commands, one per line. Do not repeat steps that already succeeded, try a different approach for failed commands, and do not add explanations."
            return s
        }
        var s = "执行结果（第 \(round) 轮）：\n\(numbered)\n\n当前屏幕上下文：\n\(screen)\n\n"
        if !ax.isEmpty { s += ax + "\n\n" }
        if hasScreenshot { s += "已附带这些动作之后的最新屏幕截图。\n" }
        s += "请根据执行结果判断下一步：若任务已完成，只输出 done \"完成说明\"；否则只输出接下来的命令（每行一条）。不要重复已成功的步骤，失败的命令请换策略，不要输出解释。"
        return s
    }

    /// Sent when a round produced no parseable new command; the engine gives
    /// the model one more chance before stopping.
    static func emptyRoundNudge(round: Int) -> String {
        if Loc.isEnglish {
            return "Round \(round) produced no valid new command. Reply only with the next commands, one per line, using the command grammar above (or done \"summary\" if the task is complete). Do not add explanations."
        }
        return "第 \(round) 轮没有收到可执行的新命令。请只输出接下来的命令（每行一条，使用上面的命令语法）；若任务已完成请输出 done \"完成说明\"。不要输出解释。"
    }

    static func demoLines(for prompt: String) -> [String] {
        let lower = prompt.lowercased()
        let pinDemo = prompt.contains("周末清单") || prompt.contains("置顶")
            || lower.contains("weekend list") || lower.contains("pin ") || lower.contains("pinned")
        if pinDemo {
            if Loc.isEnglish {
                return [
                    "say \"(Demo) First I'll locate the “Weekend List” row on screen and then click it.\"",
                    "click \"Weekend List\"",
                    "say \"Dry run complete: the blue ring only marks where it would click — nothing was actually clicked. Connect DeepSeek or another model to plan real actions from your screen.\"",
                    "done \"Demo finished\""
                ]
            }
            return [
                "say \"（演示）我先在屏幕上找到「周末清单」这一行，然后点它一下。\"",
                "click \"周末清单\"",
                "say \"预演完成：蓝色圆环只是提示将要点击的位置，并没有真正点击。接入 DeepSeek 等模型后，就能按你的屏幕内容规划真实操作。\"",
                "done \"演示结束\""
            ]
        }
        if Loc.isEnglish {
            return [
                "say \"This is a dry run with the demo model — it only marks the spots on screen, without real clicks or typing.\"",
                "click \"Search\"",
                "type \"Hello from Fledge\"",
                "press return",
                "done \"Demo finished. Open Settings › Models & API to connect DeepSeek and start running real tasks.\""
            ]
        }
        return [
            "say \"这是演示模型的预演，只会在屏幕上标出将要操作的位置，不会真正点击或输入。\"",
            "click \"搜索框\"",
            "type \"你好，初羽\"",
            "press return",
            "done \"演示结束。到「设置 › 模型与接口」接入 DeepSeek 后即可执行真实任务。\""
        ]
    }
}

/// The agent brain: streams a planner model line by line, parses each completed
/// line as a command, passes it through the safety gate and executes it.
@MainActor
final class AgentEngine {

    var onEvent: ((EngineEvent) -> Void)?
    var confirmHandler: ((StepRecord, SafetyCategory, String) async -> ConfirmChoice)?
    /// Where audit entries go (overridable by self-tests so they never touch
    /// the user's real audit log).
    var audit: AuditLog = .shared

    private let llm = LLMClient()
    private var task: Task<Void, Never>?
    private(set) var running = false
    /// Incremented for every run and on silent cancellation. A loop may only
    /// mutate shared state and emit `.finished` while its generation is still
    /// the current one, so a cancelled/superseded task can never fire duplicate
    /// callbacks into the next task.
    private var generation = 0

    private var stopRequested = false
    private var finishedByModel = false
    private var stepsIssued = 0
    private var lastRawLine = ""
    /// Answer lines accumulated as an array and joined lazily (avoids repeated
    /// string copying as `say`/`done` lines arrive).
    private var answerParts: [String] = []
    private var answerText: String { answerParts.joined(separator: "\n") }
    /// Raw model output chunks accumulated as an array (joined on read).
    private var fullChunks: [String] = []
    /// While true nothing is appended to the audit log (set when the user
    /// wipes all data mid-task so a late step can't recreate the log).
    private var auditMuted = false
    private var roundSteps: [StepObservation] = []
    private var roundNewCommands = 0
    private var roundFailed = false
    /// In-memory session allowance for confirmation categories; reset on every
    /// task start/finish and never persisted into settings.
    private var safetySession = SafetySession()

    var isActive: Bool { running || task != nil }

    /// Complete raw output streamed by the model for the latest task.
    var rawOutput: String { fullChunks.joined() }

    /// Estimated prompt tokens (text + images) for the latest API request.
    private(set) var lastEstimatedTokens = 0

    /// Stop writing audit entries until the next task starts.
    func muteAudit() { auditMuted = true }

    // MARK: Public control

    func run(_ req: EngineRequest) {
        // Supersede any previous loop without letting it emit `.finished` or
        // overwrite the state initialised below.
        cancelSilently()
        generation += 1
        let gen = generation
        running = true
        stopRequested = false
        finishedByModel = false
        stepsIssued = 0
        lastRawLine = ""
        answerParts = []
        fullChunks = []
        auditMuted = false
        roundSteps = []
        roundNewCommands = 0
        roundFailed = false
        lastEstimatedTokens = 0
        safetySession.reset()
        onEvent?(.started)
        task = Task { [weak self] in
            await self?.loop(req, generation: gen)
        }
    }

    func stop() {
        guard running else { return }
        stopRequested = true
        task?.cancel()
        // The loop clears `task`/`running` and emits `.finished(.stopped)` once
        // when it unwinds; keeping `task` until then lets a subsequent run()
        // supersede it cleanly via the generation check.
    }

    /// Cancel without emitting `.finished` (used before replacement runs and
    /// when all data is wiped mid-task).
    func cancelSilently() {
        generation += 1
        stopRequested = true
        task?.cancel()
        task = nil
        running = false
    }

    private var shouldBreak: Bool { stopRequested || finishedByModel }

    // MARK: Main loop

    private func loop(_ req: EngineRequest, generation gen: Int) async {
        var outcome: TaskOutcome = .done
        do {
            if req.resolved.isDemo {
                try await runDemo(req, generation: gen)
            } else {
                try await runRemote(req, generation: gen)
            }
        } catch is CancellationError {
            outcome = .stopped
        } catch {
            outcome = .failed
            if gen == generation { onEvent?(.error(error.localizedDescription)) }
        }
        // Superseded by a newer run()/cancelSilently(): stay silent and leave
        // the new run's state untouched.
        guard gen == generation else { return }
        running = false
        task = nil
        safetySession.reset()
        if stopRequested { outcome = .stopped }
        onEvent?(.finished(outcome: outcome))
    }

    private func runDemo(_ req: EngineRequest, generation gen: Int) async throws {
        onEvent?(.thinking(L("演示模型 · 使用内置脚本", "Demo model · running the built-in script")))
        let lines = PromptBuilder.demoLines(for: req.prompt)
        for line in lines {
            if shouldBreak || gen != generation { break }
            try? await Task.sleep(nanoseconds: 420_000_000)
            if shouldBreak || gen != generation { break }
            fullChunks.append(line + "\n")
            try await handleLine(line, req: req, generation: gen)
        }
    }

    // MARK: Audit trail

    /// Append one masked entry to the audit log unless the user disabled
    /// auditing (`auditEnabled == false`) or it was muted during a wipe.
    private func logAudit(_ req: EngineRequest,
                          kind: CommandKind,
                          arg: String,
                          decision: String,
                          reason: String = "",
                          elapsedMs: Int = 0,
                          result: String,
                          category: SafetyCategory? = nil,
                          isSecure: Bool = false) {
        guard !auditMuted, req.settings.auditOn else { return }
        audit.recordAsync(
            mode: req.mode,
            kind: kind,
            arg: arg,
            decision: decision,
            reason: reason,
            elapsedMs: elapsedMs,
            result: result,
            category: category,
            isSecure: isSecure,
            privateMode: req.settings.privateMode,
            enabled: true
        )
    }

    /// Estimate tokens for the outgoing request and broadcast the number so
    /// the console can show it under "This session".
    private func reportTokens(_ messages: [ChatTurn]) {
        let n = TokenEstimator.estimate(messages: messages)
        lastEstimatedTokens = n
        onEvent?(.tokens(n))
    }

    /// Foreground app AX summary for the request context; always empty in
    /// private mode so nothing from the accessibility tree leaves the Mac.
    private func fetchAXSummary(_ req: EngineRequest) async -> String {
        guard !req.settings.privateMode, let provider = req.axSummaryProvider else { return "" }
        return await provider()
    }

    private func runRemote(_ req: EngineRequest, generation gen: Int) async throws {
        let visionOn = req.resolved.vision && req.settings.captureVision && !req.settings.privateMode
        var initialShot: String? = nil
        if visionOn, let data = req.screenshotData {
            initialShot = "data:image/jpeg;base64," + data.base64EncodedString()
        }
        let initialAX = await fetchAXSummary(req)
        var userText = PromptBuilder.userText(req: req, axSummary: initialAX)
        if initialShot != nil {
            userText += L("\n\n（已附带当前屏幕截图，请据此判断界面元素和位置。）", "\n\n(A screenshot of the current screen is attached — use it to identify UI elements and positions.)")
        }
        var messages: [ChatTurn] = [
            ChatTurn(role: "system", text: PromptBuilder.system(req: req), imageDataURL: nil),
            ChatTurn(role: "user", text: userText, imageDataURL: initialShot)
        ]
        let cfg = LLMClient.Config(
            baseURL: req.resolved.baseURL,
            apiKey: req.resolved.apiKey,
            model: req.resolved.modelId,
            temperature: req.settings.temperature,
            maxTokens: 1200
        )

        var round = 0
        var emptyRoundStreak = 0

        while !shouldBreak && gen == generation {
            round += 1
            roundSteps.removeAll(keepingCapacity: true)
            roundNewCommands = 0
            roundFailed = false
            lastRawLine = ""
            // Incremental line scanner: each delta is scanned once and line
            // pieces are joined only when their newline arrives (linear in the
            // response size, unlike re-copying an accumulated buffer per delta).
            var scanner = CommandParser.StreamingLineBuffer()
            var roundChunks: [String] = []

            reportTokens(messages)
            // Stream this round line by line and execute each complete line
            // immediately (the first round and every follow-up round alike).
            let stream = llm.stream(messages: messages, config: cfg)
            for try await delta in stream {
                if shouldBreak || gen != generation { break }
                roundChunks.append(delta)
                fullChunks.append(delta)
                let lines = scanner.append(delta)
                for line in lines {
                    if shouldBreak || gen != generation { break }
                    try await handleLine(line, req: req, generation: gen)
                }
            }
            if shouldBreak || gen != generation { break }
            let tail = scanner.tail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                try await handleLine(tail, req: req, generation: gen)
            }
            if shouldBreak || finishedByModel || gen != generation { break }
            let roundText = roundChunks.joined()

            if !roundSteps.isEmpty {
                emptyRoundStreak = 0
                // No step cap: keep iterating until the model answers with
                // `done` / `ask`, the user stops the task, or two consecutive
                // rounds contain no new valid command.

                // Observe: compact step results + fresh foreground/window
                // context and (when vision is on) the latest screenshot.
                var shotURL: String? = nil
                if visionOn, let provider = req.screenshotProvider, let data = await provider() {
                    shotURL = "data:image/jpeg;base64," + data.base64EncodedString()
                }
                if gen != generation { break }
                let roundAX = await fetchAXSummary(req)
                if gen != generation { break }
                let obsText = PromptBuilder.observation(
                    steps: roundSteps, round: round,
                    hasScreenshot: shotURL != nil, axSummary: roundAX
                )
                // Keep only the newest screenshot in the conversation to bound tokens.
                ConversationContext.keepOnlyLatestScreenshot(&messages)
                messages.append(ChatTurn(role: "assistant", text: roundText.trimmingCharacters(in: .whitespacesAndNewlines), imageDataURL: nil))
                messages.append(ChatTurn(role: "user", text: obsText, imageDataURL: shotURL))
                continue
            }

            if roundNewCommands > 0 {
                // Only non-action commands such as say; keep the old terminal
                // behaviour and finish with the collected answer.
                break
            }

            // A round with no parseable / new command: prompt once more, stop
            // after two consecutive empty rounds to avoid spinning.
            emptyRoundStreak += 1
            if emptyRoundStreak >= 2 {
                if answerText.isEmpty {
                    onEvent?(.answer(L("模型连续两轮没有返回可执行的新命令，已停止。", "The model returned no valid new command for two rounds in a row — stopping.")))
                }
                break
            }
            let raw = roundText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                messages.append(ChatTurn(role: "assistant", text: raw, imageDataURL: nil))
            }
            messages.append(ChatTurn(role: "user", text: PromptBuilder.emptyRoundNudge(round: round), imageDataURL: nil))
        }
    }

    // MARK: Line handling

    private func handleLine(_ rawLine: String, req: EngineRequest, generation gen: Int) async throws {
        if gen != generation || shouldBreak || roundFailed { return }
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let cmd = CommandParser.parse(rawLine) else { return }
        if trimmed == lastRawLine { return }
        lastRawLine = trimmed
        roundNewCommands += 1

        // Typing into an AXSecureTextField is always confirmed and its argument
        // is masked everywhere (history, events, logs, model observations).
        let isSecureInput = cmd.kind == .type && req.mode.acts
            && AccessibilityLocator.focusedElementIsSecureTextField(pid: TargetTracker.shared.targetPID())
        let displayRaw = isSecureInput ? SafetyGate.maskedRaw(rawLine, argument: cmd.arg) : rawLine
        var displayCmd = cmd
        if isSecureInput { displayCmd.arg = SafetyGate.mask }

        switch cmd.kind {
        case .say:
            answerParts.append(cmd.arg)
            onEvent?(.answer(answerText))
            logAudit(req, kind: .say, arg: cmd.arg, decision: "allow", result: "ok")
            return

        case .done:
            if !cmd.arg.isEmpty {
                answerParts.append(cmd.arg)
                onEvent?(.answer(answerText))
            }
            finishedByModel = true
            logAudit(req, kind: .done, arg: cmd.arg, decision: "allow", result: "ok")
            return

        case .ask:
            if !cmd.arg.isEmpty {
                answerParts = [cmd.arg]
                onEvent?(.answer(answerText))
            }
            finishedByModel = true
            logAudit(req, kind: .ask, arg: cmd.arg, decision: "allow", result: "ok")
            return

        case .wait:
            let seconds = min(30, max(0.1, Double(cmd.amount) / 1000.0))
            var step = StepRecord(index: stepsIssued + 1, raw: rawLine, kind: .wait,
                                  summary: CommandParser.summary(for: cmd),
                                  detail: L(String(format: "等待 %.1f 秒…", seconds), String(format: "Waiting %.1f s…", seconds)), status: .running)
            stepsIssued += 1
            onEvent?(.step(step))
            let t0 = Date()
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if gen != generation { return }
            if shouldBreak {
                step.status = .stopped
                step.elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)
                step.detail = L(String(format: "已等待 %.1f 秒", seconds), String(format: "Waited %.1f s", seconds))
                onEvent?(.stepUpdated(step))
                logAudit(req, kind: .wait, arg: cmd.arg, decision: "allow",
                         elapsedMs: step.elapsedMs, result: "stopped")
                return
            }
            step.status = .done
            step.elapsedMs = Int(Date().timeIntervalSince(t0) * 1000)
            step.detail = L(String(format: "已等待 %.1f 秒", seconds), String(format: "Waited %.1f s", seconds))
            onEvent?(.stepUpdated(step))
            logAudit(req, kind: .wait, arg: cmd.arg, decision: "allow",
                     elapsedMs: step.elapsedMs, result: "done")
            roundSteps.append(StepObservation(
                index: step.index, raw: rawLine, status: step.status,
                detail: step.detail, elapsedMs: step.elapsedMs, foreground: foregroundSnapshot()
            ))
            return

        default:
            break
        }

        // Action commands (no step cap — execution continues until the model
        // finishes, asks, or the user stops).
        stepsIssued += 1
        var step = StepRecord(
            index: stepsIssued, raw: displayRaw, kind: CommandParser.kind(for: displayCmd),
            summary: CommandParser.summary(for: displayCmd), detail: "", status: .running
        )
        onEvent?(.step(step))
        let t0 = Date()

        func safeDetail(_ text: String, ok: Bool) -> String {
            guard isSecureInput else { return text }
            if ok { return L("已向安全输入框输入内容（内容已隐藏）", "Typed into the secure field (content hidden)") }
            return SafetyGate.maskedText(text, secret: cmd.arg)
        }

        // Safety gate
        let decision = SafetyGate.evaluate(
            cmd, mode: req.mode, allowDrive: req.settings.allowDrive,
            confirmRisky: req.settings.confirmRisky,
            sessionAllowed: safetySession.allowedCategories,
            isSecureField: isSecureInput
        )
        // Audit facts for this step (filled in by the gate branch below).
        var auditDecision = "allow"
        var auditReason = ""
        var auditCategory: SafetyCategory? = nil

        switch decision {
        case .deny(let reason):
            step.status = .failed
            step.detail = reason
            step.elapsedMs = msSince(t0)
            onEvent?(.stepUpdated(step))
            logAudit(req, kind: cmd.kind, arg: displayCmd.arg, decision: "deny", reason: reason,
                     elapsedMs: step.elapsedMs, result: "denied", isSecure: isSecureInput)
            roundFailed = true
            roundSteps.append(StepObservation(
                index: step.index, raw: step.raw, status: step.status,
                detail: step.detail, elapsedMs: step.elapsedMs, foreground: foregroundSnapshot()
            ))
            return
        case .confirm(let category, let reason):
            step.status = .waiting
            step.detail = reason
            onEvent?(.stepUpdated(step))
            var choice: ConfirmChoice = .deny
            if let handler = confirmHandler, !stopRequested {
                choice = await handler(step, category, reason)
            }
            if gen != generation { return }
            if stopRequested {
                logAudit(req, kind: cmd.kind, arg: displayCmd.arg, decision: "confirm", reason: reason,
                         elapsedMs: msSince(t0), result: "stopped", category: category, isSecure: isSecureInput)
                return
            }
            if choice == .deny {
                step.status = .skipped
                step.detail = L("你拒绝了这一步", "You declined this step")
                step.elapsedMs = msSince(t0)
                onEvent?(.stepUpdated(step))
                logAudit(req, kind: cmd.kind, arg: displayCmd.arg, decision: "deny",
                         reason: reason + L(" · 用户拒绝", " · declined by user"),
                         elapsedMs: step.elapsedMs, result: "skipped", category: category, isSecure: isSecureInput)
                roundFailed = true
                // A declined step ends the task cleanly (outcome .stopped) so
                // the model cannot retry the same action or leave the flow
                // waiting — AppModel.resolveConfirm reports the explicit reason.
                stopRequested = true
                roundSteps.append(StepObservation(
                    index: step.index, raw: step.raw, status: step.status,
                    detail: step.detail, elapsedMs: step.elapsedMs, foreground: foregroundSnapshot()
                ))
                return
            }
            let sessionGranted = choice == .allowSession && category.sessionAllowable
            if sessionGranted { safetySession.allow(category) }
            auditDecision = "confirm"
            auditReason = sessionGranted
                ? reason + L(" · 本次会话允许同类", " · session allowance")
                : reason
            auditCategory = category
            step.status = .running
            step.detail = sessionGranted
                ? L("已在本次会话内允许同类操作，继续…", "Allowed this category for the session, continuing…")
                : L("已确认，继续…", "Confirmed, continuing…")
            onEvent?(.stepUpdated(step))
        case .allow:
            break
        }

        if stopRequested {
            logAudit(req, kind: cmd.kind, arg: displayCmd.arg, decision: auditDecision,
                     reason: auditReason, elapsedMs: msSince(t0), result: "stopped",
                     category: auditCategory, isSecure: isSecureInput)
            return
        }
        let result = await InputController.perform(cmd, mode: req.mode)
        if gen != generation { return }
        if stopRequested {
            step.status = .stopped
            step.detail = safeDetail(result.detail, ok: result.ok)
            step.elapsedMs = msSince(t0)
            onEvent?(.stepUpdated(step))
            logAudit(req, kind: cmd.kind, arg: displayCmd.arg, decision: auditDecision,
                     reason: auditReason, elapsedMs: step.elapsedMs, result: "stopped",
                     category: auditCategory, isSecure: isSecureInput)
            return
        }
        step.detail = safeDetail(result.detail, ok: result.ok)
        step.status = result.ok ? .done : .failed
        step.elapsedMs = msSince(t0)
        logAudit(req, kind: cmd.kind, arg: displayCmd.arg, decision: auditDecision,
                 reason: auditReason, elapsedMs: step.elapsedMs, result: step.status.rawValue,
                 category: auditCategory, isSecure: isSecureInput)
        roundSteps.append(StepObservation(
            index: step.index, raw: step.raw, status: step.status,
            detail: step.detail, elapsedMs: step.elapsedMs, foreground: foregroundSnapshot()
        ))
        if !result.ok { roundFailed = true }
        if let p = result.point {
            switch req.mode {
            case .dryRun:
                OverlayCenter.shared.show(point: p, label: result.markerLabel ?? cmd.arg, style: .dryRun)
            case .guide:
                OverlayCenter.shared.show(point: p, label: result.markerLabel ?? cmd.arg, style: .guide)
            case .background, .drive:
                if result.ok {
                    OverlayCenter.shared.show(point: p, label: result.markerLabel ?? cmd.arg, style: .done, duration: 1.1)
                }
            }
        }
        onEvent?(.stepUpdated(step))
    }

    private func msSince(_ t0: Date) -> Int {
        Int(Date().timeIntervalSince(t0) * 1000)
    }

    /// Foreground app name plus focused window title right now, e.g.
    /// "Finder — Desktop" (falls back to the app name when no title is exposed).
    private func foregroundSnapshot() -> String {
        let app = NSWorkspace.shared.frontmostApplication
        let rawName = app?.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appName = rawName.isEmpty ? L("未知应用", "Unknown app") : rawName
        guard let pid = app?.processIdentifier else { return appName }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        var title = ""
        if let win = axElement(axApp, kAXFocusedWindowAttribute as String) {
            title = axString(win, kAXTitleAttribute as String)
        }
        if title.isEmpty,
           let wins = axAttribute(axApp, kAXWindowsAttribute as String) as? [AXUIElement],
           let first = wins.first {
            title = axString(first, kAXTitleAttribute as String)
        }
        let clean = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return appName }
        return "\(appName) — \(Fmt.truncate(clean, 60))"
    }

    private func axAttribute(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func axElement(_ el: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = axAttribute(el, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func axString(_ el: AXUIElement, _ key: String) -> String {
        guard let value = axAttribute(el, key) else { return "" }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }
}
