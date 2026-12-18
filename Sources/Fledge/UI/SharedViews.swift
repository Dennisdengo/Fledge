import SwiftUI
import Foundation

// MARK: - Mic button

struct MicButton: View {
    @ObservedObject var model: AppModel
    var size: CGFloat = 30

    var body: some View {
        Button {
            model.toggleListening()
        } label: {
            ZStack {
                if model.listening {
                    Circle()
                        .fill(LinearGradient(colors: [Color(hex: 0x55AEFF), Palette.blue], startPoint: .top, endPoint: .bottom))
                } else {
                    Circle().fill(Color.white.opacity(0.58))
                }
                Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1)
                Image(systemName: model.listening ? "waveform" : "mic.fill")
                    .font(.system(size: size * 0.40, weight: .semibold))
                    .foregroundStyle(model.listening ? Color.white : Palette.blue)
            }
            .frame(width: size, height: size)
            .shadow(color: Palette.blue.opacity(model.listening ? 0.4 : 0.12), radius: 6, y: 2)
            .scaleEffect(model.listening ? 1.04 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: model.listening)
        }
        .buttonStyle(.plain)
        .help(model.listening ? L("停止录音", "Stop recording") : L("语音输入（按住 \(model.settings.effectiveTalkCombo.label) 也可说话）", "Voice input (hold \(model.settings.effectiveTalkCombo.label) to talk too)"))
    }
}

// MARK: - Mode tabs

struct ModeSegment: View {
    @ObservedObject var model: AppModel
    var fontSize: CGFloat = 12
    var height: CGFloat = 30
    /// Icons are dropped in the narrow English popover so labels fit without truncation.
    var showIcons: Bool = true

    private var binding: Binding<AgentMode> {
        Binding(
            get: { model.settings.mode },
            set: { model.setMode($0) }
        )
    }

    var body: some View {
        GlassSegment(
            items: AgentMode.allCases,
            label: { $0.title },
            icon: showIcons ? { $0.icon } : nil,
            selection: binding,
            height: height,
            fontSize: fontSize,
            locked: { $0 == .drive && !model.settings.allowDrive }
        )
    }
}

// MARK: - Step row

struct StepStatusIcon: View {
    let status: StepStatus
    var body: some View {
        Group {
            switch status {
            case .running:
                ProgressView().controlSize(.mini).scaleEffect(0.7)
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.mint)
            case .failed:
                Image(systemName: "xmark.octagon.fill").foregroundStyle(Palette.red)
            case .skipped:
                Image(systemName: "minus.circle.fill").foregroundStyle(Palette.ink3)
            case .stopped:
                Image(systemName: "stop.circle.fill").foregroundStyle(Palette.amber)
            case .waiting:
                Image(systemName: "hand.raised.fill").foregroundStyle(Palette.amber)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .frame(width: 18, height: 18)
    }
}

func stepIcon(_ kind: StepKind) -> String {
    switch kind {
    case .click: return "cursorarrow"
    case .move: return "arrow.up.and.down.and.arrow.left.and.right"
    case .drag: return "arrow.up.left.and.arrow.down.right"
    case .type: return "keyboard"
    case .press: return "command"
    case .scroll: return "arrow.up.arrow.down"
    case .open: return "macwindow"
    case .wait: return "clock"
    case .say: return "text.bubble"
    case .done: return "checkmark.seal"
    case .ask: return "questionmark.bubble"
    case .plan: return "list.bullet"
    }
}

struct StepRowView: View {
    let step: StepRecord

    private static func elapsedText(_ ms: Int) -> String {
        if ms < 1000 { return "\(ms) ms" }
        return String(format: "%.1f s", Double(ms) / 1000)
    }

    private var elapsedLabel: String? {
        // Running / waiting steps only show a time once they have one.
        if step.status == .running || step.status == .waiting {
            return step.elapsedMs > 0 ? Self.elapsedText(step.elapsedMs) : nil
        }
        return Self.elapsedText(step.elapsedMs)
    }

    private var detailLabel: String {
        guard !step.detail.isEmpty else { return "" }
        switch step.status {
        case .failed: return L("失败原因：", "Reason: ") + step.detail
        case .skipped: return L("未执行：", "Skipped: ") + step.detail
        default: return step.detail
        }
    }

