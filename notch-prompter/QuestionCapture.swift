import Foundation
import PrompterCore
import AppKit
import AVFoundation
import CoreMedia
import CoreGraphics
import Combine

/// De onde vem a pergunta gravada.
enum QuestionSource: String, CaseIterable, Identifiable {
    case microphone
    case meetingAudio
    var id: String { rawValue }
    var label: String {
        switch self {
        case .microphone: return "Microfone"
        case .meetingAudio: return "Áudio do computador"
        }
    }
}

/// Problemas ao gravar a pergunta que exigem ação da pessoa.
enum QuestionCaptureIssue: Equatable {
    case transcriber(TranscriberIssue)
    case screenRecordingDenied
    case systemAudioFailed(String)

    var message: String {
        switch self {
        case .transcriber(let issue): return issue.message
        case .screenRecordingDenied:
            return "Para gravar o áudio do computador, o NotchPrompter precisa da permissão de Gravação de Tela e Áudio do Sistema. Libere em Ajustes do Sistema → Privacidade e Segurança → Gravação de Tela e Áudio do Sistema e tente de novo (às vezes é preciso reabrir o app). Ou use a fonte Microfone."
        case .systemAudioFailed(let detail):
            return "Não consegui capturar o áudio do computador: \(detail)"
        }
    }

    var settingsURL: URL? {
        switch self {
        case .transcriber(let issue): return issue.settingsURL
        case .screenRecordingDenied:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .systemAudioFailed: return nil
        }
    }
}

/// Grava a pergunta de quem está na plateia/reunião: transcreve ao vivo e termina com um segundo
/// clique ou sozinha depois de um silêncio. O texto vai para o Claude (ou fica para confirmar).
/// Usa o mesmo microfone do "Seguir minha fala" (um só AVAudioEngine): quem chama pausa a escuta
/// antes e a retoma depois, pelos ganchos `willStart` e `didEnd`.
final class QuestionRecorder: ObservableObject {
    enum Phase: Equatable {
        case idle
        case starting
        case recording
        case confirming
        case problem(QuestionCaptureIssue)
    }

    @Published private(set) var phase: Phase = .idle
    /// O que foi ouvido até agora (trechos fechados + parcial).
    @Published private(set) var transcript = ""
    /// Pergunta transcrita aguardando confirmação (editável na barra).
    @Published var draft = ""
    /// Nível do áudio (0…1) enquanto grava. Também marca quando há som (para a parada no silêncio).
    @Published var level: Float = 0 { didSet { noteLevel(level) } }
    /// Trechos ouvidos (parciais e finais), para diagnóstico e testes.
    private(set) var events: [String] = []
    /// Como a última gravação terminou ("silêncio", "clique", "vazia"), para testes e diagnóstico.
    @Published private(set) var lastStopReason = ""

    // Ajustes
    @Published var autoStop: Bool = UserDefaults.standard.object(forKey: Keys.autoStop) as? Bool ?? true
    @Published var silenceSeconds: Double = {
        let v = UserDefaults.standard.double(forKey: Keys.silence)
        return v > 0 ? v : QuestionRecorder.defaultSilence
    }()
    @Published var sendWithoutConfirm: Bool = UserDefaults.standard.object(forKey: Keys.sendWithoutConfirm) as? Bool ?? true
    @Published var source: QuestionSource =
        QuestionSource(rawValue: UserDefaults.standard.string(forKey: Keys.source) ?? "") ?? .microphone

    private enum Keys {
        static let autoStop = "QuestionAutoStop"
        static let silence = "QuestionSilenceSeconds"
        static let sendWithoutConfirm = "QuestionSendWithoutConfirm"
        static let source = "QuestionSource"
    }

    /// Ganchos (main thread). `willStart` devolve se pausou outra escuta.
    var willStart: (() -> Bool)?
    var didEnd: (() -> Void)?
    var onQuestion: ((String) -> Void)?
    var onEmpty: (() -> Void)?
    /// Idioma da transcrição (ex.: "pt-BR").
    var locale: () -> String = { "pt-BR" }
    /// Microfone compartilhado com o "Seguir minha fala".
    weak var microphone: MicrophoneSource?

