import SwiftUI
import AppKit

/// Main desktop window: a larger control center that mirrors the popover's
/// command box and adds a session summary, mode explanation and safety notes.
struct ConsoleView: View {
    @ObservedObject var model: AppModel
    var openSettings: () -> Void = {}
    /// Opens Fledge's own Settings window directly on the Privacy pane.
    var openPrivacySettings: () -> Void = {}
    var openHistory: () -> Void = {}
    var openOnboarding: () -> Void = {}

    @State private var showModelPicker = false
    @FocusState private var composerFocused: Bool

    var body: some View {
        ZStack {
            AppBackground()
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 206)
                Rectangle().fill(Palette.hairline).frame(width: 1)
                mainContent
            }
        }
        .frame(minWidth: 900, idealWidth: 960, minHeight: 620, idealHeight: 660)
        .sheet(isPresented: $showModelPicker) {
            ModelPickerSheet(model: model) { openSettings() }
        }
        .onAppear { model.permissions.refresh() }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                BrandMark(size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Loc.brand).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(Palette.ink)
                    Text(L("国产大模型桌面助手", "AI desktop assistant")).font(Typo.caption(10)).foregroundStyle(Palette.ink2)
                }
            }
            .padding(.top, 48)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)

            navItem(L("控制台", "Console"), "macwindow", selected: true) {}
            navItem(L("历史记录", "History"), "clock.arrow.circlepath", selected: false) { openHistory() }
            navItem(L("模型与接口", "Models & API"), "cpu", selected: false) { openSettings() }
            navItem(L("首次引导", "Onboarding"), "sparkles", selected: false) { openOnboarding() }

            Spacer()

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(L("系统权限", "Permissions")).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                    Spacer()
                    if nextMissingPermission != nil {
                        Button(L("一键授权", "Fix")) { fixNextMissingPermission() }
                            .font(Typo.caption(10)).foregroundStyle(Palette.blueDeep)
                            .buttonStyle(.plain)
                            .help(L("打开引导窗口并直达对应的系统设置页面，点一下允许即可", "Open the guided panel and jump straight to the matching System Settings pane"))
                    } else {
                        Button(L("设置", "Settings")) { model.permissions.openPrivacySettings() }
                            .font(Typo.caption(10)).foregroundStyle(Palette.blueDeep)
                            .buttonStyle(.plain)
                    }
                }
                permLine(.screenRecording, L("屏幕录制", "Screen Recording"))
                permLine(.accessibility, L("辅助功能", "Accessibility"))
                permLine(.eventPosting, L("事件注入", "Event Posting"))
                permLine(.microphone, L("麦克风", "Microphone"))
                cameraPermLine
            }
            .padding(11)
            .glass(radius: 16, tint: 0.42)
            .padding(.horizontal, 12)

            Text(Diagnostics.versionLabel)
                .font(Typo.caption(9.5))
                .foregroundStyle(Palette.ink3)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.top, 10)
        }
        .padding(.bottom, 14)
    }

    private func navItem(_ title: String, _ icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 12.5, weight: .semibold)).frame(width: 18)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .medium, design: .rounded))
                Spacer()
            }
            .foregroundStyle(selected ? Palette.blueDeep : Palette.ink2)
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.66))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                        .shadow(color: Palette.blue.opacity(0.12), radius: 6, y: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
    }

    /// First missing permission in priority order — the “Fix” shortcut.
    private var nextMissingPermission: PermissionKind? {
        if !model.permissions.accessibility { return .accessibility }
        if !model.permissions.eventPosting { return .eventPosting }
        if !model.permissions.screenRecording { return .screenRecording }
        if !model.permissions.microphone && model.settings.voiceInput { return .microphone }
        return nil
    }

    private func fixNextMissingPermission() {
        if let kind = nextMissingPermission { model.permissions.beginGuide(for: kind) }
    }

    private func permLine(_ kind: PermissionKind, _ title: String) -> some View {
        let granted = model.permissions.isGranted(kind)
        return Button {
            if granted {
                model.permissions.refresh()
            } else {
                model.permissions.beginGuide(for: kind)
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(granted ? Palette.mint : Palette.amber).frame(width: 6, height: 6)
                Text(title).font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                Spacer()
                Text(granted ? L("已允许", "Allowed") : L("去授权 ›", "Allow ›"))
                    .font(Typo.caption(10)).foregroundStyle(granted ? Palette.mintDeep : Palette.blueDeep)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(granted
              ? L("已允许，点击可重新检查", "Allowed — click to re-check")
              : L("点击打开一键授权引导，并直达系统设置对应页面；授权后自动打勾", "Click to open the guided panel and jump straight to the right System Settings pane; it ticks by itself once granted"))
    }

    /// Optional, on-demand camera row: a *permission status / shortcut* only —
    /// never a camera on/off switch. The capability itself stays in Settings ›
    /// Privacy. Off → jumps to Fledge's Privacy pane; on but not granted →
    /// triggers the macOS request / guide; granted → re-checks.
    private var cameraPermLine: some View {
        let allowed = model.settings.allowsCameraSnapshots
        let granted = model.permissions.camera
        let title = L("摄像头（按需）", "Camera (on demand)")
        let dot: Color = granted ? Palette.mint : (allowed ? Palette.amber : Palette.ink3)
        let status: String
        let tint: Color
        if granted {
            status = L("已允许", "Allowed"); tint = Palette.mintDeep
        } else if allowed {
            status = L("去授权 ›", "Allow ›"); tint = Palette.blueDeep
        } else {
            status = L("去开启 ›", "Turn on ›"); tint = Palette.blueDeep
        }
        return Button {
            if granted {
                model.permissions.refresh()
            } else if allowed {
                model.requestCameraPermission()
            } else {
                openPrivacySettings()
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(dot).frame(width: 6, height: 6)
                Text(title).font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                Spacer()
                Text(status).font(Typo.caption(10)).foregroundStyle(tint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(granted
              ? L("摄像头权限已允许（按需使用）；点击可重新检查", "Camera permission allowed (on demand) — click to re-check")
              : (allowed
                 ? L("点击弹出 macOS 摄像头授权请求，或打开「系统设置 › 隐私与安全性 › 摄像头」", "Click to show the macOS camera request, or open System Settings › Privacy & Security › Camera")
                 : L("点击打开初羽自己的「设置 › 隐私」，打开「按需拍摄摄像头画面」", "Click to open Fledge's own Settings › Privacy and turn on “On-demand camera snapshots”")))
    }

    // MARK: Main

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 12) {
                    composer
                    ScrollView {
                        ActivityFeed(model: model, showEmptyState: true) { text in
                            model.draft = text
                            composerFocused = true
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                rightColumn
                    .frame(width: Loc.isEnglish ? 252 : 244)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 18)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("控制台", "Console")).font(Typo.title(24)).foregroundStyle(Palette.ink)
                Text(model.isRunning ? model.runState.title : L("当前模型 · \(model.modelLabel)", "Current model · \(model.modelLabel)"))
                    .font(Typo.caption(12)).foregroundStyle(Palette.ink2).lineLimit(1)
            }
            Spacer()
            if !model.isConfigured {
                Button(L("配置模型", "Configure model")) { openSettings() }
                    .buttonStyle(GlassButtonStyle(prominent: true, radius: 12, hPadding: 13, vPadding: 7, fontSize: 12))
            }
            ModelPill(model: model) { showModelPicker = true }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                MicButton(model: model, size: 32)
                ZStack(alignment: .topLeading) {
                    if model.draft.isEmpty {
                        Text(L("告诉初羽你想做什么，例如：帮我把屏幕上这段文字总结一下，或问：我手里拿的是什么？", "Tell Fledge what you want to do, e.g. summarize the text on my screen — or ask: what am I holding?"))
                            .font(Typo.body(14))
                            .foregroundStyle(Palette.ink3)
                            .padding(.top, 6)
                            .allowsHitTesting(false)
                    }
                    TextField("", text: $model.draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Typo.body(14))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2...4)
                        .focused($composerFocused)
                        .onSubmit { model.ask() }
                        .disabled(model.isRunning)
                        .padding(.top, 6)
                        .accessibilityLabel(L("输入指令", "Command input"))
                }
                if model.isRunning {
                    Button {
                        model.stop()
                    } label: {
                        ZStack {
                            Circle().fill(Palette.red.opacity(0.92))
                            Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        }
                        .frame(width: 32, height: 32)
                        .shadow(color: Palette.red.opacity(0.3), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .help(L("停止", "Stop"))
                } else {
                    Button {
                        model.ask()
                    } label: {
                        ZStack {
                            Circle().fill(
                                LinearGradient(colors: [Color(hex: 0x64B6FF), Palette.blue], startPoint: .top, endPoint: .bottom)
                            )
                            Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        }
                        .frame(width: 32, height: 32)
                        .shadow(color: Palette.blue.opacity(model.draft.trimmingCharacters(in: .whitespaces).isEmpty ? 0.1 : 0.35), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                    .help(L("发送（回车）", "Send (Return)"))
                }
            }
            CameraSnapshotNotice(model: model, openPrivacySettings: openPrivacySettings)
            ModeSegment(model: model, fontSize: 12.5, height: 32)
            HStack(spacing: 5) {
                Image(systemName: model.settings.mode.icon).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(model.settings.mode.tint)
                Text(model.settings.mode.detail)
                    .font(Typo.caption(10.5))
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .glass(radius: 24, tint: 0.5, elevated: true)
    }

    private var rightColumn: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 9) {
                SectionLabel(L("本次会话", "This session"))
                statRow(L("模型", "Model"), model.modelLabel)
                statRow(L("模式", "Mode"), model.settings.mode.title)
                statRow(L("步骤", "Steps"), L("\(model.steps.count) 步", "\(model.steps.count) steps"))
                statRow(L("Token", "Tokens"), model.estimatedTokens > 0 ? "≈ \(TokenEstimator.formatted(model.estimatedTokens))" : "—")
                statRow(L("状态", "Status"), model.isRunning ? L("进行中", "Running") : model.runState.title)
                statRow(L("历史", "History"), L("\(model.sessions.count) 条", "\(model.sessions.count) saved"))
                statRow(L("上下文", "Context"), model.memoryStatusText)
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(model.memoryActive ? Palette.mintDeep : Palette.ink3)
                    Text(L("记住对话、任务状态与偏好", "Keeps dialogue, task state & preferences"))
                        .font(Typo.caption(9.5)).foregroundStyle(Palette.ink3).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(L("新会话", "New session")) { model.startNewSession() }
                        .buttonStyle(.plain)
                        .font(Typo.caption(10)).foregroundStyle(model.isRunning ? Palette.ink3 : Palette.blueDeep)
                        .disabled(model.isRunning)
                        .help(L("清除本次会话的上下文记忆（历史对话、任务状态与偏好），下一条指令从全新会话开始", "Clear this session's context memory (dialogue, task state and preferences) so the next instruction starts fresh"))
                }
                .padding(.top, 1)
                if model.currentProvider.isDemo {
                    PillTag(text: L("演示模型：只预演不执行", "Demo model: dry run only"), tint: Palette.amberDeep, icon: "info.circle", backgroundTint: Palette.amber)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(radius: 18, tint: 0.46)

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(L("安全", "Safety"))
                safetyLine("eye", L("默认预演，不真正点击", "Dry run by default — nothing is really clicked"))
                safetyLine("hand.raised", L("敏感动作先弹窗确认", "Sensitive actions ask for confirmation"))
                safetyLine("escape", L("连按两次 Esc 随时急停", "Double-press Esc to stop anytime"))
                safetyLine("keyboard", L("你一碰键鼠就暂停（驱动模式）", "Pauses when you touch mouse or keyboard (Drive mode)"))
                safetyLine("video.slash", L("摄像头默认关闭；仅在隐私设置允许且你明确提问时临时拍一张，拍完即关", "Camera off by default; one temporary snapshot only on explicit request, released right after"))
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(radius: 18, tint: 0.46)

            Spacer(minLength: 0)
        }
    }

    private func statRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(key).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3).frame(width: Loc.isEnglish ? 50 : 34, alignment: .leading)
            Text(value).font(Typo.caption(11.5)).foregroundStyle(Palette.ink).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
    }

    private func safetyLine(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.blue).frame(width: 16)
            Text(text).font(Typo.caption(11)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}
