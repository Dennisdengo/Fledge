import Foundation
import SwiftUI

/// Catalog of built-in providers. Every remote provider speaks the
/// OpenAI-compatible `/chat/completions` protocol, so adding a new Chinese
/// model vendor is just one more entry (or the fully custom provider).
/// Names, taglines and notes are bilingual (`Bi`) and resolve at read time.
enum ProviderCatalog {

    static let deepseek = ProviderPreset(
        id: "deepseek",
        name: Bi("DeepSeek", "DeepSeek"),
        monogram: Bi("DS", "DS"),
        tagline: Bi("深度求索 · 中文推理强，性价比高", "DeepSeek · strong reasoning, great value"),
        baseURL: "https://api.deepseek.com/v1",
        keyURL: "https://platform.deepseek.com/api_keys",
        keyHint: Bi("sk-…（DeepSeek 开放平台 API Key）", "sk-… (DeepSeek Platform API key)"),
        models: [
            ModelOption(id: "deepseek-chat", name: Bi("DeepSeek 对话", "DeepSeek Chat"), vision: false,
                        note: Bi("响应快，适合日常指令", "Fast replies for everyday commands")),
            ModelOption(id: "deepseek-reasoner", name: Bi("DeepSeek 深度思考", "DeepSeek Reasoner"), vision: false,
                        note: Bi("先推理再规划，复杂任务更稳", "Reasons before planning — steadier on complex tasks"))
        ],
        defaultModel: "deepseek-chat",
        requiresKey: true,
        isDemo: false,
        isCustom: false,
        region: Bi("国内直连", "Direct in China"),
        tint: Color(hex: 0x4D6BFE)
    )

    static let qwen = ProviderPreset(
        id: "qwen",
        name: Bi("通义千问", "Qwen (Tongyi)"),
        monogram: Bi("通", "Q"),
        tagline: Bi("阿里云百炼 · 支持视觉看屏幕", "Alibaba Cloud Bailian · sees your screen"),
        baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
        keyURL: "https://bailian.console.aliyun.com/?tab=model#/api-key",
        keyHint: Bi("sk-…（阿里云百炼 API Key）", "sk-… (Alibaba Cloud Bailian API key)"),
        models: [
            ModelOption(id: "qwen-vl-max", name: Bi("Qwen-VL-Max", "Qwen-VL-Max"), vision: true,
                        note: Bi("能看屏幕截图，推荐", "Reads screenshots — recommended")),
            ModelOption(id: "qwen-plus", name: Bi("Qwen-Plus", "Qwen-Plus"), vision: false,
                        note: Bi("均衡通用", "Balanced all-rounder")),
            ModelOption(id: "qwen-max", name: Bi("Qwen-Max", "Qwen-Max"), vision: false,
                        note: Bi("能力最强档", "Most capable tier"))
        ],
        defaultModel: "qwen-vl-max",
        requiresKey: true,
        isDemo: false,
        isCustom: false,
        region: Bi("国内直连", "Direct in China"),
        tint: Color(hex: 0x615CED)
    )

    static let kimi = ProviderPreset(
        id: "kimi",
        name: Bi("Kimi", "Kimi"),
        monogram: Bi("K", "K"),
        tagline: Bi("月之暗面 · 长上下文，支持视觉", "Moonshot AI · long context + vision"),
        baseURL: "https://api.moonshot.cn/v1",
        keyURL: "https://platform.moonshot.cn/console/api-keys",
        keyHint: Bi("sk-…（Moonshot 开放平台 API Key）", "sk-… (Moonshot Platform API key)"),
        models: [
            ModelOption(id: "kimi-latest", name: Bi("Kimi 视觉", "Kimi Vision"), vision: true,
                        note: Bi("可理解截图画面", "Understands screenshots")),
            ModelOption(id: "moonshot-v1-8k", name: Bi("Moonshot 8K", "Moonshot 8K"), vision: false,
                        note: Bi("纯文本对话", "Text-only chat"))
        ],
        defaultModel: "kimi-latest",
        requiresKey: true,
        isDemo: false,
        isCustom: false,
        region: Bi("国内直连", "Direct in China"),
        tint: Color(hex: 0x2A2F3A)
    )