    let transcriber = LiveTranscriber()
    private let systemAudio = SystemAudioCapture()
    private var finals: [String] = []
    private var lastChange = Date()
    private var mostWords = 0
    private var heardSpeech = false
    private var stopping = false
    private var lastLoud = Date()
    private var noiseFloor: Float?
    /// Desde quando há som sem palavras reconhecidas (para recomeçar um reconhecimento travado).
    private var loudSince: Date?
    private var lastSound = Date()
    private var restartsWithoutWords = 0
    private var lastRecognitionRestart = Date.distantPast
    private var startedAt = Date()
    private var timer: Timer?
    private var usingSource: QuestionSource = .microphone
    /// Invalida respostas atrasadas de permissões e do ScreenCaptureKit quando a gravação acaba.
    private var generation = 0
    private var cancellables: Set<AnyCancellable> = []
    /// Limite de uma pergunta (evita gravar para sempre se ninguém parar).
    private let maxDuration: TimeInterval = 600
    /// Quem pergunta para para pensar: com 1,5 s a pergunta era cortada no meio.
    static let defaultSilence: Double = 3
    /// Som claro acumulado (s): com o áudio do computador, vale como fala mesmo que o
    /// reconhecimento ao vivo fique mudo, para a gravação ainda terminar sozinha.
    private var loudTime: TimeInterval = 0
    private var canReread = false
    /// Problema do reconhecimento ao vivo durante a gravação (o áudio continua guardado).
    private var liveIssue: TranscriberIssue?
    private var captureRestarts = 0
    private var activity: NSObjectProtocol?

    var isActive: Bool { phase == .starting || phase == .recording }
    var isRecording: Bool { phase == .recording }
    var issue: QuestionCaptureIssue? {
        if case .problem(let issue) = phase { return issue }
        return nil
    }
    /// A gravação em curso usa o microfone (e não o áudio do sistema).
    var usesMicrophone: Bool { isActive && usingSource == .microphone }

    init() {
        $autoStop.dropFirst().sink { UserDefaults.standard.set($0, forKey: Keys.autoStop) }.store(in: &cancellables)
        $silenceSeconds.dropFirst().sink { UserDefaults.standard.set($0, forKey: Keys.silence) }.store(in: &cancellables)
        $sendWithoutConfirm.dropFirst().sink { UserDefaults.standard.set($0, forKey: Keys.sendWithoutConfirm) }.store(in: &cancellables)
        $source.dropFirst().sink { UserDefaults.standard.set($0.rawValue, forKey: Keys.source) }.store(in: &cancellables)

        transcriber.keepsHistory = true
        transcriber.prefersStreaming = true
        StreamingSpeech.refresh()
        transcriber.onPartial = { [weak self] text in self?.heard(partial: text) }
        transcriber.onDiagnostic = { [weak self] text in
            guard let self, self.isActive else { return }
            self.events.append(String(format: "%.1fs [%@]", Date().timeIntervalSince(self.startedAt), text))
        }
        transcriber.onFinal = { [weak self] text in
            guard let self, self.isActive else { return }
            self.finals.append(text)
            self.transcript = self.finals.joined(separator: " ")
        }
        transcriber.onStopped = { [weak self] issue in
            guard let self, self.isActive else { return }
            // O texto ao vivo parou, mas o áudio está guardado: continua e lê tudo no fim.
            if self.phase == .recording, self.canReread {
                self.events.append("[ao vivo parou: \(issue.message)]")
                self.liveIssue = issue
                return
            }
            self.fail(.transcriber(issue))
        }
        systemAudio.onStop = { [weak self] message in
            guard let self, self.isActive, self.usingSource == .meetingAudio else { return }
            self.captureDropped(message)
        }
        refreshReread()
    }

