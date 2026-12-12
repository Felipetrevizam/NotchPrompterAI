import Foundation

/// O que o prompter mostra a partir do roteiro, com ou sem os comentários entre colchetes,
/// e a correspondência de posições entre o roteiro e o texto exibido.
///
/// Posições contadas em `Character`, como em `ScriptToken.characterOffset`.
public struct ScriptDisplay: Equatable, Sendable {
    /// Texto exibido.
    public let text: String
    /// Para cada caractere do roteiro (e o fim, `count + 1` entradas), a posição no texto exibido.
    public let displayOffsetForScript: [Int]
    /// Para cada caractere exibido (e o fim), a posição no roteiro.
    public let scriptOffsetForDisplay: [Int]
    /// Intervalos (no texto exibido) que são comentários entre colchetes, para esmaecer.
    public let annotationRanges: [Range<Int>]

    public init(script: String, showAnnotations: Bool) {
        let chars = Array(script)
        let spans = Self.annotationSpans(in: chars)
        var keep = [Bool](repeating: true, count: chars.count)

        if !showAnnotations {
            for span in spans {
                for i in span { keep[i] = false }
                // "texto [pausa] texto": tira um dos espaços que sobrariam juntos.
                if span.lowerBound > 0, chars[span.lowerBound - 1] == " ",
                   span.upperBound == chars.count || chars[span.upperBound].isWhitespace {
                    keep[span.lowerBound - 1] = false
                } else if span.upperBound < chars.count, chars[span.upperBound] == " ",
                          span.lowerBound == 0 || chars[span.lowerBound - 1] == "\n" {
                    // "[pausa] Nossa receita" no começo da linha: sem o espaço da frente.
                    keep[span.upperBound] = false
                }
            }
            // Linhas que só tinham comentários somem inteiras (com a quebra de linha).
            var lineStart = 0
            for i in 0...chars.count where i == chars.count || chars[i] == "\n" {
                let line = lineStart..<i
                let hadRemoved = line.contains { !keep[$0] }
                let onlyBlank = line.allSatisfy { !keep[$0] || chars[$0].isWhitespace }
                if hadRemoved && onlyBlank {
                    for j in line { keep[j] = false }
                    if i < chars.count { keep[i] = false }
                    else if lineStart > 0 { keep[lineStart - 1] = false }
                }
                lineStart = i + 1
            }
            // No máximo uma linha em branco seguida, e nenhuma no começo.
            var newlines = 0
            var seenText = false
            for i in 0..<chars.count where keep[i] {
                if chars[i] == "\n" {
                    newlines += 1
                    if !seenText || newlines > 2 { keep[i] = false }
                } else if !chars[i].isWhitespace {
                    newlines = 0
                    seenText = true
                }
            }
        }

        var out = ""
        var toDisplay = [Int](repeating: 0, count: chars.count + 1)
        var toScript: [Int] = []
        toScript.reserveCapacity(chars.count + 1)
        var count = 0
        for i in 0..<chars.count {
            toDisplay[i] = count
            if keep[i] {
                out.append(chars[i])
                toScript.append(i)
                count += 1
            }
        }
        toDisplay[chars.count] = count
        toScript.append(chars.count)

        text = out
        displayOffsetForScript = toDisplay
        scriptOffsetForDisplay = toScript
        annotationRanges = showAnnotations ? spans : []
    }

    /// Posição no texto exibido de um caractere do roteiro (limitada ao intervalo válido).
    public func displayOffset(forScript offset: Int) -> Int {
        displayOffsetForScript[max(0, min(offset, displayOffsetForScript.count - 1))]
    }

    /// Posição no roteiro de um caractere exibido (limitada ao intervalo válido).
    public func scriptOffset(forDisplay offset: Int) -> Int {
        scriptOffsetForDisplay[max(0, min(offset, scriptOffsetForDisplay.count - 1))]
    }

    /// Trechos `[...]` com pelo menos um caractere dentro, do `[` até o primeiro `]`
    /// (a mesma regra do realce do prompter). Um `[` sem fechamento não é comentário.
    public static func annotationSpans(in chars: [Character]) -> [Range<Int>] {
        var spans: [Range<Int>] = []
        var i = 0
        while i < chars.count {
            if chars[i] == "[", let close = chars[(i + 1)...].firstIndex(of: "]"), close > i + 1 {
                spans.append(i..<(close + 1))
                i = close + 1
            } else {
                i += 1
            }
        }
        return spans
    }
}

/// Pontos de navegação do roteiro: início de cada parágrafo, posicionado na primeira palavra falada.
public enum ScriptNavigation {
    /// Primeira palavra falada a partir de `offset` e antes de `limit` (nil se o trecho só tem comentários).
    public static func firstSpokenWord(from offset: Int, before limit: Int? = nil, tokens: [ScriptToken]) -> Int? {
        guard let token = tokens.first(where: { $0.characterOffset >= offset }) else { return nil }
        if let limit, token.characterOffset >= limit { return nil }
        return token.characterOffset
    }

    /// Onde começa a fala do slide cujo `[Slide N]` está em `markerOffset`: a primeira palavra
    /// depois do marcador e das notas entre colchetes. Slide sem fala: o próprio marcador.
    public static func speechStart(ofMarkerAt markerOffset: Int, in script: String, tokens: [ScriptToken]) -> Int {
        let next = ScriptMarkers.slideOffsets(in: script).first { $0.offset > markerOffset }?.offset
        return firstSpokenWord(from: markerOffset, before: next, tokens: tokens) ?? markerOffset
    }

    /// Começo falado de cada parágrafo (bloco separado por linha em branco). Com menos de dois
    /// blocos, cada linha conta como parágrafo. Parágrafos só de comentários ficam de fora.
    public static func paragraphStarts(in script: String, tokens: [ScriptToken]) -> [Int] {
        let chars = Array(script)
        var blockStarts: [Int] = []
        var lineStarts: [Int] = []
        var previousBlank = true
        var lineStart = 0
        for i in 0...chars.count where i == chars.count || chars[i] == "\n" {
            let blank = chars[lineStart..<i].allSatisfy(\.isWhitespace)
            if !blank {
                lineStarts.append(lineStart)
                if previousBlank { blockStarts.append(lineStart) }
            }
            previousBlank = blank
            lineStart = i + 1
        }
        let starts = blockStarts.count >= 2 ? blockStarts : lineStarts
        var result: [Int] = []
        for (k, start) in starts.enumerated() {
            let limit = k + 1 < starts.count ? starts[k + 1] : nil
            if let word = firstSpokenWord(from: start, before: limit, tokens: tokens), result.last != word {
                result.append(word)
            }
        }
        return result
    }
}