    static let glm = ProviderPreset(
        id: "glm",
        name: Bi("智谱 GLM", "Zhipu GLM"),
        monogram: Bi("智", "Z"),
        tagline: Bi("智谱开放平台 · GLM 系列", "Zhipu Open Platform · GLM series"),
        baseURL: "https://open.bigmodel.cn/api/paas/v4",
        keyURL: "https://open.bigmodel.cn/usercenter/apikeys",
        keyHint: Bi("…（智谱开放平台 API Key）", "… (Zhipu Open Platform API key)"),
        models: [
            ModelOption(id: "glm-4v-plus", name: Bi("GLM-4V-Plus", "GLM-4V-Plus"), vision: true,
                        note: Bi("视觉模型，能看屏幕", "Vision model — reads the screen")),
            ModelOption(id: "glm-4-plus", name: Bi("GLM-4-Plus", "GLM-4-Plus"), vision: false,
                        note: Bi("通用旗舰", "Flagship generalist")),
            ModelOption(id: "glm-4-flash", name: Bi("GLM-4-Flash", "GLM-4-Flash"), vision: false,
                        note: Bi("轻量快速", "Lightweight and fast"))
        ],
        defaultModel: "glm-4v-plus",
        requiresKey: true,
        isDemo: false,
        isCustom: false,
        region: Bi("国内直连", "Direct in China"),
        tint: Color(hex: 0x2E6BE6)
    )

    static let siliconFlow = ProviderPreset(
        id: "siliconflow",
        name: Bi("硅基流动", "SiliconFlow"),
        monogram: Bi("硅", "S"),
        tagline: Bi("SiliconFlow · 一个 Key 调多家国产模型", "SiliconFlow · one key, many models"),
        baseURL: "https://api.siliconflow.cn/v1",
        keyURL: "https://cloud.siliconflow.cn/account/ak",
        keyHint: Bi("sk-…（硅基流动 API Key）", "sk-… (SiliconFlow API key)"),
        models: [
            ModelOption(id: "deepseek-ai/DeepSeek-V3", name: Bi("DeepSeek-V3", "DeepSeek-V3"), vision: false,
                        note: Bi("托管版 DeepSeek", "Hosted DeepSeek")),
            ModelOption(id: "Qwen/Qwen2.5-VL-72B-Instruct", name: Bi("Qwen2.5-VL-72B", "Qwen2.5-VL-72B"), vision: true,
                        note: Bi("视觉大模型", "Large vision model")),
            ModelOption(id: "deepseek-ai/DeepSeek-R1", name: Bi("DeepSeek-R1", "DeepSeek-R1"), vision: false,
                        note: Bi("推理模型", "Reasoning model"))
        ],
        defaultModel: "deepseek-ai/DeepSeek-V3",
        requiresKey: true,
        isDemo: false,
        isCustom: false,
        region: Bi("国内直连", "Direct in China"),
        tint: Color(hex: 0x6E56CF)
    )

    static let ark = ProviderPreset(
        id: "ark",
        name: Bi("豆包 · 火山方舟", "Doubao (Ark)"),
        monogram: Bi("豆", "D"),
        tagline: Bi("字节跳动 · 豆包大模型", "ByteDance · Doubao models"),
        baseURL: "https://ark.cn-beijing.volces.com/api/v3",
        keyURL: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey",
        keyHint: Bi("…（火山方舟 API Key；模型可填推理接入点 ID）", "… (Volcano Ark API key; model may be an endpoint ID)"),
        models: [
            ModelOption(id: "doubao-1.5-vision-pro-32k", name: Bi("豆包视觉 Pro", "Doubao Vision Pro"), vision: true,
                        note: Bi("可看截图", "Reads screenshots")),
            ModelOption(id: "doubao-1.5-pro-32k", name: Bi("豆包 Pro", "Doubao Pro"), vision: false,
                        note: Bi("纯文本通用", "Text-only generalist"))
        ],
        defaultModel: "doubao-1.5-vision-pro-32k",
        requiresKey: true,
        isDemo: false,
        isCustom: false,
        region: Bi("国内直连", "Direct in China"),
        tint: Color(hex: 0x1668FF)
    )