    private func refreshReread() {
        let id = locale()
        Task { @MainActor [weak self] in
            let ok = await LiveTranscriber.canRereadHistory(localeIdentifier: id)
            self?.canReread = ok
        }
    }

    /// O macOS encerrou a captura no meio (troca de monitor, por exemplo): reabre e segue. Se não
    /// der, envia o que já foi ouvido em vez de perder a pergunta.
    private func captureDropped(_ message: String) {
        events.append("[captura caiu: \(message)]")
        guard phase == .recording, !stopping else {
            if phase == .starting { fail(.systemAudioFailed(message)) }
            return
        }
        captureRestarts += 1
        let myGeneration = generation
        guard captureRestarts <= 3 else { return stop(reason: "captura caiu") }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, self.generation == myGeneration, self.phase == .recording, !self.stopping else { return }
            do {
                try await self.startCapture()
                if self.generation != myGeneration { await self.systemAudio.stop() }
                else { self.events.append("[captura reaberta]") }
            } catch {
                guard self.generation == myGeneration else { return }
                if self.transcript.isEmpty, self.loudTime < 1 { self.fail(.systemAudioFailed(error.localizedDescription)) }
                else { self.stop(reason: "captura caiu") }
            }
        }
    }

    private func startCapture() async throws {
        try await systemAudio.start { [weak self] sample in
            guard let self else { return }
            self.transcriber.append(sample)
            self.reportLevel(sample)
        }
    }

    /// Teste: encerra a captura como o macOS faz quando a tela muda.
    func dropCaptureForTest() async {
        await systemAudio.stop()
        captureDropped("teste")
    }

    /// Teste: o reconhecimento ao vivo para no meio da gravação.
    func dropLiveRecognitionForTest() {
        transcriber.stop()
        transcriber.onStopped?(.noMicrophone)
    }

    // MARK: Ações

    /// Começa a gravar. Pede as permissões que faltarem.
    func start() {
        guard !isActive else { return }
        generation += 1
        let myGeneration = generation
        phase = .starting
        transcript = ""
        draft = ""
        finals = []
        heardSpeech = false
        level = 0
        noiseFloor = nil
        loudSince = nil
        restartsWithoutWords = 0
        loudTime = 0
        mostWords = 0
        liveIssue = nil
        captureRestarts = 0
        refreshReread()
        lastRecognitionRestart = Date()
        events = []
        lastStopReason = ""
        usingSource = source
        let pausedOther = willStart?() ?? false

        LiveTranscriber.requestAuthorization { [weak self] granted in
            guard let self, self.generation == myGeneration, self.phase == .starting else { return }
            guard granted else { return self.fail(.transcriber(.speechDenied)) }
            // Logo depois de parar o reconhecimento do "Seguir minha fala", uma tarefa nova no Mac
            // às vezes não devolve nada: dá um instante para o serviço de fala liberar.
            DispatchQueue.main.asyncAfter(deadline: .now() + (pausedOther ? 0.4 : 0)) {
                guard self.generation == myGeneration, self.phase == .starting else { return }
                switch self.usingSource {
                case .microphone: self.startMicrophone(myGeneration)
                case .meetingAudio: self.startSystemAudio(myGeneration)
                }
            }
        }
    }

    private func startMicrophone(_ myGeneration: Int) {
        MicrophoneSource.requestAccess { [weak self] granted in
            guard let self, self.generation == myGeneration, self.phase == .starting else { return }
            guard granted else { return self.fail(.transcriber(.micDenied)) }
            guard let microphone = self.microphone else { return self.fail(.transcriber(.noMicrophone)) }
            let locale = self.locale()
            guard self.transcriber.start(localeIdentifier: locale) else {
                return self.fail(.transcriber(.localeUnavailable(locale)))
            }
            do {
                try microphone.start(feeding: self.transcriber)
                self.beginRecording()
            } catch {
                NSLog("[question] microfone: %@", error.localizedDescription)
                self.fail(.transcriber(.noMicrophone))
            }
        }
    }

    private func startSystemAudio(_ myGeneration: Int) {
        // Sem a permissão, o ScreenCaptureKit falha com um erro genérico: avisa com clareza.
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess() // na primeira vez, mostra o pedido do macOS
            return fail(.screenRecordingDenied)
        }
        let locale = self.locale()
        guard transcriber.start(localeIdentifier: locale) else {
            return fail(.transcriber(.localeUnavailable(locale)))
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.startCapture()
                guard self.generation == myGeneration, self.phase == .starting else {
                    await self.systemAudio.stop()
                    return
                }
                self.beginRecording()
            } catch {
                guard self.generation == myGeneration else { return }
                let text = error.localizedDescription
                let denied = text.lowercased().contains("declined") || text.lowercased().contains("permission")
                    || text.lowercased().contains("permiss")
                self.fail(denied ? .screenRecordingDenied : .systemAudioFailed(text))
            }
        }
    }

    private func beginRecording() {
        phase = .recording
        startedAt = Date()
        lastChange = Date()
        lastLoud = Date()
        // Gravando em segundo plano: sem App Nap e sem a tela apagar no meio da pergunta.
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled, .latencyCritical], reason: "Gravando a pergunta")
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.checkSilence() }
    }

    /// Termina a gravação: espera as últimas palavras do reconhecedor e envia a pergunta (ou deixa
    /// para confirmar). Durante o início, cancela.
    func stop(reason: String = "clique") {
        guard isActive, !stopping else { return }
        guard phase == .recording else {
            tearDown()
            finish(text: "", reason: reason)
            return
        }
        let now = Date()
        events.append(String(format: "%.1fs [parar: %@; última palavra há %.1f s, último som há %.1f s]",
                             now.timeIntervalSince(startedAt), reason,
                             now.timeIntervalSince(lastChange), now.timeIntervalSince(lastLoud)))
        stopping = true
        timer?.invalidate()
        timer = nil
        let myGeneration = generation
        // O áudio continua entrando até o reconhecedor fechar o trecho. O da reunião chega com
        // atraso: espera meio segundo antes de fechar, para não cortar as últimas palavras.
        let lag: TimeInterval = usingSource == .meetingAudio ? 0.6 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + lag) { [weak self] in
            guard let self, self.generation == myGeneration else { return }
            self.transcriber.finish(timeout: 1.5) { [weak self] last in
                guard let self, self.generation == myGeneration else { return }
                self.events.append(String(format: "%.1fs final: %@", Date().timeIntervalSince(self.startedAt), last))
                let text = (self.finals + [last])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                self.stopAudio()
                let seconds = Date().timeIntervalSince(self.startedAt)
                self.transcriber.transcribeHistory(timeout: min(3 + seconds * 0.1, 20)) { [weak self] again in
                    guard let self, self.generation == myGeneration else { return }
                    self.events.append(String(format: "%.1fs segunda leitura: %@",
                                              Date().timeIntervalSince(self.startedAt), again ?? "-"))
                    // A segunda leitura vale, a não ser que tenha perdido um pedaço da pergunta (o
                    // texto ao vivo pode repetir trechos, então a comparação é folgada).
                    let words = TextNormalizer.words(text).count
                    let better = again.flatMap { TextNormalizer.words($0).count * 10 >= words * 4 ? $0 : nil }
                    let result = better ?? text
                    if result.isEmpty, let issue = self.liveIssue { return self.fail(.transcriber(issue)) }
                    self.tearDown()
                    self.finish(text: result, reason: reason)
                }
            }
        }
    }

    private func finish(text: String, reason: String) {
        guard !text.isEmpty else {
            lastStopReason = "vazia"
            phase = .idle
            didEnd?()
            onEmpty?()
            return
        }
        lastStopReason = reason
        transcript = text
        if sendWithoutConfirm {
            phase = .idle
            didEnd?()
            onQuestion?(text)
        } else {
            draft = text
            phase = .confirming
            didEnd?()
        }
    }

    /// Envia a pergunta em confirmação (com as edições feitas na barra).
    func confirm() {
        guard phase == .confirming else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        phase = .idle
        if text.isEmpty { onEmpty?() } else { onQuestion?(text) }
    }

    /// Descarta a pergunta em confirmação ou a gravação em curso.
    func cancel() {
        if isActive {
            tearDown()
            lastStopReason = "cancelada"
            phase = .idle
            didEnd?()
            onEmpty?()
        } else if phase == .confirming {
            draft = ""
            phase = .idle
            onEmpty?()
        }
    }

    /// Teste: mostra um estado sem gravar de verdade.
    func setStateForTest(_ phase: Phase, transcript: String = "", draft: String = "") {
        self.transcript = transcript
        self.draft = draft
        self.phase = phase
    }

    /// Esquece o problema mostrado (depois de abrir os Ajustes).
    func clearProblem() {
        if issue != nil { phase = .idle }
    }

    /// Para com um problema (permissão, microfone, áudio do sistema).
    func fail(_ issue: QuestionCaptureIssue) {
        let wasActive = isActive
        tearDown()
        NSLog("[question] problema: %@", issue.message)
        phase = .problem(issue)
        if wasActive { didEnd?() }
    }

    // MARK: Interno

    private func heard(partial: String) {
        guard isActive, !stopping else { return }
        let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        events.append(String(format: "%.1fs %@", Date().timeIntervalSince(startedAt), text))
        // Uma parcial vazia (o reconhecedor reiniciando) não apaga o que já apareceu.
        guard !text.isEmpty else { return }
        if !text.isEmpty { heardSpeech = true }
        transcript = (finals + [text]).filter { !$0.isEmpty }.joined(separator: " ")
        // Segundos depois da fala, o transcritor ainda troca palavras e pontuação do fim. Isso não é
        // fala nova: contava como se fosse, e a gravação demorava até 5 s a mais para terminar.
        let count = TextNormalizer.words(transcript).count
        if count > mostWords {
            mostWords = count
            lastChange = Date()
        }
    }

    private func checkSilence() {
        guard phase == .recording, !stopping else { return }
        let now = Date()
        // Som chegando há um tempo e nenhuma palavra: a tarefa de reconhecimento travou; recomeça.
        if !heardSpeech, liveIssue == nil, now.timeIntervalSince(lastRecognitionRestart) > 3,
           now.timeIntervalSince(lastSound) < 0.5, loudSince.map({ now.timeIntervalSince($0) > 2.0 }) == true {
            lastRecognitionRestart = now
            loudSince = nil
            events.append(String(format: "%.1fs [sem palavras com som: recomeçando o reconhecimento; buffers %d, respostas %d]",
                                 now.timeIntervalSince(startedAt), transcriber.appendedBuffers, transcriber.recognitionCallbacks))
            // Primeiro tenta uma tarefa nova no Mac; se ficar muda de novo, o servidor da Apple.
            restartsWithoutWords += 1
            transcriber.restartRecognition(useServer: restartsWithoutWords > 1, replay: true)
        }
        if now.timeIntervalSince(startedAt) > maxDuration {
            stop(reason: "tempo máximo")
        } else if autoStop, heardSpeech || (usingSource == .meetingAudio && canReread && loudTime > 1.5), now.timeIntervalSince(lastChange) >= silenceSeconds,
                  now.timeIntervalSince(lastLoud) >= silenceSeconds {
            // Silêncio de verdade: nem palavras novas nem som acima do ruído da sala. Só as parciais
            // não bastam, porque o reconhecedor às vezes demora mais de um segundo para soltá-las.
            stop(reason: "silêncio")
        }
    }

    /// Som acima do ruído de fundo (o piso sobe devagar e desce na hora).
    private func noteLevel(_ value: Float) {
        guard phase == .recording else { return }
        let floor = min((noiseFloor ?? value) + 0.004, value)
        noiseFloor = floor
        // Fala clara (para a parada no silêncio) e qualquer som acima do ruído (para notar um
        // reconhecimento mudo, mesmo com a voz baixa vinda de uma caixa de som distante).
        if value > floor + 0.12 {
            lastLoud = Date()
            loudTime += 0.1 // ~10 medidas por segundo
        }
        if value > floor + 0.05 {
            lastSound = Date()
            if loudSince == nil { loudSince = lastSound }
        }
    }

    private func tearDown() {
        generation += 1
        stopping = false
        timer?.invalidate()
        timer = nil
        stopAudio()
        transcriber.stop()
        level = 0
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func stopAudio() {
        if usingSource == .microphone {
            microphone?.stop()
        } else {
            Task { [systemAudio] in await systemAudio.stop() }
        }
    }

    /// Nível do áudio do sistema (float de 32 bits), ~10 vezes por segundo.
    private var lastLevelReport: CFTimeInterval = 0
    private func reportLevel(_ sample: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        guard now - lastLevelReport > 0.1, let block = CMSampleBufferGetDataBuffer(sample) else { return }
        lastLevelReport = now
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                          dataPointerOut: &pointer) == kCMBlockBufferNoErr,
              let pointer, length >= 4 else { return }
        let count = length / 4
        var sum: Float = 0
        pointer.withMemoryRebound(to: Float.self, capacity: count) { samples in
            for i in 0..<count { sum += samples[i] * samples[i] }
        }
        let rms = (sum / Float(count)).squareRoot()
        let value = min(1, max(0, (20 * log10(max(rms, 1e-5)) + 60) / 50))
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRecording else { return }
            self.level = value
        }
    }
}

