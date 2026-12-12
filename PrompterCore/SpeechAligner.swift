import Foundation

/// Acompanha em que ponto do roteiro a pessoa está, a partir do texto reconhecido da fala.
///
/// Regras:
/// - compara as últimas `tailLength` palavras faladas com o roteiro, com igualdade aproximada;
/// - procura primeiro numa janela à frente da posição atual e só avança com `minMatches`+ acertos;
/// - um salto para fora da janela (pular trechos, voltar atrás) exige mais: uma cauda mais longa
///   (`jumpTailLength`), quase toda igual ao roteiro, e confirmada com palavras novas. Um roteiro
///   técnico repete expressões, e seis palavras parecidas levavam a outro slide;
/// - fala que não bate com o roteiro (improviso) não move o cursor.
public struct SpeechAligner: Sendable {
    public private(set) var tokens: [ScriptToken]
    /// Número de palavras do roteiro já lidas (índice da próxima palavra a ser lida).
    public private(set) var position: Int = 0

    public var tailLength = 6
    public var minMatches = 3
    public var windowBehind = 2
    public var windowAhead = 30
    public var jumpConfirmations = 2
    public var jumpTailLength = 10
    public var jumpMinMatches = 7

    private var pendingJump: Int?
    private var pendingJumpCount = 0

    public init(script: String) {
        self.tokens = TextNormalizer.tokenize(script)
    }

    public init(tokens: [ScriptToken]) {
        self.tokens = tokens
    }

    public var wordCount: Int { tokens.count }

    public mutating func reset(to position: Int = 0) {
        self.position = max(0, min(position, tokens.count))
        pendingJump = nil
        pendingJumpCount = 0
    }

    /// Recebe o texto reconhecido (parcial ou final) e devolve `true` se a posição mudou.
    @discardableResult
    public mutating func ingest(spokenText: String) -> Bool {
        ingest(spokenWords: TextNormalizer.words(spokenText))
    }

    @discardableResult
    public mutating func ingest(spokenWords: [String]) -> Bool {
        let tail = Array(spokenWords.suffix(tailLength))
        guard tail.count >= minMatches, !tokens.isEmpty else { return false }

        // 1) Janela local à frente da posição atual.
        let lo = max(0, position - windowBehind)
        let hi = min(tokens.count - 1, position + windowAhead)
        if lo <= hi, let best = bestEnd(for: tail, in: lo...hi, preferNear: position), best.score >= minMatches {
            pendingJump = nil
            pendingJumpCount = 0
            let newPosition = best.end + 1
            if newPosition > position {
                position = newPosition
                return true
            }
            return false
        }

        // 2) Salto longo: procura no roteiro inteiro, mas exige mais palavras e confirmação.
        let jumpTail = Array(spokenWords.suffix(jumpTailLength))
        guard jumpTail.count >= jumpMinMatches,
              let far = bestEnd(for: jumpTail, in: 0...(tokens.count - 1), preferNear: position),
              far.score >= jumpMinMatches else {
            pendingJump = nil
            pendingJumpCount = 0
            return false
        }
        let candidate = far.end + 1
        if let pending = pendingJump, candidate >= pending - 1, candidate <= pending + 12 {
            // A mesma parcial chega várias vezes por segundo: só palavra nova confirma.
            guard candidate > pending else { return false }
            pendingJumpCount += 1
        } else {
            pendingJumpCount = 1
        }
        pendingJump = candidate
        if pendingJumpCount >= jumpConfirmations {
            position = candidate
            pendingJump = nil
            pendingJumpCount = 0
            return true
        }
        return false
    }

    /// Fração (0...1) dos caracteres do roteiro já lidos, para converter em deslocamento.
    public func characterOffset(forPosition p: Int) -> Int {
        guard !tokens.isEmpty else { return 0 }
        if p <= 0 { return tokens[0].characterOffset }
        if p >= tokens.count {
            let last = tokens[tokens.count - 1]
            return last.characterOffset + last.characterLength
        }
        return tokens[p].characterOffset
    }

    // MARK: - Pontuação

    private struct Candidate { let end: Int; let score: Int }

    /// Para cada fim possível `e` no intervalo, mede quantas palavras da cauda falada casam
    /// (maior subsequência comum aproximada) com o trecho do roteiro que termina em `e`.
    /// Exige que o roteiro em `e` case com uma das duas últimas palavras faladas.
    private func bestEnd(for tail: [String], in range: ClosedRange<Int>, preferNear anchor: Int) -> Candidate? {
        var best: Candidate?
        let lastTwo = tail.suffix(2)
        for e in range {
            guard lastTwo.contains(where: { TextNormalizer.roughlyEqual($0, tokens[e].word) }) else { continue }
            let start = max(0, e - tail.count - 2)
            let segment = tokens[start...e].map(\.word)
            let score = Self.fuzzyLCS(tail, segment)
            if let b = best {
                if score > b.score || (score == b.score && abs(e + 1 - anchor) < abs(b.end + 1 - anchor)) {
                    best = Candidate(end: e, score: score)
                }
            } else {
                best = Candidate(end: e, score: score)
            }
        }
        return best
    }

    static func fuzzyLCS(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var dp = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 1...a.count {
            for j in 1...b.count {
                if TextNormalizer.roughlyEqual(a[i - 1], b[j - 1]) {
                    dp[i][j] = dp[i - 1][j - 1] + 1
                } else {
                    dp[i][j] = max(dp[i - 1][j], dp[i][j - 1])
                }
            }
        }
        return dp[a.count][b.count]
    }
}
