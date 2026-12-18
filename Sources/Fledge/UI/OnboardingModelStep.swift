import SwiftUI
import AppKit

// MARK: - Model selection step (single unified API entry)

@MainActor
enum OnboardingStyle {
    static func settingBinding(_ model: AppModel, _ keyPath: WritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { value in
                var s = model.settings
                s[keyPath: keyPath] = value
                model.settings = s
            }
        )
    }
}

/// Onboarding's model step: one unified API entry instead of a provider grid.
struct ProviderGrid: View {
    @ObservedObject var model: AppModel

    var body: some View {
        UnifiedModelEntry(model: model)
    }
}

// MARK: - Unified API entry (single input area + model dropdown + status)

/// The single place to configure every domestic OpenAI-compatible model:
/// one endpoint + API key area, automatic `GET /models` discovery, and one
/// dropdown aggregating every detected model. Reused in Settings, onboarding
/// and the model picker sheet.
struct UnifiedModelEntry: View {
    @ObservedObject var model: AppModel

    @State private var endpointDraft: String = ""
    @State private var keyDraft: String = ""
    @State private var endpointError: String?
    @FocusState private var endpointFocused: Bool

    private var provider: ProviderPreset { model.apiProvider }

    private var savedKey: String { model.key(for: provider.id) }
    private var hasSavedKey: Bool { !savedKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isLocalEndpoint: Bool {
        guard let host = URLComponents(string: endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }
    private var isDemo: Bool { model.currentProvider.isDemo }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            guidanceBox

            field(label: L("接口地址（OpenAI 兼容）", "API endpoint (OpenAI-compatible)")) {
                HStack(spacing: 8) {
                    providerDropdown
                    TextField("https://api.deepseek.com/v1", text: $endpointDraft)
                        .textFieldStyle(.plain)
                        .font(Typo.mono(11.5))
                        .foregroundStyle(Palette.ink)
                        .focused($endpointFocused)
                        .padding(.horizontal, 11).frame(height: 34)
                        .glassWell(radius: 11, focused: endpointFocused)
                        .onSubmit { commitEndpoint(endpointDraft, triggerDiscovery: true) }
                }
                if let err = endpointError {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9.5)).foregroundStyle(Palette.redDeep)
                        Text(err).font(Typo.caption(10.5)).foregroundStyle(Palette.redDeep)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            field(label: "API Key") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ZStack(alignment: .leading) {
                            if keyDraft.isEmpty {
                                Text(hasSavedKey
                                     ? L("已保存在系统钥匙串（粘贴新 Key 可替换）", "Saved in the system Keychain (paste a new key to replace)")
                                     : provider.keyHint)
                                    .font(Typo.mono(11.5))
                                    .foregroundStyle(Palette.ink3)
                                    .lineLimit(1)
                                    .allowsHitTesting(false)
                            }
                            SecureField("", text: $keyDraft)
                                .textFieldStyle(.plain)
                                .font(Typo.mono(12))
                                .foregroundStyle(Palette.ink)
                                .onSubmit { commitKey(keyDraft, endpoint: endpointDraft) }
                        }
                        .padding(.horizontal, 11).frame(height: 34)
                        .glassWell(radius: 11)

                        if hasSavedKey && !isDemo {
                            Button(L("清除", "Remove")) {
                                keyDraft = ""
                                model.clearUnifiedKey()
                                model.modelDiscovery = .idle
                            }
                            .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 10, vPadding: 6.5, fontSize: 11.5))
                        }
                    }
                    HStack(spacing: 6) {
                        Image(systemName: hasSavedKey ? "checkmark.seal.fill" : "key.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(hasSavedKey ? Palette.mintDeep : Palette.ink3)
                        Text(hasSavedKey
                             ? L("密钥已保存在系统钥匙串，只识别这一次，不写入任何文件", "Key saved in the system Keychain — detected once, never written to files")
                             : L("密钥只保存到系统钥匙串；粘贴后会自动识别可用模型", "Stored only in the system Keychain; pasting it detects available models automatically"))
                            .font(Typo.caption(10.5))
                            .foregroundStyle(hasSavedKey ? Palette.mintDeep : Palette.ink3)
                        if let url = provider.keyURL, !provider.isCustom, !isDemo {
                            Button(L("获取 API Key", "Get API key")) { openExternal(url) }
                                .buttonStyle(.plain)
                                .font(Typo.caption(10.5))
                                .foregroundStyle(Palette.blue)
                        }
                    }
                }
            }

            discoverySection
            demoFooter
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(radius: 22, tint: 0.56)
        .onAppear { syncFromModel(autoDiscover: true) }
        .onChange(of: provider.id) { _, _ in
            keyDraft = ""
            endpointError = nil
            syncFromModel(autoDiscover: true)
        }
        .onChange(of: model.currentProvider.id) { _, _ in
            endpointError = nil
            syncFromModel(autoDiscover: false)
        }
        .onChange(of: endpointDraft) { _, _ in
            endpointError = nil
        }
        .task(id: endpointDraft) {
            let trimmed = endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == model.unifiedEndpoint { return }
            guard isValidEndpoint(trimmed) else {
                endpointError = L("请输入以 http:// 或 https:// 开头的完整接口地址", "Enter a full endpoint URL starting with http:// or https://")
                return
            }
            do { try await Task.sleep(nanoseconds: 800_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            commitEndpoint(trimmed, triggerDiscovery: true)
        }
        .task(id: keyDraft) {
            let trimmed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return }
            let ep = endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidEndpoint(ep) else { return }
            do { try await Task.sleep(nanoseconds: 700_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            commitKey(trimmed, endpoint: ep)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            MonogramBadge(provider: isDemo ? ProviderCatalog.demo : provider, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(L("国产大模型 · 统一 API 入口", "Chinese models · one API entry"))
                        .font(Typo.heading(15)).foregroundStyle(Palette.ink)
                    if isDemo {
                        PillTag(text: L("离线演示", "Offline demo"), tint: Palette.mintDeep, icon: "wifi.slash", backgroundTint: Palette.mint)
                    } else if provider.isCustom {
                        PillTag(text: L("自定义接口", "Custom endpoint"), tint: Palette.blueDeep, icon: "slider.horizontal.3", backgroundTint: provider.tint)
                    } else {
                        PillTag(text: L("已识别：\(provider.name)", "Detected: \(provider.name)"), tint: provider.tint, icon: "checkmark.circle.fill", backgroundTint: provider.tint)
                    }
                }
                Text(L("填一次接口地址与 API Key，自动识别可用模型并汇总到同一个下拉菜单；切换模型后沿用现有调用流程。",
                       "Enter the endpoint and API key once — available models are detected automatically and merged into one dropdown. Picking a model uses the same request flow as before."))
                    .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: DeepSeek example guidance

    private var guidanceBox: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "lightbulb.fill").font(.system(size: 10)).foregroundStyle(Palette.blue)
                Text(L("以 DeepSeek 为例", "DeepSeek example")).font(Typo.semibold(11.5)).foregroundStyle(Palette.ink)
            }
            Text(L("① 接口地址填 https://api.deepseek.com/v1　② API Key 填 DeepSeek 开放平台（platform.deepseek.com › API keys）创建的 sk-… 密钥。换用通义千问、Kimi、智谱 GLM、硅基流动、豆包方舟时，只需把接口地址换成各自 OpenAI 兼容地址（如通义千问 https://dashscope.aliyuncs.com/compatible-mode/v1），填好会自动识别该 API 可用的模型。",
                   "① Endpoint: https://api.deepseek.com/v1. ② API key: the sk-… key created on platform.deepseek.com › API keys. For Qwen, Kimi, Zhipu GLM, SiliconFlow or Doubao Ark, just replace the endpoint with their OpenAI-compatible URL (e.g. Qwen https://dashscope.aliyuncs.com/compatible-mode/v1) — available models are detected automatically."))
                .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Palette.blue.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Palette.blue.opacity(0.20), lineWidth: 1))
    }

    // MARK: Recognition status + inline model dropdown

    /// Compact provider picker placed in front of the endpoint field. Lists
    /// every domestic OpenAI-compatible vendor plus Ollama and the custom
    /// endpoint; switching providers just selects that preset and its default
    /// model, then the usual sync/detection flow takes over.
    private var providerOptions: [ProviderPreset] {
        ProviderCatalog.featured.filter { !$0.isDemo }
    }

    private var providerDropdown: some View {
        Menu {
            ForEach(providerOptions) { p in
                Button {
                    selectProvider(p)
                } label: {
                    HStack {
                        Text(p.name)
                        if p.id == provider.id { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                MonogramBadge(provider: provider, size: 18)
                Text(provider.name)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Palette.ink3)
            }
            .padding(.horizontal, 9)
            .frame(height: 34)
            .glassWell(radius: 11)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L("选择国产大模型", "Choose a Chinese model provider"))
    }

    @ViewBuilder private var discoverySection: some View {
        HStack(alignment: .center, spacing: 9) {
            discoveryStatus
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            modelDropdown
            detectButton
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.34)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.7), lineWidth: 1))
    }

    @ViewBuilder private var discoveryStatus: some View {
        HStack(alignment: .top, spacing: 8) {
            switch model.modelDiscovery {
            case .idle:
                Image(systemName: "sparkle.magnifyingglass").font(.system(size: 11)).foregroundStyle(Palette.ink3)
                Text(hasSavedKey || isLocalEndpoint
                     ? L("点「识别模型」自动识别这个 API 可用的模型。", "Click “Detect models” to list the models this API can call.")
                     : L("填写接口地址和 API Key 后会自动识别可用模型。", "Enter the endpoint and API key — available models are detected automatically."))
                    .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            case .discovering:
                ProgressView().controlSize(.mini).scaleEffect(0.7)
                Text(L("正在识别可用模型…", "Detecting available models…"))
                    .font(Typo.caption(11)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            case .found(let list, let duplicates, let filtered):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Palette.mint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(foundSummary(count: list.count, duplicates: duplicates, filtered: filtered))
                        .font(Typo.caption(11)).foregroundStyle(Palette.mintDeep)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("已汇总到右侧下拉菜单，选择即生效。", "Merged into the dropdown on the right — picking one applies at once."))
                        .font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .empty(let filtered):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundStyle(Palette.amberDeep)
                VStack(alignment: .leading, spacing: 1) {
                    Text(filtered > 0
                         ? L("接口没有返回可用的对话模型（已忽略 \(filtered) 个非对话模型）。", "No chat models returned (ignored \(filtered) non-chat model(s)).")
                         : L("接口没有返回可用的对话模型。", "The API returned no chat models."))
                        .font(Typo.caption(11)).foregroundStyle(Palette.amberDeep)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("请确认该 API 已开通对话模型，或检查接口地址是否正确（需要 OpenAI 兼容的 GET /models）。", "Make sure the API has chat models enabled and the endpoint is OpenAI-compatible with GET /models."))
                        .font(Typo.caption(10.5)).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundStyle(Palette.redDeep)
                Text(message)
                    .font(Typo.caption(11)).foregroundStyle(Palette.redDeep)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var detectButton: some View {
        Button {
            detectModels()
        } label: {
            HStack(spacing: 4) {
                if case .discovering = model.modelDiscovery {
                    ProgressView().controlSize(.mini).scaleEffect(0.65)
                } else {
                    Image(systemName: "arrow.clockwise").font(.system(size: 9.5, weight: .semibold))
                }
                Text(model.modelDiscovery == .idle ? L("识别模型", "Detect models") : L("重新识别", "Refresh"))
            }
        }
        .buttonStyle(GlassButtonStyle(prominent: true, radius: 11, hPadding: 10, vPadding: 6.5, fontSize: 11.5))
        .disabled({ if case .discovering = model.modelDiscovery { return true } else { return false } }())
        .fixedSize()
    }

    private func foundSummary(count: Int, duplicates: Int, filtered: Int) -> String {
        var s = L("已识别 \(count) 个可用模型", "Found \(count) available model(s)")
        if duplicates > 0 { s += L("，已合并 \(duplicates) 个重复项", " · merged \(duplicates) duplicate(s)") }
        if filtered > 0 { s += L("，已忽略 \(filtered) 个非对话模型", " · ignored \(filtered) non-chat model(s)") }
        return s
    }

    // MARK: Model dropdown (inline, in front of the refresh button)

    private var options: [ModelOption] { model.modelPickerOptions }

    private var selectedOption: ModelOption? {
        let current = model.settings.modelId
        return options.first(where: { $0.id == current })
    }

    private var dropdownTitle: String {
        if let sel = selectedOption { return sel.name.isEmpty ? sel.id : sel.name }
        if !model.settings.modelId.isEmpty { return model.settings.modelId }
        return options.isEmpty ? L("暂无可用模型", "No models available") : L("请选择模型", "Choose a model")
    }

    private var dropdownSubtitle: String? {
        if let sel = selectedOption, sel.name != sel.id { return sel.id }
        return nil
    }

    private var modelDropdown: some View {
        Menu {
            ForEach(options) { option in
                Button {
                    model.setModelId(option.id)
                } label: {
                    HStack {
                        Text(option.name == option.id ? option.id : "\(option.name) · \(option.id)")
                        if option.vision { Text(L("视觉", "Vision")) }
                        if option.id == model.settings.modelId { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(dropdownTitle)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(options.isEmpty ? Palette.ink3 : Palette.ink)
                        .lineLimit(1)
                    if let sub = dropdownSubtitle {
                        Text(sub).font(Typo.mono(9.5)).foregroundStyle(Palette.ink2).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if selectedOption?.vision == true {
                    Image(systemName: "eye.fill").font(.system(size: 9.5)).foregroundStyle(Palette.mint)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Palette.ink3)
            }
            .padding(.horizontal, 9).frame(width: 168, height: 34)
            .glassWell(radius: 11)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(options.isEmpty)
        .accessibilityLabel(L("选择模型", "Choose model"))
    }

    // MARK: Offline demo (kept as a tiny secondary option)

    @ViewBuilder private var demoFooter: some View {
        if isDemo {
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash").font(.system(size: 10)).foregroundStyle(Palette.mint)
                Text(L("当前使用离线演示模型（仅预演，不需要 API Key）；填写上面的 API 信息即可切换到真实大模型。", "Currently using the offline demo model (dry run only, no API key needed); enter the API info above to switch to a real model."))
                    .font(Typo.caption(10.5)).foregroundStyle(Palette.ink2)
                Spacer(minLength: 0)
                Button(L("返回 API 模型", "Back to API models")) { model.leaveDemoModel() }
                    .buttonStyle(GlassButtonStyle(radius: 10, hPadding: 9, vPadding: 5, fontSize: 10.5))
            }
        } else {
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button(L("没有 API Key？先用离线演示模型体验（仅预演）", "No API key? Try the offline demo model (dry run only)")) {
                    model.useDemoModel()
                }
                .buttonStyle(.plain)
                .font(Typo.caption(10.5))
                .foregroundStyle(Palette.ink3)
            }
        }
    }

    // MARK: Field helper

    @ViewBuilder private func field<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
            content()
        }
    }

    // MARK: Actions

    private func selectProvider(_ preset: ProviderPreset) {
        keyDraft = ""
        endpointError = nil
        if isDemo {
            if preset.id == provider.id {
                model.leaveDemoModel()
            } else {
                model.switchModel(providerId: preset.id, modelId: preset.defaultModel)
            }
        } else if preset.id != provider.id {
            model.switchModel(providerId: preset.id, modelId: preset.defaultModel)
        } else {
            return
        }
        endpointDraft = model.unifiedEndpoint
    }

    private func syncFromModel(autoDiscover: Bool) {
        endpointDraft = model.unifiedEndpoint
        endpointError = nil
        if autoDiscover { model.discoverModels(manual: false) }
    }

    private func isValidEndpoint(_ raw: String) -> Bool {
        guard let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host, !host.isEmpty else { return false }
        return true
    }

    private func commitEndpoint(_ raw: String, triggerDiscovery: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEndpoint(trimmed) else {
            endpointError = L("请输入以 http:// 或 https:// 开头的完整接口地址", "Enter a full endpoint URL starting with http:// or https://")
            return
        }
        endpointError = nil
        if trimmed == model.unifiedEndpoint {
            if triggerDiscovery { model.discoverModels(manual: false) }
            return
        }
        let ok = model.applyUnifiedAPI(endpoint: trimmed, key: "", discover: triggerDiscovery)
        if !ok {
            endpointError = L("接口地址无效，请检查后重试", "Invalid endpoint — check it and retry")
        } else {
            endpointDraft = trimmed
        }
    }

    private func commitKey(_ raw: String, endpoint: String) {
        let trimmedKey = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }
        let ep = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEndpoint(ep) else {
            endpointError = L("请先填写有效的接口地址，再填写 API Key", "Enter a valid endpoint before the API key")
            return
        }
        if model.applyUnifiedAPI(endpoint: ep, key: trimmedKey, discover: true) {
            keyDraft = ""
            endpointError = nil
        } else {
            endpointError = L("接口地址无效，请检查后重试", "Invalid endpoint — check it and retry")
        }
    }

    private func detectModels() {
        let ep = endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEndpoint(ep) else {
            endpointError = L("请输入以 http:// 或 https:// 开头的完整接口地址", "Enter a full endpoint URL starting with http:// or https://")
            return
        }
        endpointError = nil
        let trimmedKey = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        // Commit any pending edits (endpoint and/or key) without auto-detection,
        // then run a manual detection that reports validation/network errors.
        if ep != model.unifiedEndpoint {
            guard model.applyUnifiedAPI(endpoint: ep, key: trimmedKey, discover: false) else {
                endpointError = L("接口地址无效，请检查后重试", "Invalid endpoint — check it and retry")
                return
            }
            if !trimmedKey.isEmpty { keyDraft = "" }
        } else if !trimmedKey.isEmpty {
            guard model.applyUnifiedAPI(endpoint: ep, key: trimmedKey, discover: false) else { return }
            keyDraft = ""
        }
        model.discoverModels(manual: true)
    }
}
