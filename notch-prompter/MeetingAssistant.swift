import Foundation
import Combine
import AppKit
import UniformTypeIdentifiers
import PrompterCore

/// Ouve a reunião (áudio do sistema), detecta perguntas e busca respostas no Claude
/// com base na pasta de conhecimento escolhida.
final class MeetingAssistant: ObservableObject {

    enum Speaker: String { case them = "Eles", me = "Eu" }

    /// De onde vêm as respostas.
    enum Provider: String, CaseIterable, Identifiable {
        case claudeCode
        case api
        var id: String { rawValue }
        var name: String {
            switch self {
            case .claudeCode: return "Assinatura do Claude (padrão)"
            case .api: return "API com chave (opcional)"
            }
        }
    }

    struct TranscriptLine: Identifiable {
        let id = UUID()
        let date: Date
        let speaker: Speaker
        let text: String
        let isQuestion: Bool
    }

    struct Answer: Identifiable {
        let id = UUID()
        let date = Date()
        let question: String
        var text: String = ""
        var isStreaming = true
        var warning: String?
        /// Aviso passageiro enquanto a resposta não chega (reconectando, demorando).
        var notice: String?
    }

    // MARK: Estado publicado
    @Published private(set) var isListening = false
    @Published var status = ""
    @Published private(set) var livePartial = ""
    @Published private(set) var transcript: [TranscriptLine] = []
    @Published private(set) var answers: [Answer] = []
    /// Resposta mostrada na faixa do prompter.
    @Published var currentAnswer: Answer?
    @Published var showAnswerInPrompter = true
    @Published var autoAnswer = true
    @Published var provider: Provider = .claudeCode
    /// Modelo no modo API.
    @Published var model: String = ClaudeProtocol.defaultModel
    /// Modelo (alias do CLI) no modo Claude Code.
    @Published var codeModel: String = ClaudeCodeClient.defaultModel
    @Published private(set) var knowledgeFileCount = 0
    @Published private(set) var knowledgeWordCount = 0
    @Published var locale: String = "pt-BR"
    @Published private(set) var knowledgeFolder: URL?
    @Published private(set) var knowledgeSummary = "Nenhuma pasta carregada."
    @Published private(set) var isLoadingKnowledge = false
    @Published private(set) var apiKeySource: String = APIKeyStore.source
    /// Conversas recentes do Claude Code que podem servir de contexto.
    @Published private(set) var contextSessions: [ClaudeCodeSessions.Session] = []
    /// Conversa escolhida ("" = nenhuma).
    @Published var contextSessionID = ""
    @Published private(set) var contextSessionSummary = ""
    /// Texto colado pela pessoa (ex.: trechos de uma conversa do claude.ai). Salvo só neste Mac.
    @Published var pastedContext = ""
    /// Notas e perguntas previstas (vindas do MCP). Salvas só neste Mac.
    @Published private(set) var prep = MeetingPrep()
    @Published private(set) var prepSaveError = ""
    private var warmTimer: Timer?

    private(set) var knowledgeBaseText = ""
    private var conversationText = ""
    private var conversationTitle = ""

    /// Documentos + texto colado + conversa escolhida: tudo o que vai como base para o Claude.
    var combinedKnowledge: String {
        ClaudeProtocol.knowledge(documents: knowledgeBaseText, pastedContext: pastedContext,
                                 conversation: conversationText, conversationTitle: conversationTitle,
                                 prep: prep.knowledgeText, script: scriptText)
    }

    /// Roteiro do prompter: amostra do jeito de falar da pessoa e fonte das respostas.
    var scriptText = "" {
        didSet { if scriptText != oldValue { warmCacheSoon() } }
    }

    // MARK: Internos
    private let transcriber = LiveTranscriber()
    private let capture = SystemAudioCapture()
    private let client = ClaudeClient()
    private let codeClient = ClaudeCodeClient()
    private var silenceTimer: Timer?
    private var answerTask: Task<Void, Never>?
    private let sentenceSilence: TimeInterval = 1.2
    private let transcriptWindow: TimeInterval = 60
    private var cancellables: Set<AnyCancellable> = []

