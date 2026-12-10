import Foundation
import Security

struct ChatAssistantAPIConfiguration: Codable, Equatable {
    let endpoint: URL
    let model: String
    let key: String

    init?(address: String, model: String, key: String) {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else { return nil }
        // 用户未输入协议头时默认补全 https://；若显式输入了 http:// 等不安全协议则按原样校验并拒绝。
        let normalizedAddress = trimmedAddress.contains("://") ? trimmedAddress : "https://" + trimmedAddress
        guard var parts = URLComponents(string: normalizedAddress),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil else { return nil }
        let path = parts.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        parts.percentEncodedPath = path.isEmpty ? "/v1/chat/completions"
            : "/" + path + (path == "chat/completions" || path.hasSuffix("/chat/completions") ? "" : "/chat/completions")
        guard let endpoint = parts.url else { return nil }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Self.normalizedKey(key)
        guard !model.isEmpty, !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        self.endpoint = endpoint
        self.model = model
        self.key = key
    }

    /// 去除误粘贴的 `Bearer ` 前缀和首尾引号/空白。
    static func normalizedKey(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("bearer ") {
            value = String(value.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if value.count >= 2,
           ((value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'"))) {
            value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }
}

enum ChatAssistantAPIStore {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "com.mistj.nodeseek",
         kSecAttrAccount as String: "chat-assistant-custom-api"]
    }

    /// 无 Keychain 权限（如部分侧载自签包或未签名调试包）时的本机沙盒降级存储文件。
    private static var fallbackFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("nodeseek-ai-assistant", isDirectory: true)
            .appendingPathComponent("api-config.json")
    }

    static func load() -> ChatAssistantAPIConfiguration? {
        if let keychainConfig = loadFromKeychain() {
            return keychainConfig
        }
        return loadFromFallbackFile()
    }

    static func save(_ configuration: ChatAssistantAPIConfiguration) -> Bool {
        guard let data = try? JSONEncoder().encode(configuration) else { return false }
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecSuccess {
            try? FileManager.default.removeItem(at: fallbackFileURL)
            return true
        }
        AppLog.warning(.service, "AI 助手配置写入钥匙串失败 status=\(status)，降级保存到沙盒保护文件")
        return saveToFallbackFile(data)
    }

    static func remove() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        let keychainOK = status == errSecSuccess || status == errSecItemNotFound
        var fileOK = true
        if FileManager.default.fileExists(atPath: fallbackFileURL.path) {
            do {
                try FileManager.default.removeItem(at: fallbackFileURL)
            } catch {
                fileOK = false
            }
        }
        return (keychainOK || status == errSecMissingEntitlement) && fileOK
    }

    private static func loadFromKeychain() -> ChatAssistantAPIConfiguration? {
        var result: CFTypeRef?
        let lookup = query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { _, value in value }
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let decoded = try? JSONDecoder().decode(ChatAssistantAPIConfiguration.self, from: data) else { return nil }
        return ChatAssistantAPIConfiguration(address: decoded.endpoint.absoluteString, model: decoded.model, key: decoded.key)
    }

    private static func loadFromFallbackFile() -> ChatAssistantAPIConfiguration? {
        guard let data = try? Data(contentsOf: fallbackFileURL),
              let decoded = try? JSONDecoder().decode(ChatAssistantAPIConfiguration.self, from: data) else { return nil }
        return ChatAssistantAPIConfiguration(address: decoded.endpoint.absoluteString, model: decoded.model, key: decoded.key)
    }

    private static func saveToFallbackFile(_ data: Data) -> Bool {
        do {
            let dir = fallbackFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            var mutableDir = dir
            try? mutableDir.setResourceValues(resourceValues)
            try data.write(to: fallbackFileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            AppLog.error(.service, "AI 助手配置降级写入失败: \(error.localizedDescription)")
            return false
        }
    }
}

struct ChatAssistantAPIMessage: Codable, Equatable {
    let role: String
    let content: String
}

struct ChatAssistantAPI {
    private struct Request: Encodable {
        let model: String
        let messages: [ChatAssistantAPIMessage]
        let stream: Bool
        let max_tokens: Int?

