import SwiftUI
import AppKit
import ServiceManagement


// MARK: - Settings auto-focus guard

/// Releases the auto-assigned first responder of a freshly opened Settings
/// window once, unless the user already interacted with it. Previously the
/// delayed `makeFirstResponder(nil)` ran unconditionally and could drop focus
/// right as the user clicked an input box or pressed a key to paste.
@MainActor
private enum SettingsAutoFocusGuard {
    private final class Flag { var interacted = false }

    private static var monitor: Any?
    private static var work: DispatchWorkItem?

    static func scheduleRelease() {
        cancel()
        let flag = Flag()
        let title = L("设置", "Settings")
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            if event.window?.title == title { flag.interacted = true }
            return event
        }
        let item = DispatchWorkItem {
            if let m = monitor { NSEvent.removeMonitor(m) }
            monitor = nil
            work = nil
            guard !flag.interacted else { return }
            for w in NSApp.windows where w.title == title {
                if let tv = w.firstResponder as? NSTextView, tv.string.isEmpty, !tv.hasMarkedText() {
                    w.makeFirstResponder(nil)
                }
            }
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    static func cancel() {
        work?.cancel()
        work = nil
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }
}

// MARK: - Login item helper

enum LoginItemManager {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

// MARK: - Panes

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, models, voice, safety, shortcuts, privacy, about

    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return L("通用", "General")
        case .models: return L("模型与接口", "Models & API")
        case .voice: return L("语音", "Voice")
        case .safety: return L("安全", "Safety")
        case .shortcuts: return L("快捷键", "Shortcuts")
        case .privacy: return L("隐私", "Privacy")
        case .about: return L("关于", "About")
        }
    }
    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .models: return "cpu"
        case .voice: return "waveform"
        case .safety: return "shield.lefthalf.filled"
        case .shortcuts: return "command"
        case .privacy: return "lock.fill"
        case .about: return "info"
        }
    }
}

// MARK: - Settings window

struct SettingsView: View {
    @ObservedObject var model: AppModel
    var openOnboarding: () -> Void = {}
    @State private var pane: SettingsPane

    init(model: AppModel, openOnboarding: @escaping () -> Void = {}) {
        self.model = model
        self.openOnboarding = openOnboarding
        let args = ProcessInfo.processInfo.arguments
        var initial: SettingsPane = .models
        if let i = args.firstIndex(of: "--settings-pane"), i + 1 < args.count,
           let p = SettingsPane(rawValue: args[i + 1]) {
            initial = p
        }
        _pane = State(initialValue: initial)
    }

    var body: some View {
        ZStack {
            AppBackground()
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 192)
                Rectangle().fill(Palette.hairline).frame(width: 1)
                ScrollView {
                    Group {
                        switch pane {
                        case .general: GeneralPane(model: model, openOnboarding: openOnboarding)
                        case .models: ModelsPane(model: model)
                        case .voice: VoicePane(model: model)
                        case .safety: SafetyPane(model: model)
                        case .shortcuts: ShortcutsPane(model: model)
                        case .privacy: PrivacyPane(model: model)
                        case .about: AboutPane()
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 44)
                    .padding(.bottom, 26)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(width: 880, height: 600)
        .onAppear {
            // 避免窗口打开时首个文本框被系统自动聚焦并整段选中（会顺带把页面滚下去）。
            // 若用户已在这 0.35 秒内点击或按键（例如直接点进输入框准备粘贴），则不再抢走焦点。
            SettingsAutoFocusGuard.scheduleRelease()
            if let requested = model.consumeSettingsPaneRequest() {
                pane = requested
            }
        }
        .onReceive(model.$settingsPaneRequest) { requested in
            guard let requested else { return }
            withAnimation(.easeOut(duration: 0.16)) { pane = requested }
            DispatchQueue.main.async { model.consumeSettingsPaneRequest() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L("设置", "Settings"))
                .font(Typo.title(21))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 18).padding(.top, 46).padding(.bottom, 14)
            ForEach(SettingsPane.allCases) { p in
                Button {
                    withAnimation(.easeOut(duration: 0.16)) { pane = p }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: p.icon)
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 18)
                            .foregroundStyle(pane == p ? Palette.blue : Palette.ink2)
                        Text(p.title)
                            .font(.system(size: 13, weight: pane == p ? .semibold : .medium, design: .rounded))
                        Spacer()
                    }
                    .foregroundStyle(pane == p ? Palette.ink : Palette.ink2)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background {
                        if pane == p {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.white.opacity(0.68))
                                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                                .shadow(color: Palette.blue.opacity(0.12), radius: 6, y: 2)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
            }
            Spacer()
            Text("\(Loc.brand) \(Diagnostics.versionLabel)")
                .font(Typo.caption(10)).foregroundStyle(Palette.ink3)
                .padding(.horizontal, 18).padding(.bottom, 16)
        }
    }
}

// MARK: - Pane header helper

struct PaneHeader: View {
    let title: String
    var subtitle: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Typo.title(24)).foregroundStyle(Palette.ink)
            if !subtitle.isEmpty {
                Text(subtitle).font(Typo.body(12.5)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct GlassStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step: Int = 1
    var suffix: String = ""

    var body: some View {
        HStack(spacing: 8) {
            Button { if value - step >= range.lowerBound { value -= step } } label: {
                Image(systemName: "minus").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(PlainIconButtonStyle(size: 26))
            Text("\(value)\(suffix)")
                .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Palette.ink)
                .frame(minWidth: 50)
            Button { if value + step <= range.upperBound { value += step } } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(PlainIconButtonStyle(size: 26))
        }
    }
}

// MARK: - Models pane

struct ModelsPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PaneHeader(title: L("模型与接口", "Models & API"), subtitle: L("所有国产大模型统一到一个入口：填一次接口地址与 API Key，自动识别可用模型并汇总到同一个下拉菜单，选择后沿用现有调用流程。", "Every Chinese model shares one entry: enter the endpoint and API key once, detected models are merged into one dropdown, and picking one uses the same request flow."))

            UnifiedModelEntry(model: model)
        }
    }
}

