import Foundation

/// Traduz as falhas do Claude Code em algo que dá para resolver na hora. O aviso aparece no
/// prompter, então diz primeiro o que houve e depois o que fazer.
public enum ClaudeCodeFailure: Equatable, Sendable {
    case notLoggedIn
    case limitReached(resetsAt: Date?)
    case offline
    case other(String)

    public static func classify(_ detail: String, resetsAt: Date? = nil) -> ClaudeCodeFailure {
        let lower = detail.lowercased()
        func has(_ words: String...) -> Bool { words.contains { lower.contains($0) } }
        if has("usage limit", "limit reached", "hit your limit", "hit your session limit", "hit your weekly limit",
               "rate limit", "rate_limit", "out of credits", "out_of_credits") {
            return .limitReached(resetsAt: resetsAt)
        }
        if has("login", "log in", "not logged", "invalid api key", "authentication", "oauth") { return .notLoggedIn }
        if has("unable to connect", "connection error", "fetch failed", "econnrefused", "enotfound", "etimedout",
               "network", "internet", "timed out") {
            return .offline
        }
        return .other(String(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)))
    }

    /// Vale tentar de novo sozinho: uma falha passageira, e não uma que depende da pessoa.
    public var isTransient: Bool {
        if case .other = self { return true }
        return false
    }

    public func message(timeZone: TimeZone = .current) -> String {
        switch self {
        case .notLoggedIn:
            return "o Claude Code saiu da conta. Abra o Terminal, rode claude e faça login. Depois toque em ↻."
        case .limitReached(let resetsAt):
            var text = "o limite de uso da assinatura do Claude acabou"
            if let resetsAt {
                let format = DateFormatter()
                format.locale = Locale(identifier: "pt_BR")
                format.timeZone = timeZone
                format.dateFormat = "HH:mm"
                text += " e volta às \(format.string(from: resetsAt))"
            }
            return text + ". Use suas perguntas previstas."
        case .offline:
            return "sem conexão com o Claude. Confira a internet e toque em ↻. A pergunta está guardada."
        case .other(let detail):
            return "o Claude Code falhou (\(detail)). Toque em ↻ para tentar de novo."
        }
    }
}
