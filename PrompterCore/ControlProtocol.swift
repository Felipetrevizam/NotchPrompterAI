import Foundation

// MARK: - Ferramentas expostas pelo MCP

/// Ferramentas do servidor MCP do NotchPrompter e validação das entradas.
public enum ControlTools {
    public static let maxScriptCharacters = 300_000
    public static let maxContextCharacters = 300_000
    public static let maxNoteCharacters = 100_000
    public static let maxTitleCharacters = 200
    public static let maxQACharacters = 5_000
    public static let maxNotes = 100
    public static let maxQA = 200

    public static let controlActions = ["play", "pause", "reset", "show", "hide", "next_slide", "previous_slide",
                                        "toggle_toolbar", "slide_sync_on", "slide_sync_off",
                                        "go_to_end", "toggle_side_panel", "show_comments", "hide_comments",
                                        "follow_speech_on", "follow_speech_off", "show_answers", "show_script",
                                        "ask_start", "ask_stop"]

    private static func schema(_ properties: [String: [String: Any]], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }

    private static func text(_ description: String, max: Int? = nil) -> [String: Any] {
        var p: [String: Any] = ["type": "string", "description": description]
        if let max { p["maxLength"] = max }
        return p
    }

    /// Lista no formato `tools/list` do MCP.
    public static let definitions: [[String: Any]] = [
        [
            "name": "get_status",
            "description": "NotchPrompter AI (teleprompter de reuniões neste Mac, bundle io.github.felipetrevizam.notchprompter). Mostra o estado do teleprompter: roteiro atual (início e número de slides), posição, contexto da reunião, base de conhecimento, notas, perguntas previstas e modos ligados (rolagem, seguir fala, ouvir reunião). Use antes e depois de preparar uma reunião.",
            "inputSchema": schema([:])
        ],
        [
            "name": "set_script",
            "description": "NotchPrompter AI: Define o roteiro que aparece no teleprompter (substitui o atual e volta ao início). Use um cabeçalho [Slide N] no começo de cada slide; trechos entre colchetes, como [pausa] ou [notas: ...], aparecem esmaecidos e não são lidos em voz alta.",
            "inputSchema": schema(["text": text("Roteiro completo, em texto simples.", max: maxScriptCharacters),
                                   "title": text("Nome da reunião ou da apresentação (opcional).", max: maxTitleCharacters)],
                                  required: ["text"])
        ],
        [
            "name": "import_presentation",
            "description": "NotchPrompter AI: Importa uma apresentação do Mac como roteiro: PPTX (notas do orador de cada slide; sem notas, o texto do slide), PDF (texto por página), TXT ou MD. Recebe o caminho absoluto do arquivo.",
            "inputSchema": schema(["path": text("Caminho absoluto do arquivo (.pptx, .pdf, .txt, .md). Aceita ~.", max: 2048)],
                                  required: ["path"])
        ],
        [
            "name": "set_meeting_context",
            "description": "NotchPrompter AI: Envia o contexto da reunião para o Claude que responde durante a reunião: objetivo, participantes, decisões, números e o resumo desta conversa. É o jeito de levar o conteúdo de um chat do Claude para o teleprompter. Por padrão acrescenta ao contexto existente; use replace=true para substituir.",
            "inputSchema": schema(["text": text("Contexto em texto simples ou Markdown.", max: maxContextCharacters),
                                   "title": text("Título do bloco de contexto (opcional).", max: maxTitleCharacters),
                                   "replace": ["type": "boolean", "description": "true substitui todo o contexto atual; false (padrão) acrescenta."]],
                                  required: ["text"])
        ],
        [
            "name": "set_knowledge_folder",
            "description": "NotchPrompter AI: Escolhe a pasta de documentos da base de conhecimento (PDF, DOCX, PPTX, MD, TXT, CSV, inclusive subpastas). O Claude responde às perguntas da reunião com base nesses arquivos.",
            "inputSchema": schema(["path": text("Caminho absoluto da pasta. Aceita ~.", max: 2048)], required: ["path"])
        ],
        [
            "name": "add_knowledge_note",
            "description": "NotchPrompter AI: Acrescenta uma nota à base de conhecimento da reunião (ex.: tabela de preços, dados do cliente, respostas a objeções). Fica salva até ser apagada com clear_meeting_prep.",
            "inputSchema": schema(["title": text("Título curto da nota.", max: maxTitleCharacters),
                                   "text": text("Conteúdo da nota.", max: maxNoteCharacters)],
                                  required: ["title", "text"])
        ],
        [
            "name": "add_expected_qa",
            "description": "NotchPrompter AI: Registra uma pergunta prevista e a resposta preparada. Durante a reunião, quando alguém fizer uma pergunta parecida, o Claude usa esta resposta primeiro.",
            "inputSchema": schema(["question": text("Pergunta que pode surgir.", max: maxQACharacters),
                                   "answer": text("Resposta preparada, curta, para ler no teleprompter.", max: maxQACharacters)],
                                  required: ["question", "answer"])
        ],
        [
            "name": "clear_meeting_prep",
            "description": "NotchPrompter AI: Apaga a preparação da reunião: notas, perguntas previstas e, se pedido, o contexto. Não mexe no roteiro nem na pasta de documentos.",
            "inputSchema": schema(["include_context": ["type": "boolean", "description": "true também apaga o contexto da reunião."]])
        ],
        [
            "name": "prompter_control",
            "description": "NotchPrompter AI: Controla o teleprompter: play (rolar), pause, reset (voltar ao início), show/hide (mostrar ou esconder), next_slide/previous_slide (ir ao próximo [Slide N] ou ao anterior), toggle_toolbar (mostrar ou esconder a barra de ferramentas), slide_sync_on/slide_sync_off (seguir ou não o slide aberto no PowerPoint/Keynote), go_to_end (ir à última linha do roteiro), toggle_side_panel (mostrar ou esconder o painel lateral), show_comments/hide_comments (mostrar ou esconder os [comentários]), follow_speech_on/follow_speech_off (ligar ou desligar Seguir minha fala: o roteiro acompanha a voz pelo microfone), show_answers/show_script (o prompter mostra as respostas do Claude no lugar do roteiro, ou volta ao roteiro na mesma posição), ask_start/ask_stop (começa a gravar a pergunta de quem está na reunião pelo microfone ou pelo áudio do computador e, ao parar, envia ao Claude; a resposta aparece no prompter).",
            "inputSchema": schema(["action": ["type": "string", "enum": controlActions, "description": "Ação a executar."]],
                                  required: ["action"])
        ]
    ]