// MARK: - General pane

struct GeneralPane: View {
    @ObservedObject var model: AppModel
    var openOnboarding: () -> Void = {}

    @State private var launchAtLogin = LoginItemManager.isOn
    @State private var launchNote: String?
    @State private var showResetConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            PaneHeader(title: L("通用", "General"), subtitle: L("界面语言与应用的日常行为设置。", "Interface language and everyday behavior."))

            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("界面语言", "Interface language")).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                    Text(L("切换后整个应用界面立即使用所选语言；选「跟随系统」时按系统首选语言自动选择。", "The whole interface switches instantly. \"System\" follows your system language."))
                        .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                GlassSegment(
                    items: AppLanguage.allCases,
                    label: { $0.title },
                    selection: Binding(
                        get: { model.settings.language },
                        set: { var s = model.settings; s.language = $0; model.settings = s }
                    ),
                    height: 30,
                    fontSize: 12
                )
                .frame(width: 250)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)

            GlassToggleRow(
                title: L("保存会话历史", "Save session history"),
                subtitle: L("把每次任务的指令、步骤与回答保存在本机，方便在「历史记录」里回看。", "Keep each task's prompt, steps and answer on this Mac so you can revisit them in History."),
                isOn: OnboardingStyle.settingBinding(model, \.saveHistory)
            )

            GlassToggleRow(
                title: L("语音播报回答", "Speak answers aloud"),
                subtitle: L("可选，默认关闭：回答始终以文字显示；打开后用本地 Kokoro 自然语音朗读（离线，中英双语），你一开始说话会立即停止播报。", "Optional, off by default: answers always appear as text; when on, the local Kokoro voice reads them aloud (offline, Chinese + English) and stops at once when you start talking."),
                isOn: OnboardingStyle.settingBinding(model, \.speakReplies)
            )

            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("开机自动启动", "Launch at login")).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                    Text(launchNote ?? L("登录后自动在菜单栏运行，不弹出任何窗口（应用需位于「应用程序」文件夹）。", "Runs in the menu bar after login without opening any window (the app must live in the Applications folder)."))
                        .font(Typo.caption(11.5)).foregroundStyle(launchNote == nil ? Palette.ink2 : Palette.amberDeep)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("", isOn: Binding(
                    get: { launchAtLogin },
                    set: { newValue in
                        launchNote = LoginItemManager.set(newValue)
                        launchAtLogin = LoginItemManager.isOn
                    }
                )).toggleStyle(GlassToggleStyle()).labelsHidden()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("重新运行首次引导", "Replay onboarding")).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                    Text(L("重新走一遍模型、数据说明、权限、语音与练习流程。", "Walk through model setup, data notice, permissions, voice and practice again.")).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                }
                Spacer()
                Button(L("重新开始", "Start over")) {
                    model.rerunOnboarding()
                    openOnboarding()
                }
                .buttonStyle(GlassButtonStyle(radius: 12, hPadding: 14, vPadding: 7, fontSize: 12))
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)
        }
    }
}

// MARK: - Voice pane

struct VoicePane: View {
    @ObservedObject var model: AppModel

    private var locales: [(String, String)] {
        SpeechLocale.supported.map { ($0.code, Loc.isEnglish ? $0.en : $0.zh) }
    }

