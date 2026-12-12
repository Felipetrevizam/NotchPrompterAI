import Foundation
@testable import PrompterCore

/// Casos de teste do núcleo, escritos sem framework para rodarem tanto no `swift test`
/// (via SwiftTestingEntry.swift) quanto em `scripts/run-core-tests.sh` (só swiftc).
struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

func check(_ condition: Bool, _ message: @autoclosure () -> String,
           file: StaticString = #fileID, line: UInt = #line) throws {
    if !condition { throw CheckFailure(description: "\(file):\(line): \(message())") }
}

func checkEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #fileID, line: UInt = #line) throws {
    if a != b { throw CheckFailure(description: "\(file):\(line): \(a) != \(b)") }
}

enum CoreCases {
    static let script = """
    [Slide 1]
    Bom dia a todos. Hoje vou apresentar os resultados do terceiro trimestre.
    [pause] Nossa receita cresceu doze por cento em relação ao ano passado.

    [Slide 2]
    O principal motivo foi a expansão para o mercado do Nordeste.
    Abrimos quatro novas lojas e contratamos sessenta pessoas.

    [Slide 3]
    Para o próximo ano, a meta é dobrar a presença digital e reduzir custos logísticos.
    Obrigado, e fico à disposição para perguntas.
    """

    static let all: [(name: String, run: () throws -> Void)] = [
        ("parcial que recomeça depois de uma pausa", partialRestart),
        ("falhas do Claude Code viram instruções", claudeCodeFailures),
        ("perguntas previstas: arquivo e importação", expectedQuestionsFile),
        ("perguntas previstas: lista antiga, cheia e pela metade", expectedQuestionsList),
        ("roteiro entra na base sem as indicações de palco", scriptInBase),
        ("câmera: faixa escondida no topo do prompter", cameraArea),
        ("normalização remove acentos, pontuação e caixa", normalization),
        ("tokenização ignora colchetes e guarda posições", tokenization),
        ("levenshtein e igualdade aproximada", fuzzyEquality),
        ("alinhador avança com 3+ acertos", alignerAdvances),
        ("alinhador tolera erros de reconhecimento", alignerFuzzy),
        ("alinhador não anda com improviso", alignerIgnoresImprov),
        ("alinhador não anda com menos de 3 palavras", alignerNeedsThreeWords),
        ("salto longo exige 2 confirmações", alignerLongJump),
        ("expressão repetida no roteiro não leva a outro slide", alignerRepeatedPhrase),
        ("alinhador avança progressivamente com parciais", alignerProgressive),
        ("offset em caracteres da posição", alignerCharacterOffset),
        ("detector de perguntas", questionDetector),
        ("PPTX: notas só do placeholder body", pptxNotes),
        ("PPTX: rels e ordem dos slides", pptxRelsAndOrder),
        ("DOCX: texto por parágrafo", docxText),
        ("roteiro com cabeçalhos [Slide N]", scriptBuilder),
        ("SSE: text_delta, stop_reason e erro", sseDecoding),
        ("corpo da requisição do Claude", requestBody),
        ("seletor de modelos", modelPicker),
        ("conversas do Claude Code: leitura das linhas", sessionParsing),
        ("conversas do Claude Code: lista e contexto", sessionList),
        ("MCP: initialize, tools/list e tools/call", mcpCore),
        ("ferramentas: validação de entradas", toolValidation),
        ("preparação: notas e perguntas previstas", meetingPrep),
        ("marcadores [Slide N]", slideMarkers),
        ("socket local: ida e volta", localSocketRoundTrip),
        ("sincronização de slides", slideSync),
        ("exibição sem [comentários] e mapa de posições", displayWithoutAnnotations),
        ("exibição com [comentários]", displayWithAnnotations),
        ("salto de slide cai na primeira palavra falada", slideSpeechStart),
        ("parágrafos para navegação", paragraphNavigation),
        ("PPTX: ordem real dos slides (presentation.xml)", pptxPresentationOrder)
    ]

    static func normalization() throws {
        try checkEqual(TextNormalizer.normalize("Ação!"), "acao")
        try checkEqual(TextNormalizer.normalize("Você,"), "voce")
        try checkEqual(TextNormalizer.normalize("PRÓXIMO"), "proximo")
        try checkEqual(TextNormalizer.words("Olá, mundo! Tudo bem?"), ["ola", "mundo", "tudo", "bem"])
    }

    static func tokenization() throws {
        let text = "[Slide 1] Olá mundo [pause] fim."
        let tokens = TextNormalizer.tokenize(text)
        try checkEqual(tokens.map(\.word), ["ola", "mundo", "fim"])
        let chars = Array(text)
        let first = tokens[0]
        try checkEqual(String(chars[first.characterOffset..<first.characterOffset + first.characterLength]), "Olá")
    }

    static func fuzzyEquality() throws {
        try checkEqual(TextNormalizer.levenshtein("receita", "receitas"), 1)
        try check(TextNormalizer.roughlyEqual("receita", "receitas"), "receita ~ receitas")
        try check(TextNormalizer.roughlyEqual("trimestre", "trimestres"), "plural")
        try check(!TextNormalizer.roughlyEqual("dos", "das"), "palavras curtas exigem igualdade")
        try check(!TextNormalizer.roughlyEqual("lojas", "logos"), "2 edições não casam")
    }

    static func alignerAdvances() throws {
        var aligner = SpeechAligner(script: script)
        try check(aligner.ingest(spokenText: "bom dia a todos hoje vou"), "deveria avançar")
        try checkEqual(aligner.position, 6) // bom dia a todos hoje vou
    }

