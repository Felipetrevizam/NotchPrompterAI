import Foundation
import Speech
import AVFoundation
import CoreMedia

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
        isOnDevice = recognizer.supportsOnDeviceRecognition
        if isOnDevice { request.requiresOnDeviceRecognition = true }

        lock.lock()
        self.request = request
        lock.unlock()
        lastPartial = ""

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.generation == myGeneration else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if text != self.lastPartial {
                        self.lastPartial = text
                        self.lastPartialChange = Date()
                        self.onPartial?(text)
                    }
                    if result.isFinal {
                        self.restartTask(emitFinal: true)
                        return
                    }
                }
                if error != nil {
                    // Erros comuns: silêncio longo, tarefa cancelada, serviço ocupado. Reinicia.
                    self.restartTask(emitFinal: true, delay: 0.5)
                }
            }
        }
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

    func start(feeding transcriber: LiveTranscriber) throws {
        stop()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "MicrophoneSource", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Nenhum microfone disponível."])
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            transcriber.append(buffer)
        }
        engine.prepare()
        try engine.start()
        isRunning = true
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
        case .authorized: completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        default: completion(false)
        }
    }
}