    private var permissionIssue: SpeechPermissionIssue? {
        model.speechPermissionIssue ?? model.speechPermissionIssueForUI
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            PaneHeader(title: L("语音", "Voice"), subtitle: L("语音输入与播报默认使用本机开源模型（Kokoro 自然语音合成 + 流式 Zipformer 中英识别）：离线运行、低延迟、边说边出字；录音不保存、不上传，回答始终以文字显示在屏幕上。", "Voice input and spoken replies use local open-source models by default (Kokoro natural TTS + streaming Zipformer bilingual ASR): offline, low-latency, live partial results; recordings are never stored or uploaded, and answers always appear as text on screen."))

            VStack(alignment: .leading, spacing: 8) {
                Text(L("语音引擎", "Speech engine")).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink)
                HStack(spacing: 8) {
                    engineOption(.local)
                    engineOption(.system)
                    Spacer(minLength: 0)
                }
                Text(L("本地开源模型：Kokoro-82M（中英自然语音合成）+ 流式 Zipformer（中英双语识别），完全在本机离线运行，边说边出部分结果、首段音频到达即开始播放。系统语音仅作为可选回退。",
                       "Local open-source models: Kokoro-82M (natural Chinese/English TTS) + streaming Zipformer (bilingual ASR), fully on-device and offline with live partial results and playback starting on the first audio chunk. System speech is only an optional fallback."))
                    .font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(radius: 18, tint: 0.45)

            GlassToggleRow(
                title: L("语音输入", "Voice input"),
                subtitle: L("按住 \(model.settings.effectiveTalkCombo.label) 说话，识别结果随说随显示；松开、静音 2 秒或最长 45 秒后自动转写并发送。也可以点输入框左侧的麦克风。", "Hold \(model.settings.effectiveTalkCombo.label) to talk — partial results appear as you speak; release, 2 s of silence or 45 s max auto-transcribes and sends. You can also click the mic beside the input."),
                isOn: OnboardingStyle.settingBinding(model, \.voiceInput)
            )

            GlassToggleRow(
                title: L("语音播报回答", "Speak answers aloud"),
                subtitle: L("可选，默认关闭：回答始终先以文字显示在屏幕上；打开后用本地 Kokoro 自然语音朗读，长文本按句分段排队。你一开始说话、按说话键、点停止或按急停键都会立即停止播报，不会阻塞语音输入。", "Optional, off by default: answers always appear as text on screen first; when on, the local Kokoro voice reads them aloud, queued sentence by sentence. Playback stops at once when you start talking, press the talk key, click Stop or hit the emergency stop, and never blocks voice input."),
                isOn: OnboardingStyle.settingBinding(model, \.speakReplies)
            )

            GlassToggleRow(
                title: L("实时语音对话", "Hands-free voice chat"),
                subtitle: L("持续监听你的语音：每次回答（默认仅文字显示；想听朗读可另行打开「语音播报回答」）后自动继续听下一句，连续多轮对话无需反复按键。", "Keeps listening continuously: after each answer (shown as text unless “Speak answers aloud” is also on) it automatically listens for the next sentence — multi-turn conversation without pressing anything."),
                isOn: Binding(
                    get: { model.realtimeVoiceOn },
                    set: { model.setRealtimeVoice($0) }
                )
            )

            if let issue = permissionIssue {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "mic.slash.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.amber)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(issue.message)
                            .font(Typo.caption(11.5)).foregroundStyle(Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button(L("去设置授权", "Open Settings")) { model.openSpeechSettings() }
                                .buttonStyle(GlassButtonStyle(prominent: true, radius: 11, hPadding: 12, vPadding: 6, fontSize: 11.5))
                            Button(L("请求授权", "Request access")) { model.requestSpeechPermissions() }
                                .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 12, vPadding: 6, fontSize: 11.5))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.amber.opacity(0.16)))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.amber.opacity(0.42), lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text(L("朗读音色与语速", "Voice & speed")).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink)
                    Spacer()
                    Text(String(format: "%.1f×", model.voiceSpeed))
                        .font(Typo.caption(11.5)).foregroundStyle(Palette.blueDeep)
                }
                Slider(
                    value: Binding(
                        get: { model.voiceSpeed },
                        set: { model.setVoiceSpeed($0) }
                    ),
                    in: 0.7...1.4,
                    step: 0.05
                )
                Text(L("本地 Kokoro 语音按「识别与朗读语言」自动选择中文/英文音色；语速 0.7–1.4× 只影响播报，不影响识别。", "The local Kokoro voice follows the recognition/speech language for Chinese or English; speed 0.7–1.4× only affects playback, not recognition."))
                    .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(L("试听中文", "Preview Chinese")) {
                        model.speak("你好，我是初羽。这是本地开源语音合成，自然朗读，长文本会按句排队播放，可以随时打断。")
                    }
                    .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 12, vPadding: 6, fontSize: 11.5))
                    Button(L("试听英文", "Preview English")) {
                        model.speak("Hello, I am Fledge. This is local open-source speech synthesis, and long replies are queued sentence by sentence.")
                    }
                    .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 12, vPadding: 6, fontSize: 11.5))
                    if model.speaking {
                        Button(L("停止", "Stop")) { model.stopSpeaking() }
                            .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 12, vPadding: 6, fontSize: 11.5))
                    }
                    Spacer()
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(radius: 18, tint: 0.45)

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text(L("识别与朗读语言", "Recognition & speech language")).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink)
                    Spacer()
                    Text(L("当前生效：\(SpeechLocale.effective(model.settings.locale))", "Effective: \(SpeechLocale.effective(model.settings.locale))"))
                        .font(Typo.caption(11)).foregroundStyle(Palette.blueDeep)
                }
                HStack(spacing: 8) {
                    ForEach(locales, id: \.0) { code, name in
                        let selected = SpeechLocale.isAuto(code)
                            ? SpeechLocale.isAuto(model.settings.locale)
                            : model.settings.locale == code
                        Button {
                            var s = model.settings
                            s.locale = code
                            model.settings = s
                            model.refreshVoiceState()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: selected ? "largecircle.fill.circle" : "circle").font(.system(size: 12))
                                Text(name).font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            }
                            .foregroundStyle(selected ? Palette.blueDeep : Palette.ink2)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Capsule().fill(selected ? Color.white.opacity(0.82) : Color.white.opacity(0.4)))
                            .overlay(Capsule().strokeBorder(selected ? Palette.blue.opacity(0.45) : Color.white.opacity(0.7), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text(L("默认「跟随界面语言」：界面是中文就用普通话识别与朗读，界面是英文就用英语；也可以在这里单独指定，指定后切换界面语言不会改变它。", "Defaults to “Follow interface language”: Mandarin when the interface is Chinese, English when it is English. You can also pin a specific language here; changing the interface language then leaves it unchanged."))
                    .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(radius: 18, tint: 0.45)

            HStack(spacing: 10) {
                Image(systemName: model.voiceReady ? "waveform.circle.fill" : "waveform.badge.exclamationmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.voiceReady ? Palette.blueDeep : Palette.amberDeep)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.voiceEngineKind == .local ? L("本地语音引擎", "Local speech engine") : L("系统语音引擎", "System speech engine")).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink)
                    if model.voiceReady {
                        Text(model.voiceEngineKind == .local
                             ? L("已就绪：Kokoro-82M 中英自然语音合成 + 流式 Zipformer 双语识别，全程离线低延迟，仅需麦克风权限；首次说话会自动预热模型。", "Ready: Kokoro-82M natural Chinese/English TTS + streaming Zipformer bilingual ASR — offline, low latency, Microphone access only; the models are pre-warmed on launch or first use.")
                             : L("已就绪：macOS 系统语音识别（Speech）与系统朗读（AVSpeechSynthesizer），可选回退；首次说话时会请求麦克风与语音识别权限。", "Ready: macOS system Speech recognizer and AVSpeechSynthesizer fallback; the first time you talk macOS asks for Microphone and Speech Recognition access."))
                            .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(model.voiceEngineKind == .local
                             ? L("本地语音模型未安装：在终端运行 python3 scripts/setup_voice.py 下载约 420 MB 开源模型（Kokoro + Zipformer）后点「重新检查」；也可在上方切换为系统语音回退。", "Local speech models aren't installed: run python3 scripts/setup_voice.py to download ~420 MB of open-source models (Kokoro + Zipformer), then click Recheck; you can also switch to the system-speech fallback above.")
                             : L("当前语言的系统语音识别暂不可用：请检查网络，或在「系统设置 › 键盘 › 听写」中开启听写后点「重新检查」。", "System speech recognition is unavailable for the current language: check your network, or turn on Dictation in System Settings › Keyboard, then click Recheck."))
                            .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if model.voiceReady {
                    PillTag(text: L("已就绪", "Ready"), tint: Palette.mintDeep, icon: "checkmark", backgroundTint: Palette.mint)
                } else {
                    Button(L("重新检查", "Recheck")) {
                        model.refreshVoiceState()
                    }
                    .buttonStyle(GlassButtonStyle(prominent: true, radius: 12, hPadding: 14, vPadding: 7, fontSize: 12))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)
        }
        .onAppear {
            model.refreshVoiceState()
            model.permissions.refresh()
        }
    }

    private func engineOption(_ kind: VoiceEngineKind) -> some View {
        let selected = model.voiceEngineKind == kind
        return Button {
            model.setVoiceEngine(kind)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle").font(.system(size: 12))
                Text(kind.title).font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(selected ? Palette.blueDeep : Palette.ink2)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(selected ? Color.white.opacity(0.82) : Color.white.opacity(0.4)))
            .overlay(Capsule().strokeBorder(selected ? Palette.blue.opacity(0.45) : Color.white.opacity(0.7), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Safety pane

struct SafetyPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            PaneHeader(title: L("安全", "Safety"), subtitle: L("默认一切都是安全的预演。真实操作需要你主动打开，并且敏感动作会先征求你的确认。", "Everything starts as a safe dry run. Real actions must be turned on by you, and sensitive steps ask for confirmation first."))

            GlassToggleRow(
                title: L("敏感操作先征求确认", "Confirm sensitive actions first"),
                subtitle: L("涉及发送/发布、删除/重置、支付/交易、共享、授权、隐私、密码/验证码等动作时按类别弹窗确认；关闭后不再询问常规敏感动作，但危险命令仍会被阻止，向安全输入框（AXSecureTextField）输入仍一律确认。", "Send/publish, delete/reset, pay/checkout, sharing, authorisation, privacy and password/token actions ask for confirmation by category; turning this off skips routine confirmations, but dangerous commands are still blocked and typing into a secure field (AXSecureTextField) always asks."),
                isOn: OnboardingStyle.settingBinding(model, \.confirmRisky)
            )

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "shield.lefthalf.filled").font(.system(size: 11)).foregroundStyle(Palette.ink3).padding(.top, 1)
                Text(L("始终阻止的危险命令：rm -rf / mkfs / diskutil erase / dd of=/dev / chmod -R / defaults delete / curl | sh / base64 -d | sh / osascript + System Events / killall / 关闭防火墙或 SIP 等。确认面板可「本次会话内允许同类操作」，仅保存在内存中，任务结束或退出即失效，不写入设置；密码类不会会话放行。向安全输入框输入的内容在历史与日志中打码为 ••••。", "Always blocked: rm -rf / mkfs / diskutil erase / dd of=/dev / chmod -R / defaults delete / curl | sh / base64 -d | sh / osascript + System Events / killall / disabling firewall or SIP, etc. The confirmation panel can allow a category for this session — memory only, cleared when the task ends or the app quits, never saved; credentials are never session-allowed. Input typed into a secure field is masked as •••• in history and logs."))
                    .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("确认倒计时", "Confirmation timeout")).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                    Text(L("确认框等待多久；超时自动拒绝，绝不擅自执行。", "How long the dialog waits; it auto-declines on timeout and never acts on its own.")).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                }
                Spacer()
                GlassStepper(
                    value: Binding(
                        get: { model.settings.confirmCountdown },
                        set: { var s = model.settings; s.confirmCountdown = $0; model.settings = s }
                    ),
                    range: 5...60, step: 5, suffix: L(" 秒", " s")
                )
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)

            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("允许驱动模式", "Allow Drive mode")).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                    Text(L("驱动模式会接管你的真实鼠标和键盘。开启后在菜单栏面板里选中「驱动」才会生效；连按两次 Esc 随时急停。", "Drive mode takes over your real mouse and keyboard. It only takes effect once you also select Drive in the menu bar panel; double-press Esc to stop anytime."))
                        .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("", isOn: Binding(
                    get: { model.settings.allowDrive },
                    set: { value in
                        var s = model.settings
                        s.allowDrive = value
                        if !value && s.mode == .drive { s.mode = .dryRun }
                        model.settings = s
                    }
                )).toggleStyle(GlassToggleStyle()).labelsHidden()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)

            GlassToggleRow(
                title: L("你一碰键鼠就暂停", "Pause when you touch mouse or keyboard"),
                subtitle: L("驱动模式下检测到真实的鼠标移动、点击或键盘输入时，立刻中止当前动作并暂停任务（初羽自己发出的操作不会误触发）。", "In Drive mode, any real pointer movement, click or key press aborts the current action and pauses the task at once (Fledge’s own synthetic input is ignored)."),
                isOn: OnboardingStyle.settingBinding(model, \.pointerPause)
            )

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("单次任务最大步数", "Max steps per task")).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                    Text(L("已取消步数上限：任务会持续执行直到完成、向你提问，或你手动停止（可随时按停止键）。", "No step cap: the task keeps running until it finishes, asks you, or you stop it (use the stop key anytime).")).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                }
                Spacer()
                PillTag(text: L("不限制", "Unlimited"), tint: Palette.mintDeep, icon: "infinity", backgroundTint: Palette.mint)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)

            HStack(spacing: 8) {
                KeyCap(text: model.settings.effectiveStopCombo.label)
                Text(L("连按两次，任何时候都会立刻停止一切动作并清空屏幕上的标记（始终开启，不可关闭，可在「快捷键」中更改）。", "Double-press to instantly stop everything and clear the on-screen marks (always on, cannot be disabled; change it in Shortcuts)."))
                    .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                Spacer()
            }
            .padding(.horizontal, 4)
        }
    }
}

