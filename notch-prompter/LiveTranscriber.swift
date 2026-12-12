import Foundation
import PrompterCore
import Speech
import AVFoundation
import CoreMedia
import QuartzCore

/// Transcrição contínua com SFSpeechRecognizer, alimentada por buffers de áudio
/// (microfone via AVAudioEngine ou áudio do sistema via ScreenCaptureKit).
///
/// - resultados parciais;
/// - reconhecimento no próprio Mac quando o idioma suporta;
/// - reinicia a tarefa a cada ~50 s (limite do reconhecedor) e quando ela termina ou dá erro.
/// Os callbacks chegam na main thread.
final class LiveTranscriber {
    var onPartial: ((String) -> Void)?
    /// Texto final de um trecho (quando a tarefa reinicia ou `finishUtterance` é chamado).
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?
    /// A transcrição parou e não vai se recuperar sozinha (Ditado desligado, falhas repetidas).
    var onStopped: ((TranscriberIssue) -> Void)?
    /// Eventos internos (erros e reinícios), para diagnóstico.
    var onDiagnostic: ((String) -> Void)?

    private(set) var isRunning = false
    /// Contadores para diagnóstico: buffers recebidos e respostas do reconhecedor.
    private(set) var appendedBuffers = 0
    private(set) var recognitionCallbacks = 0
    /// Teste: descarta o áudio até o próximo `restartRecognition` (simula uma tarefa muda).
    var dropAudioUntilRestart = false
    private(set) var isOnDevice = false
    private(set) var lastPartial = ""
    private(set) var lastPartialChange = Date.distantPast

    private let restartInterval: TimeInterval = 50
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var restartTimer: Timer?
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    /// Usa o transcritor do macOS 26 quando o idioma está instalado. Quem precisa fechar frases por
    /// conta própria ("Ouvir a reunião") fica no reconhecedor antigo.
    var prefersStreaming = false
    private var streaming: LiveSpeechSession?
    private var streamingFailed = false
    private var finishedSegments: [String] = []

    private var preferOnDevice = true
    private var taskStartedAt = Date()
    private var taskGotResult = false
    private var consecutiveFailures = 0
    private let maxFailures = 5

