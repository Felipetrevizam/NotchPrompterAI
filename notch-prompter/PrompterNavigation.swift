import AppKit
import SwiftUI
import PrompterCore

/// Rolagem e navegação do prompter: limites do offset, animação suave, linhas, parágrafos,
/// roda do mouse/trackpad e a pausa curta do "Seguir minha fala" durante a rolagem manual.
///
/// Geometria: o texto começa na linha de leitura (um terço da altura do prompter). Com
/// `offset = y`, a linha cujo topo está em `y` fica na linha de leitura. O conteúdo é
/// margem de cima + texto + margem de baixo, e o offset fica sempre em
/// [0, altura do conteúdo − altura visível], o que põe a última linha na linha de leitura.
extension PrompterViewModel {
    static let textHorizontalPadding: CGFloat = 16
    /// Quanto tempo o "Seguir minha fala" espera depois de uma rolagem manual.
    static let followHoldSeconds: CFTimeInterval = 2.5

    /// Onde o conteúdo pode começar, do topo do prompter: abaixo da câmera, com folga.
    var topClearance: CGFloat { CameraArea.topClearance(hiddenHeight: cameraHiddenHeight) }

    /// Altura onde fica a linha que está sendo lida (nunca atrás da câmera).
    var readingLineY: CGFloat { max((viewportHeight > 0 ? viewportHeight : prompterHeight) / 3, topClearance) }

    /// Altura mínima para ler com folga: o topo livre, o cabeçalho das respostas e 4 linhas.
    var minimumUsefulPrompterHeight: CGFloat {
        CameraArea.minimumUsefulHeight(topClearance: topClearance, headerHeight: Self.answerHeaderHeight,
                                       lineHeight: max(scriptLayout.lineHeight, CGFloat(fontSize) * 1.25 + CGFloat(lineHeight)))
    }

    /// Altura do degradê do topo, que começa logo abaixo da faixa da câmera e termina antes da
    /// linha de leitura (a linha lida nunca fica esmaecida).
    var effectiveTopFadeHeight: CGFloat {
        min(CGFloat(topFadeHeight), max(readingLineY - topClearance - 2, 0))
    }

    var visibleHeight: CGFloat { viewportHeight > 0 ? viewportHeight : prompterHeight }

    var layoutStyle: ScriptLayout.Style {
        ScriptLayout.Style(fontSize: fontSize, design: fontDesign, lineSpacing: lineHeight,
                           alignment: textAlignment, theme: prompterTheme)
    }

    /// Diagramação atualizada com o roteiro e os ajustes atuais. Se a diagramação mudou com o
    /// mesmo roteiro (fonte, largura, comentários), mantém na linha de leitura o mesmo trecho.
    @discardableResult
    func preparedLayout() -> ScriptLayout {
        let layout = activeLayout
        let script = answerMode ? answerDisplayText : scriptBaseText
        let oldVersion = layout.version
        let sameScript = layout.version > 0 && layout.currentScript == script
        let anchor = sameScript && offset > 0.5 ? layout.scriptOffset(atY: offset) : nil
        let width = (viewportWidth > 0 ? viewportWidth : prompterWidth) - 2 * Self.textHorizontalPadding
        layout.update(script: script, showAnnotations: showAnnotations, style: layoutStyle,
                      width: width, readScriptCount: answerMode ? 0 : readCharacterCount)
        if layout.version != oldVersion {
            let lineHeight = layout.lineHeight
            contentHeight = textTopInset + layout.textHeight + max(0, visibleHeight - textTopInset - lineHeight)
            scrollTarget = nil
            if let anchor {
                let position = followSpeech && readCharacterCount > 0 && !answerMode ? readCharacterCount : anchor
                pendingOffset = clampOffset(layout.lineTop(forScriptOffset: position))
            } else if offset > maxOffset {
                pendingOffset = maxOffset
            }
        }
        return layout
    }

    /// Maior offset possível: a última linha na linha de leitura.
    var maxOffset: CGFloat {
        let layout = activeLayout
        if answerMode {
            // Respostas: o fim do texto encosta embaixo do prompter.
            return max(0, textTopInset + layout.textHeight + 10 - visibleHeight)
        }
        return max(0, layout.textHeight - layout.lineHeight)
    }

