import SwiftUI
import AppKit

// MARK: - Steps

enum OnboardingStep: String, CaseIterable {
    case agent, share, permissions, voice, practice

    var title: String {
        switch self {
        case .agent: return L("选择你的模型", "Choose your model")
        case .share: return L("发送什么，发给谁", "What is sent, and to whom")
        case .permissions: return L("让初羽看见、听见、动手", "Let Fledge see, hear and act")
        case .voice: return L("开口对它说", "Talk to it")
        case .practice: return L("安全地试一下", "Try it safely")
        }
    }

    var subtitle: String {
        switch self {
        case .agent: return L("它负责规划每一步。支持 DeepSeek 等国产大模型，也可以先用演示模型体验流程。", "It plans every step. Works with DeepSeek and other leading models — or try the demo model first.")
        case .share: return L("在你同意之前，任何内容都不会离开这台 Mac。", "Nothing leaves this Mac until you agree.")
        case .permissions: return L("点「一键授权」会直接跳到对应的系统设置页面，屏幕右侧同时浮出分步引导；照着点一下即可，成功后自动打勾，无需重启。", "“One-click authorize” jumps straight to the matching System Settings pane and opens a step-by-step guide on the right; it ticks by itself once allowed — no restart needed.")
        case .voice: return L("选择语音输入与播报方式；回答始终会以文字显示在屏幕上。", "Choose voice input and spoken replies; answers always appear as text on screen.")
        case .practice: return L("可选。让演示模型走一遍完整预演，不会真正操作你的 Mac。", "Optional. Let the demo model walk through a full dry run without touching your Mac.")
        }
    }

    var tab: OnboardingTab? {
        switch self {
        case .agent, .share: return .model
        case .permissions: return .permissions
        case .voice: return .voice
        case .practice: return nil
        }
    }
}

enum OnboardingTab: Int, CaseIterable {
    case model = 0, permissions, voice

    var number: Int { rawValue + 1 }
    var name: String {
        switch self {
        case .model: return L("模型", "Model")
        case .permissions: return L("权限", "Permissions")
        case .voice: return L("语音", "Voice")
        }
    }
}