    /// Pede autorização de reconhecimento de fala. Chama `completion` na main thread.
    static func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { completion(status == .authorized) }
        }
    }

    /// Inicia (ou reinicia) a transcrição no idioma indicado (ex.: "pt-BR").
    func start(localeIdentifier: String) -> Bool {
        stop()
        clearHistory()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)) else {
            onError?("Idioma \(localeIdentifier) não suportado pelo reconhecimento de fala.")
            return false
        }
        guard recognizer.isAvailable else {
            onError?("Reconhecimento de fala indisponível agora (\(localeIdentifier)).")
            return false
        }
        self.recognizer = recognizer
        preferOnDevice = true
        consecutiveFailures = 0
        streamingFailed = false
        isRunning = true
        startTask()
        restartTimer = Timer.scheduledTimer(withTimeInterval: restartInterval, repeats: true) { [weak self] _ in
            // O transcritor novo não tem limite de um minuto.
            guard let self, self.streaming == nil else { return }
            self.restartTask(emitFinal: true)
        }
        return true
    }

    func stop() {
        finishing = nil
        isRunning = false
        restartTimer?.invalidate()
        restartTimer = nil
        generation += 1
        lock.lock()
        request?.endAudio()
        request = nil
        streaming?.cancel()
        streaming = nil
        lock.unlock()
        task?.cancel()
        task = nil
        lastPartial = ""
    }

    /// Encerra o áudio, espera o resultado final do trecho (as últimas palavras costumam chegar
    /// depois da última parcial) e para. `completion` recebe o texto, na main thread.
    private var finishing: ((String) -> Void)?
    func finish(timeout: TimeInterval = 1.5, completion: @escaping (String) -> Void) {
        guard isRunning, task != nil || streaming != nil else {
            let text = lastPartial
            stop()
            completion(text)
            return
        }
        let before = lastPartial
        finishing = { text in completion(text.isEmpty ? before : text) }
        restartTimer?.invalidate()
        restartTimer = nil
        finishedSegments = []
        lock.lock()
        request?.endAudio()
        streaming?.finish()
        lock.unlock()
        let myGeneration = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.generation == myGeneration else { return }
            self.completeFinishing((self.finishedSegments + [self.lastPartial]).filter { !$0.isEmpty }.joined(separator: " "))
        }
    }

    private func completeFinishing(_ text: String) {
        guard let done = finishing else { return }
        finishing = nil
        stop()
        done(text)
    }

    /// Recomeça a tarefa de reconhecimento sem perder o texto (vai para `onFinal`). Usado quando
    /// o áudio chega mas o reconhecedor não devolve nada.
    /// Com `replay`, a tarefa nova recebe de novo o áudio guardado (`keepsHistory`), para não perder
    /// a pergunta que já foi falada enquanto a tarefa anterior estava muda.
    func restartRecognition(useServer: Bool = false, replay: Bool = false) {
        guard isRunning, finishing == nil else { return }
        // O modelo do próprio Mac às vezes fica mudo numa tarefa; o servidor da Apple é a reserva.
        if useServer {
            preferOnDevice = false
            streamingFailed = true
        }
        dropAudioUntilRestart = false
        restartTask(emitFinal: true)
        guard replay else { return }
        lock.lock()
        for buffer in pcmHistory {
            request?.append(buffer)
            streaming?.append(buffer)
        }
        lock.unlock()
        onDiagnostic?("áudio guardado reenviado")
    }

    // MARK: Áudio guardado (para reenviar a uma tarefa nova)

    /// Guarda o áudio recebido (até `historySeconds`) para `restartRecognition(replay:)`.
    var keepsHistory = false {
        didSet { clearHistory() }
    }
    /// Um pouco mais que a gravação mais longa (`QuestionRecorder.maxDuration`): cortar o começo
    /// desligaria a releitura da pergunta inteira.
    private let historySeconds: Double = 660
    private var historyTruncated = false
    private var pcmHistory: [AVAudioPCMBuffer] = []
    private var historyDuration: Double = 0

    func clearHistory() {
        lock.lock()
        pcmHistory = []
        historyDuration = 0
        historyTruncated = false
        lock.unlock()
    }

    /// Lê de novo, de uma vez, todo o áudio guardado. Ao vivo, o reconhecedor às vezes solta a frase
    /// sem as últimas palavras, mesmo com o som completo. No macOS 26 usa o transcritor novo, bem mais
    /// preciso, se o idioma já estiver instalado; nada vai para o disco nem para a rede.
    /// Devolve nil se não der certo a tempo. Main thread.
    func transcribeHistory(timeout: TimeInterval, completion: @escaping (String?) -> Void) {
        lock.lock()
        let buffers = historyTruncated ? [] : pcmHistory
        lock.unlock()
        guard #available(macOS 26, *), let recognizer, !buffers.isEmpty else { return completion(nil) }
        let locale = recognizer.locale
        var done = false
        let finish: (String?) -> Void = { text in
            guard !done else { return }
            done = true
            completion(text)
        }
        let work = Task.detached {
            let text = try? await Self.accurateText(of: buffers, locale: locale)
            DispatchQueue.main.async { finish(text?.isEmpty == false ? text : nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            work.cancel()
            finish(nil)
        }
    }

    @available(macOS 26, *)
    private static func accurateText(of buffers: [AVAudioPCMBuffer], locale: Locale) async throws -> String? {
        guard SpeechTranscriber.isAvailable else { return nil }
        // Só com o modelo já instalado: no meio da reunião não é hora de baixar nada.
        let id = locale.identifier(.bcp47)
        guard let installed = await SpeechTranscriber.installedLocales.first(where: { $0.identifier(.bcp47) == id }) else { return nil }
        let module = SpeechTranscriber(locale: installed, preset: .transcription)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { return nil }

        // O formato muda se o microfone trocar no meio (fone conectado): converte cada trecho à parte.
        var converted: [AVAudioPCMBuffer] = []
        var start = 0
        while start < buffers.count {
            var end = start + 1
            while end < buffers.count, buffers[end].format == buffers[start].format { end += 1 }
            converted.append(try Self.convert(Array(buffers[start..<end]), to: format))
            start = end
        }

        let analyzer = SpeechAnalyzer(modules: [module])
        async let collected = module.results.reduce(into: "") { $0 += String($1.text.characters) }
        let input = AsyncStream<AnalyzerInput> { stream in
            for part in converted { stream.yield(AnalyzerInput(buffer: part)) }
            stream.finish()
        }
        if let end = try await analyzer.analyzeSequence(input) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collected.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Junta buffers do mesmo formato num só, no formato pedido.
    private static func convert(_ parts: [AVAudioPCMBuffer], to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let failure = NSError(domain: "LiveTranscriber", code: 1, userInfo: [NSLocalizedDescriptionKey: "conversão do áudio"])
        guard let source = parts.first?.format, let converter = AVAudioConverter(from: source, to: format) else { throw failure }
        let frames = parts.reduce(0.0) { $0 + Double($1.frameLength) }
        let capacity = AVAudioFrameCount(frames * format.sampleRate / source.sampleRate) + 4096
        guard let whole = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw failure }
        var next = 0
        var problem: NSError?
        converter.convert(to: whole, error: &problem) { _, status in
            guard next < parts.count else { status.pointee = .endOfStream; return nil }
            status.pointee = .haveData
            next += 1
            return parts[next - 1]
        }
        if let problem { throw problem }
        return whole
    }

    /// O transcritor do macOS 26 está pronto neste idioma: a pergunta pode ser lida no fim mesmo
    /// que o reconhecimento ao vivo falhe.
    static func canRereadHistory(localeIdentifier: String) async -> Bool {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return false }
        let id = Locale(identifier: localeIdentifier).identifier(.bcp47)
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == id }
    }

    /// Cópia do buffer (o do microfone é reaproveitado pelo AVAudioEngine).
    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        out.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
        for (from, to) in zip(source, target) {
            guard let src = from.mData, let dst = to.mData else { continue }
            memcpy(dst, src, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return out
    }

    /// Chame com o lock.
    private func remember(duration: Double) {
        historyDuration += duration
        while historyDuration > historySeconds {
            if let first = pcmHistory.first {
                historyDuration -= Double(first.frameLength) / first.format.sampleRate
                pcmHistory.removeFirst()
                historyTruncated = true
            } else {
                historyDuration = 0
            }
        }
    }

    /// Fecha o trecho atual: devolve o texto parcial e começa uma tarefa nova.
    @discardableResult
    func finishUtterance() -> String {
        let text = lastPartial
        restartTask(emitFinal: false)
        return text
    }

    // MARK: Entrada de áudio (pode ser chamada de qualquer thread)

    func append(_ buffer: AVAudioPCMBuffer) {
        if keepsHistory, let copy = Self.copy(buffer) {
            lock.lock()
            pcmHistory.append(copy)
            remember(duration: Double(copy.frameLength) / copy.format.sampleRate)
            lock.unlock()
        }
        if dropAudioUntilRestart { return }
        lock.lock()
        appendedBuffers += 1
        request?.append(buffer)
        // O buffer do microfone é reaproveitado pelo AVAudioEngine, e a sessão lê depois.
        if let streaming, let copy = Self.copy(buffer) { streaming.append(copy) }
        lock.unlock()
    }

    /// Áudio do sistema. Copia sempre: o ScreenCaptureKit tem poucos buffers e para de entregar som
    /// (depois de ~5 s) se alguém segurar os originais.
    func append(_ sampleBuffer: CMSampleBuffer) {
        guard let copy = Self.copy(sampleBuffer) else { return }
        lock.lock()
        if keepsHistory {
            pcmHistory.append(copy)
            remember(duration: Double(copy.frameLength) / copy.format.sampleRate)
        }
        appendedBuffers += 1
        request?.append(copy)
        streaming?.append(copy)
        lock.unlock()
    }

    private static func copy(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames > 0, let out = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(cmAudioFormatDescription: description),
                                                     frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        out.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                                  into: out.mutableAudioBufferList)
        return status == noErr ? out : nil
    }

    // MARK: Tarefas

    private func startTask() {
        guard isRunning, let recognizer else { return }
        generation += 1
        let myGeneration = generation

        if prefersStreaming, !streamingFailed, let session = StreamingSpeech.start(locale: recognizer.locale, onText: { [weak self] text, closed in
            guard let self, self.generation == myGeneration else { return }
            self.heardStreaming(text, closed: closed)
        }, onEnd: { [weak self] error in
            guard let self, self.generation == myGeneration else { return }
            if self.finishing != nil {
                return self.completeFinishing((self.finishedSegments + [self.lastPartial]).filter { !$0.isEmpty }.joined(separator: " "))
            }
            // Terminou sem ninguém pedir: segue com o reconhecedor antigo.
            self.onDiagnostic?("transcritor novo parou: \(error?.localizedDescription ?? "-")")
            self.streamingFailed = true
            self.restartTask(emitFinal: true)
        }) {
            isOnDevice = true
            onDiagnostic?("transcritor novo (no Mac)")
            lastPartial = ""
            lock.lock()
            streaming = session
            lock.unlock()
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(macOS 13, *) { request.addsPunctuation = true }
        isOnDevice = preferOnDevice && recognizer.supportsOnDeviceRecognition
        request.requiresOnDeviceRecognition = isOnDevice
        onDiagnostic?("tarefa nova (\(isOnDevice ? "no Mac" : "servidor"))")

        lock.lock()
        self.request = request
        lock.unlock()
        lastPartial = ""
        taskStartedAt = Date()
        taskGotResult = false

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.generation == myGeneration else { return }
                self.recognitionCallbacks += 1
                if let error {
                    if self.finishing != nil {
                        self.onDiagnostic?("fechou com erro \((error as NSError).domain) \((error as NSError).code)")
                        return self.completeFinishing(self.lastPartial)
                    }
                    self.handle(error: error as NSError)
                    return
                }
                guard let result else { return }
                let text = result.bestTranscription.formattedString
                if !text.isEmpty {
                    self.taskGotResult = true
                    self.consecutiveFailures = 0
                }
                // Fechando o trecho, um resultado final vazio não apaga o que já foi ouvido.
                if self.finishing != nil, text.isEmpty {
                    if result.isFinal { self.completeFinishing(self.lastPartial) }
                    return
                }
                // Depois de uma pausa, o reconhecedor às vezes recomeça a parcial do zero: o que já
                // foi dito vira um trecho fechado, em vez de sumir da tela.
                if self.finishing == nil, TranscriptSegments.restarted(previous: self.lastPartial, new: text) {
                    self.onFinal?(self.lastPartial)
                }
                if text != self.lastPartial {
                    self.lastPartial = text
                    self.lastPartialChange = Date()
                    self.onPartial?(text)
                }
                if result.isFinal {
                    if self.finishing != nil { return self.completeFinishing(text.isEmpty ? self.lastPartial : text) }
                    self.restartTask(emitFinal: true, delay: self.taskGotResult ? 0 : 0.5)
                }
            }
        }
    }

    private func heardStreaming(_ raw: String, closed: Bool) {
        recognitionCallbacks += 1
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if closed {
            lastPartial = ""
            guard !text.isEmpty else { return }
            if finishing != nil { finishedSegments.append(text) } else {
                // A parcial completa antes de fechar: quem segue a fala precisa das últimas palavras.
                lastPartialChange = Date()
                onPartial?(text)
                onFinal?(text)
            }
        } else if !text.isEmpty, text != lastPartial {
            lastPartial = text
            lastPartialChange = Date()
            onPartial?(text)
        }
    }

    /// Trata o erro de uma tarefa: erros conhecidos param a escuta com uma explicação;
    /// os outros reiniciam com espera crescente, sem entrar em loop.
    private func handle(error: NSError) {
        NSLog("[LiveTranscriber] erro %@ %d: %@", error.domain, error.code, error.localizedDescription)
        onDiagnostic?("erro \(error.domain) \(error.code): \(error.localizedDescription)")
        if let issue = TranscriberIssue(error: error) {
            stop()
            onStopped?(issue)
            return
        }
        let quickFailure = !taskGotResult && Date().timeIntervalSince(taskStartedAt) < 3
        if quickFailure {
            consecutiveFailures += 1
            // Se o modelo do próprio Mac falhar, tenta o servidor da Apple.
            if isOnDevice, consecutiveFailures == 2 { preferOnDevice = false }
            if consecutiveFailures >= maxFailures {
                stop()
                onStopped?(.repeatedFailure("\(error.localizedDescription) (\(error.domain) \(error.code))"))
                return
            }
        }
        let delay = quickFailure ? min(0.5 * pow(2, Double(consecutiveFailures - 1)), 5) : 0.3
        restartTask(emitFinal: true, delay: delay)
    }

    private func restartTask(emitFinal: Bool, delay: TimeInterval = 0) {
        let text = lastPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        generation += 1 // ignora callbacks atrasados da tarefa antiga
        lock.lock()
        request?.endAudio()
        request = nil
        streaming?.cancel()
        streaming = nil
        lock.unlock()
        task?.cancel()
        task = nil
        lastPartial = ""
        if emitFinal, !text.isEmpty { onFinal?(text) }
        guard isRunning else { return }
        if delay > 0, !prefersStreaming || streamingFailed {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isRunning, self.task == nil else { return }
                self.startTask()
            }
        } else {
            startTask()
        }
    }
}