    func clampOffset(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), maxOffset)
    }

    /// Chamado pela view do texto quando muda de tamanho.
    func viewportDidResize(width: CGFloat, height: CGFloat) {
        guard width != viewportWidth || height != viewportHeight else { return }
        viewportWidth = width
        viewportHeight = height
        // A largura entra na diagramação; a altura muda a margem de baixo.
        scriptLayout.invalidateGeometry()
        answerLayout.invalidateGeometry()
    }

    // MARK: Animação

    /// Destino atual da rolagem (o fim da animação em curso, ou a posição atual).
    var navigationBase: CGFloat { scrollTarget ?? offset }

    /// Rola suavemente até `y` (limitado ao conteúdo).
    func animateScroll(to y: CGFloat) {
        preparedLayout()
        scrollTarget = clampOffset(y)
    }

    /// Avança um quadro da rolagem: tempo, animação e limites. Chamado pelo display link.
    func advanceScroll(dt: CFTimeInterval, autoScroll: Bool, now: CFTimeInterval) {
        preparedLayout()
        var newOffset = offset
        if let pending = pendingOffset {
            pendingOffset = nil
            newOffset = pending
        }
        if let hold = followHoldUntil, now >= hold {
            followHoldUntil = nil
            reanchorFollowingAtReadingLine()
        }
        if autoScroll {
            let step = CGFloat(speed * dt)
            newOffset += step
            if let target = scrollTarget { scrollTarget = target + step }
        }
        if let target = scrollTarget {
            let k = CGFloat(1 - exp(-dt * 12))
            newOffset += (target - newOffset) * k
            if abs(target - newOffset) < 0.25 {
                newOffset = target
                scrollTarget = nil
            }
        }
        let limit = maxOffset
        if newOffset >= limit {
            newOffset = limit
            if let target = scrollTarget, target > limit { scrollTarget = limit }
            if autoScroll && isPlaying && dt > 0 { pause() }
        }
        newOffset = max(0, newOffset)
        if newOffset != offset { offset = newOffset }
    }

    // MARK: Rolagem manual

    /// Marca uma rolagem feita pela pessoa: o "Seguir minha fala" para de mexer por alguns segundos
    /// e depois continua do ponto em que a pessoa deixou o texto.
    func noteManualScroll() {
        guard followSpeech, !answerMode else { return }
        followHoldUntil = CFAbsoluteTimeGetCurrent() + Self.followHoldSeconds
    }

    var isFollowHeld: Bool {
        guard let hold = followHoldUntil else { return false }
        return CFAbsoluteTimeGetCurrent() < hold
    }

    /// Depois da pausa: o alinhador passa a procurar a partir do que está na linha de leitura.
    func reanchorFollowingAtReadingLine() {
        guard followSpeech, !answerMode else { return }
        ensureAlignerCurrent()
        let position = preparedLayout().scriptOffset(atY: offset)
        let word = aligner.tokens.firstIndex { $0.characterOffset >= position } ?? aligner.wordCount
        aligner.reset(to: word)
        carryWords = []
        wordsSinceAdvance = 0
        readCharacterCount = word > 0 ? aligner.characterOffset(forPosition: word) : 0
    }

    /// Roda do mouse ou trackpad. Trackpad (deltas precisos, em pontos) rola na proporção do gesto;
    /// a roda do mouse (deltas em "linhas") anda uma linha de texto por clique na sensibilidade 1.
    func handleScrollWheel(deltaY: CGFloat, precise: Bool) {
        guard deltaY != 0 else { return }
        let sensitivity = CGFloat(scrollSensitivity)
        let points: CGFloat
        if precise {
            points = deltaY * 0.5 * sensitivity
        } else {
            let lines = max(-3, min(3, deltaY))
            points = lines * preparedLayout().lineHeight * sensitivity
        }
        animateScroll(to: navigationBase - points)
        noteManualScroll()
    }

    // MARK: Linhas e parágrafos

    /// Anda `count` linhas de texto (negativo: para cima), parando no topo de uma linha.
    func moveLines(_ count: Int) {
        guard count != 0 else { return }
        let tops = preparedLayout().lineTops
        let base = navigationBase
        guard let current = tops.lastIndex(where: { $0 <= base + 0.5 }) else {
            animateScroll(to: 0)
            return
        }
        var index = current + count
        // No meio de uma linha, subir uma vez volta ao topo dela.
        if count < 0, base > tops[current] + 0.5 { index += 1 }
        index = min(max(index, 0), tops.count - 1)
        animateScroll(to: tops[index])
        noteManualScroll()
    }

    func moveParagraph(forward: Bool) {
        let layout = preparedLayout()
        let base = navigationBase
        let tops = paragraphStarts.map { layout.lineTop(forScriptOffset: $0) }
        let target = forward ? tops.first { $0 > base + 1 } : tops.last { $0 < base - 1 }
        animateScroll(to: target ?? (forward ? maxOffset : 0))
        noteManualScroll()
    }

    /// Começo falado de cada parágrafo do roteiro.
    var paragraphStarts: [Int] {
        let script = scriptBaseText
        if let cached = paragraphCache, cached.script == script { return cached.starts }
        let starts = ScriptNavigation.paragraphStarts(in: script, tokens: TextNormalizer.tokenize(script))
        paragraphCache = (script, starts)
        return starts
    }

    /// Vai à última linha de fala do roteiro, na linha de leitura. Se o roteiro termina com
    /// comentários ([oculto], [fim]), para na última frase a ler, não neles.
    func goToEnd() {
        if isPlaying { pause() }
        if answerMode {
            animateScroll(to: maxOffset)
            return
        }
        ensureAlignerCurrent()
        let layout = preparedLayout()
        let target = aligner.tokens.last.map { layout.lineTop(forScriptOffset: $0.characterOffset) } ?? maxOffset
        animateScroll(to: target)
        noteManualScroll()
    }

    func goToTop() {
        animateScroll(to: 0)
        if !answerMode { resetSpeechPosition() }
    }

    /// Onde começa a fala do slide com o `[Slide N]` em `markerOffset` (pula o marcador e as notas).
    func speechStart(ofMarkerAt markerOffset: Int) -> Int {
        ensureAlignerCurrent()
        return ScriptNavigation.speechStart(ofMarkerAt: markerOffset, in: scriptBaseText, tokens: aligner.tokens)
    }

    /// O alinhador é refeito 300 ms depois de mudar o roteiro; quem precisa dele antes refaz na hora.
    func ensureAlignerCurrent() {
        if alignerScript != scriptBaseText { rebuildAligner() }
    }

    // MARK: Tamanho

    func increasePrompterHeight() { prompterHeight = min(700, prompterHeight + 20) }
    func decreasePrompterHeight() { prompterHeight = max(80, prompterHeight - 20) }
    func increaseSpeedStep() { speed = min(100, speed + speedIncrement) }
    func decreaseSpeedStep() { speed = max(1, speed - speedIncrement) }
}