    public static var names: [String] { definitions.compactMap { $0["name"] as? String } }

    public struct InvalidArgument: LocalizedError {
        public let message: String
        public init(message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// Texto obrigatório/opcional, aparado e limitado.
    public static func string(_ args: [String: Any], _ key: String, required: Bool = true, max: Int) throws -> String? {
        guard let raw = args[key] else {
            if required { throw InvalidArgument(message: "Falta o parâmetro \"\(key)\".") }
            return nil
        }
        guard let value = raw as? String else { throw InvalidArgument(message: "\"\(key)\" deve ser texto.") }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if required && trimmed.isEmpty { throw InvalidArgument(message: "\"\(key)\" está vazio.") }
        guard trimmed.count <= max else {
            throw InvalidArgument(message: "\"\(key)\" passa do limite de \(max) caracteres (\(trimmed.count)).")
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func bool(_ args: [String: Any], _ key: String) -> Bool {
        args[key] as? Bool ?? false
    }

    /// Caminho absoluto existente (expande ~). `directory` exige pasta; caso contrário, arquivo.
    public static func existingPath(_ args: [String: Any], _ key: String, directory: Bool,
                                    extensions: [String] = []) throws -> URL {
        let raw = try string(args, key, max: 2048)!
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw InvalidArgument(message: "Use um caminho absoluto (\(raw)).") }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) else {
            throw InvalidArgument(message: "Não encontrei \(expanded).")
        }
        if directory, !isDir.boolValue { throw InvalidArgument(message: "\(expanded) não é uma pasta.") }
        if !directory, isDir.boolValue { throw InvalidArgument(message: "\(expanded) é uma pasta, não um arquivo.") }
        let url = URL(fileURLWithPath: expanded, isDirectory: directory).standardizedFileURL
        if !extensions.isEmpty, !extensions.contains(url.pathExtension.lowercased()) {
            throw InvalidArgument(message: "Formato não suportado: .\(url.pathExtension). Use \(extensions.joined(separator: ", ")).")
        }
        return url
    }
}

// MARK: - Mensagens no socket

/// Linha enviada do MCP ao app e a resposta.
public enum ControlMessage {
    public static func request(tool: String, arguments: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["tool": tool, "arguments": arguments])
    }

