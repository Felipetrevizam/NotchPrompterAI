import Foundation
import ScreenCaptureKit
import CoreMedia

/// Captura o áudio do sistema (os outros participantes da reunião) com ScreenCaptureKit,
/// excluindo o áudio deste próprio app. Só o áudio é usado; o vídeo fica no mínimo.
final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "notchprompter.system-audio")
    private var onSample: ((CMSampleBuffer) -> Void)?
    var onStop: ((String) -> Void)?

    var isRunning: Bool { stream != nil }

    func start(onSample: @escaping (CMSampleBuffer) -> Void) async throws {
        await stop()
        self.onSample = onSample

        // Pede/verifica a permissão de Gravação de Tela.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw NSError(domain: "SystemAudioCapture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Nenhuma tela encontrada para capturar o áudio."])
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 16_000
        config.channelCount = 1
        // Vídeo mínimo: o ScreenCaptureKit exige um fluxo de tela, mas não usamos os quadros.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 3

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        onSample?(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
        let message = error.localizedDescription
        DispatchQueue.main.async { [weak self] in self?.onStop?(message) }
    }
}
