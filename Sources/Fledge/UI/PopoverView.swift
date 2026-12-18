import SwiftUI
import AppKit

/// Menu bar popover — the quick command box (360 wide, same layout as the reference:
/// header, ask field with mic, shortcut hint, mode tabs, activity feed, recent, footer).
struct PopoverView: View {
    @ObservedObject var model: AppModel
    var openSettings: () -> Void = {}
    /// Opens Fledge's own Settings window directly on the Privacy pane.
    var openPrivacySettings: () -> Void = {}
    var openHistory: () -> Void = {}
    var openConsole: () -> Void = {}

    @State private var showModelPicker = false
    @FocusState private var askFocused: Bool

    private var hotkeyLabel: String {
        model.settings.effectiveTalkCombo.label
    }

    private var stopKeyLabel: String {
        model.settings.effectiveStopCombo.label
    }

    private var statusColor: Color {
        if model.isRunning { return Palette.blue }
        if model.runState == .failed { return Palette.red }
        return Palette.mint
    }

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 9)
                if !model.isConfigured {
                    ModelOfferCard(model: model, openSettings: openSettings)
                        .padding(.horizontal, 14).padding(.bottom, 9)
                }
                askRow
                    .padding(.horizontal, 14)
                if model.cameraBusy || !(model.cameraNotice ?? "").isEmpty {
                    CameraSnapshotNotice(model: model, openPrivacySettings: openPrivacySettings)
                        .padding(.horizontal, 14).padding(.top, 8)
                }
                hintRow
                    .padding(.horizontal, 14).padding(.top, 6)
                ModeSegment(model: model, fontSize: Loc.isEnglish ? 11.5 : 12, showIcons: !Loc.isEnglish)
                    .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 10)
                Rectangle().fill(Palette.hairline).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ActivityFeed(model: model, showEmptyState: true) { text in
                            model.draft = text
                            askFocused = true
                        }
                        recentSection
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
                .frame(maxHeight: .infinity)
                Rectangle().fill(Palette.hairline).frame(height: 1)
                footer
                    .padding(.horizontal, 14).padding(.vertical, 9)
            }
        }
        .frame(width: 360, height: 620)
        .sheet(isPresented: $showModelPicker) {
            ModelPickerSheet(model: model) {
                openSettings()
            }
        }
        .onAppear { model.permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.permissions.refresh()
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            BrandMark(size: 26)
            Text(Loc.brand)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.ink)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                StatusDot(color: statusColor, pulsing: model.isRunning)
                Text(model.runState.title)
                    .font(Typo.caption(11)).foregroundStyle(Palette.ink2).lineLimit(1)
            }
            Button { openSettings() } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(PlainIconButtonStyle(size: 28))
            .help(L("设置", "Settings"))
        }
    }

    // MARK: Ask field

    private var askRow: some View {
        HStack(spacing: 8) {
            MicButton(model: model, size: 30)
            TextField(L("让初羽帮你做点什么…", "Ask Fledge to do something…"), text: $model.draft)
                .textFieldStyle(.plain)
                .font(Typo.body(13.5))
                .foregroundStyle(Palette.ink)
                .focused($askFocused)
                .onSubmit { model.ask() }
                .disabled(model.isRunning)
                .accessibilityLabel(L("输入指令", "Command input"))
            if model.isRunning {
                Button {
                    model.stop()
                } label: {
                    ZStack {
                        Circle().fill(Palette.red.opacity(0.92))
                        Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    }
                    .frame(width: 28, height: 28)
                    .shadow(color: Palette.red.opacity(0.35), radius: 5, y: 2)
                }
                .buttonStyle(.plain)
                .help(L("停止（也可以连按两次 Esc）", "Stop (or double-press Esc)"))
            } else if !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    model.ask()
                } label: {
                    ZStack {
                        Circle().fill(LinearGradient(colors: [Color(hex: 0x55AEFF), Palette.blue], startPoint: .top, endPoint: .bottom))
                        Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    }
                    .frame(width: 28, height: 28)
                    .shadow(color: Palette.blue.opacity(0.35), radius: 5, y: 2)
                }
                .buttonStyle(.plain)
                .help(L("发送", "Send"))
            }
        }
        .padding(.leading, 7).padding(.trailing, 8)
        .frame(height: 46)
        .glass(radius: 23, tint: 0.5)
    }

    private var hintRow: some View {
        HStack(spacing: 5) {
            Text(L("按住", "Hold")).font(Typo.caption(10.5)).foregroundStyle(Palette.ink2)
            KeyCap(text: hotkeyLabel)
            Text(L("在任何应用里说话", "to talk in any app")).font(Typo.caption(10.5)).foregroundStyle(Palette.ink2)
            Spacer(minLength: 4)
            Text(L("\(stopKeyLabel) ×2 急停", "\(stopKeyLabel) ×2 to stop")).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
        }
    }

    // MARK: Recent

    @ViewBuilder private var recentSection: some View {
        if !model.sessions.isEmpty {
            HStack {
                Text(L("最近", "Recent")).font(Typo.caption(11)).foregroundStyle(Palette.ink3)
                Spacer()
                Button(L("全部历史", "All history")) { openHistory() }
                    .font(Typo.caption(10.5)).foregroundStyle(Palette.blueDeep)
                    .buttonStyle(.plain)
            }
            .padding(.top, 2)
            ForEach(Array(model.sessions.prefix(3))) { s in
                Button {
                    openHistory()
                } label: {
                    SessionRowCompact(session: s)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 7) {
            Button { openHistory() } label: {
                Label(L("历史", "History"), systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(GlassButtonStyle(radius: 12, hPadding: Loc.isEnglish ? 8 : 10, vPadding: 6, fontSize: 11.5))
            Button { openConsole() } label: {
                Label(L("控制台", "Console"), systemImage: "macwindow")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(GlassButtonStyle(radius: 12, hPadding: Loc.isEnglish ? 8 : 10, vPadding: 6, fontSize: 11.5))
            Spacer(minLength: 2)
            ModelPill(model: model, compact: true) { showModelPicker = true }
                .layoutPriority(1)
        }
    }
}

struct SessionRowCompact: View {
    let session: TaskRecord

    private var icon: String {
        switch session.outcome {
        case .failed: return "exclamationmark.circle.fill"
        case .stopped: return "stop.circle.fill"
        case .done: return "checkmark.circle.fill"
        }
    }
    private var tint: Color {
        switch session.outcome {
        case .failed: return Palette.red
        case .stopped: return Palette.amber
        case .done: return Palette.mint
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 12.5)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.title).font(Typo.semibold(12)).foregroundStyle(Palette.ink).lineLimit(1)
                Text("\(Fmt.relative(session.startedAt)) · \(session.mode.title) · \(L("\(session.steps.count) 步", "\(session.steps.count) steps"))")
                    .font(Typo.caption(10.5)).foregroundStyle(Palette.ink3).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(Fmt.duration(session.duration)).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.white.opacity(0.42)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(0.72), lineWidth: 0.8))
        .contentShape(Rectangle())
    }
}