    private var detailColor: Color {
        step.status == .failed ? Palette.red : Palette.ink2
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(Color.white.opacity(0.62))
                Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1)
                Image(systemName: stepIcon(step.kind))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Palette.blueDeep)
            }
            .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2.5) {
                Text(step.displaySummary)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !detailLabel.isEmpty {
                    Text(detailLabel)
                        .font(Typo.caption(11))
                        .foregroundStyle(detailColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                StepStatusIcon(status: step.status)
                if let elapsedLabel {
                    Text(elapsedLabel)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Palette.ink3)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 34, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Collapsible raw model output

/// Folded `模型原始输出 / Raw model output` block shared by the console and
/// the history detail view. Renders nothing when `text` is empty.
struct RawOutputDisclosure: View {
    let text: String
    @State private var expanded: Bool

    init(text: String, expanded: Bool = false) {
        self.text = text
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Palette.ink3)
                        Image(systemName: "terminal").font(.system(size: 10)).foregroundStyle(Palette.ink3)
                        Text(L("模型原始输出", "Raw model output"))
                            .font(Typo.caption(11)).foregroundStyle(Palette.ink3)
                        Spacer()
                        Text(L("\(trimmed.count) 字符", "\(trimmed.count) chars"))
                            .font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("展开或折叠模型原始输出", "Toggle raw model output"))
                if expanded {
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(trimmed)
                            .font(Typo.mono(11))
                            .foregroundStyle(Palette.ink2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.45)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.7), lineWidth: 0.8))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .glass(radius: 16, tint: 0.40)
        }
    }
}

// MARK: - Activity feed

struct ActivityFeed: View {
    @ObservedObject var model: AppModel
    var showEmptyState: Bool = true
    var onExample: ((String) -> Void)? = nil

    private var examples: [String] {
        [
            L("点一下屏幕上写着「搜索框」的地方", "Click the spot on screen labeled “Search”"),
            L("把当前页面里有用的信息总结成三句话", "Summarize the useful info on this page in three sentences"),
            L("帮我在 Finder 里找到今天的截图", "Find today's screenshots in Finder")
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.listening {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "waveform").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.blue)
                    Text(model.transcript.isEmpty
                         ? L("正在听你说话…", "Listening…")
                         : L("正在听：\(model.transcript)", "Hearing: \(model.transcript)"))
                        .font(Typo.caption(11.5)).foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(L("取消", "Cancel")) { model.speech.cancel() }
                        .buttonStyle(GlassButtonStyle(radius: 10, hPadding: 10, vPadding: 4, fontSize: 11))
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.blue.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.blue.opacity(0.22), lineWidth: 1))
            }
            if !model.answer.isEmpty {
                AnswerCard(text: model.answer, speaking: model.speaking)
            }
            if model.speaking {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.wave.2.fill").font(.system(size: 11)).foregroundStyle(Palette.blue)
                    Text(L("正在朗读回答…", "Reading the answer aloud…")).font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                    Spacer(minLength: 0)
                    Button(L("停止播报", "Stop speaking")) { model.stopSpeaking() }
                        .buttonStyle(GlassButtonStyle(radius: 10, hPadding: 10, vPadding: 4, fontSize: 11))
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .glass(radius: 13, tint: 0.4)
            }
            if !model.steps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(L("执行过程", "Activity")).font(Typo.caption(11)).foregroundStyle(Palette.ink3)
                        if model.isRunning {
                            Text(model.thinkingNote.isEmpty ? L("进行中…", "Working…") : model.thinkingNote)
                                .font(Typo.caption(11)).foregroundStyle(Palette.blue)
                        }
                        Spacer()
                        if !model.steps.isEmpty {
                            Text(L("\(model.steps.count) 步", "\(model.steps.count) steps")).font(Typo.caption(11)).foregroundStyle(Palette.ink3)
                        }
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(model.steps.enumerated()), id: \.element.id) { idx, step in
                            StepRowView(step: step)
                            if idx < model.steps.count - 1 {
                                Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 34)
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glass(radius: 18, tint: 0.46)
                }
            }
            if model.isRunning && model.steps.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).scaleEffect(0.8)
                    Text(model.thinkingNote.isEmpty ? L("正在思考下一步…", "Thinking about the next step…") : model.thinkingNote)
                        .font(Typo.body(12.5)).foregroundStyle(Palette.ink2)
                    Spacer()
                }
                .padding(12)
                .glass(radius: 18, tint: 0.46)
            }
            if let err = model.lastError, !err.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Palette.red)
                    Text(err).font(Typo.caption(11.5)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.red.opacity(0.14)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.red.opacity(0.42), lineWidth: 1))
            }
            if let spErr = model.speechError, !spErr.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "mic.slash.fill").font(.system(size: 11)).foregroundStyle(Palette.amberDeep)
                        Text(spErr).font(Typo.caption(11.5)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    if model.speechPermissionIssue != nil || model.speechPermissionIssueForUI != nil {
                        HStack(spacing: 7) {
                            Spacer(minLength: 0)
                            Button(L("去设置授权", "Open Settings")) { model.openSpeechSettings() }
                                .buttonStyle(GlassButtonStyle(prominent: true, radius: 10, hPadding: 11, vPadding: 5, fontSize: 11))
                            Button(L("请求授权", "Request access")) { model.requestSpeechPermissions() }
                                .buttonStyle(GlassButtonStyle(radius: 10, hPadding: 11, vPadding: 5, fontSize: 11))
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.amber.opacity(0.16)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.amber.opacity(0.42), lineWidth: 1))
            }
            RawOutputDisclosure(text: model.rawModelOutput)
            if showEmptyState && model.steps.isEmpty && model.answer.isEmpty && !model.isRunning {
                EmptyHint(examples: examples, onPick: onExample)
            }
        }
    }
}