// MARK: - Onboarding root

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    var finish: () -> Void = {}

    @State private var step: OnboardingStep
    @State private var consent = false
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel, finish: @escaping () -> Void = {}) {
        self.model = model
        self.finish = finish
        let args = ProcessInfo.processInfo.arguments
        var initial: OnboardingStep = .agent
        if let i = args.firstIndex(of: "--onboard-step"), i + 1 < args.count,
           let s = OnboardingStep(rawValue: args[i + 1]) {
            initial = s
        }
        _step = State(initialValue: initial)
    }

    private var permissions: PermissionManager { model.permissions }
    private var provider: ProviderPreset { model.currentProvider }

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 10)
                hero
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        stepBody
                            .padding(.top, 14)
                    }
                    .padding(.horizontal, 40)
                    .padding(.top, 10)
                    .padding(.bottom, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Rectangle().fill(Palette.hairline).frame(height: 1)
                footer
                    .padding(.horizontal, 40).padding(.vertical, 14)
            }
        }
        .frame(width: 720, height: 700)
        .onAppear {
            model.permissions.refresh()
            appeared = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.permissions.refresh()
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                BrandMark(size: 26)
                Text(Loc.brand)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.ink)
            }
            Spacer()
            HStack(spacing: 2) {
                ForEach(OnboardingTab.allCases, id: \.self) { tab in
                    tabPill(tab)
                }
            }
            .padding(3)
            .background(Capsule().fill(Color.white.opacity(0.4)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.8), lineWidth: 1))
        }
    }

    private func tabPill(_ tab: OnboardingTab) -> some View {
        let current = step.tab == tab
        let done = step.tab.map { tab.rawValue < $0.rawValue } ?? true
        return HStack(spacing: 5) {
            if done && !current {
                Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold))
            } else {
                Text("\(tab.number)").font(.system(size: 11.5, weight: .bold, design: .rounded)).monospacedDigit()
            }
            Text(tab.name).font(.system(size: 12, weight: current ? .semibold : .medium, design: .rounded))
        }
        .foregroundStyle(current ? Color.white : Palette.ink2)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background {
            if current {
                Capsule().fill(
                    LinearGradient(colors: [Color(hex: 0x59AEFF), Palette.blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 1))
                .shadow(color: Palette.blue.opacity(0.35), radius: 6, y: 2)
            }
        }
    }

    // MARK: Hero

    @ViewBuilder private var hero: some View {
        switch step {
        case .share:
            OnboardingHero(icon: "paperplane.fill", tint: Palette.blue,
                           caption: L("只会把你同意发送的内容（指令文字、可选截图）发给你选择的模型服务商，不会发给别人。", "Only what you agree to send (command text, optional screenshot) goes to the provider you chose — never to anyone else."))
        case .permissions:
            OnboardingHero(icon: "lock.shield.fill", tint: Palette.blue,
                           caption: L("三项系统权限，随时可以在「系统设置 › 隐私与安全性」里撤回。", "Three system permissions — revocable anytime in System Settings › Privacy & Security."))
        case .voice:
            OnboardingHero(icon: "waveform", tint: Palette.mint,
                           caption: L("语音只在本机转写成文字；录音不会上传，回答始终以文字显示。", "Speech is transcribed on this Mac only; recordings are never uploaded, and answers always appear as text."))
        default:
            EmptyView()
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(step.title)
                .font(Typo.title(28))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(step.subtitle)
                .font(Typo.body(14))
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Footer

    private var primaryTitle: String {
        switch step {
        case .share: return L("我明白了", "I understand")
        case .practice: return L("完成", "Finish")
        default: return L("继续", "Continue")
        }
    }

    private var primaryEnabled: Bool {
        switch step {
        case .share: return consent
        default: return true
        }
    }

    private var canSkip: Bool {
        step == .agent || step == .voice
    }

    private var footerNote: String? {
        switch step {
        case .permissions: return L("\(permissions.grantedCount) / 5 已允许", "\(permissions.grantedCount) / 5 allowed")
        case .practice: return L("完成前可随时返回修改", "You can go back and change things before finishing")
        case .voice: return L("语音为可选项", "Voice is optional")
        default: return nil
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if step != .agent {
                Button {
                    goBack()
                } label: {
                    Label(L("返回", "Back"), systemImage: "chevron.left")
                }
                .buttonStyle(GlassButtonStyle(radius: 14, hPadding: 14, vPadding: 9, fontSize: 13))
            }
            Spacer()
            if let note = footerNote {
                Text(note).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
            }
            if canSkip {
                Button(L("跳过", "Skip")) { skip() }
                    .buttonStyle(GlassButtonStyle(radius: 14, hPadding: 14, vPadding: 9, fontSize: 13))
            }
            Button(primaryTitle) { primary() }
                .buttonStyle(GlassButtonStyle(prominent: true, radius: 16, hPadding: 26, vPadding: 10, fontSize: 14))
                .disabled(!primaryEnabled)
                .opacity(primaryEnabled ? 1 : 0.55)
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Navigation

    private func primary() {
        switch step {
        case .agent:
            withAnimation(anim) { step = .share }
        case .share:
            let s = model.settings
            if !s.disclosureAccepted { model.settings.disclosureAccepted = true }
            withAnimation(anim) { step = .permissions }
        case .permissions:
            withAnimation(anim) { step = .voice }
        case .voice:
            withAnimation(anim) { step = .practice }
        case .practice:
            complete()
        }
    }

    private func goBack() {
        guard let idx = OnboardingStep.allCases.firstIndex(of: step), idx > 0 else { return }
        withAnimation(anim) { step = OnboardingStep.allCases[idx - 1] }
    }

    private func skip() {
        switch step {
        case .agent:
            withAnimation(anim) { step = .permissions }
        case .voice:
            withAnimation(anim) { step = .practice }
        default:
            break
        }
    }

    private func complete() {
        if model.isRunning { model.stop() }
        model.completeOnboarding()
        finish()
    }

    private var anim: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.48, dampingFraction: 0.86)
    }

    // MARK: Step body

    @ViewBuilder private var stepBody: some View {
        switch step {
        case .agent: ProviderGrid(model: model)
        case .share: shareBody
        case .permissions: permissionsBody
        case .voice: voiceBody
        case .practice: practiceBody
        }
    }

    // MARK: Share / disclosure

    private var shareBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    MonogramBadge(provider: provider, size: 26)
                    Text(L("发送给 \(provider.name)", "Sent to \(provider.name)"))
                        .font(Typo.heading(14.5)).foregroundStyle(Palette.ink)
                    Spacer()
                    if provider.isDemo {
                        PillTag(text: L("演示模型不联网", "Demo model is offline"), tint: Palette.mintDeep, icon: "wifi.slash", backgroundTint: Palette.mint)
                    } else {
                        PillTag(text: provider.id == "ollama" ? L("仅本机", "Local only") : (URL(string: model.effectiveBaseURL(for: provider))?.host ?? provider.name), tint: provider.isCustom ? Palette.blueDeep : provider.tint, icon: "network", backgroundTint: provider.tint)
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    disclosureLine("text.alignleft", L("你输入的指令文字", "The command text you type"), L("例如「帮我点一下搜索框」", "e.g. “click the search field for me”"))
                    disclosureLine("photo", L("当前屏幕的截图（可选）", "A screenshot of the current screen (optional)"), model.effectiveVision(for: provider, modelId: model.settings.modelId)
                                   ? L("仅当所选模型支持视觉、且未开启「隐私模式」时，自动压缩后随请求发送", "Only when the selected model supports vision and Private mode is off — compressed on-device and sent with the request") : L("当前所选模型是纯文本模型，不会发送截图，只发送前台应用名和窗口标题", "The selected model is text-only: no screenshot is sent, only the frontmost app name and window title"))
                    disclosureLine("waveform", L("语音转写后的文字", "The transcript of your speech"), L("说出的话在本机转成文字后才随请求发送，录音本身不会上传", "Speech is turned into text on this Mac before sending; the recording itself is never uploaded"))
                    disclosureLine("checkmark.circle", L("动作是否成功的反馈", "Whether each action succeeded"), L("让模型知道点击有没有生效", "So the model knows whether a click worked"))
                }

                Rectangle().fill(Palette.hairline).frame(height: 1)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "nosign").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink2)
                        Text(L("不会发送", "Never sent")).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink)
                    }
                    Text(L("钥匙串与密码、你输入到其他应用里的内容、截图以外的文件、麦克风录音原件。", "Keychain items and passwords, anything you type into other apps, files outside the screenshot, and the raw microphone recording."))
                        .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Rectangle().fill(Palette.hairline).frame(height: 1)

                Text(L("默认以「预演」模式运行：只在屏幕上标出位置，不真正点击。涉及发送、删除、支付、提交或输入密码的动作，会先弹窗征求你的确认；连按两次 Esc 随时急停。", "Runs in Dry run mode by default: it only marks spots on screen without real clicks. Actions like sending, deleting, paying, submitting or entering passwords ask for your confirmation first; double-press Esc to stop anytime."))
                    .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(radius: 22, tint: 0.46)

            HStack(spacing: 12) {
                Text(L("我已了解并同意以上说明，继续设置", "I understand and agree to the above — continue setup"))
                    .font(Typo.semibold(13)).foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                Toggle("", isOn: $consent)
                    .toggleStyle(GlassToggleStyle())
                    .labelsHidden()
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            .glass(radius: 16, tint: 0.42)
        }
    }

    private func disclosureLine(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.blue)
                .frame(width: 18, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink)
                Text(detail).font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Permissions

    private var permissionsBody: some View {
        VStack(spacing: 10) {
            PermissionRow(
                icon: "rectangle.dashed.badge.record",
                title: L("屏幕录制", "Screen Recording"),
                detail: L("让它看到当前屏幕，才能判断界面上的元素和你正在看的内容。", "Lets it see the current screen so it can identify on-screen elements and what you're looking at."),
                granted: permissions.screenRecording,
                actionTitle: L("一键授权", "Authorize")
            ) { permissions.beginGuide(for: .screenRecording) }

            PermissionRow(
                icon: "cursorarrow.click.2",
                title: L("系统与 App 保护覆盖（无障碍 / 辅助功能）", "System & App Protection Override (Accessibility)"),
                detail: L("在目标应用里查找并点击按钮、输入文字；后台模式也依赖它。点「一键授权」会打开「系统与 App 保护覆盖」并浮出引导：点「初羽」右侧 ⓘ → 设为允许即可（旧版系统在「辅助功能」，不是左侧顶层的「无障碍」功能页）。", "Finds and clicks buttons and types text inside the target app; Background mode relies on it too. “Authorize” opens System & App Protection Override with a guide panel: click ⓘ next to Fledge → allow (called Accessibility on older macOS — not the top-level Accessibility features pane)."),
                granted: permissions.accessibility,
                actionTitle: L("一键授权", "Authorize")
            ) { permissions.beginGuide(for: .accessibility) }

            PermissionRow(
                icon: "cursorarrow.motionlines",
                title: L("事件注入（驱动模式）", "Event posting (Drive mode)"),
                detail: L("驱动模式下移动鼠标、点击、拖拽和按键时用到；后台模式不需要。和辅助功能在同一个页面允许。", "Used in Drive mode to move the pointer, click, drag and press keys; Background mode doesn't need it. Allowed on the same pane as Accessibility."),
                granted: permissions.eventPosting,
                actionTitle: L("一键授权", "Authorize")
            ) { permissions.beginGuide(for: .eventPosting) }

            PermissionRow(
                icon: "mic.fill",
                title: L("麦克风（语音输入需要）", "Microphone (needed for voice input)"),
                detail: L("按住快捷键说话或使用免提实时对话时用于本机开源语音识别；录音只用于实时转写，不会保存或上传。", "Used for on-device open-source speech recognition while you hold the hotkey or use hands-free chat; audio is used for live transcription only and is never stored or uploaded."),
                granted: permissions.microphone,
                actionTitle: L("一键授权", "Authorize")
            ) { permissions.beginGuide(for: .microphone) }

            PermissionRow(
                icon: "waveform.badge.mic",
                title: L("语音识别（可选）", "Speech Recognition (optional)"),
                detail: L("默认使用本地开源语音模型（离线，不依赖语音识别权限）；只有切换到「系统语音」回退时才需要此项授权。", "The default local open-source speech models work offline without this permission; it is only needed if you switch to the system-speech fallback."),
                granted: permissions.speechRecognition,
                actionTitle: L("一键授权", "Authorize")
            ) { permissions.beginGuide(for: .speechRecognition) }

            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill").font(.system(size: 11)).foregroundStyle(Palette.blue)
                Text(L("引导窗口会一直浮在系统设置上方，检测到授权后自动打勾并收起；若已设为允许仍提示未授权，引导窗口里点「重启初羽」即可生效。没有权限也可以先用「预演」或「引导」模式体验。", "The guide panel floats above System Settings, ticks and closes by itself once the grant is detected; if it's already allowed but still reported missing, click “Relaunch Fledge” in the guide. Without permissions you can still try Dry run or Guide mode."))
                    .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: Voice

    private var voiceBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassToggleRow(
                title: L("语音输入", "Voice input"),
                subtitle: L("按住 \(model.settings.effectiveTalkCombo.label) 从任何应用里说话，识别结果随说随显示；松开后自动转写并发送，静音 2 秒或最长 45 秒自动结束。", "Hold \(model.settings.effectiveTalkCombo.label) to talk from any app — partial results appear as you speak; release to transcribe and send, or it ends after 2 s of silence / 45 s max."),
                isOn: OnboardingStyle.settingBinding(model, \.voiceInput)
            )
            if model.settings.voiceInput {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 10) {
                        Text(L("说话快捷键", "Push-to-talk key")).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                        HStack(spacing: 6) {
                            ForEach(HotkeyOption.allCases) { opt in
                                let selected = model.settings.effectiveTalkCombo == opt.combo
                                Button {
                                    var s = model.settings
                                    s.effectiveTalkCombo = opt.combo
                                    model.settings = s
                                } label: {
                                    Text(opt.label)
                                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(selected ? Color.white : Palette.ink2)
                                        .padding(.horizontal, 11).padding(.vertical, 5)
                                        .background(
                                            Capsule().fill(selected ? AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x59AEFF), Palette.blue], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Color.white.opacity(0.55)))
                                        )
                                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.8), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Spacer()
                    }
                    Text(L("当前说话键 \(model.settings.effectiveTalkCombo.label)，连按两次 \(model.settings.effectiveStopCombo.label) 急停；可以在「设置 › 快捷键」里录制任意组合键并检测冲突。", "Current talk key \(model.settings.effectiveTalkCombo.label); double-press \(model.settings.effectiveStopCombo.label) to stop. Record any combo (with conflict checks) in Settings › Shortcuts."))
                        .font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
            }

            GlassToggleRow(
                title: L("语音播报回答", "Speak answers aloud"),
                subtitle: L("可选，默认关闭：回答始终先以文字显示在屏幕上；打开后用本地 Kokoro 自然语音朗读，长文本按句分段排队，你一开始说话、点停止或按急停键会立即停止播报。", "Optional, off by default: answers always appear on screen as text first; when on, the local Kokoro voice reads them aloud, queued sentence by sentence, and stops at once when you start talking, click Stop or hit the emergency stop."),
                isOn: OnboardingStyle.settingBinding(model, \.speakReplies)
            )

            GlassToggleRow(
                title: L("实时语音对话", "Hands-free voice chat"),
                subtitle: L("持续监听你的语音：每次回答（默认仅文字显示；想听朗读可另行打开「语音播报回答」）后自动继续听你说话，像打电话一样连续对话。", "Keeps listening continuously: after each answer (shown as text unless “Speak answers aloud” is also on) it automatically listens again for a continuous, hands-free conversation."),
                isOn: Binding(
                    get: { model.realtimeVoiceOn },
                    set: { model.setRealtimeVoice($0) }
                )
            )

            HStack(spacing: 10) {
                Image(systemName: model.voiceReady ? "waveform.circle.fill" : "waveform.badge.exclamationmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.voiceReady ? Palette.blueDeep : Palette.amberDeep)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.voiceEngineKind == .local ? L("本地开源语音引擎", "Local open-source speech engine") : L("系统语音引擎", "System speech engine")).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink)
                    Text(model.voiceEngineKind == .local
                         ? (model.voiceReady
                            ? L("Kokoro-82M 中英自然语音合成 + 流式 Zipformer 双语识别，全部在本机离线运行，边说边出字；仅需麦克风权限，录音与文字都不上传。", "Kokoro-82M natural Chinese/English TTS + streaming Zipformer bilingual ASR, fully on-device and offline with live partial results; only Microphone access is needed and nothing is uploaded.")
                            : L("本地语音模型尚未安装：请在终端运行 python3 scripts/setup_voice.py 下载开源模型（约 420 MB），完成后点「重新检查」。也可在「设置 › 语音」切换为系统语音回退。", "Local speech models aren't installed: run python3 scripts/setup_voice.py to download the open-source models (~420 MB), then click Recheck. You can also switch to the system-speech fallback in Settings › Voice."))
                         : (model.voiceReady
                            ? L("使用 macOS 系统语音识别（Speech）与系统朗读（AVSpeechSynthesizer）回退；首次说话时会请求麦克风与语音识别权限。", "Uses the macOS system Speech recognizer and AVSpeechSynthesizer fallback; the first time you talk macOS asks for Microphone and Speech Recognition access.")
                            : L("当前语言的系统语音识别暂不可用：请检查网络或在「系统设置 › 键盘 › 听写」开启听写，也可以在「设置 › 语音」中切换回本地开源模型。", "System speech recognition is unavailable for the current language: check your network or turn on Dictation in System Settings › Keyboard, or switch back to the local open-source models in Settings › Voice.")))
                        .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if model.voiceReady {
                    PillTag(text: L("已就绪", "Ready"), tint: Palette.mintDeep, icon: "checkmark", backgroundTint: Palette.mint)
                } else {
                    Button(L("重新检查", "Recheck")) { model.refreshVoiceState() }
                        .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 12, vPadding: 6, fontSize: 11.5))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)

            if let issue = model.speechPermissionIssue ?? model.speechPermissionIssueForUI {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "mic.slash.fill").font(.system(size: 11)).foregroundStyle(Palette.amberDeep).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(issue.message).font(Typo.caption(11)).foregroundStyle(Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 7) {
                            Button(L("去设置授权", "Open Settings")) { model.openSpeechSettings() }
                                .buttonStyle(GlassButtonStyle(prominent: true, radius: 10, hPadding: 11, vPadding: 5, fontSize: 11))
                            Button(L("请求授权", "Request access")) { model.requestSpeechPermissions() }
                                .buttonStyle(GlassButtonStyle(radius: 10, hPadding: 11, vPadding: 5, fontSize: 11))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.amber.opacity(0.16)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.amber.opacity(0.42), lineWidth: 1))
            }
        }
        .onAppear {
            model.refreshVoiceState()
            model.permissions.refresh()
        }
    }

    // MARK: Practice

    private var practiceRows: [(String, String, Bool)] {
        [
            ("tray.full.fill", L("收件箱", "Inbox"), false),
            ("doc.text.fill", L("项目计划.docx", "Project plan.docx"), false),
            ("checklist", L("周末清单", "Weekend List"), true)
        ]
    }

    private var practiceBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Circle().fill(Palette.red.opacity(0.75)).frame(width: 8, height: 8)
                    Circle().fill(Palette.amber.opacity(0.8)).frame(width: 8, height: 8)
                    Circle().fill(Palette.mint.opacity(0.85)).frame(width: 8, height: 8)
                    Spacer()
                    Text(L("练习窗口 · 不会真的被操作", "Practice window · nothing here is really touched")).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                Rectangle().fill(Palette.hairline).frame(height: 1)
                ForEach(Array(practiceRows.enumerated()), id: \.offset) { idx, row in
                    HStack(spacing: 10) {
                        Image(systemName: row.0).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.blue).frame(width: 22)
                        Text(row.1).font(Typo.body(13.5)).foregroundStyle(Palette.ink)
                        Spacer()
                        if row.2 { PillTag(text: L("演示目标", "Demo target"), tint: Palette.blueDeep, backgroundTint: Palette.blue) }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    if idx < practiceRows.count - 1 {
                        Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 46)
                    }
                }
            }
            .glass(radius: 20, tint: 0.5)

            HStack(spacing: 12) {
                Button {
                    model.ask(L("帮我把「周末清单」置顶", "Pin the “Weekend List” to the top for me"))
                } label: {
                    HStack(spacing: 5) {
                        if model.isRunning { ProgressView().controlSize(.mini).scaleEffect(0.7) }
                        Text(model.isRunning ? L("演示中…", "Running demo…") : L("运行演示", "Run demo"))
                    }
                }
                .buttonStyle(GlassButtonStyle(prominent: true, radius: 13, hPadding: 16, vPadding: 8, fontSize: 12.5))
                .disabled(model.isRunning)
                Text(L("会调用演示模型，在预演模式下列出步骤，并在屏幕上用蓝色圆环标出将要点击的位置。", "Uses the demo model to list the steps in Dry run mode and mark where it would click with a blue ring."))
                    .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.steps.isEmpty || !model.answer.isEmpty || model.isRunning {
                ActivityFeed(model: model, showEmptyState: false)
            }
        }
    }
}

