import Foundation
import AppKit
import PrompterCore

/// Lê o slide atual do PowerPoint ou do Keynote por AppleScript, uma vez por segundo, só
/// quando um deles está aberto (nunca abre os apps). Roda numa fila própria.
final class SlideSyncController {
    enum Outcome {
        case reading(SlideSync.Reading)
        case noPresentation
        case denied(SlideSync.Source)
        case failed(String)
    }

    private let queue = DispatchQueue(label: "notchprompter.slide-sync")
    private var timer: DispatchSourceTimer?
    private var scripts: [SlideSync.Source: NSAppleScript] = [:]

    func start(onUpdate: @escaping (Outcome) -> Void) {
        stop()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let outcome = self.poll()
            DispatchQueue.main.async { onUpdate(outcome) }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    /// Prefere a apresentação em andamento; senão, a janela de edição do app que estiver aberto.
    private func poll() -> Outcome {
        var readings: [SlideSync.Reading] = []
        var denied: SlideSync.Source?
        var failure: String?
        for source in SlideSync.Source.allCases
        where !NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleID).isEmpty {
            let script = scripts[source] ?? NSAppleScript(source: source.script)!
            scripts[source] = script
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            if let error {
                let code = error[NSAppleScript.errorNumber] as? Int ?? 0
                if code == -1743 || code == -10004 { denied = source }
                else if code != -600 { failure = "\(source.rawValue): \(error[NSAppleScript.errorMessage] as? String ?? "erro \(code)")" }
                continue
            }
            if let text = result.stringValue, let reading = SlideSync.parse(text, source: source) {
                readings.append(reading)
            }
        }
        if let best = readings.first(where: \.presenting) ?? readings.first { return .reading(best) }
        if let denied { return .denied(denied) }
        if let failure { return .failed(failure) }
        return .noPresentation
    }
}

extension PrompterViewModel {
    func updateSlideSync() {
        if slideSyncEnabled {
            slideReading = nil
            slideSyncWarning = "Procurando uma apresentação aberta no PowerPoint ou no Keynote…"
            slideSync.start { [weak self] outcome in self?.handleSlideSync(outcome) }
        } else {
            slideSync.stop()
            slideReading = nil
            slideSyncWarning = ""
        }
    }

    private func handleSlideSync(_ outcome: SlideSyncController.Outcome) {
        guard slideSyncEnabled else { return }
        switch outcome {
        case .reading(let reading):
            let previous = slideReading
            slideReading = reading
            switch SlideSync.decide(reading, previous: previous, script: scriptBaseText) {
            case .jump(let offset):
                slideSyncWarning = ""
                // Na primeira linha de fala do slide, não no [Slide N] nem nas notas.
                // Com as respostas na tela, o roteiro anda por baixo e aparece ao voltar.
                if answerMode {
                    savedScriptOffset = scriptLayout.lineTop(forScriptOffset: speechStart(ofMarkerAt: offset))
                } else {
                    jump(toCharacter: speechStart(ofMarkerAt: offset))
                }
            case .stay:
                slideSyncWarning = ""
            case .mismatch(let message):
                slideSyncWarning = message
            }
        case .noPresentation:
            slideReading = nil
            slideSyncWarning = "Abra a apresentação no PowerPoint ou no Keynote. PDF: abra no Keynote ou no PowerPoint para sincronizar (o Preview não informa a página)."
        case .denied(let source):
            slideReading = nil
            slideSyncWarning = "Sem permissão para ler o \(source.rawValue). Libere o NotchPrompter em Ajustes do Sistema → Privacidade e Segurança → Automação."
        case .failed(let message):
            slideSyncWarning = "Não consegui ler o slide: \(message)"
        }
    }

    static let automationSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
}
