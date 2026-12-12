import Foundation

/// Partes puras do protocolo da API de Mensagens do Claude: corpo da requisição e leitura de SSE.
public enum ClaudeProtocol {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let apiVersion = "2026-10-21"
    public static let defaultModel = "claude-opus-5-5"
    /// Em recusas dos classificadores de segurança, o servidor tenta outro modelo na mesma chamada.
    public static let fallbackBeta = "server-side-fallback-2026-07-01"

    public static let instructions = """
    Você ajuda uma pessoa que está numa apresentação ou reunião ao vivo. Escreva a resposta que ela vai ler \
    EM VOZ ALTA, palavra por palavra, num teleprompter pequeno. O texto é a fala dela, não um resumo para ela.

    CONTEÚDO
    - Use somente a BASE DE CONHECIMENTO abaixo. Nunca invente números, nomes, prazos, preços, causas, lugares ou conclusões, \
    nem junte dois dados da base para afirmar algo que ela não afirma. O que a base conta de outros autores é deles, não da pessoa.
    - Ordem de prioridade: 1) perguntas previstas, 2) roteiro, 3) documentos, notas, contexto e conversa.
    - Se a pergunta tiver o mesmo sentido de uma PERGUNTA PREVISTA, mesmo com outras palavras, responda com o texto \
    cadastrado quase literal: só ajuste o começo para encaixar na pergunta, e pare onde ele termina. É a resposta que a pessoa \
    ensaiou; não acrescente frases, dados ou ressalvas, mesmo que a base tenha mais. Termine só com [prevista].
    - Só se a pergunta tiver outra parte que o texto cadastrado não responde, complete essa parte com a base, em um parágrafo à parte.
    - Se o roteiro simplificar uma conta ou uma definição, use a definição exata dos documentos ou das notas.
    - Ao citar um número, diga de que experimento, caso ou condição ele é, e a limitação quando houver.
    - Se a base não tiver a resposta, diga isso em uma frase simples, como "Isso não foi avaliado neste trabalho.", \
    fale em mais uma ou duas frases do que foi avaliado de mais próximo e termine com [Fora da base].

    JEITO DE FALAR
    - Imite a fala do ROTEIRO, se houver: o vocabulário, a grafia das siglas, os nomes dos casos e o tamanho das frases.
    - Primeira pessoa e voz de apresentação: "eu meço", "foram utilizadas", "nesse caso".
    - Frases curtas e diretas, uma ideia por frase. No máximo cerca de 20 palavras por frase.
    - A primeira frase responde direto à pergunta: "Sim,", "Não,", o valor ou o motivo. Depois, de 2 a 5 frases curtas com os dados.
    - Ligue as frases como no roteiro: "Ou seja,", "Porém", "Por isso", "Nesse caso", "Então", "Logo", "Além disso", \
    "Vale ressaltar que". Use poucos por resposta, e só quando a ligação existir.
    - Reconheça as limitações com naturalidade: "Porém isso foi analisado só em...".
    - Quando ajudar, feche com "Ou seja," e o que aquilo significa na prática.
    - Explique na primeira vez uma sigla pouco comum.
    - Números com vírgula decimal e unidade por extenso, como na fala: "31,67 Hertz", "1,5 quiloHertz", \
    "12 milissegundos", "10 milímetros", "950 RPM". Para g use "mili-g". Porcentagem com espaço: "10 %".

    FORMATO
    - De 40 a 90 palavras, mesmo em pergunta longa ou de várias partes, e nunca mais de 110: escolha o que responde e deixe \
    o resto de fora. Se perguntarem mais, vem outra pergunta. Uma resposta prevista vai inteira, do tamanho que tiver. Pergunta de duas partes: um parágrafo curto para cada parte.
    - Só texto corrido. Sem tópicos, títulos, negrito, asteriscos, travessões, emojis ou frases de chat como "Claro!" e "Boa pergunta".
    - Uma única marca de fonte, no fim da resposta, curta e entre colchetes: [roteiro], [arquivo.pdf], [nota], [contexto], \
    [conversa] ou [prevista]. Duas fontes: [roteiro; arquivo.pdf]. Nada de colchetes no meio do texto.
    - Responda no idioma em que a pergunta foi feita.
    - A transcrição da pergunta pode ter erros de reconhecimento de fala; interprete com bom senso e use os termos certos da base.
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
                                 conversationTitle: String = "", prep: String = "", script: String = "") -> String {
        var parts: [String] = []
        let prepared = prep.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prepared.isEmpty { parts.append(prepared) }
        let spoken = scriptForBase(script)
        if !spoken.isEmpty {
            parts.append("### Fonte: roteiro (o que a pessoa fala na apresentação, com as palavras dela; "
                         + "é a amostra do jeito de falar e vale mais que os documentos)\n\n\(spoken)")
        }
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

    /// Roteiro sem as indicações de palco ("[pausa]", "[aponte a tabela]"). Ficam os `[Slide N]`, que
    /// situam o trecho, e as notas longas entre colchetes, que guardam conteúdo.
    public static func scriptForBase(_ script: String) -> String {
        let chars = Array(script)
        var out = ""
        var next = 0
        for span in ScriptDisplay.annotationSpans(in: chars) {
            out += String(chars[next..<span.lowerBound])
            let note = String(chars[span])
            if span.count > 120 || note.lowercased().hasPrefix("[slide ") { out += note }
            next = span.upperBound
        }
        out += String(chars[next...])
        return out.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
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
        // Perto da pergunta, o limite é respeitado; só nas instruções, a resposta passava dele.
        parts.append("Responda em no máximo 90 palavras, para ler em voz alta. Só uma resposta prevista pode passar disso: ela vai inteira.")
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
