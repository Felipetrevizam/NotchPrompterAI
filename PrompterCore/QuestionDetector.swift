import Foundation

/// Detector de perguntas por regras simples (pt e en).
public enum QuestionDetector {
    /// Palavras/expressões que, no início da frase, indicam pergunta.
    static let starters: [String] = [
        // pt
        "como", "qual", "quais", "quanto", "quanta", "quantos", "quantas", "por que", "porque",
        "pra que", "para que", "onde", "aonde", "quando", "quem", "o que", "voces", "voce",
        "e possivel", "tem como", "sera que", "pode", "podem", "poderia", "poderiam", "existe",
        "ha", "vai", "vao", "e verdade", "da pra", "da para", "conseguem", "consegue",
        // en
        "what", "how", "why", "where", "when", "who", "whom", "which", "whose", "can", "could",
        "would", "will", "should", "do", "does", "did", "is", "are", "was", "were", "have", "has",
        "may", "shall"
    ]

    /// Expressões que, em qualquer ponto, indicam pergunta.
    static let markers: [String] = [
        "por que", "o que", "como voces", "como voce", "qual e", "quais sao", "quanto custa",
        "voces podem", "voce pode", "voce poderia", "voces poderiam", "e possivel", "tem como",
        "sera que", "gostaria de saber", "queria saber", "me explica", "pode explicar",
        "what is", "what are", "how do", "how does", "how much", "how many", "why do", "why is",
        "can you", "could you", "would you", "is it possible", "do you", "are you"
    ]

    public static func isQuestion(_ sentence: String) -> Bool {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasSuffix("?") || trimmed.hasPrefix("¿") { return true }

        let words = TextNormalizer.words(trimmed)
        guard words.count >= 2 else { return false }
        let normalized = " " + words.joined(separator: " ") + " "

        for starter in starters where normalized.hasPrefix(" " + starter + " ") {
            // "que"/"pode"/"vai"/"e"... sozinhos no início são ambíguos: exigem frase curta-média.
            if ["ha", "vai", "vao", "pode", "podem", "is", "are", "was", "were", "do", "does",
                "did", "have", "has", "will", "may", "shall"].contains(starter) {
                return words.count <= 25
            }
            return true
        }
        for marker in markers where normalized.contains(" " + marker + " ") {
            return true
        }
        return false
    }
}
