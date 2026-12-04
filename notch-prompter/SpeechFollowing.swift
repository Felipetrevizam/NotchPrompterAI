import Foundation
import Combine
import SwiftUI
import PrompterCore

/// "Seguir minha fala": o microfone é transcrito e o alinhador move o prompter
/// para a frase que está sendo lida.
extension PrompterViewModel {

    func setUpSpeechFollowing() {
        rebuildAligner()

        $text
            .removeDuplicates()
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.rebuildAligner() }
            .store(in: &cancellablesForFollowing)

        $followSpeech
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                enabled ? self.startFollowing() : self.stopFollowing()
            }
            .store(in: &cancellablesForFollowing)

        micTranscriber.onPartial = { [weak self] text in self?.handleSpokenPartial(text) }
        micTranscriber.onFinal = { [weak self] text in
            guard let self else { return }
            self.carryWords = Array((self.carryWords + TextNormalizer.words(text)).suffix(self.aligner.tailLength))
            self.meeting.addTranscriptLine(text, speaker: .me)
        }
        micTranscriber.onError = { [weak self] message in self?.followStatus = message }
    }

    /// Texto efetivamente usado pelo alinhador e pelo prompter.
    var scriptBaseText: String {
        text.isEmpty ? "Put some text in Settings..." : text
    }

    func rebuildAligner() {
        aligner = SpeechAligner(script: scriptBaseText)
        carryWords = []
        readCharacterCount = 0
    }

    func resetSpeechPosition() {
        aligner.reset()
        carryWords = []
        readCharacterCount = 0
    }

    private func startFollowing() {
        // Seguir a fala substitui a rolagem por tempo e a ativação por voz.
        pause()
        voiceActivation = false
        followStatus = "Pedindo permissões…"

        MicrophoneSource.requestAccess { [weak self] micGranted in
            guard let self, self.followSpeech else { return }
            guard micGranted else {
                self.followSpeech = false
                self.showMicrophoneAlert = true
                self.followStatus = "Sem acesso ao microfone."
                return
            }
            LiveTranscriber.requestAuthorization { speechGranted in
                guard self.followSpeech else { return }
                guard speechGranted else {
                    self.followSpeech = false
                    self.followStatus = "Sem permissão de Reconhecimento de fala (Ajustes do Sistema → Privacidade)."
                    return
                }
                guard self.micTranscriber.start(localeIdentifier: self.speechLocale) else {
                    self.followSpeech = false
                    return
                }
                do {
                    try self.micSource.start(feeding: self.micTranscriber)
                    self.followStatus = self.micTranscriber.isOnDevice
                        ? "Ouvindo (\(self.speechLocale), no próprio Mac)"
                        : "Ouvindo (\(self.speechLocale), via servidor da Apple)"
                } catch {
                    self.micTranscriber.stop()
                    self.followSpeech = false
                    self.followStatus = "Erro ao abrir o microfone: \(error.localizedDescription)"
                }
            }
        }
    }

    private func stopFollowing() {
        micSource.stop()
        micTranscriber.stop()
        followStatus = ""
    }

    /// Reinicia a escuta (por exemplo, depois de trocar o idioma).
    func restartFollowingIfNeeded() {
        guard followSpeech else { return }
        stopFollowing()
        startFollowing()
    }

    private func handleSpokenPartial(_ partial: String) {
        let spoken = carryWords + TextNormalizer.words(partial)
        guard aligner.ingest(spokenWords: spoken) else { return }
        readCharacterCount = aligner.characterOffset(forPosition: aligner.position)
        scrollToReadPosition()
    }

    /// Converte a posição em caracteres num offset: fração de caracteres × altura do conteúdo,
    /// deixando a linha atual no terço superior da janela.
    func scrollToReadPosition() {
        guard contentHeight > 0 else { return }
        // O prompter mostra "\n" + texto + "\n\n[the end]" com 32 pt de margem no topo.
        let displayedCount = Double(scriptBaseText.count + 1 + 12)
        let fraction = Double(readCharacterCount + 1) / max(displayedCount, 1)
        let topPadding: CGFloat = 32
        let textHeight = max(contentHeight - topPadding, 0)
        let lineY = topPadding + CGFloat(fraction) * textHeight
        let target = min(max(lineY - prompterHeight / 3, 0), contentHeight)
        withAnimation(.easeInOut(duration: 0.45)) {
            offset = target
        }
    }
}
