import Foundation
import Security
import PrompterCore

/// Chamada HTTP direta à API de Mensagens do Claude, com streaming SSE.
final class ClaudeClient {
    enum ClientError: LocalizedError {
        case missingKey
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .missingKey:
                return "Sem chave da API. Cole a chave na aba Reunião ou defina ANTHROPIC_API_KEY."
            case .http(let code, let body):
                return "Erro \(code) da API: \(body.prefix(300))"
            }
        }
    }

    enum Event {
        case text(String)
        case stop(String)
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        return URLSession(configuration: config)
    }()

    /// Variações da requisição, da preferida à mais simples. Se a API recusar um parâmetro
    /// (400 citando "fallback" ou "effort"), tenta a próxima sem ele.
    private func variants(for model: String) -> [(fallbacks: Bool, lowEffort: Bool)] {
        let supportsFallbacks = ClaudeProtocol.model(withID: model).supportsServerFallbacks
        var list: [(Bool, Bool)] = []
        if supportsFallbacks { list.append((true, true)) }
        list.append((false, true))
        list.append((false, false))
        return list
    }

    private func shouldRetry(_ error: Error) -> Bool {
        guard case ClientError.http(400, let body) = error else { return false }
        let lower = body.lowercased()
        return lower.contains("fallback") || lower.contains("effort") || lower.contains("output_config")
    }

    /// Envia uma pergunta e chama `onEvent` (na main thread) a cada pedaço de texto.
    func stream(model: String, apiKey: String, knowledgeBase: String, userText: String,
                onEvent: @escaping (Event) -> Void) async throws {
        let options = variants(for: model)
        for (index, option) in options.enumerated() {
            do {
                try await streamOnce(model: model, apiKey: apiKey, knowledgeBase: knowledgeBase, userText: userText,
                                     useFallbacks: option.fallbacks, lowEffort: option.lowEffort, onEvent: onEvent)
                return
            } catch where index < options.count - 1 && shouldRetry(error) {
                continue
            }
        }
    }

    private func streamOnce(model: String, apiKey: String, knowledgeBase: String, userText: String,
                            useFallbacks: Bool, lowEffort: Bool, onEvent: @escaping (Event) -> Void) async throws {
        let body = ClaudeProtocol.requestBody(model: model, knowledgeBase: knowledgeBase, userText: userText,
                                              maxTokens: 2048, stream: true, useFallbacks: useFallbacks,
                                              lowEffort: lowEffort)
        let request = try makeRequest(body: body, apiKey: apiKey, useFallbacks: useFallbacks)
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var errorBody = ""
            for try await line in bytes.lines { errorBody += line; if errorBody.count > 2000 { break } }
            throw ClientError.http(status, errorBody)
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let payload = ClaudeProtocol.ssePayload(fromLine: line) else { continue }
            switch ClaudeProtocol.decodeEvent(name: nil, data: payload) {
            case .textDelta(let text):
                await MainActor.run { onEvent(.text(text)) }
            case .stop(let reason):
                await MainActor.run { onEvent(.stop(reason)) }
            case .error(let message):
                throw ClientError.http(status, message)
            case .other:
                break
            }
        }
    }

    /// Aquece o cache da base de conhecimento: mesma requisição, sem stream e com max_tokens 0.
    /// Erros são ignorados.
    func warmCache(model: String, apiKey: String, knowledgeBase: String) async {
        for option in variants(for: model) {
            let body = ClaudeProtocol.requestBody(model: model, knowledgeBase: knowledgeBase, userText: "ok",
                                                  maxTokens: 0, stream: false, useFallbacks: option.fallbacks,
                                                  lowEffort: option.lowEffort)
            guard let request = try? makeRequest(body: body, apiKey: apiKey, useFallbacks: option.fallbacks),
                  let (data, response) = try? await session.data(for: request) else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""
            if shouldRetry(ClientError.http(status, text)) { continue }
            return
        }
    }

    private func makeRequest(body: [String: Any], apiKey: String, useFallbacks: Bool) throws -> URLRequest {
        var request = URLRequest(url: ClaudeProtocol.endpoint)
        request.httpMethod = "POST"
        for (key, value) in ClaudeProtocol.headers(apiKey: apiKey, useFallbacks: useFallbacks) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}

/// Chave da API no Keychain (ou na variável de ambiente ANTHROPIC_API_KEY).
enum APIKeyStore {
    private static let service = "io.github.felipetrevizam.notchprompter"
    private static let account = "anthropic-api-key"

    static func load() -> String? {
        if let key = keychainValue(), !key.isEmpty { return key }
        if let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !env.isEmpty { return env }
        return nil
    }

    static var source: String {
        if let key = keychainValue(), !key.isEmpty { return "Keychain" }
        if let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !env.isEmpty { return "ANTHROPIC_API_KEY" }
        return ""
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        delete()
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(trimmed.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func keychainValue() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
