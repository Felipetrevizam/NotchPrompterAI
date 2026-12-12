import Foundation
import Combine
import SwiftUI
import PrompterCore

/// "Seguir minha fala": o microfone é transcrito e o alinhador move o prompter
/// para a frase que está sendo lida.
extension PrompterViewModel {

    func setUpSpeechFollowing() {
        rebuildAligner()

        $speechLocale.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.followIssue = nil }
            .store(in: &cancellablesForFollowing)

        $text
            .removeDuplicates()
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.rebuildAligner() }
            .store(in: &cancellablesForFollowing)

        // As respostas usam o roteiro como fonte e como amostra do jeito de falar.
        $text
            .removeDuplicates()
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] text in self?.meeting.scriptText = text }
            .store(in: &cancellablesForFollowing)

        $followSpeech
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] enabled in
                // O sink roda antes de `followSpeech` mudar (willSet). Se começar aqui, quem lê
                // `followSpeech` logo em seguida ainda vê o valor antigo; com o microfone já liberado,
                // a resposta da permissão chega na hora e a escuta desistia em silêncio.
                DispatchQueue.main.async {
                    guard let self, self.followSpeech == enabled else { return }
                    enabled ? self.startFollowing() : self.stopFollowing()
                }
            }
            .store(in: &cancellablesForFollowing)

        micTranscriber.prefersStreaming = true
        micTranscriber.onPartial = { [weak self] text in self?.handleSpokenPartial(text) }
        micTranscriber.onFinal = { [weak self] text in
            guard let self else { return }
            self.carryWords = Array((self.carryWords + TextNormalizer.words(text)).suffix(self.aligner.jumpTailLength))
            self.meeting.addTranscriptLine(text, speaker: .me)
        }
        micTranscriber.onError = { [weak self] message in self?.followStatus = message }
        micSource.onLevel = { [weak self] level in
            guard let self else { return }
            if self.questionRecorder.usesMicrophone {
                self.questionRecorder.level = level
            } else {
                self.micLevel = level
            }
        }
        micSource.onLost = { [weak self] error in
            guard let self else { return }
            if self.questionRecorder.usesMicrophone {
                self.questionRecorder.fail(.transcriber(.noMicrophone))
                return
            }
            guard self.followSpeech else { return }
            NSLog("[follow] microfone perdido: %@", error.localizedDescription)
            self.micTranscriber.stop()
            self.followIssue = .noMicrophone
            self.followSpeech = false
        }
        micTranscriber.onStopped = { [weak self] issue in
            guard let self else { return }
            self.followIssue = issue
            self.followSpeech = false
        }

        // Diagnóstico: `--follow` liga "Seguir minha fala" na abertura.
        if ProcessInfo.processInfo.arguments.contains("--follow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.followSpeech = true }
        }

        // Teste sem microfone: `--simulate-speech "frase lida"` alimenta o alinhador como se fosse fala.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--simulate-speech"), i + 1 < args.count {
            let phrase = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                self.simulateSpeech(phrase)
                NSLog("[simulate-speech] posição=%d/%d caracteres=%d offset=%.1f altura=%.1f",
                      self.aligner.position, self.aligner.wordCount, self.readCharacterCount,
                      Double(self.offset), Double(self.contentHeight))
            }
        }
    }

    /// Simula uma fala (para testar o alinhamento sem microfone).
    /// A frase cresce, como as parciais da fala real, para confirmar saltos longos.
    func simulateSpeech(_ phrase: String) {
        handleSpokenPartial(phrase.split(separator: " ").dropLast().joined(separator: " "))
        handleSpokenPartial(phrase)
    }

    /// Texto efetivamente usado pelo alinhador e pelo prompter.
    var scriptBaseText: String {
        text.isEmpty ? "Put some text in Settings..." : text
    }

    func rebuildAligner() {
        aligner = SpeechAligner(script: scriptBaseText)
        alignerScript = scriptBaseText
        carryWords = []
        readCharacterCount = 0
        wordsSinceAdvance = 0
    }

    func resetSpeechPosition() {
        aligner.reset()
        carryWords = []
        readCharacterCount = 0
        wordsSinceAdvance = 0
    }

    func startFollowing() {
        // Gravando a pergunta pelo microfone: retoma quando a gravação acabar (um microfone só).
        if questionRecorder.usesMicrophone {
            followPausedForQuestion = true
            followStatus = "Pausado enquanto grava a pergunta"
            return
        }
        // Seguir a fala substitui a rolagem por tempo e a ativação por voz.
        pause()
        voiceActivation = false
        followIssue = nil
        lastHeard = ""
        wordsSinceAdvance = 0
        followStatus = "Pedindo permissões…"

        MicrophoneSource.requestAccess { [weak self] micGranted in
            guard let self else { return }
            guard self.followSpeech, !self.questionRecorder.usesMicrophone else {
                if !self.followSpeech { self.followStatus = "" }
                return
            }
            guard micGranted else {
                self.followIssue = .micDenied
                self.followSpeech = false
                return
            }
            self.followStatus = "Microfone liberado; verificando o reconhecimento de fala…"
            LiveTranscriber.requestAuthorization { speechGranted in
                guard self.followSpeech, !self.questionRecorder.usesMicrophone else {
                    if !self.followSpeech { self.followStatus = "" }
                    return
                }
                guard speechGranted else {
                    self.followIssue = .speechDenied
                    self.followSpeech = false
                    return
                }
                guard self.micTranscriber.start(localeIdentifier: self.speechLocale) else {
                    self.followIssue = .localeUnavailable(self.speechLocale)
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
                    self.followIssue = .noMicrophone
                    self.followSpeech = false
                    NSLog("[follow] erro ao abrir o microfone: %@", error.localizedDescription)
                }
            }
        }
    }

    func stopFollowing() {
        micLevel = 0
        // O microfone pode estar gravando a pergunta: aí só a transcrição da fala para.
        if !questionRecorder.usesMicrophone { micSource.stop() }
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
        let newWords = TextNormalizer.words(partial)
        lastHeard = partial.split(separator: " ").suffix(8).joined(separator: " ")
        let spoken = carryWords + newWords
        guard aligner.ingest(spokenWords: spoken) else {
            wordsSinceAdvance += 1
            return
        }
        wordsSinceAdvance = 0
        readCharacterCount = aligner.characterOffset(forPosition: aligner.position)
        // Logo depois de uma rolagem manual, não puxa o texto de volta (a pausa termina sozinha).
        if !isFollowHeld && !answerMode { scrollToReadPosition() }
    }

    /// Põe na linha de leitura a linha que está sendo falada.
    func scrollToReadPosition() {
        scroll(toCharacter: readCharacterCount)
    }

    /// Rola (suavemente) para que a linha do caractere `position` do roteiro fique na linha de leitura.
    /// A posição vem da diagramação real do texto, com ou sem os comentários visíveis.
    func scroll(toCharacter position: Int) {
        animateScroll(to: preparedLayout().lineTop(forScriptOffset: position))
    }

    /// Caractere do roteiro que está na linha de leitura agora (ou onde a rolagem em curso vai parar).
    var characterAtReadingLine: Int {
        if followSpeech, readCharacterCount > 0 { return readCharacterCount }
        if answerMode { return scriptLayout.scriptOffset(atY: savedScriptOffset ?? 0) }
        return preparedLayout().scriptOffset(atY: navigationBase)
    }

    /// Vai para um caractere do roteiro e, se estiver seguindo a fala, move o alinhador junto.
    func jump(toCharacter position: Int) {
        if followSpeech {
            ensureAlignerCurrent()
            followHoldUntil = nil
            let word = aligner.tokens.firstIndex { $0.characterOffset >= position } ?? aligner.wordCount
            aligner.reset(to: word)
            carryWords = []
            wordsSinceAdvance = 0
            readCharacterCount = word > 0 ? aligner.characterOffset(forPosition: word) : 0
        }
        scroll(toCharacter: position)
    }

    func goToNextSlide() -> Int? {
        if answerMode { showScript() }
        guard let marker = ScriptMarkers.next(after: characterAtReadingLine, in: scriptBaseText) else { return nil }
        jump(toCharacter: speechStart(ofMarkerAt: marker.offset))
        return marker.number
    }

    func goToPreviousSlide() -> Int? {
        if answerMode { showScript() }
        guard let marker = ScriptMarkers.previous(before: characterAtReadingLine, in: scriptBaseText) else { return nil }
        jump(toCharacter: speechStart(ofMarkerAt: marker.offset))
        return marker.number
    }

    // MARK: Botão de escutar (painel lateral e barra)

    enum ListenState { case off, starting, listening, problem }

    var listenState: ListenState {
        if followSpeech { return followStatus.hasPrefix("Ouvindo") ? .listening : .starting }
        return followIssue == nil ? .off : .problem
    }

    /// Texto da dica do botão de escutar, com o motivo quando há um problema.
    var listenHelp: String {
        switch listenState {
        case .off: return "Seguir minha fala"
        case .starting: return "Seguir minha fala: \(followStatus.isEmpty ? "ligando…" : followStatus) Clique para desligar."
        case .listening: return "Seguir minha fala: \(followStatus). Clique para desligar."
        case .problem:
            let issue = followIssue?.message ?? ""
            return "Seguir minha fala: \(issue) " + (followIssue?.settingsURL != nil
                ? "Clique para abrir os Ajustes do Sistema; depois clique de novo para tentar."
                : "Clique para tentar de novo.")
        }
    }

    /// Mesmo comportamento no painel, na barra e no menu: liga/desliga; com problema, abre os
    /// Ajustes do Sistema certos (ou tenta de novo, se não houver ajuste a fazer).
    func listenButtonTapped() {
        if !followSpeech, let issue = followIssue {
            followIssue = nil
            if let url = issue.settingsURL {
                NSWorkspace.shared.open(url)
            } else {
                followSpeech = true
            }
            return
        }
        followSpeech.toggle()
    }
}
