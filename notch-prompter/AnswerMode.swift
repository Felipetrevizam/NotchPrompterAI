import Foundation
import Combine
import AppKit

/// Modo "Respostas": o prompter mostra a pergunta e a resposta do Claude no lugar do roteiro,
/// com a mesma fonte e o mesmo tema, em streaming. O roteiro fica guardado na posição em que
/// estava e volta exatamente a ela ao sair. As perguntas da plateia vêm depois do roteiro, então
/// a resposta precisa ocupar a área de leitura, e não uma faixa pequena.
extension PrompterViewModel {

    var activeLayout: ScriptLayout { answerMode ? answerLayout : scriptLayout }

    func setUpAnswerMode() {
        meeting.$answers
            .receive(on: DispatchQueue.main)
            .sink { [weak self] answers in self?.answersChanged(answers) }
            .store(in: &cancellablesForFollowing)
    }

    private func answersChanged(_ answers: [MeetingAssistant.Answer]) {
        let newest = answers.first?.id
        if let newest, newest != lastSeenAnswerID {
            lastSeenAnswerID = newest
            // Resposta nova: vai para o topo dela (e abre o modo, se a opção estiver ligada).
            if meeting.showAnswerInPrompter {
                showAnswers(index: 0)
            } else if answerMode {
                answerIndex = 0
                resetAnswerScroll()
            }
        } else if answers.isEmpty, answerMode {
            showScript()
        }
        if answerMode { objectWillChange.send() } // redesenha o texto que está chegando
    }

    /// Resposta mostrada agora.
    var shownAnswer: MeetingAssistant.Answer? {
        let answers = meeting.answers
        guard !answers.isEmpty else { return nil }
        return answers[min(max(answerIndex, 0), answers.count - 1)]
    }

    /// Margem de cima do texto: no roteiro, a linha de leitura; nas respostas, logo abaixo do
    /// cabeçalho com a pergunta, para a resposta começar no alto mesmo num prompter baixo.
    /// Nas respostas, o cabeçalho fica logo abaixo da câmera, e o texto logo abaixo dele.
    var textTopInset: CGFloat { answerMode ? topClearance + Self.answerHeaderHeight : readingLineY }
    static let answerHeaderHeight: CGFloat = 26

    /// Pergunta numa linha, para o cabeçalho.
    var shownQuestion: String {
        if let header = questionCaptureHeader { return header }
        return shownAnswer.map { Self.singleLine($0.question) } ?? ""
    }

    /// Texto do modo Respostas: a resposta e, se houver, o aviso de erro. A pergunta fica no
    /// cabeçalho, numa linha esmaecida.
    var answerDisplayText: String {
        if let capturing = questionCaptureText { return capturing }
        guard let answer = shownAnswer else {
            return "Nenhuma pergunta ainda.\n\nClique no microfone do painel (ou ⌃⌥Q) para gravar a pergunta, ou digite na barra. A resposta aparece aqui."
        }
        var parts: [String] = []
        let body = Self.plainAnswer(answer.text)
        if !body.isEmpty {
            parts.append(body)
        } else if answer.isStreaming {
            parts.append(answer.notice ?? "Pensando…")
        }
        if let warning = answer.warning {
            parts.append("⚠︎ Não consegui responder: \(warning)")
        } else if body.isEmpty && !answer.isStreaming {
            parts.append("⚠︎ O Claude não devolveu texto. Tente de novo.")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: Ações

    func toggleAnswerMode() {
        answerMode ? showScript() : showAnswers(index: 0)
    }

    /// Abre o modo Respostas na resposta `index` (0 = mais recente), guardando a posição do roteiro.
    func showAnswers(index: Int) {
        if !answerMode {
            savedScriptOffset = scrollTarget ?? offset
            if isPlaying { pause() }
            answerMode = true
        }
        answerIndex = index
        resetAnswerScroll()
        isPrompterVisible = true
    }

    /// Volta ao roteiro, exatamente onde estava.
    func showScript() {
        guard answerMode else { return }
        let saved = savedScriptOffset ?? 0
        scrollTarget = nil
        pendingOffset = nil
        answerMode = false
        offset = saved
        preparedLayout() // se a fonte ou a largura mudaram, mantém o mesmo trecho na linha de leitura
        if pendingOffset == nil { offset = clampOffset(saved) }
        savedScriptOffset = nil
    }

    /// Resposta mais antiga (`step` = 1) ou mais nova (-1).
    func showOlderAnswer(_ step: Int) {
        let count = meeting.answers.count
        guard count > 0 else { return }
        if !answerMode { showAnswers(index: 0); return }
        let next = min(max(answerIndex + step, 0), count - 1)
        guard next != answerIndex else { return }
        answerIndex = next
        resetAnswerScroll()
    }

    private func resetAnswerScroll() {
        scrollTarget = nil
        pendingOffset = nil
        offset = 0
    }

    // MARK: Texto

    static func singleLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Tira a marcação de Markdown que ficaria crua no prompter (negrito, títulos).
    static func plainAnswer(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .components(separatedBy: "\n")
            .map { line -> String in
                var l = Substring(line)
                while l.hasPrefix("#") { l = l.dropFirst() }
                if l.count != line.count { l = l.drop { $0 == " " } }
                if l.hasPrefix("* ") { return "• " + l.dropFirst(2) }
                if l.hasPrefix("- ") { return "• " + l.dropFirst(2) }
                return String(l)
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