    static func alignerFuzzy() throws {
        var aligner = SpeechAligner(script: script)
        aligner.ingest(spokenText: "bom dia a todos hoje vou apresentar os resultados")
        let before = aligner.position
        // "receitas" e "crescer" diferem por 1-2 letras; "nosso" ~ "nossa".
        try check(aligner.ingest(spokenText: "do terceiro trimestre nosso receitas cresceu doze"), "deveria avançar")
        try check(aligner.position > before, "posição deveria aumentar")
        let words = aligner.tokens.map(\.word)
        try checkEqual(words[aligner.position - 1], "doze")
    }

    static func alignerIgnoresImprov() throws {
        var aligner = SpeechAligner(script: script)
        aligner.ingest(spokenText: "bom dia a todos hoje vou")
        let before = aligner.position
        try check(!aligner.ingest(spokenText: "antes de começar deixa eu compartilhar a tela aqui rapidinho"),
                  "improviso não deveria mover")
        try checkEqual(aligner.position, before)
    }

    static func alignerNeedsThreeWords() throws {
        var aligner = SpeechAligner(script: script)
        try check(!aligner.ingest(spokenText: "bom dia"), "duas palavras não bastam")
        try checkEqual(aligner.position, 0)
    }

    static func alignerLongJump() throws {
        var aligner = SpeechAligner(script: script)
        aligner.ingest(spokenText: "bom dia a todos hoje vou")
        let before = aligner.position
        // Pula direto para o slide 3 (fora da janela de 30 palavras).
        try check(!aligner.ingest(spokenText: "para o próximo ano a meta é dobrar"), "1ª detecção não salta")
        try checkEqual(aligner.position, before)
        try check(aligner.ingest(spokenText: "para o próximo ano a meta é dobrar a presença digital"), "2ª confirma")
        let words = aligner.tokens.map(\.word)
        try checkEqual(words[aligner.position - 1], "digital")
    }

    /// No ensaio da apresentação, uma expressão técnica que aparece em vários slides levava o
    /// roteiro cinco slides adiante.
    static func alignerRepeatedPhrase() throws {
        let filler = (1...60).map { "enchimento\($0)" }.joined(separator: " ")
        var aligner = SpeechAligner(script: "o primeiro ensaio mostra o resultado principal \(filler) "
                                    + "aqui o erro do nível medido no faceamento foi menor")
        aligner.ingest(spokenText: "o primeiro ensaio mostra")
        let before = aligner.position
        for partial in ["bom então o erro do nível medido", "bom então o erro do nível medido", "bom então o erro do nível medido ali"] {
            try check(!aligner.ingest(spokenText: partial), "seis palavras iguais não bastam para saltar")
        }
        try checkEqual(aligner.position, before)
        // Quem pulou mesmo para lá continua falando, e o roteiro vai junto.
        aligner.ingest(spokenText: "aqui o erro do nível medido no faceamento")
        try check(aligner.ingest(spokenText: "aqui o erro do nível medido no faceamento foi menor"), "salto real")
        try checkEqual(aligner.position, aligner.wordCount)
    }

    static func alignerProgressive() throws {
        var aligner = SpeechAligner(script: script)
        var partial = ""
        let spoken = "bom dia a todos hoje vou apresentar os resultados do terceiro trimestre nossa receita cresceu"
        var last = 0
        for word in spoken.split(separator: " ") {
            partial += (partial.isEmpty ? "" : " ") + word
            aligner.ingest(spokenText: partial)
            try check(aligner.position >= last, "posição nunca volta")
            last = aligner.position
        }
        let words = aligner.tokens.map(\.word)
        try checkEqual(words[aligner.position - 1], "cresceu")
    }

    static func alignerCharacterOffset() throws {
        var aligner = SpeechAligner(script: script)
        aligner.ingest(spokenText: "bom dia a todos hoje vou")
        let offset = aligner.characterOffset(forPosition: aligner.position)
        let chars = Array(script)
        try checkEqual(String(chars[offset..<offset + "apresentar".count]), "apresentar")
        try checkEqual(aligner.characterOffset(forPosition: 0), Array(script).firstIndex(of: "B")!)
    }

    static func questionDetector() throws {
        let questions = [
            "Quanto custa a licença anual",
            "como vocês fazem a integração com o ERP",
            "e qual é o prazo de implantação?",
            "Vocês podem mandar a proposta até sexta",
            "é possível rodar isso on-premise",
            "será que dá para começar em janeiro",
            "What is the pricing model",
            "how does the onboarding work",
            "Por que o custo subiu"
        ]
        for q in questions { try check(QuestionDetector.isQuestion(q), "deveria ser pergunta: \(q)") }
        let statements = [
            "Obrigado pela apresentação",
            "Perfeito, vamos seguir",
            "a gente já usa uma ferramenta parecida",
            "ok",
            "We are happy with the results"
        ]
        for s in statements { try check(!QuestionDetector.isQuestion(s), "não deveria ser pergunta: \(s)") }
    }

