import Foundation

/// Sincronização com o slide aberto no PowerPoint ou no Keynote: leitura da resposta do
/// AppleScript e decisão de para onde o prompter salta.
public enum SlideSync {
    public enum Source: String, Sendable, CaseIterable {
        case keynote = "Keynote"
        case powerPoint = "PowerPoint"

        public var bundleID: String {
            switch self {
            case .keynote: return "com.apple.iWork.Keynote"
            case .powerPoint: return "com.microsoft.Powerpoint"
            }
        }

        /// Script que devolve "modo|slide|total" ("show" na apresentação, "edit" na edição) ou "none".
        public var script: String {
            switch self {
            case .keynote:
                return """
                tell application id "com.apple.iWork.Keynote"
                    if (count of documents) is 0 then return "none"
                    set d to front document
                    set mode to "edit"
                    if playing then set mode to "show"
                    return mode & "|" & (slide number of current slide of d) & "|" & (count of slides of d)
                end tell
                """
            case .powerPoint:
                return """
                tell application id "com.microsoft.Powerpoint"
                    if (count of slide show windows) > 0 then
                        set w to slide show window 1
                        set n to slide index of slide of slide show view of w
                        set t to count of slides of presentation of w
                        return "show|" & n & "|" & t
                    end if
                    if (count of document windows) is 0 then return "none"
                    set t to count of slides of presentation of document window 1
                    try
                        set n to slide index of slide of view of document window 1
                    on error
                        set n to slide index of slide range of selection of document window 1
                    end try
                    return "edit|" & n & "|" & t
                end tell
                """
            }
        }
    }

    public struct Reading: Equatable, Sendable {
        public let source: Source
        public let presenting: Bool
        public let slide: Int
        public let total: Int

        public init(source: Source, presenting: Bool, slide: Int, total: Int) {
            self.source = source
            self.presenting = presenting
            self.slide = slide
            self.total = total
        }

        public var label: String { "\(source.rawValue) · slide \(slide)/\(total)" }
    }

    /// Lê "show|4|12" / "edit|4|12". Nil para "none" ou texto inesperado.
    public static func parse(_ output: String, source: Source) -> Reading? {
        let parts = output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|").map(String.init)
        guard parts.count == 3, let slide = Int(parts[1]), let total = Int(parts[2]),
              slide >= 1, total >= 1, slide <= total else { return nil }
        return Reading(source: source, presenting: parts[0] == "show", slide: slide, total: total)
    }

    public enum Decision: Equatable, Sendable {
        /// Saltar para este caractere do roteiro (início do [Slide N]).
        case jump(offset: Int)
        /// Mesmo slide de antes: não mexe (a fala continua dentro do slide).
        case stay
        /// Roteiro e apresentação não batem: avisar em vez de saltar.
        case mismatch(String)
    }

    /// Decide o que fazer com uma leitura. Só salta quando o slide muda (ou na primeira leitura)
    /// e quando o número de [Slide N] do roteiro é igual ao de slides da apresentação.
    public static func decide(_ reading: Reading, previous: Reading?, script: String) -> Decision {
        let markers = ScriptMarkers.slideOffsets(in: script)
        guard !markers.isEmpty else {
            return .mismatch("O roteiro não tem marcadores [Slide N]. Importe a apresentação para sincronizar.")
        }
        guard markers.count == reading.total else {
            return .mismatch("A apresentação tem \(reading.total) slides e o roteiro tem \(markers.count) [Slide N]; não vou saltar para não errar o lugar.")
        }
        if let previous, previous.slide == reading.slide, previous.total == reading.total,
           previous.source == reading.source {
            return .stay
        }
        // Pelo número do marcador; se a numeração do roteiro for outra, pela ordem.
        let marker = markers.first { $0.number == reading.slide } ?? markers[reading.slide - 1]
        return .jump(offset: marker.offset)
    }
}
