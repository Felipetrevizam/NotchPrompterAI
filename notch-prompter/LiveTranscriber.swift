import Foundation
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

    private(set) var isRunning = false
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
        isRunning = true
        startTask()
        restartTimer = Timer.scheduledTimer(withTimeInterval: restartInterval, repeats: true) { [weak self] _ in
            self?.restartTask(emitFinal: true)
        }
        return true
    }

    func stop() {
        isRunning = false
        restartTimer?.invalidate()
        restartTimer = nil
        generation += 1
        lock.lock()
        request?.endAudio()
        request = nil
        lock.unlock()
        task?.cancel()
        task = nil
        lastPartial = ""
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
        lock.lock()
        request?.append(buffer)
        lock.unlock()
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        request?.appendAudioSampleBuffer(sampleBuffer)
        lock.unlock()
    }

    // MARK: Tarefas

    private func startTask() {
        guard isRunning, let recognizer else { return }
        generation += 1
        let myGeneration = generation

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(macOS 13, *) { request.addsPunctuation = true }
        isOnDevice = preferOnDevice && recognizer.supportsOnDeviceRecognition
        request.requiresOnDeviceRecognition = isOnDevice

        lock.lock()
        self.request = request
        lock.unlock()
        lastPartial = ""
        taskStartedAt = Date()
        taskGotResult = false

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.generation == myGeneration else { return }
                if let error {
                    self.handle(error: error as NSError)
                    return
                }
                guard let result else { return }
                let text = result.bestTranscription.formattedString
                if !text.isEmpty {
                    self.taskGotResult = true
                    self.consecutiveFailures = 0
                }
                if text != self.lastPartial {
                    self.lastPartial = text
                    self.lastPartialChange = Date()
                    self.onPartial?(text)
                }
                if result.isFinal {
                    self.restartTask(emitFinal: true, delay: self.taskGotResult ? 0 : 0.5)
                }
            }
        }
    }

    /// Trata o erro de uma tarefa: erros conhecidos param a escuta com uma explicação;
    /// os outros reiniciam com espera crescente, sem entrar em loop.
    private func handle(error: NSError) {
        NSLog("[LiveTranscriber] erro %@ %d: %@", error.domain, error.code, error.localizedDescription)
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
        lock.unlock()
        task?.cancel()
        task = nil
        lastPartial = ""
        if emitFinal, !text.isEmpty { onFinal?(text) }
        guard isRunning else { return }
        if delay > 0 {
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

    func start(feeding transcriber: LiveTranscriber) throws {
        stop()
        self.transcriber = transcriber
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