    static let notesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <p:notes xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
    <p:cSld><p:spTree>
      <p:sp><p:nvSpPr><p:cNvPr id="2" name="Slide Image"/><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr></p:sp>
      <p:sp><p:nvSpPr><p:cNvPr id="3" name="Notes"/><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr>
        <p:txBody><a:p><a:r><a:t>Falar do </a:t></a:r><a:r><a:t>crescimento</a:t></a:r></a:p><a:p><a:r><a:t>Mencionar o Nordeste</a:t></a:r></a:p></p:txBody></p:sp>
      <p:sp><p:nvSpPr><p:cNvPr id="4" name="Slide Number"/><p:nvPr><p:ph type="sldNum"/></p:nvPr></p:nvSpPr>
        <p:txBody><a:p><a:r><a:t>7</a:t></a:r></a:p></p:txBody></p:sp>
    </p:spTree></p:cSld></p:notes>
    """

    static func pptxNotes() throws {
        try checkEqual(OfficeXML.notesBodyText(Data(notesXML.utf8)), "Falar do crescimento\nMencionar o Nordeste")
        // O texto do slide pega tudo.
        let all = OfficeXML.slideText(Data(notesXML.utf8))
        try check(all.contains("7") && all.contains("Nordeste"), "slideText pega todas as formas")
    }

    static func pptxRelsAndOrder() throws {
        let rels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout2.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide" Target="../notesSlides/notesSlide5.xml"/>
        </Relationships>
        """
        try checkEqual(OfficeXML.notesTarget(relsData: Data(rels.utf8)), "../notesSlides/notesSlide5.xml")
        try checkEqual(OfficeXML.sortedSlideFiles(["slide10.xml", "slide2.xml", "slide1.xml", "slideLayout1.xml"]),
                       ["slide1.xml", "slide2.xml", "slide10.xml"])
    }

    static func docxText() throws {
        let xml = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
        <w:p><w:r><w:t>Preço: </w:t></w:r><w:r><w:t>R$ 10</w:t></w:r></w:p><w:p/><w:p><w:r><w:t>Prazo 30 dias</w:t></w:r></w:p>
        </w:body></w:document>
        """
        try checkEqual(OfficeXML.docxText(Data(xml.utf8)), "Preço: R$ 10\nPrazo 30 dias")
    }

    static func scriptBuilder() throws {
        let s = OfficeXML.buildScript(slides: [(1, " Olá \n"), (2, "Tchau")])
        try checkEqual(s, "[Slide 1]\nOlá\n\n[Slide 2]\nTchau")
    }

    static func sseDecoding() throws {
        let line = #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Olá"}}"#
        let payload = try unwrap(ClaudeProtocol.ssePayload(fromLine: line))
        try checkEqual(ClaudeProtocol.decodeEvent(name: nil, data: payload), .textDelta("Olá"))
        try checkEqual(ClaudeProtocol.ssePayload(fromLine: "event: message_start"), nil)
        let stop = #"{"type":"message_delta","delta":{"stop_reason":"refusal"},"usage":{"output_tokens":3}}"#
        try checkEqual(ClaudeProtocol.decodeEvent(name: "message_delta", data: stop), .stop(reason: "refusal"))
        let err = #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
        try checkEqual(ClaudeProtocol.decodeEvent(name: "error", data: err), .error("Overloaded"))
        let thinking = #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}"#
        try checkEqual(ClaudeProtocol.decodeEvent(name: nil, data: thinking), .other)
    }

    static func requestBody() throws {
        let body = ClaudeProtocol.requestBody(model: "claude-opus-5-5", knowledgeBase: "### Fonte: a.txt\nx",
                                              userText: "pergunta")
        try checkEqual(body["model"] as? String, "claude-opus-5-5")
        try checkEqual(body["max_tokens"] as? Int, 2048)
        try checkEqual(body["stream"] as? Bool, true)
        try checkEqual((body["output_config"] as? [String: String])?["effort"], "low")
        try check(body["thinking"] == nil, "sem parâmetro thinking")
        try check(body["temperature"] == nil, "sem temperature")
        let system = try unwrap(body["system"] as? [[String: Any]])
        try checkEqual(system.count, 2)
        try check(system[0]["cache_control"] == nil, "instruções sem cache próprio")
        try checkEqual((system[1]["cache_control"] as? [String: String])?["type"], "ephemeral")
        // Aquecimento: sem stream e max_tokens 0
        let warm = ClaudeProtocol.requestBody(model: "m", knowledgeBase: "kb", userText: "ok", maxTokens: 0, stream: false)
        try check(warm["stream"] == nil, "aquecimento sem stream")
        try checkEqual(warm["max_tokens"] as? Int, 0)
        // A mensagem do usuário não reenvia turnos do assistente.
        let msgs = try unwrap(body["messages"] as? [[String: Any]])
        try checkEqual(msgs.count, 1)
        try checkEqual(msgs[0]["role"] as? String, "user")
        let text = ClaudeProtocol.userMessage(question: "Q?", recentTranscript: "[Eles] oi",
                                              previous: [.init(question: "A", answer: "B")])
        try check(text.contains("<pergunta>\nQ?\n</pergunta>") && text.contains("[Eles] oi") && text.contains("P: A"),
                  "mensagem do usuário com contexto")
        // JSON serializável
        _ = try JSONSerialization.data(withJSONObject: body)
    }

    static func modelPicker() throws {
        try checkEqual(ClaudeProtocol.model(withID: nil).id, "claude-opus-5-5")
        try checkEqual(ClaudeProtocol.model(withID: "claude-opus-5").id, "claude-opus-5-5") // valor antigo
        try checkEqual(ClaudeProtocol.model(withID: "claude-haiku-5-5").name, "Claude Haiku 5.5")
        try check(!ClaudeProtocol.model(withID: "claude-haiku-5-5").supportsServerFallbacks, "Haiku sem fallbacks")
        try check(ClaudeProtocol.model(withID: "claude-sonnet-5-5").supportsServerFallbacks, "Sonnet com fallbacks")
        let noEffort = ClaudeProtocol.requestBody(model: "claude-fable-5-2", knowledgeBase: "", userText: "x",
                                                  useFallbacks: true, lowEffort: false)
        try check(noEffort["output_config"] == nil, "sem output_config quando lowEffort == false")
        try checkEqual(noEffort["fallbacks"] as? String, "default")
    }

    static func sessionParsing() throws {
        func line(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        let user = try line(["type": "user", "cwd": "/Users/x/Proj", "message": ["role": "user",
            "content": "<system-reminder>ignorar</system-reminder>Qual o preço do plano anual?"]])
        let assistant = try line(["type": "assistant", "message": ["role": "assistant", "content": [
            ["type": "thinking", "thinking": "x"], ["type": "text", "text": "R$ 1.200 por ano."],
            ["type": "tool_use", "name": "Bash", "input": [:]]]]])
        let toolResult = try line(["type": "user", "message": ["role": "user", "content": [
            ["type": "tool_result", "content": "saída"]]]])
        let sidechain = try line(["type": "assistant", "isSidechain": true, "message": ["content": "subagente"]])
        let command = try line(["type": "user", "message": ["content": "<command-name>/clear</command-name>"]])
        let title = try line(["type": "custom-title", "customTitle": "Plano comercial"])
        let m = try unwrap(ClaudeCodeSessions.message(fromLine: user))
        try checkEqual(m.role, .user)
        try checkEqual(m.text, "Qual o preço do plano anual?")
        try checkEqual(ClaudeCodeSessions.message(fromLine: assistant)?.text, "R$ 1.200 por ano.")
        try check(ClaudeCodeSessions.message(fromLine: toolResult) == nil, "tool_result fora")
        try check(ClaudeCodeSessions.message(fromLine: sidechain) == nil, "subagente fora")
        try check(ClaudeCodeSessions.message(fromLine: command) == nil, "comando fora")
        try checkEqual(ClaudeCodeSessions.explicitTitle(fromLine: title), "Plano comercial")
        let jsonl = [user, toolResult, assistant, sidechain].reduce(Data()) { $0 + $1 + Data("\n".utf8) }
        let text = ClaudeCodeSessions.transcript(fromJSONL: jsonl)
        try checkEqual(text, "Pessoa: Qual o preço do plano anual?\n\nClaude: R$ 1.200 por ano.")
        // Corte: mantém o começo e o fim
        let long = (0..<200).map { i in try! line(["type": i % 2 == 0 ? "user" : "assistant",
            "message": ["content": "mensagem \(i) " + String(repeating: "x", count: 50)]]) }
            .reduce(Data()) { $0 + $1 + Data("\n".utf8) }
        let cut = ClaudeCodeSessions.transcript(fromJSONL: long, maxCharacters: 2000)
        try check(cut.count <= 2000, "respeita o limite")
        try check(cut.hasPrefix("Pessoa: mensagem 0 ") && cut.contains("mensagem 199") && cut.contains("omitido"),
                  "primeiro pedido + parte recente")
        try checkEqual(ClaudeCodeSessions.shortTitle("# Planejamento estratégico\n\nmais texto"), "Planejamento estratégico")
        try checkEqual(ClaudeCodeSessions.shortTitle(String(repeating: "a", count: 100), limit: 10).count, 10)
    }

    static func sessionList() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("np-sessions-\(UUID().uuidString)")
        let project = root.appendingPathComponent("-Users-x-Proj")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ id: String, _ objects: [[String: Any]], age: TimeInterval) throws {
            let data = try objects.map { try JSONSerialization.data(withJSONObject: $0) }
                .reduce(Data()) { $0 + $1 + Data("\n".utf8) }
            let url = project.appendingPathComponent("\(id).jsonl")
            try data.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try write("a", [["type": "queue-operation"], ["type": "user", "cwd": "/Users/x/Proj",
                        "message": ["content": "Montar o pitch\ncom detalhes"]]], age: 100)
        try write("b", [["type": "user", "cwd": "/Users/x/Outra", "message": ["content": "oi"]],
                        ["type": "custom-title", "customTitle": "Título novo"]], age: 10)
        try write("c", [["type": "user", "message": ["content": "esta é a sessão atual"]]], age: 1)
        let original = try Data(contentsOf: project.appendingPathComponent("a.jsonl"))
        let list = ClaudeCodeSessions.list(root: root, excluding: ["c"])
        try checkEqual(list.map(\.id), ["b", "a"])
        try checkEqual(list[0].title, "Título novo")
        try checkEqual(list[1].title, "Montar o pitch")
        try checkEqual(list[1].folderName, "Proj")
        try checkEqual(try Data(contentsOf: project.appendingPathComponent("a.jsonl")), original)
        let kb = ClaudeProtocol.knowledge(documents: "### Fonte: a.md\n\nA", pastedContext: "colado",
                                          conversation: "Pessoa: oi", conversationTitle: "T")
        try check(kb.hasPrefix("### Fonte: a.md") && kb.contains("### Fonte: contexto") && kb.contains("conversa anterior \"T\""),
                  "base com contexto e conversa")
        try checkEqual(ClaudeProtocol.knowledge(documents: "", pastedContext: " ", conversation: ""), "")
    }

    static func mcpCore() throws {
        var calls: [(String, [String: Any])] = []
        let core = MCPServerCore(version: "1.0") { name, args in
            calls.append((name, args))
            return (name != "get_status", "feito: \(name)")
        }
        func send(_ object: [String: Any]) throws -> [String: Any]? {
            let line = try JSONSerialization.data(withJSONObject: object)
            guard let out = core.handle(line: line) else { return nil }
            return try unwrap(JSONSerialization.jsonObject(with: out) as? [String: Any])
        }
        let initResult = try unwrap(send(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                          "params": ["protocolVersion": "2025-03-26", "capabilities": [:],
                                                     "clientInfo": ["name": "t", "version": "1"]]])?["result"] as? [String: Any])
        try checkEqual(initResult["protocolVersion"] as? String, "2025-03-26")
        try checkEqual((initResult["serverInfo"] as? [String: Any])?["name"] as? String, "notchprompter")
        try check(try send(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil, "notificação sem resposta")
        let tools = try unwrap((try send(["jsonrpc": "2.0", "id": "a", "method": "tools/list"])?["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        try check(tools.count >= 9, "lista de ferramentas")
        for tool in tools {
            try check((tool["description"] as? String ?? "").count > 30, "descrição de \(tool["name"] ?? "")")
            try checkEqual((tool["inputSchema"] as? [String: Any])?["type"] as? String, "object")
        }
        let call = try unwrap(send(["jsonrpc": "2.0", "id": 3, "method": "tools/call",
                                    "params": ["name": "set_script", "arguments": ["text": "[Slide 1]\nOlá"]]]))
        let result = try unwrap(call["result"] as? [String: Any])
        try checkEqual(result["isError"] as? Bool, false)
        try checkEqual(((result["content"] as? [[String: Any]])?.first)?["text"] as? String, "feito: set_script")
        try checkEqual(calls.last?.0, "set_script")
        try checkEqual(calls.last?.1["text"] as? String, "[Slide 1]\nOlá")
        let status = try unwrap((try send(["jsonrpc": "2.0", "id": 4, "method": "tools/call",
                                           "params": ["name": "get_status"]])?["result"] as? [String: Any]))
        try checkEqual(status["isError"] as? Bool, true)
        let unknown = try unwrap(send(["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "rm_rf"]]))
        try checkEqual((unknown["error"] as? [String: Any])?["code"] as? Int, -32602)
        try checkEqual(calls.count, 2) // a ferramenta desconhecida não chega ao app
        let missing = try unwrap(send(["jsonrpc": "2.0", "id": 6, "method": "resources/list"]))
        try checkEqual((missing["error"] as? [String: Any])?["code"] as? Int, -32601)
        let bad = try unwrap(core.handle(line: Data("{oops".utf8)))
        try check(String(decoding: bad, as: UTF8.self).contains("-32700"), "JSON inválido")
    }

    static func toolValidation() throws {
        try checkEqual(try ControlTools.string(["t": "  oi  "], "t", max: 10), "oi")
        try check((try? ControlTools.string([:], "t", max: 10)) == nil, "obrigatório")
        try check((try? ControlTools.string(["t": "   "], "t", max: 10)) == nil, "vazio")
        try check((try? ControlTools.string(["t": 3], "t", max: 10)) == nil, "tipo")
        try check((try? ControlTools.string(["t": String(repeating: "a", count: 11)], "t", max: 10)) == nil, "limite")
        try check(try ControlTools.string([:], "t", required: false, max: 10) == nil, "opcional")
        let dir = FileManager.default.temporaryDirectory
        try checkEqual(try ControlTools.existingPath(["p": dir.path], "p", directory: true).path, dir.standardizedFileURL.path)
        try check((try? ControlTools.existingPath(["p": "relativo/x"], "p", directory: true)) == nil, "relativo")
        try check((try? ControlTools.existingPath(["p": "/nao/existe/x.pptx"], "p", directory: false)) == nil, "inexistente")
        try check((try? ControlTools.existingPath(["p": dir.path], "p", directory: false)) == nil, "pasta não é arquivo")
        let file = dir.appendingPathComponent("np-\(UUID().uuidString).exe")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try check((try? ControlTools.existingPath(["p": file.path], "p", directory: false, extensions: ["pptx"])) == nil,
                  "extensão")
    }

    static func meetingPrep() throws {
        var prep = MeetingPrep()
        try check(prep.isEmpty && prep.knowledgeText.isEmpty, "vazia")
        prep.add(qa: .init(question: "Qual o preço?", answer: "R$ 10"))
        prep.add(qa: .init(question: "qual o PREÇO", answer: "R$ 12"))
        prep.add(note: .init(title: "Cliente", text: "ACME"))
        prep.add(note: .init(title: "cliente", text: "ACME S.A."))
        try checkEqual(prep.expectedQA.count, 1)
        try checkEqual(prep.expectedQA[0].answer, "R$ 12")
        try checkEqual(prep.notes, [.init(title: "cliente", text: "ACME S.A.")])
        let text = prep.knowledgeText
        try check(text.hasPrefix("### Fonte: prevista") && text.contains("P: qual o PREÇO\nR: R$ 12")
                  && text.contains("### Fonte: nota \"cliente\""), "texto da base")
        let kb = ClaudeProtocol.knowledge(documents: "DOCS", pastedContext: "", conversation: "", prep: text)
        try check(kb.hasPrefix("### Fonte: prevista") && kb.hasSuffix("DOCS"), "previstas antes dos documentos")
        let decoded = try JSONDecoder().decode(MeetingPrep.self, from: JSONEncoder().encode(prep))
        try checkEqual(decoded, prep)
    }

    static func expectedQuestionsFile() throws {
        let items: [MeetingPrep.ExpectedQA] = [
            .init(question: "Qual é o prazo?", answer: "Três meses.\n\nFonte: não é rótulo aqui.\n## nem isto\nFim.",
                  source: "proposta, p. 4", keywords: "data, entrega"),
            .init(question: "Quanto custa?", answer: "R$ 12")]
        let parsed = ExpectedQuestions.parse("# Minha lista\n\n" + ExpectedQuestions.markdown(items))
        try checkEqual(parsed.count, 2)
        try checkEqual(parsed[0].answer, "Três meses.\n\nFonte: não é rótulo aqui.\n### nem isto\nFim.")
        try checkEqual(parsed[0].source, "proposta, p. 4")
        try checkEqual(parsed[0].keywords, "data, entrega")
        try checkEqual(parsed[1], items[1])

        let file = "## Quanto custa\r\nR$ 15\r\n\r\n## Quem paga?\r\nO cliente.\r\nfonte: contrato\r\n"
            + "## Sem resposta?\r\n\r\n## quem PAGA\r\nRepetida\r\n## Qual é o prazo?\r\nUm ano."
        var plan = ExpectedQuestions.plan(importing: ExpectedQuestions.parse(file), into: items)
        try checkEqual(plan.added.map(\.question), ["Quem paga?"])
        try checkEqual(plan.added[0].source, "contrato")
        try checkEqual(plan.updated.map(\.answer), ["R$ 15", "Um ano."])
        try checkEqual(plan.updated[1].source, "proposta, p. 4") // o arquivo sem fonte não apaga a da lista
        try checkEqual(plan.invalid, 2)
        plan = ExpectedQuestions.plan(importing: [items[1]], into: items)
        try check(!plan.hasChanges && plan.unchanged == 1 && plan.ignored == 1, "arquivo igual não muda nada")
        try check(ExpectedQuestions.parse("texto sem perguntas").isEmpty, "arquivo sem ##")
    }

    static func expectedQuestionsList() throws {
        // Arquivo salvo por uma versão sem fonte nem palavras-chave.
        let old = #"{"notes":[],"expectedQA":[{"question":"A?","answer":"a"},{"question":"B?","answer":"b"}]}"#
        var prep = try JSONDecoder().decode(MeetingPrep.self, from: Data(old.utf8))
        prep.expectedQA[0].source = "cap. 2"
        prep.add(qa: .init(question: "a", answer: "novo")) // pelo MCP: atualiza no lugar
        try checkEqual(prep.expectedQA.map(\.answer), ["novo", "b"])
        try checkEqual(prep.expectedQA[0].source, "cap. 2")
        try check(prep.knowledgeText.contains("R: novo\nFonte da resposta: cap. 2"), "fonte na base")
        prep.expectedQA.append(.init(question: "Pela metade?", answer: " "))
        try check(!prep.knowledgeText.contains("Pela metade"), "sem resposta não entra na base")
        while prep.expectedQA.count < ControlTools.maxQA { prep.add(qa: .init(question: "q\(prep.expectedQA.count)", answer: "x")) }
        try check(!prep.add(qa: .init(question: "mais uma", answer: "x")), "lista cheia recusa")
        try checkEqual(prep.expectedQA[1].answer, "b")
    }

    static func scriptInBase() throws {
        let long = "[oculto: " + String(repeating: "limitação importante ", count: 8) + "]"
        let script = "[Slide 1]\nBom dia. [pausa]\n[aponte a tabela]\n\nO valor é 31,67 Hertz.\n[Slide 2]\n\(long)\n"
        try checkEqual(ClaudeProtocol.scriptForBase(script), "[Slide 1]\nBom dia.\nO valor é 31,67 Hertz.\n[Slide 2]\n\(long)")
        let base = ClaudeProtocol.knowledge(documents: "DOCS", pastedContext: "", conversation: "", prep: "PREVISTAS", script: script)
        let order = ["PREVISTAS", "### Fonte: roteiro", "DOCS"].compactMap { base.range(of: $0)?.lowerBound }
        try check(order.count == 3 && order == order.sorted(), "previstas, roteiro e documentos, nesta ordem")
        try check(ClaudeProtocol.knowledge(documents: "D", pastedContext: "", conversation: "", script: " \n") == "D", "sem roteiro")
    }

    static func slideMarkers() throws {
        let text = "Intro\n[Slide 1]\nA\n[slide 2 - preço]\nB\n[pausa]\n[Slide 3]\nC"
        let markers = ScriptMarkers.slideOffsets(in: text)
        try checkEqual(markers.map(\.number), [1, 2, 3])
        try checkEqual(markers[0].offset, 6)
        try checkEqual(ScriptMarkers.next(after: 0, in: text)?.number, 1)
        try checkEqual(ScriptMarkers.next(after: markers[0].offset, in: text)?.number, 2)
        try check(ScriptMarkers.next(after: markers[2].offset, in: text) == nil, "sem próximo no fim")
        try checkEqual(ScriptMarkers.previous(before: markers[2].offset + 3, in: text)?.number, 2)
        try checkEqual(ScriptMarkers.previous(before: markers[0].offset, in: text)?.number, 1)
        try check(ScriptMarkers.previous(before: 0, in: text) == nil, "antes do primeiro")
        try checkEqual(ScriptMarkers.current(at: markers[1].offset + 4, in: text), 2)
    }

    static func localSocketRoundTrip() throws {
        let path = "/tmp/np-test-\(getpid()).sock"
        let server = LocalSocket.Server(path: path) { data in
            let request = ControlMessage.parseRequest(data)
            return ControlMessage.response(ok: true, text: "eco \(request?.tool ?? "?") \(request?.arguments["n"] as? Int ?? -1)")
        }
        try server.start()
        defer { server.stop() }
        var info = stat()
        try checkEqual(stat(path, &info), 0)
        try checkEqual(Int(info.st_mode & 0o777), 0o600)
        let reply = try LocalSocket.send(ControlMessage.request(tool: "get_status", arguments: ["n": 7]), path: path)
        let parsed = ControlMessage.parseResponse(reply)
        try check(parsed.ok, "ok")
        try checkEqual(parsed.text, "eco get_status 7")
        let big = String(repeating: "x", count: 500_000)
        let bigReply = try LocalSocket.send(ControlMessage.request(tool: big, arguments: [:]), path: path)
        try checkEqual(ControlMessage.parseResponse(bigReply).text.count, 500_000 + 7) // "eco " + texto + " -1"
    }

    static func slideSync() throws {
        try checkEqual(SlideSync.parse("show|4|12\n", source: .keynote),
                       SlideSync.Reading(source: .keynote, presenting: true, slide: 4, total: 12))
        try checkEqual(SlideSync.parse("edit|2|3", source: .powerPoint)?.label, "PowerPoint · slide 2/3")
        try check(SlideSync.parse("none", source: .keynote) == nil, "sem apresentação")
        try check(SlideSync.parse("show|9|3", source: .keynote) == nil, "slide fora do total")
        let script = "[Slide 1]\nA\n[Slide 2]\nB\n[Slide 3]\nC"
        let offsets = ScriptMarkers.slideOffsets(in: script).map(\.offset)
        let s2 = SlideSync.Reading(source: .powerPoint, presenting: true, slide: 2, total: 3)
        try checkEqual(SlideSync.decide(s2, previous: nil, script: script), .jump(offset: offsets[1]))
        try checkEqual(SlideSync.decide(s2, previous: s2, script: script), .stay)
        let s3 = SlideSync.Reading(source: .powerPoint, presenting: true, slide: 3, total: 3)
        try checkEqual(SlideSync.decide(s3, previous: s2, script: script), .jump(offset: offsets[2]))
        let other = SlideSync.Reading(source: .powerPoint, presenting: true, slide: 2, total: 12)
        guard case .mismatch = SlideSync.decide(other, previous: nil, script: script) else {
            throw CheckFailure(description: "contagem diferente deveria avisar")
        }
        guard case .mismatch = SlideSync.decide(s2, previous: nil, script: "sem marcadores") else {
            throw CheckFailure(description: "sem marcadores deveria avisar")
        }
        // Numeração do roteiro começando em 5: usa a ordem.
        let renumbered = "[Slide 5]\nA\n[Slide 6]\nB\n[Slide 7]\nC"
        try checkEqual(SlideSync.decide(s2, previous: nil, script: renumbered),
                       .jump(offset: ScriptMarkers.slideOffsets(in: renumbered)[1].offset))
    }

    static func displayWithoutAnnotations() throws {
        let display = ScriptDisplay(script: script, showAnnotations: false)
        try check(!display.text.contains("["), "sobrou colchete: \(display.text)")
        try check(display.text.hasPrefix("Bom dia a todos."), "começo: \(display.text.prefix(30))")
        try check(display.text.contains("trimestre.\nNossa receita"), "linha com [pause] perdeu o texto")
        try check(display.text.contains("passado.\n\nO principal"), "bloco do slide 2: \(display.text)")
        try check(!display.text.contains("\n\n\n"), "linhas em branco demais")
        // Cada palavra do roteiro cai na mesma palavra do texto exibido.
        let shown = Array(display.text)
        let original = Array(script)
        for token in TextNormalizer.tokenize(script) {
            let d = display.displayOffset(forScript: token.characterOffset)
            try checkEqual(String(shown[d..<(d + token.characterLength)]),
                           String(original[token.characterOffset..<(token.characterOffset + token.characterLength)]))
            try checkEqual(display.scriptOffset(forDisplay: d), token.characterOffset)
        }
        // Posições dentro de um comentário vão para o texto seguinte; o fim vai para o fim.
        let marker = try unwrap(ScriptMarkers.slideOffsets(in: script).dropFirst().first)
        try check(shown[display.displayOffset(forScript: marker.offset)] == "O", "marcador do slide 2")
        try checkEqual(display.displayOffset(forScript: original.count + 50), shown.count)
        try checkEqual(ScriptDisplay(script: "[só nota]\n[outra]", showAnnotations: false).text, "")
        try checkEqual(ScriptDisplay(script: "a [x] b", showAnnotations: false).text, "a b")
        try checkEqual(ScriptDisplay(script: "lista [1 sem fim", showAnnotations: false).text, "lista [1 sem fim")
    }

    static func displayWithAnnotations() throws {
        let display = ScriptDisplay(script: script, showAnnotations: true)
        try checkEqual(display.text, script)
        try checkEqual(display.annotationRanges.count, 4)
        try checkEqual(display.displayOffset(forScript: 10), 10)
        // As palavras entre colchetes não entram no alinhador.
        let words = TextNormalizer.tokenize("[notas: falar devagar] Bom dia [pausa] a todos").map(\.word)
        try checkEqual(words, ["bom", "dia", "a", "todos"])
    }

    static func slideSpeechStart() throws {
        let tokens = TextNormalizer.tokenize(script)
        let chars = Array(script)
        for marker in ScriptMarkers.slideOffsets(in: script) {
            let start = ScriptNavigation.speechStart(ofMarkerAt: marker.offset, in: script, tokens: tokens)
            try check(start > marker.offset && chars[start] != "[", "slide \(marker.number) caiu em \(start)")
        }
        let notes = "[Slide 1]\n[notas: lembrar do gráfico]\n[notas: mais uma]\nTexto falado.\n\n[Slide 2]\n\n[Slide 3]\nFim."
        let t = TextNormalizer.tokenize(notes)
        let markers = ScriptMarkers.slideOffsets(in: notes)
        let first = ScriptNavigation.speechStart(ofMarkerAt: markers[0].offset, in: notes, tokens: t)
        try check(String(Array(notes)[first..<(first + 5)]) == "Texto", "pulou as notas")
        // Slide sem fala: fica no marcador, não salta para o slide seguinte.
        try checkEqual(ScriptNavigation.speechStart(ofMarkerAt: markers[1].offset, in: notes, tokens: t), markers[1].offset)
    }

    static func paragraphNavigation() throws {
        let tokens = TextNormalizer.tokenize(script)
        let starts = ScriptNavigation.paragraphStarts(in: script, tokens: tokens)
        try checkEqual(starts.count, 3)
        let chars = Array(script)
        try check(starts.allSatisfy { chars[$0] != "[" }, "parágrafo começando em comentário")
        let lines = ScriptNavigation.paragraphStarts(in: "Linha um.\nLinha dois.\n[nota]\nLinha três.",
                                                     tokens: TextNormalizer.tokenize("Linha um.\nLinha dois.\n[nota]\nLinha três."))
        try checkEqual(lines.count, 3)
    }

    static func pptxPresentationOrder() throws {
        // Slides reordenados no PowerPoint: o arquivo slide3.xml é o primeiro.
        let presentation = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>
          <p:sldIdLst><p:sldId id="258" r:id="rId4"/><p:sldId id="256" r:id="rId2"/><p:sldId id="257" r:id="rId3"/></p:sldIdLst>
        </p:presentation>
        """.utf8)
        let rels = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster1.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/>
          <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide2.xml"/>
          <Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide3.xml"/>
        </Relationships>
        """.utf8)
        try checkEqual(OfficeXML.presentationSlideOrder(presentationXML: presentation, relsXML: rels),
                       ["slide3.xml", "slide1.xml", "slide2.xml"])
        try checkEqual(OfficeXML.presentationSlideOrder(presentationXML: Data("lixo".utf8), relsXML: rels), [])
    }

    static func unwrap<T>(_ value: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
        guard let value else { throw CheckFailure(description: "\(file):\(line): valor nulo") }
        return value
    }

    static func partialRestart() throws {
        let long = "Gostaria de entender melhor a sua metodologia"
        try check(TranscriptSegments.restarted(previous: long, new: "Como você"), "trecho novo")
        try check(!TranscriptSegments.restarted(previous: long, new: "Gostaria de"), "correção encurtada")
        try check(!TranscriptSegments.restarted(previous: long, new: long + " como você"), "continua")
        try check(!TranscriptSegments.restarted(previous: long, new: ""), "vazia")
        try check(!TranscriptSegments.restarted(previous: "Quanto", new: "Quantos"), "começo da fala")
    }

    static func claudeCodeFailures() throws {
        let reset = Date(timeIntervalSince1970: 1_797_102_000) // 12/12/2026 19:00 UTC
        let limit = ClaudeCodeFailure.classify("You've hit your session limit · resets 4pm", resetsAt: reset)
        try checkEqual(limit, .limitReached(resetsAt: reset))
        try check(limit.message(timeZone: TimeZone(identifier: "America/Sao_Paulo")!).contains("16:"), limit.message())
        try checkEqual(ClaudeCodeFailure.classify("Claude AI usage limit reached|1797102000"), .limitReached(resetsAt: nil))
        try checkEqual(ClaudeCodeFailure.classify("Not logged in · Please run /login"), .notLoggedIn)
        try checkEqual(ClaudeCodeFailure.classify("API Error: Unable to connect to API (ECONNREFUSED)"), .offline)
        let other = ClaudeCodeFailure.classify("o processo terminou (código 137)")
        try check(other.isTransient && !limit.isTransient, "só a falha desconhecida tenta sozinha")
        try check(other.message().contains("137"), other.message())
    }

    /// Medidas reais do MacBook Air 13" (1470×956, câmera 32 pt, áreas 646 e 645 pt) e o prompter
    /// de 210×180 centralizado, 4 pt acima da borda.
    static func cameraArea() throws {
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let camera = CameraArea.cameraRect(screenFrame: screen, safeAreaTop: 32, leftAreaWidth: 646, rightAreaWidth: 645)
        try check(camera != nil, "tem câmera")
        try checkEqual(camera!.minX, 646)
        try checkEqual(camera!.width, 179)
        try checkEqual(camera!.minY, 924)
        let window = CGRect(x: 630, y: 956 - 180 + 4, width: 210, height: 180)
        let hidden = CameraArea.hiddenHeight(windowFrame: window, screenFrame: screen, camera: camera)
        try checkEqual(hidden, 36) // 4 acima da tela + 32 da câmera
        try checkEqual(CameraArea.topClearance(hiddenHeight: hidden), 40)
        // Janela à esquerda, longe da câmera: só a borda acima da tela.
        let left = CGRect(x: 20, y: 780, width: 210, height: 180)
        try checkEqual(CameraArea.hiddenHeight(windowFrame: left, screenFrame: screen, camera: camera), 4)
        try checkEqual(CameraArea.topClearance(hiddenHeight: 4), 8)
        // Monitor externo sem câmera.
        try check(CameraArea.cameraRect(screenFrame: screen, safeAreaTop: 0, leftAreaWidth: 0, rightAreaWidth: 0) == nil, "sem câmera")
        try checkEqual(CameraArea.hiddenHeight(windowFrame: window, screenFrame: screen, camera: nil), 4)
        // Tela de outra origem (segundo monitor acima): coordenadas absolutas.
        let upper = CGRect(x: 163, y: 956, width: 1512, height: 982)
        let cam2 = CameraArea.cameraRect(screenFrame: upper, safeAreaTop: 38, leftAreaWidth: 662, rightAreaWidth: 662)!
        try checkEqual(cam2.minX, 825)
        let w2 = CGRect(x: 163 + 650, y: 956 + 982 - 150 + 4, width: 210, height: 150)
        try checkEqual(CameraArea.hiddenHeight(windowFrame: w2, screenFrame: upper, camera: cam2), 42)
        // Altura útil: 40 + 26 + 4 × 22 = 154 → 160.
        try checkEqual(CameraArea.minimumUsefulHeight(topClearance: 40, headerHeight: 26, lineHeight: 22), 160)
    }
}
