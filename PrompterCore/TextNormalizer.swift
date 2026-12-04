import Foundation

/// Uma palavra do roteiro, já normalizada, com a posição (em `Character`s) no texto original.
public struct ScriptToken: Equatable, Sendable {
    public let word: String
    /// Índice do primeiro caractere da palavra no texto original (contado em `Character`).
    public let characterOffset: Int
    /// Quantidade de `Character`s da palavra no texto original.
    public let characterLength: Int

    public init(word: String, characterOffset: Int, characterLength: Int) {
        self.word = word
        self.characterOffset = characterOffset
        self.characterLength = characterLength
    }
}

public enum TextNormalizer {
    /// Minúsculas, sem acentos e sem pontuação.
    public static func normalize(_ word: String) -> String {
        let folded = word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(Character.init))
    }

    /// Palavras normalizadas de um texto falado (sem posições).
    public static func words(_ text: String) -> [String] {
        tokenize(text, skipBracketed: false).map(\.word)
    }

    /// Quebra o texto em palavras normalizadas, guardando a posição de cada uma.
    /// Com `skipBracketed`, o que está entre colchetes (`[pause]`, `[Slide 3]`) é ignorado,
    /// porque não é falado.
    public static func tokenize(_ text: String, skipBracketed: Bool = true) -> [ScriptToken] {
        var tokens: [ScriptToken] = []
        var current = ""
        var start = 0
        var index = 0
        var bracketDepth = 0

        func flush() {
            if !current.isEmpty {
                let normalized = normalize(current)
                if !normalized.isEmpty {
                    tokens.append(ScriptToken(word: normalized, characterOffset: start,
                                              characterLength: index - start))
                }
                current = ""
            }
        }

        for ch in text {
            if skipBracketed && ch == "[" {
                flush()
                bracketDepth += 1
            } else if skipBracketed && ch == "]" && bracketDepth > 0 {
                bracketDepth -= 1
            } else if bracketDepth > 0 {
                // dentro de colchetes: ignora
            } else if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" || ch == "-" && !current.isEmpty {
                if current.isEmpty { start = index }
                current.append(ch)
            } else {
                flush()
            }
            index += 1
        }
        flush()
        return tokens
    }

    /// Distância de Levenshtein (edições de um caractere).
    public static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// Igualdade aproximada: idênticas, ou Levenshtein <= 1 quando ambas têm 4+ letras.
    public static func roughlyEqual(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard a.count >= 4, b.count >= 4, abs(a.count - b.count) <= 1 else { return false }
        return levenshtein(a, b) <= 1
    }
}
