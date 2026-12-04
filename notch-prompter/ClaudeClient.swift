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

    /// Envia uma pergunta e chama `onEvent` (na main thread) a cada pedaço de texto.
    func stream(model: String, apiKey: String, knowledgeBase: String, userText: String,
                onEvent: @escaping (Event) -> Void) async throws {
        do {
            try await streamOnce(model: model, apiKey: apiKey, knowledgeBase: knowledgeBase,
                                 userText: userText, useFallbacks: true, onEvent: onEvent)
        } catch ClientError.http(400, let body) where body.contains("fallback") {
            // Conta/plataforma sem o recurso de fallback no servidor: tenta sem ele.
            try await streamOnce(model: model, apiKey: apiKey, knowledgeBase: knowledgeBase,
                                 userText: userText, useFallbacks: false, onEvent: onEvent)
        }
    }

    private func streamOnce(model: String, apiKey: String, knowledgeBase: String, userText: String,
                            useFallbacks: Bool, onEvent: @escaping (Event) -> Void) async throws {
        let body = ClaudeProtocol.requestBody(model: model, knowledgeBase: knowledgeBase, userText: userText,
                                              maxTokens: 2048, stream: true, useFallbacks: useFallbacks)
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
        for useFallbacks in [true, false] {
            let body = ClaudeProtocol.requestBody(model: model, knowledgeBase: knowledgeBase, userText: "ok",
                                                  maxTokens: 0, stream: false, useFallbacks: useFallbacks)
            guard let request = try? makeRequest(body: body, apiKey: apiKey, useFallbacks: useFallbacks),
                  let (data, response) = try? await session.data(for: request) else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""
            if status == 400, text.contains("fallback"), useFallbacks { continue }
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