        init(model: String, messages: [ChatAssistantAPIMessage], stream: Bool, maxTokens: Int? = nil) {
            self.model = model
            self.messages = messages
            self.stream = stream
            self.max_tokens = maxTokens
        }
    }
    private struct Response: Decodable {
        struct Choice: Decodable {
            struct MessageBody: Decodable {
                let role: String?
                let content: String?
                let reasoning_content: String?
            }
            let message: MessageBody?
        }
        let choices: [Choice]?
    }
    private struct ErrorEnvelope: Decodable {
        struct ErrorDetail: Decodable {
            let message: String?
            let type: String?
            let code: String?
        }
        let error: ErrorDetail?
        let message: String?
    }
    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
                let reasoning_content: String?
                let reasoning: String?
            }
            let delta: Delta?
            let message: ChatAssistantAPIMessage?
        }
        let choices: [Choice]?
    }

    enum Failure: LocalizedError, Equatable {
        case rejected
        case httpStatus(Int, message: String?)
        case empty

        var errorDescription: String? {
            switch self {
            case .rejected:
                return ChatAssistantText.text("apiFailed")
            case let .httpStatus(code, message):
                let detail = message?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let detail, !detail.isEmpty {
                    let clipped = detail.count <= 140 ? detail : String(detail.prefix(140)) + "…"
                    return "HTTP \(code)：\(clipped)"
                }
                switch code {
                case 401: return "HTTP 401：API Key 无效或未授权"
                case 403: return "HTTP 403：没有访问权限"
                case 404: return "HTTP 404：接口地址或模型 ID 不存在"
                case 429: return "HTTP 429：请求过于频繁或额度不足"
                case 500...599: return "HTTP \(code)：模型服务暂时不可用"
                default: return "HTTP \(code)：\(ChatAssistantText.text("apiFailed"))"
                }
            case .empty:
                return ChatAssistantText.text("apiEmptyResponse")
            }
        }
    }

    func generate(configuration: ChatAssistantAPIConfiguration, instructions: String, conversation: String,
                  transport: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> String {
        let messages = [
            ChatAssistantAPIMessage(role: "system", content: instructions),
            ChatAssistantAPIMessage(role: "user", content: conversation)
        ]
        return try await chat(configuration: configuration, messages: messages, transport: transport)
    }

    /// 轻量连通性测试，用于配置页保存前一键校验地址、模型和 Key。
    func testConnection(configuration: ChatAssistantAPIConfiguration,
                        transport: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> String {
        let messages = [ChatAssistantAPIMessage(role: "user", content: "Reply with OK.")]
        return try await chat(configuration: configuration, messages: messages, maxTokens: 16, transport: transport)
    }

    func chat(configuration: ChatAssistantAPIConfiguration,
              messages: [ChatAssistantAPIMessage],
              maxTokens: Int? = nil,
              transport: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> String {
        let request = try makeRequest(configuration: configuration, messages: messages, stream: false, maxTokens: maxTokens)
        let data: Data
        let response: URLResponse
        if let transport {
            (data, response) = try await transport(request)
        } else {
            let session = makeSession()
            defer { session.finishTasksAndInvalidate() }
            (data, response) = try await session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.rejected }
        guard (200..<300).contains(http.statusCode) else {
            throw Failure.httpStatus(http.statusCode, message: Self.extractErrorMessage(from: data))
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let message = decoded.choices?.first?.message
        let rawContent = message?.content?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackReasoning = message?.reasoning_content?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (rawContent?.isEmpty == false ? rawContent : fallbackReasoning) ?? ""
        guard !text.isEmpty else {
            throw Failure.empty
        }
        return text
    }

    /// 流式多轮对话；若服务端不支持 SSE、返回 400/405/501 或未返回有效流内容，自动降级为非流式请求。
    func streamChat(configuration: ChatAssistantAPIConfiguration,
                    messages: [ChatAssistantAPIMessage],
                    onDelta: @MainActor @escaping (String) -> Void) async throws -> String {
        do {
            return try await performStreamChat(configuration: configuration, messages: messages, onDelta: onDelta)
        } catch let error as Failure {
            switch error {
            case .empty:
                let fallback = try await chat(configuration: configuration, messages: messages)
                await onDelta(fallback)
                return fallback
            case let .httpStatus(code, _) where code == 400 || code == 405 || code == 501:
                let fallback = try await chat(configuration: configuration, messages: messages)
                await onDelta(fallback)
                return fallback
            default:
                throw error
            }
        }
    }

    private func performStreamChat(configuration: ChatAssistantAPIConfiguration,
                                   messages: [ChatAssistantAPIMessage],
                                   onDelta: @MainActor @escaping (String) -> Void) async throws -> String {
        let request = try makeRequest(configuration: configuration, messages: messages, stream: true)
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.rejected }
        guard (200..<300).contains(http.statusCode) else {
            var errorData = Data()
            for try await byte in bytes {
                errorData.append(byte)
                if errorData.count >= 8_192 { break }
            }
            throw Failure.httpStatus(http.statusCode, message: Self.extractErrorMessage(from: errorData))
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if !contentType.contains("text/event-stream") {
            var rawData = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                rawData.append(byte)
            }
            if let decoded = try? JSONDecoder().decode(Response.self, from: rawData),
               let content = decoded.choices?.first?.message?.content?.trimmingCharacters(in: .whitespacesAndNewlines),
               !content.isEmpty {
                await onDelta(content)
                return content
            }
            // 部分代理未标明 text/event-stream 但实际按 SSE 行返回，继续尝试按行解析。
            if let fallback = Self.parseSSEPayload(String(decoding: rawData, as: UTF8.self)), !fallback.isEmpty {
                await onDelta(fallback)
                return fallback
            }
            throw Failure.empty
        }

        var accumulated = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let delta = Self.extractSSEDelta(from: line) else { continue }
            if delta == "[DONE]" { break }
            accumulated += delta
            await onDelta(accumulated)
        }

        let finalText = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalText.isEmpty else { throw Failure.empty }
        return finalText
    }

    static func extractSSEDelta(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload.isEmpty { return nil }
        if payload == "[DONE]" { return "[DONE]" }
        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data),
              let choice = chunk.choices?.first else {
            return nil
        }
        if let content = choice.delta?.content, !content.isEmpty {
            return content
        }
        if let message = choice.message?.content, !message.isEmpty {
            return message
        }
        return nil
    }

    static func parseSSEPayload(_ text: String) -> String? {
        var result = ""
        for line in text.components(separatedBy: .newlines) {
            guard let delta = extractSSEDelta(from: line) else { continue }
            if delta == "[DONE]" { break }
            result += delta
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func extractErrorMessage(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) {
            if let message = envelope.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
                return message
            }
            if let message = envelope.message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
                return message
            }
        }
        return nil
    }

    private func makeRequest(configuration: ChatAssistantAPIConfiguration,
                             messages: [ChatAssistantAPIMessage],
                             stream: Bool,
                             maxTokens: Int? = nil) throws -> URLRequest {
        var request = URLRequest(url: configuration.endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        if !configuration.key.isEmpty {
            request.setValue("Bearer \(configuration.key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(
            Request(model: configuration.model, messages: messages, stream: stream, maxTokens: maxTokens)
        )
        return request
    }

    private func makeSession() -> URLSession {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.httpCookieStorage = nil
        settings.urlCache = nil
        settings.timeoutIntervalForRequest = 60
        settings.timeoutIntervalForResource = 120
        return URLSession(configuration: settings, delegate: ChatAssistantRedirectPolicy(), delegateQueue: nil)
    }
}

/// 仅允许同域名同端口 HTTPS 重定向，既兼容网关/CDN 路径跳转又防止 API Key 泄漏给第三方域名。
private final class ChatAssistantRedirectPolicy: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let original = task.originalRequest?.url
        let target = request.url
        let sameOrigin = target?.scheme?.lowercased() == "https"
            && target?.host?.lowercased() == original?.host?.lowercased()
            && target?.port == original?.port
        completionHandler(sameOrigin ? request : nil)
    }
}
