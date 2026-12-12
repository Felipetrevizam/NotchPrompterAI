import Foundation

public enum TranscriptSegments {
    /// A parcial nova começou outro trecho (e não é só uma correção da anterior)?
    public static func restarted(previous: String, new: String) -> Bool {
        let old = TextNormalizer.words(previous), now = TextNormalizer.words(new)
        guard old.count >= 4, !now.isEmpty, now.count * 2 <= old.count else { return false }
        // Uma correção mantém o começo da frase.
        return !old.prefix(3).contains(now[0])
    }
}