    static let ollama = ProviderPreset(
        id: "ollama",
        name: Bi("Ollama 本地", "Ollama (local)"),
        monogram: Bi("O", "O"),
        tagline: Bi("模型跑在本机，屏幕画面不出电脑", "Runs on this Mac — screen stays local"),
        baseURL: "http://127.0.0.1:11434/v1",
        keyURL: nil,
        keyHint: Bi("本地服务无需密钥，留空即可", "No key needed for the local server — leave blank"),
        models: [
            ModelOption(id: "qwen2.5vl:7b", name: Bi("Qwen2.5-VL 7B", "Qwen2.5-VL 7B"), vision: true,
                        note: Bi("本地视觉模型", "Local vision model")),
            ModelOption(id: "qwen3:8b", name: Bi("Qwen3 8B", "Qwen3 8B"), vision: false,
                        note: Bi("本地通用", "Local generalist")),
            ModelOption(id: "deepseek-r1:8b", name: Bi("DeepSeek-R1 8B", "DeepSeek-R1 8B"), vision: false,
                        note: Bi("本地推理", "Local reasoning"))
        ],
        defaultModel: "qwen2.5vl:7b",
        requiresKey: false,
        isDemo: false,
        isCustom: false,
        region: Bi("本机", "On-device"),
        tint: Color(hex: 0x4F6478)
    )

    static let demo = ProviderPreset(
        id: "demo",
        name: Bi("演示模型", "Demo model"),
        monogram: Bi("演", "D"),
        tagline: Bi("内置脚本，不需要密钥和网络", "Built-in script — no key or network needed"),
        baseURL: "",
        keyURL: nil,
        keyHint: Bi("无需密钥", "No key needed"),
        models: [
            ModelOption(id: "fledge-demo", name: Bi("演示模型", "Demo model"), vision: false,
                        note: Bi("固定脚本，用于体验预演流程", "Scripted walkthrough of the dry-run flow"))
        ],
        defaultModel: "fledge-demo",
        requiresKey: false,
        isDemo: true,
        isCustom: false,
        region: Bi("离线", "Offline"),
        tint: Color(hex: 0x18B39A)
    )

    static let custom = ProviderPreset(
        id: "custom",
        name: Bi("自定义接口", "Custom endpoint"),
        monogram: Bi("自", "C"),
        tagline: Bi("任意 OpenAI 兼容接口，接入更多模型", "Any OpenAI-compatible API"),
        baseURL: "https://api.example.com/v1",
        keyURL: nil,
        keyHint: Bi("sk-…（填写你的接口密钥，可留空）", "sk-… (your API key; may be blank)"),
        models: [],
        defaultModel: "",
        requiresKey: false,
        isDemo: false,
        isCustom: true,
        region: Bi("自定义", "Custom"),
        tint: Color(hex: 0x3D8BFF)
    )

    static let all: [ProviderPreset] = [deepseek, qwen, kimi, glm, siliconFlow, ark, ollama, demo, custom]

    static func provider(_ id: String) -> ProviderPreset {
        all.first(where: { $0.id == id }) ?? deepseek
    }

    /// Providers shown on the onboarding grid, in order.
    static let featured: [ProviderPreset] = [deepseek, qwen, kimi, glm, siliconFlow, ark, ollama, demo, custom]

    /// Providers reachable through the unified API entry (all domestic
    /// OpenAI-compatible vendors plus local Ollama).
    static let apiProviders: [ProviderPreset] = [deepseek, qwen, kimi, glm, siliconFlow, ark, ollama]

