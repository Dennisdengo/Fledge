import SwiftUI
import AppKit

/// History window: search, grouped session list, and step-by-step detail.
struct HistoryView: View {
    @ObservedObject var model: AppModel
    var openConsole: () -> Void = {}

    @State private var query = ""
    @State private var selectedID: UUID?

    private var filtered: [TaskRecord] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return model.sessions }
        return model.sessions.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.answer.localizedCaseInsensitiveContains(q)
                || $0.modelLabel.localizedCaseInsensitiveContains(q)
        }
    }

    private var selected: TaskRecord? {
        if let id = selectedID, let hit = filtered.first(where: { $0.id == id }) { return hit }
        return filtered.first
    }

    private var groups: [(String, [TaskRecord])] {
        let cal = Calendar.current
        var today: [TaskRecord] = [], yesterday: [TaskRecord] = [], earlier: [TaskRecord] = []
        for s in filtered {
            if cal.isDateInToday(s.startedAt) { today.append(s) }
            else if cal.isDateInYesterday(s.startedAt) { yesterday.append(s) }
            else { earlier.append(s) }
        }
        var out: [(String, [TaskRecord])] = []
        if !today.isEmpty { out.append((L("今天", "Today"), today)) }
        if !yesterday.isEmpty { out.append((L("昨天", "Yesterday"), yesterday)) }
        if !earlier.isEmpty { out.append((L("更早", "Earlier"), earlier)) }
        return out
    }

    var body: some View {
        ZStack {
            AppBackground()
            HStack(spacing: 0) {
                listColumn
                    .frame(width: 286)
                Rectangle().fill(Palette.hairline).frame(width: 1)
                detailColumn
            }
        }
        .frame(width: 880, height: 580)
    }

    // MARK: Left list

    private var listColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("历史记录", "History")).font(Typo.title(22)).foregroundStyle(Palette.ink)
                Text(L("共 \(model.sessions.count) 条 · 保存在本机", "\(model.sessions.count) entries · stored on this Mac"))
                    .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
            }
            .padding(.top, 44)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink3)
                ZStack(alignment: .leading) {
                    if query.isEmpty {
                        Text(L("搜索指令、回答或模型", "Search prompts, answers or models"))
                            .font(Typo.body(12.5))
                            .foregroundStyle(Palette.ink3)
                            .allowsHitTesting(false)
                    }
                    TextField("", text: $query)
                        .textFieldStyle(.plain)
                        .font(Typo.body(12.5))
                        .foregroundStyle(Palette.ink)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 34)
            .glassWell(radius: 12)

            if filtered.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 26, weight: .light)).foregroundStyle(Palette.ink3)
                    Text(model.sessions.isEmpty ? L("还没有历史记录", "No history yet") : L("没有匹配的记录", "No matching entries"))
                        .font(Typo.semibold(12.5)).foregroundStyle(Palette.ink2)
                    Text(model.sessions.isEmpty ? L("去控制台或菜单栏面板让它做点什么吧。", "Open the console or the menu bar popover and give it a task.") : L("换个关键词试试。", "Try a different keyword."))
                        .font(Typo.caption(11)).foregroundStyle(Palette.ink3)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(groups, id: \.0) { group in
                            Text(group.0).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                                .padding(.top, 4)
                            ForEach(group.1) { s in
                                listRow(s)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    private func listRow(_ s: TaskRecord) -> some View {
        let isSel = selected?.id == s.id
        return Button {
            selectedID = s.id
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: outcomeIcon(s)).font(.system(size: 12.5)).foregroundStyle(outcomeTint(s))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink).lineLimit(2)
                    Text("\(Fmt.relative(s.startedAt)) · \(s.mode.title) · \(Fmt.duration(s.duration))")
                        .font(Typo.caption(10.5)).foregroundStyle(Palette.ink2).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(isSel ? Color.white.opacity(0.82) : Color.white.opacity(0.34)))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(isSel ? Palette.blue.opacity(0.5) : Color.white.opacity(0.6), lineWidth: isSel ? 1.3 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Right detail

    @ViewBuilder private var detailColumn: some View {
        if let s = selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(s.title).font(Typo.title(20)).foregroundStyle(Palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 6) {
                                PillTag(text: s.mode.title, tint: modeTextTint(s.mode), icon: s.mode.icon, backgroundTint: s.mode.tint)
                                PillTag(text: s.outcome.title, tint: outcomeTextTint(s), icon: outcomeIcon(s), backgroundTint: outcomeTint(s))
                                PillTag(text: Fmt.duration(s.duration), tint: Palette.ink2, icon: "timer")
                            }
                        }
                        Spacer()
                        Menu {
                            Button(L("再试一次", "Run again")) { model.rerun(s); openConsole() }
                            Button(L("删除这条记录", "Delete this entry"), role: .destructive) { model.deleteSession(s.id) }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.ink2)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 30)
                    }

                    Text("\(Fmt.dayTime.string(from: s.startedAt)) · \(s.modelLabel)")
                        .font(Typo.caption(11)).foregroundStyle(Palette.ink3)

                    if !s.answer.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 5) {
                                Image(systemName: "text.bubble.fill").font(.system(size: 10)).foregroundStyle(Palette.blue)
                                Text(L("回答", "Answer")).font(Typo.caption(11)).foregroundStyle(Palette.ink3)
                            }
                            Text(s.answer).font(Typo.body(13.5)).foregroundStyle(Palette.ink)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glass(radius: 18, tint: 0.55)
                    }

                    if !s.steps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(L("执行步骤", "Steps")).font(Typo.caption(11)).foregroundStyle(Palette.ink3)
                                Spacer()
                                Text(L("\(s.steps.count) 步", "\(s.steps.count) steps")).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                            }
                            VStack(spacing: 0) {
                                ForEach(Array(s.steps.enumerated()), id: \.element.id) { idx, step in
                                    StepRowView(step: step)
                                    if idx < s.steps.count - 1 {
                                        Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 34)
                                    }
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .glass(radius: 18, tint: 0.46)
                        }
                    }

                    if let raw = s.rawModelOutput, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        RawOutputDisclosure(text: raw)
                    }

                    HStack(spacing: 10) {
                        Button(L("再试一次", "Run again")) { model.rerun(s); openConsole() }
                            .buttonStyle(GlassButtonStyle(prominent: true, radius: 13, hPadding: 16, vPadding: 8, fontSize: 12.5))
                        Text(L("会以当前模型和模式重新执行这条指令", "Re-runs this prompt with the current model and mode"))
                            .font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                        Spacer()
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 44)
                .padding(.bottom, 24)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "text.book.closed").font(.system(size: 30, weight: .light)).foregroundStyle(Palette.ink3)
                Text(L("选择左侧的一条记录查看详情", "Select an entry on the left to see details")).font(Typo.caption(12)).foregroundStyle(Palette.ink2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func outcomeIcon(_ s: TaskRecord) -> String {
        switch s.outcome {
        case .failed: return "exclamationmark.circle.fill"
        case .stopped: return "stop.circle.fill"
        case .done: return "checkmark.circle.fill"
        }
    }

    private func outcomeTint(_ s: TaskRecord) -> Color {
        switch s.outcome {
        case .failed: return Palette.red
        case .stopped: return Palette.amber
        case .done: return Palette.mint
        }
    }

    private func modeTextTint(_ mode: AgentMode) -> Color {
        switch mode {
        case .dryRun: return Palette.blueDeep
        case .background: return Palette.violetDeep
        case .drive: return Palette.amberDeep
        case .guide: return Palette.mintDeep
        }
    }

    private func outcomeTextTint(_ s: TaskRecord) -> Color {
        switch s.outcome {
        case .failed: return Palette.redDeep
        case .stopped: return Palette.amberDeep
        case .done: return Palette.mintDeep
        }
    }
}