// MARK: - Hero banner

struct OnboardingHero: View {
    let icon: String
    let tint: Color
    let caption: String

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.white.opacity(0.72))
                Circle().strokeBorder(Color.white, lineWidth: 1.2)
                Image(systemName: icon).font(.system(size: 19, weight: .semibold)).foregroundStyle(tint)
            }
            .frame(width: 44, height: 44)
            Text(caption)
                .font(Typo.semibold(13))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background {
            // Decorations live in GeometryReader so they never inflate the
            // banner's layout height or overlap the top bar / title.
            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.26), Palette.blue.opacity(0.12), Color.white.opacity(0.55)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                    Circle()
                        .fill(Color.white.opacity(0.55))
                        .frame(width: 84, height: 84)
                        .blur(radius: 8)
                        .position(x: geo.size.width * 0.22, y: geo.size.height * 0.62)
                    Circle()
                        .fill(Palette.blue.opacity(0.16))
                        .frame(width: 110, height: 110)
                        .blur(radius: 12)
                        .position(x: geo.size.width * 0.86, y: geo.size.height * 0.40)
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        )
        .shadow(color: Palette.blue.opacity(0.12), radius: 14, y: 7)
        .padding(.horizontal, 40)
        .padding(.bottom, 4)
    }
}

// MARK: - Permission row