// MARK: - Shortcuts pane

struct ShortcutsPane: View {
    @ObservedObject var model: AppModel
    @StateObject private var recorder = HotkeyRecorder()

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            PaneHeader(title: L("快捷键", "Shortcuts"), subtitle: L("按住说话与急停都可以自定义：点「录制」后按下新的组合键，录制时会检测冲突并给出提示。全局快捷键需要辅助功能 / 事件注入权限：点下方「一键授权引导」会直接打开「系统设置 › 隐私与安全性 › 系统与 App 保护覆盖」（旧版叫“辅助功能 / 无障碍”）并逐步引导，点一次允许即可。", "Both push-to-talk and emergency stop are customizable: click Record and press a new combo; conflicts are detected and explained while recording. Global shortcuts require Accessibility permission: “One-click guide” opens System Settings › Privacy & Security › System & App Protection Override (called Accessibility on older macOS) and walks you through a single click."))

            VStack(spacing: 8) {
                shortcutEditor(
                    role: .talk,
                    title: L("按住说话", "Push to talk"),
                    detail: L("按住说话，识别结果随说随显示；松开后自动转写并发送，静音 2 秒或最长 45 秒自动结束。需要包含修饰键。", "Hold to talk — partial results appear as you speak; release to transcribe and send, or it ends after 2 s of silence / 45 s max. Must include a modifier."),
                    combo: model.settings.effectiveTalkCombo,
                    presets: HotkeyOption.allCases
                )
                shortcutEditor(
                    role: .stop,
                    title: L("紧急停止（连按两次）", "Emergency stop (double-press)"),
                    detail: L("连续按两次立即停止当前任务、关闭确认框并清空标记；只能是 Esc，或包含修饰键的组合。", "Double-press to halt the task, close any confirmation and clear marks; must be Esc or include a modifier."),
                    combo: model.settings.effectiveStopCombo,
                    presets: []
                )
            }

