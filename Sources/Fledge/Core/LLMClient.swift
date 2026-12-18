import Foundation

enum LLMError: LocalizedError {
    case badURL(String)
    case noAPIKey(String)
    case http(status: Int, message: String)
    case emptyResponse
    case invalidModelList
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .badURL(let s): return L("接口地址无效：\(s)", "Invalid endpoint URL: \(s)")
        case .noAPIKey(let p): return L("\(p) 还没有填写 API Key", "\(p) doesn't have an API key yet")
        case .http(let status, let message): return L("接口返回 \(status)：\(message)", "Server returned \(status): \(message)")
        case .emptyResponse: return L("模型没有返回任何内容", "The model returned nothing")
        case .invalidModelList: return L("接口没有返回可识别的模型列表（需要 OpenAI 兼容的 GET /models）", "The endpoint did not return a recognizable model list (needs an OpenAI-compatible GET /models)")
        case .transport(let message): return L("网络请求失败：\(message)", "Network request failed: \(message)")
        }
    }
}

/// Thin OpenAI-compatible HTTP client (`/chat/completions`, streaming SSE).
/// Works with DeepSeek, Qwen, Kimi, GLM, SiliconFlow, Ark, Ollama and any
/// custom OpenAI-compatible endpoint.
final class LLMClient {

    struct Config {
        var baseURL: String
        var apiKey: String
        var model: String
        var temperature: Double = 0.2
        var maxTokens: Int? = 1600
    }