    public static func parseRequest(_ data: Data) -> (tool: String, arguments: [String: Any])? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tool = json["tool"] as? String else { return nil }
        return (tool, json["arguments"] as? [String: Any] ?? [:])
    }

    public static func response(ok: Bool, text: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["ok": ok, "text": text])) ?? Data("{\"ok\":false}".utf8)
    }

    public static func parseResponse(_ data: Data) -> (ok: Bool, text: String) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (false, "Resposta inválida do NotchPrompter AI.")
        }
        return (json["ok"] as? Bool ?? false, json["text"] as? String ?? "")
    }
}

// MARK: - Servidor MCP (JSON-RPC 2.0 por stdio)

/// Lógica pura do servidor MCP: recebe uma linha JSON-RPC e devolve a resposta (ou nil para notificações).
public struct MCPServerCore {
    public static let serverName = "notchprompter"
    public static let defaultProtocolVersion = "2025-06-18"
    public let version: String
    /// Executa uma ferramenta (repassando ao app) e devolve (sucesso, texto).
    public let call: (String, [String: Any]) -> (ok: Bool, text: String)

    public init(version: String, call: @escaping (String, [String: Any]) -> (ok: Bool, text: String)) {
        self.version = version
        self.call = call
    }

    public func handle(line: Data) -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(),
                           "error": ["code": -32700, "message": "JSON inválido"]])
        }
        let id = json["id"]
        guard let method = json["method"] as? String else {
            return id == nil ? nil : error(id: id, code: -32600, message: "Requisição inválida")
        }
        let params = json["params"] as? [String: Any] ?? [:]
        // Notificações (sem id) não têm resposta.
        guard let id else { return nil }

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            return result(id: id, [
                "protocolVersion": requested ?? Self.defaultProtocolVersion,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": Self.serverName, "title": "NotchPrompter AI", "version": version],
                "instructions": "Ferramentas do NotchPrompter AI, o teleprompter de reuniões instalado neste Mac (bundle io.github.felipetrevizam.notchprompter; não confundir com o NotchPrompter original). Preparam o teleprompter para uma reunião: roteiro, contexto, notas, perguntas previstas e controles. Para levar o conteúdo deste chat, resuma o que importa e envie com set_meeting_context."
            ])
        case "ping":
            return result(id: id, [:])
        case "tools/list":
            return result(id: id, ["tools": ControlTools.definitions])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return error(id: id, code: -32602, message: "Falta o nome da ferramenta")
            }
            guard ControlTools.names.contains(name) else {
                return error(id: id, code: -32602, message: "Ferramenta desconhecida: \(name)")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let outcome = call(name, arguments)
            return result(id: id, ["content": [["type": "text", "text": outcome.text]], "isError": !outcome.ok])
        default:
            return error(id: id, code: -32601, message: "Método não suportado: \(method)")
        }
    }

    private func result(id: Any, _ result: [String: Any]) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func error(id: Any?, code: Int, message: String) -> Data? {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]])
    }

    private func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }
}

// MARK: - Preparação da reunião (notas e perguntas previstas)

public struct MeetingPrep: Codable, Equatable, Sendable {
    public struct Note: Codable, Equatable, Sendable {
        public var title: String
        public var text: String
        public init(title: String, text: String) { self.title = title; self.text = text }
    }

    public struct ExpectedQA: Codable, Equatable, Identifiable, Sendable {
        /// Só para a tela (não vai para o arquivo nem conta na comparação).
        public var id = UUID()
        public var question: String
        public var answer: String
        public var source: String?
        public var keywords: String?

        public init(question: String, answer: String, source: String? = nil, keywords: String? = nil) {
            self.question = question
            self.answer = answer
            self.source = source
            self.keywords = keywords
        }

        private enum CodingKeys: String, CodingKey { case question, answer, source, keywords }

        public static func == (a: Self, b: Self) -> Bool {
            a.question == b.question && a.answer == b.answer && a.source == b.source && a.keywords == b.keywords
        }
    }