/// Microfone → LiveTranscriber.
final class MicrophoneSource {
    private let engine = AVAudioEngine()
    private(set) var isRunning = false
    /// Nível do microfone (0…1), na main thread, ~10 vezes por segundo.
    var onLevel: ((Float) -> Void)?
    /// O microfone mudou (fone conectado ou desconectado) e não deu para voltar a ouvir. Main thread.
    var onLost: ((Error) -> Void)?
    private var lastLevelReport: CFTimeInterval = 0
    private weak var transcriber: LiveTranscriber?
    private var configObserver: NSObjectProtocol?

    init() {
        // Trocar o microfone padrão (AirPods, fone USB) para o AVAudioEngine em silêncio.
        // Sem isto, "Seguir minha fala" continuava ligado sem ouvir nada.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restartAfterDeviceChange()
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    private var lastStart: CFTimeInterval = 0

    private func restartAfterDeviceChange() {
        // Ignora o aviso que o próprio start pode gerar (evita reabrir em loop).
        guard isRunning, let transcriber, CACurrentMediaTime() - lastStart > 1 else { return }
        NSLog("[follow] microfone mudou; reabrindo")
        do {
            try start(feeding: transcriber)
        } catch {
            isRunning = false
            onLost?(error)
        }
    }

    /// Autoteste: toca um arquivo, em tempo real, no lugar do microfone.
    static var testFile: URL?
    private var testTimer: DispatchSourceTimer?

    private func startTestFile(_ url: URL, transcriber: LiveTranscriber) throws {
        let file = try AVAudioFile(forReading: url)
        let frames = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "notchprompter.test-mic"))
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler { [weak self] in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
                  file.framePosition < file.length, (try? file.read(into: buffer, frameCount: frames)) != nil else { return }
            transcriber.append(buffer)
            self?.reportLevel(buffer)
        }
        timer.resume()
        testTimer = timer
        isRunning = true
    }

    func start(feeding transcriber: LiveTranscriber) throws {
        stop()
        self.transcriber = transcriber
        if let url = Self.testFile { return try startTestFile(url, transcriber: transcriber) }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "MicrophoneSource", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Nenhum microfone disponível."])
        }
        input.removeTap(onBus: 0)
        // O microfone do MacBook entrega 3 canais; o reconhecedor de fala espera mono.
        // Repassa só o primeiro canal, como um buffer mono na mesma taxa.
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                 channels: 1, interleaved: false)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            let feed = (format.channelCount > 1 ? mono.flatMap { MicrophoneSource.firstChannel(of: buffer, as: $0) } : nil) ?? buffer
            transcriber.append(feed)
            self?.reportLevel(feed)
        }
        engine.prepare()
        lastStart = CACurrentMediaTime()
        try engine.start()
        isRunning = true
    }

    /// Copia o canal 0 de um buffer (float, não intercalado) para um buffer mono.
    static func firstChannel(of buffer: AVAudioPCMBuffer, as format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let source = buffer.floatChannelData?[0],
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let target = out.floatChannelData?[0] else { return nil }
        out.frameLength = buffer.frameLength
        target.update(from: source, count: Int(buffer.frameLength))
        return out
    }

    private func reportLevel(_ buffer: AVAudioPCMBuffer) {
        let now = CACurrentMediaTime()
        guard now - lastLevelReport > 0.1, let onLevel, let samples = buffer.floatChannelData?[0] else { return }
        lastLevelReport = now
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        let rms = (sum / Float(count)).squareRoot()
        // Escala aproximada: fala normal (~0,02–0,1 RMS) ocupa boa parte do indicador.
        let level = min(1, max(0, (20 * log10(max(rms, 1e-5)) + 60) / 50))
        DispatchQueue.main.async { onLevel(level) }
    }

    func stop() {
        guard isRunning else { return }
        if let testTimer {
            testTimer.cancel()
            self.testTimer = nil
            isRunning = false
            return
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
    }

    /// Pede acesso ao microfone. `completion` na main thread.
    static func requestAccess(_ completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        // Sempre assíncrono, igual aos outros casos: quem chama não depende de quando a resposta chega.
        case .authorized: DispatchQueue.main.async { completion(true) }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        default: DispatchQueue.main.async { completion(false) }
        }
    }
}