    /// Join base URL with the chat completions path, tolerating users who pasted
    /// the full endpoint already.
    static func chatEndpoint(_ baseURL: String) -> URL? {
        var s = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/chat/completions") {
            return URL(string: s)
        }
        return URL(string: s + "/chat/completions")
    }

    private func makeRequest(messages: [ChatTurn], config: Config, stream: Bool) throws -> URLRequest {
        let trimmedKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLocal = (URL(string: config.baseURL)?.host ?? "").contains("127.0.0.1") || (URL(string: config.baseURL)?.host ?? "").contains("localhost")
        if trimmedKey.isEmpty && !isLocal && !config.baseURL.isEmpty {
            // Ollama / local servers don't need a key; remote ones do.
            if !(config.baseURL.localizedCaseInsensitiveContains("localhost") || config.baseURL.contains("127.0.0.1")) {
                // Allow empty keys for custom local-compatible endpoints; the server will answer 401.
            }
        }
        guard let url = Self.chatEndpoint(config.baseURL) else { throw LLMError.badURL(config.baseURL) }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }

        var payload: [String: Any] = [
            "model": config.model,
            "stream": stream,
            "temperature": config.temperature,
            "messages": messages.map { turn -> [String: Any] in
                if let img = turn.imageDataURL, !img.isEmpty, turn.role == "user" {
                    return [
                        "role": turn.role,
                        "content": [
                            ["type": "text", "text": turn.text],
                            ["type": "image_url", "image_url": ["url": img]]
                        ]
                    ]
                }
                return ["role": turn.role, "content": turn.text]
            }
        ]
        if let mt = config.maxTokens { payload["max_tokens"] = mt }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return req
    }

    /// Stream assistant text deltas.
    func stream(messages: [ChatTurn], config: Config) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let req = try self.makeRequest(messages: messages, config: config, stream: true)
                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        continuation.finish(throwing: LLMError.transport(L("没有收到 HTTP 响应", "No HTTP response received")))
                        return
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        // Collect error lines with bounded total work (array +
                        // running count) instead of repeatedly appending to a String.
                        var bodyParts: [String] = []
                        var bodyCount = 0
                        for try await line in bytes.lines {
                            bodyParts.append(line)
                            bodyCount += line.count
                            if bodyCount > 1200 { break }
                        }
                        throw LLMError.http(status: http.statusCode, message: Self.extractMessage(bodyParts.joined()))
                    }
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        guard trimmed.hasPrefix("data:") else { continue }
                        var payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        if payload.hasPrefix("data:") { payload = String(payload.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
                        guard let data = payload.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
                            throw LLMError.http(status: http.statusCode, message: msg)
                        }
                        if let choices = obj["choices"] as? [[String: Any]],
                           let delta = choices.first?["delta"] as? [String: Any] {
                            if let content = delta["content"] as? String, !content.isEmpty {
                                continuation.yield(content)
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let e as LLMError {
                    continuation.finish(throwing: e)
                } catch {
                    if (error as NSError).code == NSURLErrorCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: LLMError.transport(error.localizedDescription))
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Models listing endpoint for an OpenAI-compatible base URL. Accepts a
    /// base URL with or without `/v1`, a pasted `/chat/completions` URL, or a
    /// full `/models` URL.
    static func modelsEndpoint(_ baseURL: String) -> URL? {
        var s = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/models") { return URL(string: s) }
        if s.hasSuffix("/chat/completions") {
            s.removeLast("/chat/completions".count)
            while s.hasSuffix("/") { s.removeLast() }
        }
        return URL(string: s + "/models")
    }

    /// Parse model IDs from an OpenAI-style model list response. Tolerates
    /// `{"data": [...]}`, `{"models": [...]}` and a bare array; items may be
    /// strings or objects carrying `id` / `name` / `model`.
    static func parseModelIDs(_ data: Data) throws -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw LLMError.invalidModelList
        }
        let items: [Any]
        if let arr = root as? [Any] {
            items = arr
        } else if let obj = root as? [String: Any] {
            if let arr = obj["data"] as? [Any] {
                items = arr
            } else if let arr = obj["models"] as? [Any] {
                items = arr
            } else {
                throw LLMError.invalidModelList
            }
        } else {
            throw LLMError.invalidModelList
        }
        var ids: [String] = []
        for item in items {
            if let s = item as? String, !s.isEmpty {
                ids.append(s)
            } else if let dict = item as? [String: Any] {
                if let id = dict["id"] as? String, !id.isEmpty {
                    ids.append(id)
                } else if let name = dict["name"] as? String, !name.isEmpty {
                    ids.append(name)
                } else if let model = dict["model"] as? String, !model.isEmpty {
                    ids.append(model)
                }
            }
        }
        return ids
    }

    /// GET `{baseURL}/models` with the same bearer key used for chat. Used by
    /// the unified API entry to discover every model this key can call.
    func listModels(baseURL: String, apiKey: String) async throws -> [String] {
        guard let url = Self.modelsEndpoint(baseURL) else { throw LLMError.badURL(baseURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            if (error as NSError).code == NSURLErrorCancelled { throw CancellationError() }
            throw LLMError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw LLMError.transport(L("没有收到 HTTP 响应", "No HTTP response received"))
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.http(status: http.statusCode, message: Self.extractMessage(body))
        }
        return try Self.parseModelIDs(data)
    }

    /// Non-streaming short request used by the connection test.
    func ping(config: Config) async throws -> String {
        var cfg = config
        cfg.maxTokens = 24
        cfg.temperature = 0
        let c = cfg
        var req = try makeRequest(messages: [
            ChatTurn(role: "user", text: L("请只回复四个字：连接成功", "Reply with exactly: OK"), imageDataURL: nil)
        ], config: c, stream: false)
        req.timeoutInterval = 30
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw LLMError.transport(L("没有收到 HTTP 响应", "No HTTP response received")) }
            guard (200..<300).contains(http.statusCode) else {
                let body = String(data: data, encoding: .utf8) ?? ""
                throw LLMError.http(status: http.statusCode, message: Self.extractMessage(body))
            }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                throw LLMError.emptyResponse
            }
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let e as LLMError {
            throw e
        } catch {
            throw LLMError.transport(error.localizedDescription)
        }
    }

    static func extractMessage(_ body: String) -> String {
        if let data = body.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? [String: Any] {
                if let m = err["message"] as? String { return m }
            }
            if let m = obj["message"] as? String { return m }
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L("未知错误", "Unknown error") : Fmt.truncate(trimmed, 180)
    }
}