    /// Duas perguntas com a mesma chave são a mesma pergunta (sem acento, pontuação e maiúsculas).
    public static func key(_ question: String) -> String { TextNormalizer.words(question).joined(separator: " ") }

    public var notes: [Note] = []
    public var expectedQA: [ExpectedQA] = []

    public init(notes: [Note] = [], expectedQA: [ExpectedQA] = []) {
        self.notes = notes
        self.expectedQA = expectedQA
    }

    public var isEmpty: Bool { notes.isEmpty && expectedQA.isEmpty }

    /// Nota nova; uma nota com o mesmo título é substituída.
    public mutating func add(note: Note) {
        notes.removeAll { $0.title.caseInsensitiveCompare(note.title) == .orderedSame }
        notes.append(note)
        if notes.count > ControlTools.maxNotes { notes.removeFirst(notes.count - ControlTools.maxNotes) }
    }

    /// Pergunta nova no fim; a mesma pergunta é atualizada no lugar, com a fonte e as palavras-chave
    /// que já tinha. Devolve false se a lista está cheia: nunca apaga uma antiga para caber.
    @discardableResult
    public mutating func add(qa: ExpectedQA) -> Bool {
        let key = Self.key(qa.question)
        if let index = expectedQA.firstIndex(where: { Self.key($0.question) == key }) {
            expectedQA[index].question = qa.question
            expectedQA[index].answer = qa.answer
            if let source = qa.source { expectedQA[index].source = source }
            if let keywords = qa.keywords { expectedQA[index].keywords = keywords }
            return true
        }
        guard expectedQA.count < ControlTools.maxQA else { return false }
        expectedQA.append(qa)
        return true
    }

    /// Texto para a base: perguntas previstas primeiro, depois as notas.
    public var knowledgeText: String {
        var parts: [String] = []
        // Na tela, uma pergunta pode estar pela metade: sem resposta, ainda não entra na base.
        let ready = expectedQA.filter { !Self.key($0.question).isEmpty && !$0.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !ready.isEmpty {
            let list = ready.map { item in
                var lines = ["P: \(item.question)"]
                if let keywords = item.keywords, !keywords.isEmpty { lines.append("Palavras-chave: \(keywords)") }
                lines.append("R: \(item.answer)")
                if let source = item.source, !source.isEmpty { lines.append("Fonte da resposta: \(source)") }
                return lines.joined(separator: "\n")
            }.joined(separator: "\n\n")
            parts.append("### Fonte: prevista (perguntas e respostas preparadas; use primeiro quando a pergunta for parecida)\n\n\(list)")
        }
        for note in notes {
            parts.append("### Fonte: nota \"\(note.title)\"\n\n\(note.text)")
        }
        return parts.joined(separator: "\n\n")
    }
}

// MARK: - Marcadores de slide no roteiro

public enum ScriptMarkers {
    /// Posição (em caracteres) de cada `[Slide N]` do roteiro, em ordem.
    public static func slideOffsets(in text: String) -> [(number: Int, offset: Int)] {
        guard let regex = try? NSRegularExpression(pattern: #"\[\s*slide\s+(\d+)[^\]]*\]"#, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard let range = Range(match.range, in: text), let numberRange = Range(match.range(at: 1), in: text),
                  let number = Int(text[numberRange]) else { return nil }
            return (number, text.distance(from: text.startIndex, to: range.lowerBound))
        }
    }

    /// Próximo marcador depois de `position` (com folga para não repetir o atual).
    public static func next(after position: Int, in text: String) -> (number: Int, offset: Int)? {
        slideOffsets(in: text).first { $0.offset > position + 2 }
    }

    /// Marcador anterior ao slide em que `position` está.
    public static func previous(before position: Int, in text: String) -> (number: Int, offset: Int)? {
        let markers = slideOffsets(in: text)
        guard let currentIndex = markers.lastIndex(where: { $0.offset <= position + 2 }) else { return nil }
        return currentIndex > 0 ? markers[currentIndex - 1] : markers[currentIndex]
    }

    /// Slide em que `position` está (nil antes do primeiro marcador).
    public static func current(at position: Int, in text: String) -> Int? {
        slideOffsets(in: text).last { $0.offset <= position + 2 }?.number
    }
}