struct PermissionRow: View {
    let icon: String
    let title: String
    let detail: String
    let granted: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 13) {
            ZStack {
                if granted {
                    // Soft halo + crisp emerald disc so a granted state reads at
                    // a glance even on the frosted card.
                    Circle().fill(Palette.mint.opacity(0.16)).frame(width: 46, height: 46)
                    Circle()
                        .fill(LinearGradient(colors: [Palette.mintBright, Palette.mint], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 38, height: 38)
                        .shadow(color: Palette.mint.opacity(0.45), radius: 6, y: 2)
                    Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.2).frame(width: 38, height: 38)
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .heavy))
                        .foregroundStyle(Color.white)
                        .shadow(color: Palette.mintDeep.opacity(0.45), radius: 1.5, y: 1)
                } else {
                    Circle().fill(Color.white.opacity(0.78)).frame(width: 38, height: 38)
                    Circle().strokeBorder(Palette.blue.opacity(0.35), lineWidth: 1).frame(width: 38, height: 38)
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.blueDeep)
                }
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                Text(detail).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            if granted {
                PillTag(text: L("已授权", "Authorized"), tint: Palette.mintDeep, icon: "checkmark", backgroundTint: Palette.mint)
            } else {
                Button(actionTitle) { action() }
                    .buttonStyle(GlassButtonStyle(prominent: true, radius: 12, hPadding: 14, vPadding: 7, fontSize: 12))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .glass(radius: 18, tint: granted ? 0.42 : 0.50)
    }
}