            if let issue = recorder.issue {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11)).foregroundStyle(Palette.amberDeep).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.message)
                            .font(Typo.caption(11.5)).foregroundStyle(Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L("请换一个组合键，或点「取消」退出录制。", "Press another combo, or click Cancel to stop recording."))
                            .font(Typo.caption(10.5)).foregroundStyle(Palette.ink2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.amber.opacity(0.17)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.amber.opacity(0.45), lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 7) {
                shortcutRow([model.settings.effectiveTalkCombo.label], L("按住说话：松开自动转写发送；静音 2 秒或 45 秒自动结束", "Push to talk: release to transcribe and send; ends after 2 s silence or 45 s"))
                shortcutRow([model.settings.effectiveStopCombo.label, model.settings.effectiveStopCombo.label], L("紧急停止：连按两次立即停止当前任务、关闭确认框并清空标记（始终开启，不可关闭）", "Emergency stop: double-press to halt the task, close any confirmation and clear marks (always on, cannot be disabled)"))
                shortcutRow(["Return"], L("在输入框中发送指令", "Send the command from the input field"))
                shortcutRow(["⌘", "A"], L("选中输入框中的全部文字（输入框内可用，不影响系统其他快捷键）", "Select all text in the input field (only inside the app, other system shortcuts are unaffected)"))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(radius: 18, tint: 0.45)

            HStack(spacing: 8) {
                Image(systemName: model.permissions.accessibility ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(model.permissions.accessibility ? Palette.mint : Palette.amber)
                Text(model.permissions.accessibility ? L("辅助功能权限已授权，全局快捷键可用。", "Accessibility is granted; the global hotkey works.") : L("尚未授予辅助功能权限：点「一键授权引导」会直接打开「系统设置 › 隐私与安全性 › 系统与 App 保护覆盖」并浮出分步引导，照着点一下允许即可。", "Accessibility isn't granted yet: “One-click guide” opens System Settings › Privacy & Security › System & App Protection Override with step-by-step instructions — just click Allow once."))
                    .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !model.permissions.accessibility {
                    Button(L("一键授权引导", "One-click guide")) { model.permissions.beginGuide(for: .accessibility) }
                        .buttonStyle(GlassButtonStyle(prominent: true, radius: 11, hPadding: 12, vPadding: 6, fontSize: 11.5))
                }
            }
            .padding(.horizontal, 4)
        }
        .onChange(of: recorder.role) { _, newValue in
            model.hotkeyRecording = newValue != nil
        }
        .onDisappear {
            recorder.cancel()
            model.hotkeyRecording = false
        }
    }

    private func shortcutEditor(role: HotkeyRole, title: String, detail: String,
                                combo: HotkeyCombo, presets: [HotkeyOption]) -> some View {
        let recording = recorder.role == role
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 11) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.semibold(13)).foregroundStyle(Palette.ink)
                    Text(detail).font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if recording {
                    Text(L("按下新快捷键…", "Press new shortcut…"))
                        .font(Typo.caption(11)).foregroundStyle(Palette.blueDeep)
                    Button(L("取消", "Cancel")) { recorder.cancel() }
                        .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 11, vPadding: 5, fontSize: 11.5))
                } else {
                    KeyCap(text: combo.label)
                    Button(L("录制", "Record")) {
                        recorder.begin(role,
                                       talk: model.settings.effectiveTalkCombo,
                                       stop: model.settings.effectiveStopCombo) { savedRole, newCombo in
                            var s = model.settings
                            switch savedRole {
                            case .talk: s.effectiveTalkCombo = newCombo
                            case .stop: s.effectiveStopCombo = newCombo
                            }
                            model.settings = s
                        }
                    }
                    .buttonStyle(GlassButtonStyle(prominent: true, radius: 11, hPadding: 12, vPadding: 6, fontSize: 11.5))
                    if combo != (role == .talk ? HotkeyCombo.ctrlSpace : HotkeyCombo.escape) {
                        Button(L("恢复默认", "Reset")) {
                            var s = model.settings
                            switch role {
                            case .talk: s.effectiveTalkCombo = .ctrlSpace
                            case .stop: s.effectiveStopCombo = .escape
                            }
                            model.settings = s
                        }
                        .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 11, vPadding: 5, fontSize: 11.5))
                    }
                }
            }
            if recording {
                Text(role == .talk
                     ? L("按下新的组合键（需含 ⌃ ⌥ ⇧ ⌘ 之一）；按 Esc 取消录制。", "Press a new combo (must include ⌃ ⌥ ⇧ or ⌘); press Esc to cancel.")
                     : L("按下新的急停键（Esc 或含 ⌃ ⌥ ⇧ ⌘ 的组合）；点「取消」退出录制。", "Press a new stop key (Esc or a combo with ⌃ ⌥ ⇧ ⌘); click Cancel to stop recording."))
                    .font(Typo.caption(10.5)).foregroundStyle(Palette.blueDeep)
            }
            if !presets.isEmpty {
                HStack(spacing: 6) {
                    Text(L("快捷预设", "Presets")).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                    ForEach(presets) { opt in
                        let selected = combo == opt.combo
                        Button {
                            var s = model.settings
                            s.effectiveTalkCombo = opt.combo
                            model.settings = s
                        } label: {
                            Text(opt.label)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(selected ? Color.white : Palette.ink2)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(
                                    Capsule().fill(selected
                                                   ? AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x59AEFF), Palette.blue], startPoint: .top, endPoint: .bottom))
                                                   : AnyShapeStyle(Color.white.opacity(0.55)))
                                )
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.8), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(recording ? Color.white.opacity(0.78) : Color.white.opacity(0.36)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(recording ? Palette.blue.opacity(0.55) : Color.white.opacity(0.65), lineWidth: 1))
    }

    private func shortcutRow(_ keys: [String], _ desc: String) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) { ForEach(Array(keys.enumerated()), id: \.offset) { _, k in KeyCap(text: k) } }
            Text(desc).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Privacy pane