struct EmptyHint: View {
    let examples: [String]
    var onPick: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [Color(hex: 0x9FD0FF), Palette.blue.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "sparkles").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                }
                .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("告诉它你想做什么", "Tell it what you want done")).font(Typo.semibold(13)).foregroundStyle(Palette.ink)
                    Text(L("它会先规划步骤，再在你的屏幕上动手。", "It plans the steps first, then acts on your screen.")).font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                }
                Spacer()
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(examples, id: \.self) { ex in
                    Button {
                        onPick?(ex)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.turn.down.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Palette.blue)
                            Text(ex).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.42)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.7), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .glass(radius: 20, tint: 0.5)
    }
}

struct AnswerCard: View {
    let text: String
    var speaking: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "text.bubble.fill").font(.system(size: 10)).foregroundStyle(Palette.blue)
                Text(L("回答", "Answer")).font(Typo.caption(11)).foregroundStyle(Palette.ink3)
                Spacer()
                if speaking {
                    HStack(spacing: 4) {
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 9.5)).foregroundStyle(Palette.blue)
                        Text(L("朗读中", "Speaking")).font(Typo.caption(10.5)).foregroundStyle(Palette.blue)
                    }
                }
            }
            Text(text)
                .font(Typo.body(13.5))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(radius: 20, tint: 0.55)
    }
}

// MARK: - Model pill

struct ModelPill: View {
    @ObservedObject var model: AppModel
    var compact: Bool = false
    var action: () -> Void

    /// 窄容器（如 360 宽的弹窗页脚）里只显示模型名，避免把「供应商 · 模型」截断成省略号。
    private var title: String {
        guard compact else { return model.modelLabel }
        let r = model.resolveModel()
        return r.modelId.isEmpty ? r.provider.name : r.modelId
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                MonogramBadge(provider: model.currentProvider, size: 18)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(compact ? 0.70 : 0.82)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Palette.ink3)
            }
            .padding(.leading, 5).padding(.trailing, 9).padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.52)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.85), lineWidth: 1))
            .shadow(color: Palette.blue.opacity(0.08), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .help(L("切换模型（可在设置中配置接口与密钥）", "Switch model (configure endpoints and keys in Settings)"))
    }
}

// MARK: - Offer card (shown when the selected model cannot do real work)

struct ModelOfferCard: View {
    @ObservedObject var model: AppModel
    var openSettings: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Palette.amberDeep)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.currentProvider.isDemo ? L("当前是演示模型，只会预演", "This is the demo model — dry run only") : L("\(model.currentProvider.name) 还没有填写 API Key", "No API key for \(model.currentProvider.name) yet"))
                    .font(Typo.caption(11.5)).foregroundStyle(Palette.ink)
                Text(model.currentProvider.isDemo ? L("接入 DeepSeek 等模型后可以真正执行任务", "Connect DeepSeek or another model to run real tasks") : L("填写后即可真实工作，密钥保存在系统钥匙串", "Add one to get real work done — keys live in the system Keychain"))
                    .font(Typo.caption(10.5)).foregroundStyle(Palette.ink2)
            }
            Spacer(minLength: 4)
            Button(L("去配置", "Set up")) { openSettings() }
                .buttonStyle(GlassButtonStyle(prominent: true, radius: 11, hPadding: 11, vPadding: 5, fontSize: 11.5))
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Palette.amber.opacity(0.15)))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Palette.amber.opacity(0.42), lineWidth: 1))
    }
}

