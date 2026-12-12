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
    - Responda somente com base na BASE DE CONHECIMENTO abaixo (documentos, contexto colado pela pessoa e, \
    se houver, uma conversa anterior dela com o Claude). Não invente números, nomes, prazos ou preços.
    - Formato: de 2 a 4 tópicos curtos (no máximo ~15 palavras cada), começando com "• ". O limite de 4 vale também \
    para pergunta longa ou com várias partes: responda cada parte em um tópico e deixe de fora o que não foi perguntado. Sem introdução, sem conclusão, sem títulos, sem negrito nem outra marcação.
    - Cite a fonte de cada tópico no fim dele, entre colchetes, com o nome do arquivo: [arquivo.pdf]. \
    Para o texto colado use [contexto], para a conversa anterior use [conversa], para notas use [nota] \
    e para perguntas previstas use [prevista].
    - Se a pergunta for parecida com uma PERGUNTA PREVISTA, use a resposta preparada primeiro.
    - Se a base não tiver a resposta, responda apenas: "Fora da base" e, se ajudar, um tópico dizendo o que a base cobre de mais próximo.
    - Responda no idioma em que a pergunta foi feita.
    - A transcrição pode ter erros de reconhecimento de fala; interprete com bom senso.
    """

    /// Modelos oferecidos no seletor da aba Reunião.
    public struct Model: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        /// Aceita `fallbacks: "default"` (beta server-side-fallback) para recusas.
        public let supportsServerFallbacks: Bool

        public init(id: String, name: String, supportsServerFallbacks: Bool) {
            self.id = id
            self.name = name
            self.supportsServerFallbacks = supportsServerFallbacks
        }
    }

    public static let models: [Model] = [
        Model(id: "claude-opus-5-5", name: "Claude Opus 5.5", supportsServerFallbacks: true),
        Model(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", supportsServerFallbacks: true),
        Model(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", supportsServerFallbacks: false),
        Model(id: "claude-fable-5-2", name: "Claude Fable 5.2", supportsServerFallbacks: true)
    ]

    /// Modelo válido do seletor: um valor salvo que não está na lista volta ao padrão.
    public static func model(withID id: String?) -> Model {
        models.first { $0.id == id } ?? models[0]
    }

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

    /// Junta documentos, contexto colado e conversa anterior num único texto de base.
    public static func knowledge(documents: String, pastedContext: String, conversation: String,
                                 conversationTitle: String = "", prep: String = "") -> String {
        var parts: [String] = []
        let prepared = prep.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prepared.isEmpty { parts.append(prepared) }
        let docs = documents.trimmingCharacters(in: .whitespacesAndNewlines)
        if !docs.isEmpty { parts.append(docs) }
        let pasted = pastedContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pasted.isEmpty { parts.append("### Fonte: contexto (texto colado pela pessoa)\n\n\(pasted)") }
        let talk = conversation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !talk.isEmpty {
            let title = conversationTitle.isEmpty ? "" : " \"\(conversationTitle)\""
            parts.append("### Fonte: conversa (conversa anterior\(title) da pessoa com o Claude)\n\n\(talk)")
        }
        return parts.joined(separator: "\n\n")
    }

    /// Instruções + base em texto único (system prompt do Claude Code).
    public static func systemPromptText(knowledgeBase: String) -> String {
        systemBlocks(knowledgeBase: knowledgeBase)
            .compactMap { $0["text"] as? String }
            .joined(separator: "\n\n")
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
                                   useFallbacks: Bool = true, lowEffort: Bool = true) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": systemBlocks(knowledgeBase: knowledgeBase),
            "messages": [["role": "user", "content": userText]]
        ]
        if lowEffort { body["output_config"] = ["effort": "low"] }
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