struct PrivacyPane: View {
    @ObservedObject var model: AppModel
    @State private var cleared = false
    @State private var wiped = false
    @State private var showWipeConfirm = false
    @State private var exportNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            PaneHeader(title: L("隐私", "Privacy"), subtitle: L("初羽不上传遥测，不保存账号；所有设置都在本机，密钥只保存在系统钥匙串。", "Fledge sends no telemetry and keeps no account; all settings stay on this Mac and keys live only in the system Keychain."))

            GlassToggleRow(
                title: L("按需拍摄摄像头画面", "On-demand camera snapshots"),
                subtitle: L("默认关闭，摄像头平时保持关闭、不采集也不预览。打开后，只有你明确提问（例如“我手里拿的是什么”）时才临时拍一张静止画面：开启时与首次使用时会请求 macOS 摄像头权限；拍到的画面与屏幕截图一样作为图片输入随该次请求发给当前模型分析，拍完立即关闭并释放摄像头；不保存、不写入历史/日志/诊断包；隐私模式下不会使用。", "Off by default — the camera stays off and never captures or previews. When on, it only takes one still frame when you explicitly ask (e.g. “What am I holding?”), after requesting macOS camera permission when enabled and on first use. That still is sent as image input with that one request to your current model — just like a screenshot — and the camera is closed and released right after. Nothing is saved to history, logs or diagnostics, and it is never used in Private mode."),
                isOn: Binding(
                    get: { model.settings.allowsCameraSnapshots },
                    set: { model.setCameraSnapshotsAllowed($0) }
                )
            )
            if model.settings.allowsCameraSnapshots {
                CameraPrivacyStatusNote(model: model)
            } else {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.ink3)
                        .padding(.top, 1)
                    Text(L("首次打开本开关（或在对话里第一次问“我手里拿的是什么”）时，macOS 会弹出摄像头授权请求，点「允许」即可；一次授权长期有效，之后不需要每次手动打开「相机」App。macOS 的「系统设置 › 隐私与安全性 › 摄像头」只会列出曾经请求过权限的应用，也没有手动“+”添加按钮，所以授权前在那里看不到「初羽」属于正常现象。", "The first time you turn this on (or first ask “What am I holding?”), macOS asks for camera access — click “Allow” once and it stays granted, with no need to open the Camera app each time. macOS only lists apps that have requested access under System Settings › Privacy & Security › Camera and offers no “+” button to add one, so Fledge won't appear there until that first request."))
                        .font(Typo.caption(11))
                        .foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 2)
            }
            if let note = model.cameraNotice, !note.isEmpty {
                Text(note)
                    .font(Typo.caption(11))
                    .foregroundStyle(Palette.blueDeep)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }

            GlassToggleRow(
                title: L("发送屏幕截图给视觉模型", "Send screenshots to vision models"),
                subtitle: L("仅当所选模型支持视觉时生效：先在本机按下方设置压缩成 JPEG，再随请求发送给你配置的服务商。关闭后不发送截图（仍会发送前台应用的可交互元素摘要，除非开启隐私模式）。", "Applies only when the selected model supports vision: the screenshot is compressed to JPEG on-device with the settings below, then sent with the request to your provider. When off, no screenshot is sent (the foreground app's interactive element summary is still sent unless Private mode is on)."),
                isOn: OnboardingStyle.settingBinding(model, \.captureVision)
            )

            GlassToggleRow(
                title: L("上下文记忆", "Context memory"),
                subtitle: L("在同一会话里保存并复用最近的历史对话（最多 8 轮）、上一次任务的关键状态与结果，以及你的偏好（默认模式、界面语言、你明确说过的要求，如“以后回答简短一点”），让后续指令不再孤立。只保存在本机，并随每次请求发给当前模型；关闭后不读取也不记录，点控制台「新会话」或「清除全部历史」会立即删除；隐私模式下自动暂停。", "Keeps and reuses the recent dialogue in the same session (up to 8 turns), the last task's key state and result, and your preferences (default mode, interface language, and explicit requests such as “from now on keep it short”) so follow-up instructions are no longer isolated. Stored only on this Mac and sent with each request to your current model; when off it is neither read nor written, “New session” in the Console or “Clear all history” deletes it at once, and Private mode pauses it."),
                isOn: Binding(
                    get: { model.settings.contextMemoryOn },
                    set: { value in
                        var s = model.settings
                        s.contextMemory = value
                        model.settings = s
                    }
                )
            )

            GlassToggleRow(
                title: L("隐私模式", "Private mode"),
                subtitle: L("更严格：无论模型是否支持视觉，都不发送任何屏幕截图，也不发送前台应用的可交互元素（按钮、链接、输入框等）文本摘要；只发送你输入的文字与主屏尺寸等基础上下文。同时会立即取消正在进行的摄像头拍摄并释放摄像头，隐私模式下不会使用摄像头。", "Stricter: no screenshot is ever sent, whether or not the model supports vision, and the foreground app's interactive element summary (buttons, links, fields…) is not sent either — only your text and basic context such as the display size. Any snapshot in flight is cancelled and the camera released at once, and the camera is never used in Private mode."),
                isOn: OnboardingStyle.settingBinding(model, \.privateMode)
            )

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "photo.badge.arrow.down").font(.system(size: 11)).foregroundStyle(Palette.blue)
                    Text(L("截图压缩", "Screenshot compression")).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink)
                    Spacer()
                }
                HStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Text(L("最大边长", "Max edge")).font(Typo.semibold(12)).foregroundStyle(Palette.ink)
                        GlassStepper(
                            value: Binding(
                                get: { model.settings.screenshotMaxEdgePixels },
                                set: { v in var s = model.settings; s.screenshotMaxEdgePixels = v; model.settings = s }
                            ),
                            range: 640...2560, step: 160, suffix: " px"
                        )
                    }
                    HStack(spacing: 8) {
                        Text(L("JPEG 质量", "JPEG quality")).font(Typo.semibold(12)).foregroundStyle(Palette.ink)
                        GlassStepper(
                            value: Binding(
                                get: { model.settings.screenshotQualityPercent },
                                set: { v in var s = model.settings; s.screenshotQualityPercent = v; model.settings = s }
                            ),
                            range: 30...95, step: 5, suffix: "%"
                        )
                    }
                    Spacer(minLength: 0)
                }
                Text(L("只发送最新一张截图：按最长边等比缩小并压缩为 JPEG（默认 1280 px / 62%）。多轮任务的历史轮不重复携带旧截图的 base64，模型始终看到最新画面。", "Only the newest screenshot is sent: scaled so its longest edge fits the limit, then JPEG-compressed (default 1280 px / 62%). Earlier rounds never resend old base64 screenshots — the model always sees the latest frame."))
                    .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(radius: 16, tint: 0.42)

            GlassToggleRow(
                title: L("记录审计日志", "Write audit log"),
                subtitle: L("每次命令执行追加写入 ~/Library/Application Support/Fledge/audit.jsonl（仅当前用户可读 0600，单文件 2 MB，最多保留 5 个文件轮转）。记录时间、模式、命令类型、脱敏参数、决策、原因、耗时与结果，绝不写入 API Key；隐私模式下参数一律打码为 ••••。关闭后不再写入。", "Each executed command is appended to ~/Library/Application Support/Fledge/audit.jsonl (owner-only 0600, 2 MB per file, 5 files kept in rotation): time, mode, command kind, masked argument, decision, reason, elapsed time and result — never API keys. In Private mode every argument is masked as ••••. Turn off to stop writing."),
                isOn: Binding(
                    get: { model.settings.auditOn },
                    set: { value in
                        var s = model.settings
                        s.auditEnabled = value
                        model.settings = s
                    }
                )
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "building.2.fill").font(.system(size: 11)).foregroundStyle(Palette.blue)
                    Text(L("当前会把内容发送到", "Content is currently sent to")).font(Typo.semibold(12.5)).foregroundStyle(Palette.ink)
                }
                Text("\(model.currentProvider.name) · \(model.effectiveBaseURL(for: model.currentProvider))")
                    .font(Typo.mono(11.5)).foregroundStyle(Palette.ink2).textSelection(.enabled)
                Text(L("发送内容：你输入的指令文字、前台应用名与窗口标题；若未开启隐私模式，还会附带前台应用的可交互元素文本摘要（按钮/链接/输入框标题，去重、按视觉顺序，最多 50 项、约 1.5k 字符）；若模型支持视觉、已开启「发送屏幕截图」且未开启隐私模式，还会附带最新一张压缩截图；摄像头画面（需在隐私设置里打开「按需拍摄摄像头画面」且未开启隐私模式）：只有你明确提问（如“我手里拿的是什么”）时才临时拍一张静止画面，拍完立即关闭并释放摄像头，再把这一张 JPEG 作为图片输入随该次请求发给当前模型（仅用于该次回答，不写入历史/日志/诊断包；模型若不接受图片输入会直接提示，不会在对话里保留画面）；语音只发送转写后的文字。若开启「上下文记忆」且未开启隐私模式，还会附带同一会话最近的对话、上一次任务状态与偏好摘要。不会发送钥匙串、密码、安全输入框内容或未出现在屏幕上的文件。", "What is sent: your typed command, foreground app name and window title; unless Private mode is on, the foreground app's interactive element summary (button/link/field labels, deduplicated, in visual order, at most 50 items / ~1.5k chars); if the model supports vision and both screenshot capture and non-Private mode are on, the latest compressed screenshot as well; camera snapshots (only with “On-demand camera snapshots” on in Privacy and outside Private mode) happen only when you explicitly ask (e.g. “What am I holding?”) — one still frame is taken, the camera is closed and released right away, and that JPEG is sent as image input with that one request to your current model (for that answer only — never written to history, logs or diagnostics); voice only sends the transcript. With Context memory on outside Private mode, a compact summary of the session's recent dialogue, last task state and preferences is included as well. Keychain data, passwords, secure-field contents and files not on screen are never sent."))
                    .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glass(radius: 18, tint: 0.46)

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("导出诊断包", "Export diagnostics")).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                    Text(exportNote ?? L("导出文本文件：版本、系统、权限状态、设置（绝不含 API Key）与最近审计日志；隐私模式下自动脱敏参数。", "Exports a text file with version, system, permission states, settings (never API keys) and the recent audit log; arguments are redacted in Private mode."))
                        .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(L("导出诊断包…", "Export diagnostics…")) { exportDiagnostics() }
                    .buttonStyle(GlassButtonStyle(tint: Palette.blue, radius: 12, hPadding: 14, vPadding: 7, fontSize: 12))
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("会话历史", "Session history")).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                    Text(cleared ? L("已清除全部本地历史。", "All local history has been cleared.") : L("当前保存在本机：\(model.sessions.count) 条记录。", "Currently stored on this Mac: \(model.sessions.count) entries."))
                        .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                }
                Spacer()
                Button(L("清除全部历史", "Clear all history")) {
                    model.clearHistory()
                    cleared = true
                }
                .buttonStyle(GlassButtonStyle(tint: Palette.red, radius: 12, hPadding: 14, vPadding: 7, fontSize: 12))
                .disabled(model.sessions.isEmpty)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("清空全部数据", "Clear all data")).font(Typo.semibold(13.5)).foregroundStyle(Palette.ink)
                    Text(wiped ? L("已清空历史、审计日志与设置（恢复默认），并移除钥匙串中保存的全部 API Key。", "History, audit log and settings (reset to defaults) have been cleared, and every API key in the Keychain removed.") : L("删除全部历史记录、审计日志与设置（恢复默认），并移除钥匙串中保存的全部 API Key。操作前会二次确认。", "Deletes all history, the audit log and settings (reset to defaults), and removes every API key stored in the Keychain. Asks for confirmation first."))
                        .font(Typo.caption(11.5)).foregroundStyle(wiped ? Palette.mintDeep : Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(L("清空全部数据…", "Clear all data…")) { showWipeConfirm = true }
                    .buttonStyle(GlassButtonStyle(tint: Palette.red, radius: 12, hPadding: 14, vPadding: 7, fontSize: 12))
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(radius: 18, tint: 0.45)

            HStack(spacing: 8) {
                KeyCap(text: L("钥匙串", "Keychain"))
                Text(L("API Key 通过系统钥匙串（Keychain）按识别到的服务商分别存放，不会写入设置文件、审计日志或诊断包。", "API keys are stored in the system Keychain per detected provider and never written to settings files, the audit log or diagnostics."))
                    .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                Spacer()
            }
            .padding(.horizontal, 4)
        }
        .alert(L("确定清空全部数据？", "Clear all data?"), isPresented: $showWipeConfirm) {
            Button(L("取消", "Cancel"), role: .cancel) {}
            Button(L("清空全部数据", "Clear everything"), role: .destructive) {
                model.wipeAllData()
                wiped = true
                cleared = true
                exportNote = nil
            }
        } message: {
            Text(L("将删除全部历史记录、审计日志和设置（恢复默认），并移除钥匙串中保存的全部 API Key。此操作不可撤销。", "This deletes all history, the audit log and settings (reset to defaults), and removes every API key stored in the Keychain. This cannot be undone."))
        }
    }

    private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.title = L("导出诊断包", "Export Diagnostics")
        panel.nameFieldStringValue = Diagnostics.defaultFileName()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if model.exportDiagnostics(to: url) {
            exportNote = L("已导出到 \(url.path)", "Exported to \(url.path)")
        } else {
            exportNote = L("导出失败：无法写入所选位置。", "Export failed: couldn't write to the selected location.")
        }
    }
}