// MARK: - Model picker sheet

struct ModelPickerSheet: View {
    @ObservedObject var model: AppModel
    var onMore: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            AppBackground()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("模型与接口", "Models & API")).font(Typo.title(19)).foregroundStyle(Palette.ink)
                    Spacer()
                    Button(L("完成", "Done")) { dismiss() }
                        .buttonStyle(GlassButtonStyle(prominent: true, radius: 12, hPadding: 15, vPadding: 6, fontSize: 12.5))
                }
                ScrollView {
                    UnifiedModelEntry(model: model)
                        .padding(.bottom, 4)
                }
                HStack(spacing: 8) {
                    Button(L("更多设置…", "More settings…")) { dismiss(); onMore() }
                        .buttonStyle(GlassButtonStyle(radius: 12, hPadding: 13, vPadding: 6, fontSize: 12))
                    Spacer()
                    Text(model.effectiveBaseURL(for: model.apiProvider))
                        .font(Typo.mono(10.5)).foregroundStyle(Palette.ink3).lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(20)
        }
        .frame(width: 500, height: 560)
    }
}

// MARK: - Confirm panel view

struct ConfirmView: View {
    let pending: PendingConfirm
    var onAllow: () -> Void
    var onDeny: () -> Void
    var onAllowSession: () -> Void = {}

    var body: some View {
        ZStack {
            AppBackground()
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(Palette.amber.opacity(0.18))
                        Image(systemName: "hand.raised.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.amber)
                    }
                    .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("需要你的确认", "Your confirmation is needed")).font(Typo.title(18)).foregroundStyle(Palette.ink)
                        Text(L("这一步可能产生实际影响，初羽不会替你决定", "This step may have real consequences — Fledge won't decide for you")).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "tag.fill").font(.system(size: 9.5)).foregroundStyle(Palette.amber)
                        Text(L("类别：\(pending.category.title)", "Category: \(pending.category.title)"))
                            .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Palette.amber.opacity(0.14)))
                    Text(pending.reason).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pending.step.raw)
                        .font(Typo.mono(11.5)).foregroundStyle(Palette.ink2)
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.55)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                        .textSelection(.enabled)
                }
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    let remain = max(0, Int(ceil(pending.deadline.timeIntervalSince(context.date))))
                    HStack(spacing: 6) {
                        Image(systemName: "timer").font(.system(size: 10)).foregroundStyle(Palette.ink3)
                        Text(L("\(remain) 秒后自动拒绝", "Auto-declining in \(remain) s")).font(Typo.caption(11)).foregroundStyle(Palette.ink3)
                    }
                }
                VStack(spacing: 8) {
                    if pending.allowsSession {
                        Button(L("本次会话内允许同类操作", "Allow this category for this session")) {
                            onAllowSession()
                        }
                        .buttonStyle(GlassButtonStyle(radius: 13, hPadding: 14, vPadding: 8, fontSize: 12.5))
                        .frame(maxWidth: .infinity)
                        Text(L("仅本次任务有效（内存态），任务结束或退出后失效，不会写入设置。", "For this task only (in memory); expires when the task ends or the app quits and is never saved."))
                            .font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(L("密码 / 安全输入框仅本次允许，不会被会话放行。", "Passwords / secure fields are allowed once only and are never session-allowed."))
                            .font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                            .multilineTextAlignment(.center)
                    }
                    HStack(spacing: 10) {
                        Spacer()
                        Button(L("拒绝", "Deny")) { onDeny() }
                            .buttonStyle(GlassButtonStyle(radius: 13, hPadding: 16, vPadding: 8, fontSize: 13))
                        Button(L("允许这一次", "Allow once")) { onAllow() }
                            .buttonStyle(GlassButtonStyle(prominent: true, tint: Palette.amber, radius: 13, hPadding: 18, vPadding: 8, fontSize: 13))
                    }
                }
            }
            .padding(22)
        }
        .frame(width: 440)
    }
}
