import Foundation
import Combine
import AppKit
import PrompterCore

/// Ouve a reunião (áudio do sistema), detecta perguntas e busca respostas no Claude
/// com base na pasta de conhecimento escolhida.
final class MeetingAssistant: ObservableObject {

    enum Speaker: String { case them = "Eles", me = "Eu" }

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
    @Published var model: String = ClaudeProtocol.defaultModel
    @Published var locale: String = "pt-BR"
    @Published private(set) var knowledgeFolder: URL?
    @Published private(set) var knowledgeSummary = "Nenhuma pasta carregada."
    @Published private(set) var isLoadingKnowledge = false
    @Published private(set) var apiKeySource: String = APIKeyStore.source

    private(set) var knowledgeBaseText = ""

    // MARK: Internos
    private let transcriber = LiveTranscriber()
    private let capture = SystemAudioCapture()
    private let client = ClaudeClient()
    private var silenceTimer: Timer?
    private var answerTask: Task<Void, Never>?
    private let sentenceSilence: TimeInterval = 1.2
    private let transcriptWindow: TimeInterval = 60
    private var cancellables: Set<AnyCancellable> = []

    private enum Keys {
        static let folder = "MeetingKnowledgeFolder"
        static let model = "MeetingModel"
        static let locale = "MeetingLocale"
        static let autoAnswer = "MeetingAutoAnswer"
        static let showInPrompter = "MeetingShowAnswerInPrompter"
    }

    init() {
        let defaults = UserDefaults.standard
        // Valor salvo fora da lista do seletor (ex.: digitado à mão) volta ao padrão.
        model = ClaudeProtocol.model(withID: defaults.string(forKey: Keys.model)).id
        locale = defaults.string(forKey: Keys.locale) ?? "pt-BR"
        autoAnswer = defaults.object(forKey: Keys.autoAnswer) as? Bool ?? true
        showAnswerInPrompter = defaults.object(forKey: Keys.showInPrompter) as? Bool ?? true

        $model.dropFirst().sink { defaults.set($0, forKey: Keys.model) }.store(in: &cancellables)
        $locale.dropFirst().sink { defaults.set($0, forKey: Keys.locale) }.store(in: &cancellables)
        $autoAnswer.dropFirst().sink { defaults.set($0, forKey: Keys.autoAnswer) }.store(in: &cancellables)
        $showAnswerInPrompter.dropFirst().sink { defaults.set($0, forKey: Keys.showInPrompter) }.store(in: &cancellables)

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

        if let path = defaults.string(forKey: Keys.folder) {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                loadKnowledge(from: url, warm: false)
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
        guard let apiKey = APIKeyStore.load() else {
            status = ClaudeClient.ClientError.missingKey.localizedDescription
            return
        }

        // Uma resposta por vez: a nova pergunta substitui a anterior se ela ainda estiver chegando.
        answerTask?.cancel()
        finishStreamingAnswer()

        let previous = answers.suffix(3)
            .filter { !$0.text.isEmpty && $0.warning == nil }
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
        let knowledge = knowledgeBaseText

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

    func chooseKnowledgeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Usar esta pasta"
        panel.message = "Escolha a pasta com os documentos da reunião (.txt .md .csv .pdf .docx .pptx)"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: Keys.folder)
        loadKnowledge(from: url, warm: true)
    }

    func reloadKnowledge() {
        guard let folder = knowledgeFolder else { return }
        loadKnowledge(from: folder, warm: true)
    }

    private func loadKnowledge(from folder: URL, warm: Bool) {
        knowledgeFolder = folder
        isLoadingKnowledge = true
        knowledgeSummary = "Lendo \(folder.lastPathComponent)…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let (text, files, failures) = Self.readKnowledge(folder)
            await MainActor.run {
                guard let self else { return }
                self.knowledgeBaseText = text
                self.isLoadingKnowledge = false
                let approxTokens = text.count / 4
                var summary = "\(files.count) arquivo(s), ~\(approxTokens.formatted()) tokens"
                if !failures.isEmpty { summary += " · não li: " + failures.joined(separator: ", ") }
                if files.isEmpty { summary = "Nenhum arquivo suportado em \(folder.lastPathComponent)." }
                self.knowledgeSummary = summary
                if warm { self.warmCache() }
            }
        }
    }

    private static func readKnowledge(_ folder: URL) -> (String, [String], [String]) {
        var parts: [String] = []
        var files: [String] = []
        var failures: [String] = []
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ("", [], []) }
        var urls: [URL] = []
        for case let url as URL in enumerator
        where DocumentText.knowledgeExtensions.contains(url.pathExtension.lowercased()) {
            urls.append(url)
        }
        urls.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        for url in urls {
            let name = url.path.replacingOccurrences(of: folder.path + "/", with: "")
            do {
                let text = try DocumentText.fullText(url).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { failures.append(name); continue }
                parts.append("### Fonte: \(name)\n\n\(text)")
                files.append(name)
            } catch {
                failures.append(name)
            }
        }
        return (parts.joined(separator: "\n\n"), files, failures)
    }

    /// Aquece o cache da base (max_tokens 0). Erros ignorados.
    func warmCache() {
        guard let apiKey = APIKeyStore.load(), !knowledgeBaseText.isEmpty else { return }
        let model = self.model
        let knowledge = knowledgeBaseText
        Task.detached { [client] in
            await client.warmCache(model: model, apiKey: apiKey, knowledgeBase: knowledge)
        }
    }
}
