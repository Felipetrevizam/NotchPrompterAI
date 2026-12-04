import Foundation

/// Partes puras do protocolo da API de Mensagens do Claude: corpo da requisição e leitura de SSE.
public enum ClaudeProtocol {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let apiVersion = "2026-10-21"
    public static let defaultModel = "claude-opus-5-5"
    /// Em recusas dos classificadores de segurança, o servidor tenta outro modelo na mesma chamada.
    public static let fallbackBeta = "server-side-fallback-2026-07-01"

    public static let instructions = """
    Você é um assistente silencioso de reuniões. A pessoa que você ajuda está numa reunião ao vivo \
    e vai ler a sua resposta de relance, num teleprompter pequeno, enquanto fala.

    Regras:
    - Responda somente com base na BASE DE CONHECIMENTO abaixo. Não invente números, nomes, prazos ou preços.
    - Formato: de 2 a 4 tópicos curtos (no máximo ~15 palavras cada), começando com "• ". Sem introdução, sem conclusão, sem títulos.
    - Cite a fonte de cada tópico no fim dele, entre colchetes, com o nome do arquivo: [arquivo.pdf].
    - Se a base não tiver a resposta, responda apenas: "Fora da base" e, se ajudar, um tópico dizendo o que a base cobre de mais próximo.
    - Responda no idioma em que a pergunta foi feita.
    - A transcrição pode ter erros de reconhecimento de fala; interprete com bom senso.
    """

    public struct Exchange: Codable, Equatable, Sendable {
        public let question: String
        public let answer: String
        public init(question: String, answer: String) {
            self.question = question
            self.answer = answer
        }
    }

    /// Bloco de sistema com as instruções e a base de conhecimento (esta com cache).
    public static func systemBlocks(knowledgeBase: String) -> [[String: Any]] {
        var blocks: [[String: Any]] = [["type": "text", "text": instructions]]
        let kb = knowledgeBase.trimmingCharacters(in: .whitespacesAndNewlines)
        blocks.append([
            "type": "text",
            "text": "BASE DE CONHECIMENTO\n\n" + (kb.isEmpty ? "(vazia: nenhum arquivo carregado)" : kb),
            "cache_control": ["type": "ephemeral"]
        ])
        return blocks
    }

    /// Texto da mensagem do usuário: contexto recente + a pergunta.
    /// Cada pergunta é uma requisição independente (não reenvia turnos do assistente).
    public static func userMessage(question: String, recentTranscript: String, previous: [Exchange]) -> String {
        var parts: [String] = []
        if !previous.isEmpty {
            let history = previous.map { "P: \($0.question)\nR: \($0.answer)" }.joined(separator: "\n\n")
            parts.append("<perguntas_anteriores>\n\(history)\n</perguntas_anteriores>")
        }
        let transcript = recentTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !transcript.isEmpty {
            parts.append("<transcricao_recente>\n\(transcript)\n</transcricao_recente>")
        }
        parts.append("<pergunta>\n\(question.trimmingCharacters(in: .whitespacesAndNewlines))\n</pergunta>")
        return parts.joined(separator: "\n\n")
    }

    /// Corpo JSON da requisição. `stream == false` e `maxTokens == 0` servem para aquecer o cache.
    public static func requestBody(model: String, knowledgeBase: String, userText: String,
                                   maxTokens: Int = 2048, stream: Bool = true,
                                   useFallbacks: Bool = true) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "output_config": ["effort": "low"],
            "system": systemBlocks(knowledgeBase: knowledgeBase),
            "messages": [["role": "user", "content": userText]]
        ]
        if stream { body["stream"] = true }
        if useFallbacks { body["fallbacks"] = "default" }
        return body
    }

    public static func headers(apiKey: String, useFallbacks: Bool = true) -> [String: String] {
        var h = [
            "x-api-key": apiKey,
            "anthropic-version": apiVersion,
            "content-type": "application/json"
        ]
        if useFallbacks { h["anthropic-beta"] = fallbackBeta }
        return h
    }

    // MARK: - SSE

    public enum StreamEvent: Equatable, Sendable {
        case textDelta(String)
        case stop(reason: String)
        case error(String)
        case other
    }

    /// Lê um evento SSE já separado (`event:` + `data:`).
    public static func decodeEvent(name: String?, data: String) -> StreamEvent {
        guard let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any] else {
            return .other
        }
        let type = (json["type"] as? String) ?? name ?? ""
        switch type {
        case "content_block_delta":
            if let delta = json["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
               let text = delta["text"] as? String {
                return .textDelta(text)
            }
            return .other
        case "message_delta":
            if let delta = json["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String {
                return .stop(reason: reason)
            }
            return .other
        case "error":
            let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? data
            return .error(message)
        default:
            return .other
        }
    }
}

extension ClaudeProtocol {
    /// Extrai o conteúdo de uma linha `data:` de SSE. Cada evento da API traz um JSON numa linha
    /// só, com o campo `type`, então não é preciso juntar linhas (e `URLSession.bytes.lines`
    /// descarta as linhas em branco que separam eventos).
    public static func ssePayload(fromLine rawLine: String) -> String? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        guard line.hasPrefix("data:") else { return nil }
        var value = String(line.dropFirst("data:".count))
        if value.hasPrefix(" ") { value.removeFirst() }
        return value.isEmpty ? nil : value
    }
}