    private enum Keys {
        static let folder = "MeetingKnowledgeFolder"
        static let model = "MeetingModel"
        static let provider = "MeetingProvider"
        static let codeModel = "MeetingCodeModel"
        static let locale = "MeetingLocale"
        static let autoAnswer = "MeetingAutoAnswer"
        static let showInPrompter = "MeetingShowAnswerInPrompter"
        static let contextSession = "MeetingContextSession"
    }

    private static var prepFile: URL {
        pastedContextFile.deletingLastPathComponent().appendingPathComponent("preparacao.json")
    }

    /// Arquivo local do texto colado (fora do repositório e do iCloud).
    private static var pastedContextFile: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotchPrompter", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("contexto-colado.txt")
    }

    init() {
        let defaults = UserDefaults.standard
        // Valor salvo fora da lista do seletor (ex.: digitado à mão) volta ao padrão.
        model = ClaudeProtocol.model(withID: defaults.string(forKey: Keys.model)).id
        provider = Provider(rawValue: defaults.string(forKey: Keys.provider) ?? "") ?? .claudeCode
        let savedCodeModel = defaults.string(forKey: Keys.codeModel)
        codeModel = ClaudeCodeClient.models.contains { $0.id == savedCodeModel } ? savedCodeModel! : ClaudeCodeClient.defaultModel
        $provider.dropFirst().sink { defaults.set($0.rawValue, forKey: Keys.provider) }.store(in: &cancellables)
        $codeModel.dropFirst().sink { defaults.set($0, forKey: Keys.codeModel) }.store(in: &cancellables)
        locale = defaults.string(forKey: Keys.locale) ?? "pt-BR"
        autoAnswer = defaults.object(forKey: Keys.autoAnswer) as? Bool ?? true
        showAnswerInPrompter = defaults.object(forKey: Keys.showInPrompter) as? Bool ?? true

        $model.dropFirst().sink { defaults.set($0, forKey: Keys.model) }.store(in: &cancellables)
        $locale.dropFirst().sink { defaults.set($0, forKey: Keys.locale) }.store(in: &cancellables)
        $autoAnswer.dropFirst().sink { defaults.set($0, forKey: Keys.autoAnswer) }.store(in: &cancellables)
        $showAnswerInPrompter.dropFirst().sink { defaults.set($0, forKey: Keys.showInPrompter) }.store(in: &cancellables)

        pastedContext = (try? String(contentsOf: Self.pastedContextFile, encoding: .utf8)) ?? ""
        if let data = try? Data(contentsOf: Self.prepFile) {
            if let saved = try? JSONDecoder().decode(MeetingPrep.self, from: data) {
                prep = saved
            } else {
                // Arquivo ilegível: guarda uma cópia antes que a próxima gravação passe por cima.
                _ = backUpPrep("ilegivel")
            }
        }
        $pastedContext.dropFirst()
            .debounce(for: .seconds(1.5), scheduler: DispatchQueue.main)
            .removeDuplicates()
            .sink { [weak self] text in
                try? text.write(to: Self.pastedContextFile, atomically: true, encoding: .utf8)
                self?.warmCache()
            }
            .store(in: &cancellables)
        contextSessionID = defaults.string(forKey: Keys.contextSession) ?? ""
        $contextSessionID.dropFirst().removeDuplicates().sink { [weak self] id in
            defaults.set(id, forKey: Keys.contextSession)
            self?.loadContextSession(id)
        }
        .store(in: &cancellables)

        transcriber.onPartial = { [weak self] text in self?.livePartial = text }
        transcriber.onFinal = { [weak self] text in self?.closeSentence(text) }
        transcriber.onError = { [weak self] message in self?.status = message }
        transcriber.onStopped = { [weak self] issue in
            guard let self else { return }
            self.stopListening()
            self.status = issue.message
        }
        capture.onStop = { [weak self] message in
            guard let self, self.isListening else { return }
            self.stopListening()
            self.status = "Captura de áudio parou: \(message)"
        }

        // Diagnóstico: `--knowledge <pasta> --ask "pergunta"` responde e registra tempo e texto no log.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--ask"), i + 1 < args.count {
            let question = args[i + 1]
            if let c = args.firstIndex(of: "--context-session"), c + 1 < args.count {
                refreshSessions()
                contextSessionID = args[c + 1]
            } else {
                contextSessionID = ""
            }
            if let k = args.firstIndex(of: "--knowledge"), k + 1 < args.count {
                loadKnowledge(from: URL(fileURLWithPath: args[k + 1], isDirectory: true), warm: true)
            }
            // Espera a pasta terminar de carregar (centenas de PDFs levam um tempo).
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                for _ in 0..<600 where self?.isLoadingKnowledge == true {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                self?.runDiagnosticQuestion(question)
            }
            return
        }

        refreshSessions()
        if !contextSessionID.isEmpty { loadContextSession(contextSessionID, warm: false) }
        if let path = defaults.string(forKey: Keys.folder) {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                // No modo Claude Code, aquecer só abre o processo local (não gasta nada).
                loadKnowledge(from: url, warm: provider == .claudeCode)
            }
        }
    }

    // MARK: Ouvir a reunião

    func toggleListening() {
        isListening ? stopListening() : startListening()
    }

    func startListening() {
        status = "Pedindo permissões…"
        LiveTranscriber.requestAuthorization { [weak self] granted in
            guard let self else { return }
            guard granted else {
                self.status = "Sem permissão de Reconhecimento de fala (Ajustes do Sistema → Privacidade)."
                return
            }
            guard self.transcriber.start(localeIdentifier: self.locale) else { return }
            Task { @MainActor in
                do {
                    try await self.capture.start { [weak self] sample in
                        self?.transcriber.append(sample)
                    }
                    self.isListening = true
                    self.status = "Ouvindo a reunião (\(self.locale)\(self.transcriber.isOnDevice ? ", no próprio Mac" : ""))"
                    self.startSilenceTimer()
                } catch {
                    self.transcriber.stop()
                    self.status = "Não consegui capturar o áudio do sistema: \(error.localizedDescription). "
                        + "Dê permissão em Ajustes do Sistema → Privacidade e Segurança → Gravação de Tela e Áudio do Sistema, e reabra o app."
                }
            }
        }
    }

    func stopListening() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        let pending = transcriber.lastPartial
        transcriber.stop()
        if !pending.isEmpty { closeSentence(pending) }
        livePartial = ""
        Task { await capture.stop() }
        isListening = false
        status = "Parado."
    }

    private func startSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self else { return }
            let partial = self.transcriber.lastPartial.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !partial.isEmpty,
                  Date().timeIntervalSince(self.transcriber.lastPartialChange) >= self.sentenceSilence else { return }
            let sentence = self.transcriber.finishUtterance()
            self.closeSentence(sentence)
        }
    }

    private func closeSentence(_ text: String) {
        livePartial = ""
        let sentence = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty else { return }
        let question = QuestionDetector.isQuestion(sentence)
        addLine(TranscriptLine(date: Date(), speaker: .them, text: sentence, isQuestion: question))
        if question, autoAnswer {
            ask(sentence)
        }
    }

    /// Linhas vindas do microfone (quando "Seguir minha fala" está ligado).
    func addTranscriptLine(_ text: String, speaker: Speaker) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        addLine(TranscriptLine(date: Date(), speaker: speaker, text: trimmed, isQuestion: false))
    }

    private func addLine(_ line: TranscriptLine) {
        transcript.append(line)
        if transcript.count > 400 { transcript.removeFirst(transcript.count - 400) }
    }

    /// Última fala dos outros participantes (para o botão "Responder a última fala").
    var lastTheirLine: String? {
        let partial = livePartial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !partial.isEmpty { return partial }
        return transcript.last { $0.speaker == .them }?.text
    }

    func answerLastUtterance() {
        guard let line = lastTheirLine else {
            status = "Ainda não ouvi ninguém."
            return
        }
        ask(line)
    }

    // MARK: Respostas

    func ask(_ rawQuestion: String) {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let apiKey = APIKeyStore.load()
        if provider == .api, apiKey == nil {
            // O erro aparece junto da pergunta (no prompter e na aba Reunião), não só no status.
            status = ClaudeClient.ClientError.missingKey.localizedDescription
            answerTask?.cancel()
            finishStreamingAnswer()
            var failed = Answer(question: question)
            failed.isStreaming = false
            failed.warning = status
            answers.insert(failed, at: 0)
            currentAnswer = failed
            return
        }

        // Uma resposta por vez: a nova pergunta substitui a anterior se ela ainda estiver chegando.
        answerTask?.cancel()
        finishStreamingAnswer()

        // As 3 mais recentes (a lista começa pela mais nova), em ordem cronológica: a plateia
        // costuma emendar uma pergunta na anterior.
        let previous = answers
            .filter { !$0.text.isEmpty && $0.warning == nil }
            .prefix(3).reversed()
            .map { ClaudeProtocol.Exchange(question: $0.question, answer: $0.text) }
        let cutoff = Date().addingTimeInterval(-transcriptWindow)
        let recent = transcript.filter { $0.date >= cutoff }
            .map { "[\($0.speaker.rawValue)] \($0.text)" }
            .joined(separator: "\n")
        let userText = ClaudeProtocol.userMessage(question: question, recentTranscript: recent, previous: Array(previous))

        let answer = Answer(question: question)
        answers.insert(answer, at: 0)
        currentAnswer = answer
        let answerID = answer.id
        let model = self.model
        let knowledge = combinedKnowledge

        if provider == .claudeCode {
            codeClient.ask(model: codeModel, systemPrompt: ClaudeProtocol.systemPromptText(knowledgeBase: knowledge),
                           userText: userText) { [weak self] event in
                switch event {
                case .text(let chunk):
                    self?.update(answerID) { $0.text += chunk; $0.notice = nil }
                case .reconnecting:
                    self?.update(answerID) { $0.text = ""; $0.notice = "Sem conexão com o Claude. Tentando de novo…" }
                case .slow:
                    self?.update(answerID) {
                        if $0.notice == nil { $0.notice = "Está demorando mais que o normal. Confira a internet." }
                    }
                case .stop(let reason):
                    if reason == "refusal" {
                        self?.update(answerID) { $0.warning = "O Claude recusou responder esta pergunta." }
                    }
                }
            } onDone: { [weak self] error in
                self?.update(answerID) {
                    if let error { $0.warning = error.localizedDescription }
                    $0.notice = nil
                    $0.isStreaming = false
                }
            }
            return
        }
        guard let apiKey else { return }

        answerTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.client.stream(model: model, apiKey: apiKey, knowledgeBase: knowledge, userText: userText) { event in
                    switch event {
                    case .text(let chunk):
                        self.update(answerID) { $0.text += chunk }
                    case .stop(let reason):
                        if reason == "refusal" {
                            self.update(answerID) { $0.warning = "O Claude recusou responder esta pergunta." }
                        } else if reason == "max_tokens" {
                            self.update(answerID) { $0.warning = "Resposta cortada (limite de tokens)." }
                        }
                    }
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                await MainActor.run {
                    self.update(answerID) { $0.warning = error.localizedDescription }
                }
            }
            await MainActor.run {
                self.update(answerID) { $0.isStreaming = false }
            }
        }
    }

    /// Refaz uma pergunta que falhou, no lugar dela.
    func retry(_ answer: Answer) {
        answers.removeAll { $0.id == answer.id }
        ask(answer.question)
    }

    private func runDiagnosticQuestion(_ question: String) {
        let start = Date()
        var first: TimeInterval?
        var probe: AnyCancellable?
        probe = $currentAnswer.sink { answer in
            guard let answer else { return }
            if first == nil, !answer.text.isEmpty { first = Date().timeIntervalSince(start) }
            if !answer.isStreaming {
                NSLog("[ask] provedor=%@ base=%@ primeira palavra=%.2fs total=%.2fs aviso=%@\n%@",
                      self.provider.name, self.knowledgeSummary, first ?? -1, Date().timeIntervalSince(start),
                      answer.warning ?? "-", answer.text)
                let line = String(format: "[ask] provedor=%@ base=%@ conversa=%@ primeira palavra=%.2fs total=%.2fs aviso=%@\n%@\n",
                                  self.provider.name, self.knowledgeSummary, self.contextSessionSummary, first ?? -1, Date().timeIntervalSince(start),
                                  answer.warning ?? "-", answer.text)
                let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("NotchPrompter/diagnostic.log")
                try? line.write(to: url, atomically: true, encoding: .utf8)
                probe?.cancel()
            }
        }
        ask(question)
    }

    private func finishStreamingAnswer() {
        for index in answers.indices where answers[index].isStreaming {
            answers[index].isStreaming = false
        }
        if currentAnswer?.isStreaming == true { currentAnswer?.isStreaming = false }
    }

    private func update(_ id: UUID, _ change: (inout Answer) -> Void) {
        if let index = answers.firstIndex(where: { $0.id == id }) {
            change(&answers[index])
            if currentAnswer?.id == id { currentAnswer = answers[index] }
        }
    }

    func dismissCurrentAnswer() {
        currentAnswer = nil
    }

    func clearHistory() {
        answerTask?.cancel()
        codeClient.cancel()
        answers = []
        transcript = []
        currentAnswer = nil
    }

    // MARK: Chave da API

    func saveAPIKey(_ key: String) {
        if APIKeyStore.save(key) {
            status = key.isEmpty ? "Chave removida do Keychain." : "Chave salva no Keychain."
        } else {
            status = "Não consegui salvar a chave no Keychain."
        }
        apiKeySource = APIKeyStore.source
        if !key.isEmpty { warmCache() }
    }

    // MARK: Base de conhecimento

    /// Usa uma pasta como base de conhecimento (também pelo MCP).
    func setKnowledgeFolder(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: Keys.folder)
        loadKnowledge(from: url, warm: true)
    }

    // MARK: Preparação (MCP)

    /// Acrescenta ou substitui o contexto da reunião (o campo "Colar contexto").
    func setContext(_ text: String, title: String?, replace: Bool) {
        let block = title.map { "## \($0)\n\n\(text)" } ?? text
        let current = replace ? "" : pastedContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [current, block].filter { !$0.isEmpty }.joined(separator: "\n\n")
        pastedContext = String(combined.suffix(ControlTools.maxContextCharacters))
    }

    func addNote(title: String, text: String) {
        prep.add(note: .init(title: title, text: text))
        savePrep()
    }

    /// Devolve false se a lista está cheia.
    @discardableResult
    func addExpectedQA(question: String, answer: String) -> Bool {
        let added = prep.add(qa: .init(question: question, answer: answer))
        if added { savePrep() }
        return added
    }

    /// Edição pela tela de perguntas previstas (a mesma lista do MCP).
    func editExpected(_ change: (inout [MeetingPrep.ExpectedQA]) -> Void) {
        let before = prep.expectedQA
        change(&prep.expectedQA)
        if prep.expectedQA != before { savePrep() }
    }

    /// Aplica uma importação já confirmada. Copia a lista atual antes; sem a cópia, não importa.
    func importExpected(_ plan: ExpectedQuestions.ImportPlan) -> Bool {
        guard backUpPrep("antes-de-importar") else { return false }
        (plan.updated + plan.added).forEach { prep.add(qa: $0) }
        savePrep()
        return true
    }

    /// Cópia de preparacao.json em "backups", ao lado dele.
    private func backUpPrep(_ reason: String) -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: Self.prepFile.path) else { return true } // nada a perder
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd-HHmmss-SSS"
        let folder = Self.prepFile.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.copyItem(at: Self.prepFile, to: folder.appendingPathComponent("preparacao-\(stamp.string(from: Date()))-\(reason).json"))
            return true
        } catch {
            NSLog("[preparação] cópia de segurança falhou: %@", error.localizedDescription)
            return false
        }
    }

    func clearPrep(includeContext: Bool) {
        _ = backUpPrep("antes-de-limpar")
        prep = MeetingPrep()
        if includeContext { pastedContext = "" }
        savePrep()
    }

    private func savePrep() {
        if let data = try? JSONEncoder().encode(prep) {
            do { try data.write(to: Self.prepFile, options: .atomic); prepSaveError = "" } catch {
                prepSaveError = "Não consegui salvar: \(error.localizedDescription)"
            }
        }
        warmCacheSoon()
    }

    /// Prepara o Claude com a base nova depois que a edição para (a cada tecla seria um processo novo).
    private func warmCacheSoon() {
        warmTimer?.invalidate()
        warmTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in self?.warmCache() }
    }

    /// Teste: fecha o processo do Claude, para o próximo abrir com o ambiente simulado.
    func restartClaudeForTest() { codeClient.restartForTest() }

    /// Teste: põe uma resposta pronta na lista (sem chamar o Claude).
    func insertAnswerForTest(question: String, text: String, streaming: Bool = false, warning: String? = nil) {
        var answer = Answer(question: question)
        answer.text = text
        answer.isStreaming = streaming
        answer.warning = warning
        answers.insert(answer, at: 0)
        currentAnswer = answer
    }

    /// Há uma resposta chegando agora.
    var isAnswering: Bool { currentAnswer?.isStreaming == true || answers.first?.isStreaming == true }

    func chooseKnowledgeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Usar esta pasta"
        panel.message = "Escolha a pasta com os documentos da reunião (.txt .md .csv .pdf .docx .pptx)"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setKnowledgeFolder(url)
    }

    func reloadKnowledge() {
        guard let folder = knowledgeFolder else { return }
        loadKnowledge(from: folder, warm: true)
    }

    private func loadKnowledge(from folder: URL, warm: Bool) {
        knowledgeFolder = folder
        isLoadingKnowledge = true
        knowledgeSummary = "Lendo \(folder.lastPathComponent)…"
        let script = scriptText.isEmpty ? UserDefaults.standard.string(forKey: "PrompterText") ?? "" : scriptText
        let reserved = script.count + prep.knowledgeText.count
        Task.detached(priority: .userInitiated) { [weak self] in
            let (text, files, failures, skipped) = Self.readKnowledge(folder, reserved: reserved)
            await MainActor.run {
                // Uma leitura mais lenta de uma pasta anterior não substitui a pasta escolhida depois.
                guard let self, self.knowledgeFolder == folder else { return }
                self.knowledgeBaseText = [text, Self.missingFilesNote(skipped + failures)].filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
                self.isLoadingKnowledge = false
                let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
                self.knowledgeFileCount = files.count
                self.knowledgeWordCount = words
                var summary = "\(files.count) arquivo(s) carregado(s), \(words.formatted()) palavras"
                if !failures.isEmpty { summary += " · não li: " + failures.prefix(5).joined(separator: ", ") + (failures.count > 5 ? "…" : "") }
                if !skipped.isEmpty {
                    summary += " · \(skipped.count) arquivo(s) ficaram de fora do limite de \((Self.knowledgeCharacterBudget / 1000).formatted()) mil caracteres (os da pasta principal entram primeiro): "
                        + skipped.prefix(3).joined(separator: ", ") + (skipped.count > 3 ? "…" : "")
                }
                if files.isEmpty { summary = "Nenhum arquivo suportado em \(folder.lastPathComponent)." }
                self.knowledgeSummary = summary
                if warm { self.warmCache() }
            }
        }
    }

    /// Limite do texto da base (~170 mil tokens). Sem ele, uma pasta com centenas de PDFs de
    /// referência passava de 1 milhão de tokens e o Claude recusava todas as perguntas
    /// ("Prompt is too long").
    static let knowledgeCharacterBudget = 600_000

    /// Nomes dos arquivos que ficaram de fora: sem isto o Claude não sabe que a referência existe e
    /// não tem como avisar que não leu.
    private static func missingFilesNote(_ names: [String]) -> String {
        guard !names.isEmpty else { return "" }
        return "### Arquivos da pasta sem o texto na base\n\nVocê só tem os nomes. Se a resposta depender do conteúdo de um deles, "
            + "diga em uma linha que o texto desse arquivo não está na base.\n"
            + names.prefix(250).map { "- \(String($0.prefix(120)))" }.joined(separator: "\n")
    }

    /// Lê a pasta: primeiro os arquivos da pasta principal (documento principal, notas, perguntas), depois
    /// as subpastas, até o limite. Devolve texto, arquivos lidos, falhas e os que ficaram de fora.
    private static func readKnowledge(_ folder: URL, reserved: Int) -> (String, [String], [String], [String]) {
        var parts: [String] = []
        var files: [String] = []
        var failures: [String] = []
        var skipped: [String] = []
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ("", [], [], []) }
        var urls: [URL] = []
        for case let url as URL in enumerator
        where DocumentText.knowledgeExtensions.contains(url.pathExtension.lowercased()) {
            urls.append(url)
        }
        func depth(_ url: URL) -> Int { url.pathComponents.count }
        urls.sort {
            depth($0) != depth($1) ? depth($0) < depth($1)
                : $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
        // O roteiro e as perguntas previstas dividem o mesmo limite, e vêm antes dos documentos.
        let knowledgeCharacterBudget = max(Self.knowledgeCharacterBudget - reserved, 200_000)
        var total = 0
        var full = false
        for url in urls {
            let name = url.path.replacingOccurrences(of: folder.path + "/", with: "")
            let remaining = knowledgeCharacterBudget - total
            // Cheio: o resto fica de fora sem ser lido (ler centenas de PDFs levava minutos).
            guard !full, remaining > 2_000 else { skipped.append(name); continue }
            do {
                var text = try DocumentText.fullText(url).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { failures.append(name); continue }
                if text.count > remaining {
                    // Arquivo da pasta principal grande demais: entra o começo. Das subpastas, fica de fora.
                    guard depth(url) == depth(folder) + 1 else { skipped.append(name); full = true; continue }
                    text = String(text.prefix(remaining)) + "\n[… cortado: limite da base]"
                }
                parts.append("### Fonte: \(name)\n\n\(text)")
                files.append(name)
                total += text.count + name.count + 14
            } catch {
                failures.append(name)
            }
        }
        return (parts.joined(separator: "\n\n"), files, failures, skipped)
    }

    // MARK: Contexto: conversa do Claude Code e texto colado

    /// Relê a lista de conversas recentes do Claude Code (só metadados).
    func refreshSessions() {
        contextSessions = ClaudeCodeSessions.list()
        if !contextSessionID.isEmpty, !contextSessions.contains(where: { $0.id == contextSessionID }) {
            // Conversa antiga fora da lista: mantém se o arquivo ainda existe.
            if let file = Self.sessionFile(id: contextSessionID),
               let session = ClaudeCodeSessions.session(file: file) {
                contextSessions.append(session)
            }
        }
    }

    private static func sessionFile(id: String) -> URL? {
        let root = ClaudeCodeSessions.defaultRoot
        guard let projects = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
        return projects.map { $0.appendingPathComponent("\(id).jsonl") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Lê o texto da conversa escolhida (só leitura; o arquivo original não muda).
    private func loadContextSession(_ id: String, warm: Bool = true) {
        guard !id.isEmpty else {
            conversationText = ""
            conversationTitle = ""
            contextSessionSummary = ""
            if warm { warmCache() }
            return
        }
        guard let file = contextSessions.first(where: { $0.id == id })?.file ?? Self.sessionFile(id: id) else {
            conversationText = ""
            contextSessionSummary = "Não achei essa conversa em ~/.claude/projects."
            return
        }
        let title = contextSessions.first { $0.id == id }?.title ?? id
        contextSessionSummary = "Lendo a conversa…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let text = (try? ClaudeCodeSessions.transcript(of: file)) ?? ""
            await MainActor.run {
                guard let self, self.contextSessionID == id else { return }
                self.conversationText = text
                self.conversationTitle = title
                let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
                self.contextSessionSummary = text.isEmpty
                    ? "A conversa não tem texto legível."
                    : "\(words.formatted()) palavras da conversa entram como contexto (só leitura)."
                if warm { self.warmCache() }
            }
        }
    }

    /// Importa um .md/.txt para o campo "Colar contexto" (acrescenta ao que já houver).
    func importContextFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.plainText, .text] + ["md", "markdown", "txt"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Escolha arquivos .md ou .txt com o contexto (ex.: uma conversa exportada do claude.ai)"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        var added: [String] = []
        for url in panel.urls {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            added.append("--- \(url.lastPathComponent) ---\n\(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        guard !added.isEmpty else {
            status = "Não consegui ler o arquivo como texto."
            return
        }
        let current = pastedContext.trimmingCharacters(in: .whitespacesAndNewlines)
        pastedContext = ([current].filter { !$0.isEmpty } + added).joined(separator: "\n\n")
    }

    /// Aquece o cache da base (max_tokens 0). Erros ignorados.
    func warmCache() {
        if provider == .claudeCode {
            codeClient.prewarm(model: codeModel,
                               systemPrompt: ClaudeProtocol.systemPromptText(knowledgeBase: combinedKnowledge))
            return
        }
        let knowledge = combinedKnowledge
        guard let apiKey = APIKeyStore.load(), !knowledge.isEmpty else { return }
        let model = self.model
        Task.detached { [client] in
            await client.warmCache(model: model, apiKey: apiKey, knowledgeBase: knowledge)
        }
    }
}