/// Problemas da transcrição que exigem ação da pessoa.
enum TranscriberIssue: Equatable {
    case dictationDisabled
    case speechDenied
    case micDenied
    case noMicrophone
    case localeUnavailable(String)
    case repeatedFailure(String)

    init?(error: NSError) {
        let text = (error.localizedDescription + " " + (error.userInfo.description)).lowercased()
        if (error.domain == "kLSRErrorDomain" && error.code == 201)
            || (error.domain == "kAFAssistantErrorDomain" && error.code == 1700)
            || text.contains("dictation are disabled") || text.contains("siri and dictation") {
            self = .dictationDisabled
        } else if error.domain == "kAFAssistantErrorDomain" && error.code == 1101 && text.contains("denied") {
            self = .speechDenied
        } else {
            return nil
        }
    }

    var message: String {
        switch self {
        case .dictationDisabled:
            return "O Ditado do macOS está desligado, e o reconhecimento de fala da Apple depende dele. Ligue em Ajustes do Sistema → Teclado → Ditado e tente de novo."
        case .speechDenied:
            return "Sem permissão de Reconhecimento de fala. Libere o NotchPrompter em Ajustes do Sistema → Privacidade e Segurança → Reconhecimento de Fala."
        case .micDenied:
            return "Sem acesso ao microfone. Libere o NotchPrompter em Ajustes do Sistema → Privacidade e Segurança → Microfone."
        case .noMicrophone:
            return "Nenhum microfone disponível."
        case .localeUnavailable(let id):
            return "O reconhecimento de fala não está disponível para \(id)."
        case .repeatedFailure(let detail):
            return "O reconhecimento de fala falhou várias vezes seguidas: \(detail)"
        }
    }

    /// Painel dos Ajustes do Sistema que resolve o problema.
    var settingsURL: URL? {
        switch self {
        case .dictationDisabled:
            return URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
        case .speechDenied:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        case .micDenied:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        default:
            return nil
        }
    }
}
