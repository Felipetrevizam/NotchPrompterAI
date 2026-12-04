import Foundation

/// Extração de texto de partes XML de arquivos do Office (PPTX e DOCX), sem dependências.
public enum OfficeXML {

    // MARK: PPTX

    /// Texto de um slide (`ppt/slides/slideN.xml`): todos os `<a:t>`, um parágrafo `<a:p>` por linha.
    public static func slideText(_ data: Data) -> String {
        let parser = DrawingMLTextParser(onlyBodyPlaceholder: false)
        return parser.parse(data)
    }

    /// Notas do orador (`ppt/notesSlides/notesSlideM.xml`): só o placeholder `type="body"`.
    public static func notesBodyText(_ data: Data) -> String {
        let parser = DrawingMLTextParser(onlyBodyPlaceholder: true)
        return parser.parse(data)
    }

    /// Alvo do relacionamento de notas em `ppt/slides/_rels/slideN.xml.rels`
    /// (por exemplo `../notesSlides/notesSlide3.xml`).
    public static func notesTarget(relsData: Data) -> String? {
        let parser = RelsParser()
        return parser.parse(relsData).first { $0.type.hasSuffix("/notesSlide") }?.target
    }

    /// Ordena nomes como `slide10.xml`, `slide2.xml` pelo número.
    public static func sortedSlideFiles(_ names: [String]) -> [String] {
        names.compactMap { name -> (Int, String)? in
            guard let n = slideNumber(name) else { return nil }
            return (n, name)
        }
        .sorted { $0.0 < $1.0 }
        .map(\.1)
    }

    public static func slideNumber(_ fileName: String) -> Int? {
        let base = (fileName as NSString).lastPathComponent
        guard base.hasPrefix("slide"), base.hasSuffix(".xml") else { return nil }
        return Int(base.dropFirst("slide".count).dropLast(".xml".count))
    }

    // MARK: DOCX

    /// Texto de `word/document.xml`: `<w:t>`, um parágrafo `<w:p>` por linha.
    public static func docxText(_ data: Data) -> String {
        WordTextParser().parse(data)
    }

    // MARK: Roteiro

    /// Monta o roteiro com um cabeçalho `[Slide N]` por slide.
    public static func buildScript(slides: [(number: Int, text: String)]) -> String {
        slides.map { slide in
            let body = slide.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return "[Slide \(slide.number)]\n" + body
        }
        .joined(separator: "\n\n")
    }
}

// MARK: - Parsers

private final class DrawingMLTextParser: NSObject, XMLParserDelegate {
    private let onlyBodyPlaceholder: Bool
    private var paragraphs: [String] = []
    private var currentParagraph = ""
    private var inText = false
    // Estado da forma atual (<p:sp>)
    private var shapeDepth = 0
    private var shapeIsBody = false
    private var shapeParagraphs: [String] = []

    init(onlyBodyPlaceholder: Bool) {
        self.onlyBodyPlaceholder = onlyBodyPlaceholder
    }

    func parse(_ data: Data) -> String {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return paragraphs
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func local(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init) ?? name
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch local(elementName) {
        case "sp":
            shapeDepth += 1
            if shapeDepth == 1 {
                shapeIsBody = false
                shapeParagraphs = []
            }
        case "ph":
            if shapeDepth > 0, attributeDict["type"] == "body" { shapeIsBody = true }
        case "p":
            currentParagraph = ""
        case "t":
            inText = true
        case "br":
            currentParagraph += "\n"
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { currentParagraph += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch local(elementName) {
        case "t":
            inText = false
        case "p":
            if shapeDepth > 0 {
                shapeParagraphs.append(currentParagraph)
            } else if !onlyBodyPlaceholder {
                paragraphs.append(currentParagraph)
            }
            currentParagraph = ""
        case "sp":
            if shapeDepth == 1 {
                if !onlyBodyPlaceholder || shapeIsBody {
                    paragraphs.append(contentsOf: shapeParagraphs)
                }
                shapeParagraphs = []
            }
            shapeDepth = max(0, shapeDepth - 1)
        default: break
        }
    }
}

private final class RelsParser: NSObject, XMLParserDelegate {
    struct Relationship { let type: String; let target: String }
    private var rels: [Relationship] = []

    func parse(_ data: Data) -> [Relationship] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return rels
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName.hasSuffix("Relationship"), let type = attributeDict["Type"], let target = attributeDict["Target"] {
            rels.append(Relationship(type: type, target: target))
        }
    }
}

private final class WordTextParser: NSObject, XMLParserDelegate {
    private var paragraphs: [String] = []
    private var current = ""
    private var inText = false

    func parse(_ data: Data) -> String {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return paragraphs.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "w:p": current = ""
        case "w:t": inText = true
        case "w:tab": current += "\t"
        case "w:br": current += "\n"
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch elementName {
        case "w:t": inText = false
        case "w:p": paragraphs.append(current); current = ""
        default: break
        }
    }
}