// MARK: - Atalhos locais

extension PrompterViewModel {
    /// Teclas com o app em foco: ↑/↓ linha, ⇧↑/↓ 5 linhas, ⌥↑/↓ parágrafo, [ ] slide,
    /// Home, ⌘↑ ou 0 início, End ou ⌘↓ fim, R roteiro ⇄ respostas, espaço rolar/pausar, C comentários, − e = fonte.
    /// Devolve `false` (deixa a tecla seguir) dentro de campos de texto ou com ⌘/⌃.
    func handleLocalKey(_ event: NSEvent) -> Bool {
        if NSApp.keyWindow?.firstResponder is NSText { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // ⌘↑ / ⌘↓: início e fim do roteiro.
        if flags.contains(.command), !flags.contains(.control), event.keyCode == 126 || event.keyCode == 125 {
            event.keyCode == 126 ? goToTop() : goToEnd()
            return true
        }
        if flags.contains(.command) || flags.contains(.control) { return false }
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)
        switch event.keyCode {
        case 126: // ↑
            option ? moveParagraph(forward: false) : moveLines(shift ? -5 : -1)
            return true
        case 125: // ↓
            option ? moveParagraph(forward: true) : moveLines(shift ? 5 : 1)
            return true
        case 115: // Home
            goToTop()
            return true
        case 119: // End
            goToEnd()
            return true
        default:
            break
        }
        guard !option, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch key {
        case "[": _ = goToPreviousSlide()
        case "]": _ = goToNextSlide()
        case "0": goToTop()
        case " ":
            guard !followSpeech else { return false }
            togglePlayPause()
        case "c": showAnnotations.toggle()
        case "r": toggleAnswerMode()
        case "q": questionButtonTapped()
        case "-": decreaseFont()
        case "=", "+": increaseFont()
        default: return false
        }
        return true
    }
}
