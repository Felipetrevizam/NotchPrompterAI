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
        ("normalização remove acentos, pontuação e caixa", normalization),
        ("tokenização ignora colchetes e guarda posições", tokenization),
        ("levenshtein e igualdade aproximada", fuzzyEquality),
        ("alinhador avança com 3+ acertos", alignerAdvances),
        ("alinhador tolera erros de reconhecimento", alignerFuzzy),
        ("alinhador não anda com improviso", alignerIgnoresImprov),
        ("alinhador não anda com menos de 3 palavras", alignerNeedsThreeWords),
        ("salto longo exige 2 confirmações", alignerLongJump),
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
        ("conversas do Claude Code: lista e contexto", sessionList)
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

    static func unwrap<T>(_ value: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
        guard let value else { throw CheckFailure(description: "\(file):\(line): valor nulo") }
        return value
    }
}