    /// Detect which built-in provider an endpoint belongs to by its host.
    /// Returns nil for unknown hosts (treated as a custom OpenAI-compatible
    /// endpoint) and for invalid URLs.
    static func detectAPIProvider(_ raw: String) -> ProviderPreset? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host?.lowercased(), !host.isEmpty else { return nil }
        // Local Ollama on its default port gets its identity (and no key).
        if host == "127.0.0.1" || host == "localhost" || host == "::1" {
            return comps.port == 11434 ? ollama : nil
        }
        if host == "api.deepseek.com" || host.hasSuffix(".deepseek.com") { return deepseek }
        if host == "dashscope.aliyuncs.com" || (host.hasPrefix("dashscope.") && host.hasSuffix(".aliyuncs.com")) { return qwen }
        if host == "api.moonshot.cn" || host.hasSuffix(".moonshot.cn") { return kimi }
        if host == "open.bigmodel.cn" || host.hasSuffix(".bigmodel.cn") { return glm }
        if host == "api.siliconflow.cn" || host == "api.siliconflow.com"
            || host.hasSuffix(".siliconflow.cn") || host.hasSuffix(".siliconflow.com") { return siliconFlow }
        if host.hasPrefix("ark.") && host.hasSuffix(".volces.com") { return ark }
        return nil
    }
}

// MARK: - Model aggregation (unified API discovery)

/// Merges model IDs returned by an OpenAI-compatible `GET /models` call into
/// a single dropdown list: trims, ignores non-chat models, merges duplicates
/// (case-insensitive, keeping the first occurrence and preferring catalog
/// metadata for known models) and guesses vision support from the model ID.
enum ModelCatalog {

    struct Aggregate: Equatable {
        var models: [ModelOption]
        var duplicates: Int
        var filtered: Int
    }

    /// Substrings marking non-chat models (embeddings, rerankers, speech,
    /// image/video generators) that should not clutter the chat dropdown.
    static let nonChatTokens: [String] = [
        "embedding", "embed-", "-embed", "bge-", "m3e", "gte-", "rerank",
        "moderation", "whisper", "tts-", "-tts", "asr-", "-asr", "sensevoice",
        "cosyvoice", "funasr", "paraformer", "transcribe", "realtime", "audio",
        "speech", "voice", "dall-e", "gpt-image", "image", "flux", "kolors",
        "cogview", "cogvideo", "wanx", "seedream", "seededit", "seedance",
        "diffusion", "sdxl", "stable-", "midjourney", "video", "ocr"
    ]

    /// Substrings that indicate a model accepts image input.
    static let visionTokens: [String] = [
        "-vl", "vl-", "vision", "-4v", "4v-", "omni", "qvq", "gpt-4o",
        "gpt-4.1", "gpt-5", "claude", "gemini", "internvl", "minicpm-v",
        "llava", "pixtral", "yi-vision", "step-1v", "step-1o", "hunyuan-vision",
        "ernie-4.5-vl", "seed-1.6-vision", "kimi-latest", "kimi-k2.5"
    ]

    static func isChatModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        for token in nonChatTokens where lower.contains(token) { return false }
        return true
    }

    static func looksLikeVision(_ id: String) -> Bool {
        let lower = id.lowercased()
        for token in visionTokens where lower.contains(token) { return true }
        return false
    }

    /// Catalog metadata for a known model ID, across every provider preset.
    static func knownOption(for id: String) -> ModelOption? {
        let target = id.lowercased()
        for p in ProviderCatalog.all where !p.isCustom && !p.isDemo {
            if let hit = p.models.first(where: { $0.id.lowercased() == target }) { return hit }
        }
        return nil
    }

    /// Aggregate raw IDs from `GET /models`: filter non-chat models, merge
    /// duplicates case-insensitively, and enrich known models with catalog
    /// display names / vision flags.
    static func aggregate(rawIDs: [String], customVision: Bool = true) -> Aggregate {
        var seen = Set<String>()
        var out: [ModelOption] = []
        var duplicates = 0
        var filtered = 0
        for raw in rawIDs {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if id.isEmpty { continue }
            if !isChatModel(id) { filtered += 1; continue }
            let key = id.lowercased()
            if seen.contains(key) { duplicates += 1; continue }
            seen.insert(key)
            if let known = knownOption(for: id) {
                out.append(known)
            } else {
                out.append(ModelOption(
                    id: id,
                    name: Bi(id, id),
                    vision: looksLikeVision(id),
                    note: Bi("接口识别", "From API")
                ))
            }
        }
        // `customVision` is kept for API compatibility; discovered models use
        // per-model catalog flags or the ID heuristic above.
        _ = customVision
        return Aggregate(models: out, duplicates: duplicates, filtered: filtered)
    }
}
