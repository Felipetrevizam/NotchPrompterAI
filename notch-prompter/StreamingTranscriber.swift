import Foundation
import AVFoundation
import Speech

/// Uma sessão de transcrição ao vivo alimentada por buffers.
protocol LiveSpeechSession: AnyObject {
    func append(_ buffer: AVAudioPCMBuffer)
    /// Não vem mais som: fecha o que falta e chama `onEnd`.
    func finish()
    func cancel()
}

/// Transcritor do macOS 26 (SpeechAnalyzer), no próprio Mac. Bem mais fiel que o
/// SFSpeechRecognizer, que em falas longas perdia a maior parte das palavras.
enum StreamingSpeech {
    private static let lock = NSLock()
    private static var installed: Set<String> = []

    /// Descobre os idiomas instalados (assíncrono no macOS, e quem começa a ouvir não espera).
    static func refresh() {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return }
        Task.detached {
            let ids = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
            lock.withLock { installed = Set(ids) }
        }
    }

    static func isReady(_ locale: Locale) -> Bool {
        lock.withLock { installed.contains(locale.identifier(.bcp47)) }
    }

    /// Os avisos chegam na main thread. `onText(texto, fechado)`: o texto aberto é substituído a
    /// cada aviso, até vir fechado.
    static func start(locale: Locale, onText: @escaping (String, Bool) -> Void,
                      onEnd: @escaping (Error?) -> Void) -> LiveSpeechSession? {
        guard #available(macOS 26, *), isReady(locale) else { return nil }
        return AnalyzerSession(locale: locale, onText: onText, onEnd: onEnd)
    }
}

@available(macOS 26, *)
private final class AnalyzerSession: LiveSpeechSession {
    private let audio: AsyncStream<AVAudioPCMBuffer>
    private let feed: AsyncStream<AVAudioPCMBuffer>.Continuation
    private var work: Task<Void, Never>?

    init(locale: Locale, onText: @escaping (String, Bool) -> Void, onEnd: @escaping (Error?) -> Void) {
        (audio, feed) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self)
        let audio = self.audio
        work = Task.detached(priority: .userInitiated) {
            var failure: Error?
            do {
                let module = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                               reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
                    throw NSError(domain: "StreamingSpeech", code: 1)
                }
                let analyzer = SpeechAnalyzer(modules: [module])
                let reader = Task {
                    for try await result in module.results {
                        let text = String(result.text.characters), closed = result.isFinal
                        DispatchQueue.main.async { onText(text, closed) }
                    }
                }
                let (input, inputFeed) = AsyncStream.makeStream(of: AnalyzerInput.self)
                try await analyzer.start(inputSequence: input)
                var converter: AVAudioConverter?
                for await buffer in audio {
                    if Task.isCancelled { break }
                    if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: format) }
                    if let converter, let ready = Self.convert(buffer, with: converter) {
                        inputFeed.yield(AnalyzerInput(buffer: ready))
                    }
                }
                inputFeed.finish()
                if Task.isCancelled {
                    await analyzer.cancelAndFinishNow()
                } else {
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                }
                try await reader.value
            } catch { failure = error }
            let result = failure
            DispatchQueue.main.async { onEnd(result) }
        }
    }

    /// O conversor guarda o estado entre os pedaços, para não estalar nas emendas.
    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                         frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64) else { return nil }
        var given = false
        var problem: NSError?
        converter.convert(to: out, error: &problem) { _, status in
            guard !given else { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        return problem == nil && out.frameLength > 0 ? out : nil
    }

    func append(_ buffer: AVAudioPCMBuffer) { feed.yield(buffer) }
    func finish() { feed.finish() }
    func cancel() {
        work?.cancel()
        feed.finish()
    }
}