// MARK: - Integração com o prompter

extension PrompterViewModel {

    func setUpQuestionCapture() {
        let recorder = questionRecorder
        recorder.microphone = micSource
        // Idioma de quem pergunta (o mesmo de "Ouvir a reunião").
        recorder.locale = { [weak self] in self?.meeting.locale ?? "pt-BR" }
        recorder.willStart = { [weak self] in self?.pauseFollowingForQuestion() ?? false }
        recorder.didEnd = { [weak self] in self?.resumeFollowingAfterQuestion() }
        recorder.onQuestion = { [weak self] text in self?.sendCapturedQuestion(text) }
        recorder.onEmpty = { [weak self] in
            guard let self else { return }
            // Nada foi ouvido: volta ao roteiro se foi a gravação que abriu as respostas.
            if self.answerModeOpenedForQuestion { self.showScript() }
            self.answerModeOpenedForQuestion = false
        }
        // Pergunta longa num prompter baixo: acompanha o fim do texto que está chegando.
        recorder.$transcript
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.answerMode, self.questionRecorder.isRecording else { return }
                DispatchQueue.main.async {
                    self.preparedLayout()
                    self.animateScroll(to: self.maxOffset)
                }
            }
            .store(in: &cancellablesForFollowing)
        // O texto ao vivo e o estado redesenham o prompter e os botões.
        recorder.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellablesForFollowing)

        // Diagnóstico: `--question-source system` grava o áudio do computador.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--question-source"), i + 1 < args.count {
            recorder.source = args[i + 1] == "system" ? .meetingAudio : .microphone
        }
    }

    // MARK: Botão do microfone (painel lateral, barra, atalhos, MCP)

    enum QuestionButtonState { case ready, recording, confirming, answering, problem }

    var questionButtonState: QuestionButtonState {
        switch questionRecorder.phase {
        case .starting, .recording: return .recording
        case .confirming: return .confirming
        case .problem: return .problem
        case .idle: return meeting.isAnswering ? .answering : .ready
        }
    }

    var questionButtonHelp: String {
        let source = questionRecorder.source.label.lowercased()
        switch questionButtonState {
        case .ready:
            return "Gravar a pergunta (\(source)). Clique, deixe a pessoa perguntar e a resposta aparece no prompter. ⌃⌥Q"
        case .recording:
            return questionRecorder.autoStop
                ? "Gravando a pergunta (\(source)). Para sozinho depois de \(String(format: "%.1f", questionRecorder.silenceSeconds)) s de silêncio, ou clique para parar."
                : "Gravando a pergunta (\(source)). Clique para parar e enviar."
        case .confirming:
            return "Confira a pergunta na barra e tecle Enter (ou clique aqui) para enviar."
        case .answering:
            return "O Claude está respondendo no prompter. Clique para gravar outra pergunta."
        case .problem:
            let issue = questionRecorder.issue
            return (issue?.message ?? "") + (issue?.settingsURL != nil
                ? " Clique para abrir os Ajustes do Sistema."
                : " Clique para tentar de novo.")
        }
    }

    /// Mesmo comportamento no painel, na barra, nos atalhos e no MCP.
    func questionButtonTapped() {
        switch questionRecorder.phase {
        case .idle: startQuestionCapture()
        case .starting, .recording: questionRecorder.stop(reason: "clique")
        case .confirming: questionRecorder.confirm()
        case .problem(let issue):
            questionRecorder.clearProblem()
            if let url = issue.settingsURL {
                NSWorkspace.shared.open(url)
            } else {
                startQuestionCapture()
            }
        }
    }

    func startQuestionCapture() {
        guard !questionRecorder.isActive else { return }
        if questionRecorder.phase == .confirming { questionRecorder.cancel() }
        answerModeOpenedForQuestion = !answerMode
        showAnswers(index: 0) // guarda a posição do roteiro
        questionRecorder.start()
    }

    func stopQuestionCapture() {
        if questionRecorder.isActive { questionRecorder.stop(reason: "clique") }
        else if questionRecorder.phase == .confirming { questionRecorder.confirm() }
    }

    private func sendCapturedQuestion(_ text: String) {
        answerModeOpenedForQuestion = false
        meeting.addTranscriptLine(text, speaker: .them)
        meeting.ask(text)
        if !answerMode { showAnswers(index: 0) }
    }

    // MARK: Um microfone só

    @discardableResult
    private func pauseFollowingForQuestion() -> Bool {
        guard followSpeech else { return false }
        followPausedForQuestion = true
        let wasRunning = micTranscriber.isRunning || micSource.isRunning
        stopFollowing()
        // Fecha o microfone também: a gravação o abre de novo, limpo, para ela.
        micSource.stop()
        followStatus = "Pausado enquanto grava a pergunta"
        return wasRunning
    }

    private func resumeFollowingAfterQuestion() {
        guard followPausedForQuestion else { return }
        followPausedForQuestion = false
        guard followSpeech else { return }
        startFollowing()
    }

    // MARK: Texto no prompter enquanto grava

    /// Texto da área de leitura durante a gravação/confirmação (nil fora dela). O estado fica no
    /// cabeçalho; a área mostra o que está sendo ouvido, para caber num prompter baixo.
    var questionCaptureText: String? {
        let recorder = questionRecorder
        let listening = "Ouvindo a pergunta · \(recorder.source.label.lowercased())"
        switch recorder.phase {
        case .starting:
            return listening
        case .recording:
            let heard = recorder.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            return heard.isEmpty ? listening : heard + " …"
        case .confirming:
            return "\(recorder.draft)\n\n[Enter na barra envia · Esc descarta]"
        case .problem(let issue):
            return answerModeOpenedForQuestion || meeting.answers.isEmpty ? "⚠︎ \(issue.message)" : nil
        case .idle:
            return nil
        }
    }

    /// Cabeçalho do modo Respostas durante a gravação.
    var questionCaptureHeader: String? {
        switch questionRecorder.phase {
        // O ponto vermelho já diz que está gravando; o texto diz de onde vem o som.
        case .starting, .recording: return "● \(questionRecorder.source.label)"
        case .confirming: return "Confira a pergunta"
        default: return nil
        }
    }
}