// MARK: - About pane

struct AboutPane: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                BrandMark(size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Loc.brand).font(Typo.title(26)).foregroundStyle(Palette.ink)
                    Text(L("macOS 语音 + 屏幕桌面助手 · 国产大模型版", "Voice + screen desktop assistant for macOS · built for leading models")).font(Typo.body(13)).foregroundStyle(Palette.ink2)
                    HStack(spacing: 6) {
                        PillTag(text: Diagnostics.versionLabel, tint: Palette.blueDeep, icon: "tag", backgroundTint: Palette.blue)
                        PillTag(text: "macOS 14+", tint: Palette.ink2, icon: "desktopcomputer")
                        PillTag(text: "MIT", tint: Palette.mintDeep, icon: "checkmark.seal", backgroundTint: Palette.mint)
                    }
                }
            }

            Text(L("它像一个坐在你屏幕旁边的助手：你说一句话，它看见当前屏幕、规划步骤，然后一步步操作你的 Mac。支持 DeepSeek、通义千问、Kimi、智谱 GLM、硅基流动、豆包方舟、Ollama 本地模型等任何 OpenAI 兼容接口，并可在设置中自由切换与扩展。", "It sits beside your screen like a helper: say one sentence, and it reads the current screen, plans the steps and operates your Mac one step at a time. Works with DeepSeek, Qwen, Kimi, Zhipu GLM, SiliconFlow, Volcengine Ark, local Ollama models and any OpenAI-compatible API — switch or extend providers freely in Settings."))
                .font(Typo.body(13)).foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)

        }
    }
}
