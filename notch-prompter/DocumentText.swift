import Foundation
import PDFKit
import PrompterCore

enum DocumentTextError: LocalizedError {
    case unsupported(String)
    case unzipFailed(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let ext): return "Formato não suportado: .\(ext)"
        case .unzipFailed(let name): return "Não consegui abrir \(name) (arquivo compactado inválido?)"
        case .unreadable(let name): return "Não consegui ler \(name)"
        }
    }
}

/// Extração de texto de TXT/MD/CSV, PDF, DOCX e PPTX usando só frameworks da Apple
/// e as ferramentas do sistema (/usr/bin/ditto para descompactar).
enum DocumentText {

    /// Descompacta um arquivo .pptx/.docx numa pasta temporária e chama `body` com ela.
    static func withUnzipped<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notchprompter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", url.path, dir.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw DocumentTextError.unzipFailed(url.lastPathComponent) }
        return try body(dir)
    }

    /// Arquivos dos slides na ordem da apresentação (ou pelo número do arquivo, se não der para ler).
    static func slideFiles(in dir: URL) -> [String] {
        let slidesDir = dir.appendingPathComponent("ppt/slides")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: slidesDir.path)) ?? []
        if let presentation = try? Data(contentsOf: dir.appendingPathComponent("ppt/presentation.xml")),
           let rels = try? Data(contentsOf: dir.appendingPathComponent("ppt/_rels/presentation.xml.rels")) {
            let ordered = OfficeXML.presentationSlideOrder(presentationXML: presentation, relsXML: rels)
                .filter { names.contains($0) }
            if !ordered.isEmpty { return ordered }
        }
        return OfficeXML.sortedSlideFiles(names)
    }

    /// Slides de um PPTX, em ordem: notas do orador (placeholder body) ou, sem notas, o texto do slide.
    static func pptxSlides(_ url: URL, preferNotes: Bool = true) throws -> [(number: Int, text: String)] {
        try withUnzipped(url) { dir in
            let slidesDir = dir.appendingPathComponent("ppt/slides")
            let ordered = slideFiles(in: dir)
            var result: [(Int, String)] = []
            for (index, name) in ordered.enumerated() {
                let slideURL = slidesDir.appendingPathComponent(name)
                var text = ""
                if preferNotes {
                    let relsURL = slidesDir.appendingPathComponent("_rels/\(name).rels")
                    if let rels = try? Data(contentsOf: relsURL),
                       let target = OfficeXML.notesTarget(relsData: rels) {
                        let notesURL = slidesDir.appendingPathComponent(target).standardizedFileURL
                        if let notes = try? Data(contentsOf: notesURL) {
                            text = OfficeXML.notesBodyText(notes)
                        }
                    }
                }
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let data = try? Data(contentsOf: slideURL) {
                    text = OfficeXML.slideText(data)
                }
                result.append((index + 1, text))
            }
            return result
        }
    }

    /// Texto de um PPTX para a base de conhecimento: slide + notas.
    static func pptxFullText(_ url: URL) throws -> String {
        try withUnzipped(url) { dir in
            let slidesDir = dir.appendingPathComponent("ppt/slides")
            var parts: [String] = []
            for (index, name) in slideFiles(in: dir).enumerated() {
                var part = "[Slide \(index + 1)]\n"
                if let data = try? Data(contentsOf: slidesDir.appendingPathComponent(name)) {
                    part += OfficeXML.slideText(data)
                }
                let relsURL = slidesDir.appendingPathComponent("_rels/\(name).rels")
                if let rels = try? Data(contentsOf: relsURL), let target = OfficeXML.notesTarget(relsData: rels),
                   let notes = try? Data(contentsOf: slidesDir.appendingPathComponent(target).standardizedFileURL) {
                    let notesText = OfficeXML.notesBodyText(notes)
                    if !notesText.isEmpty { part += "\nNotas: " + notesText }
                }
                parts.append(part)
            }
            return parts.joined(separator: "\n\n")
        }
    }

    static func docxText(_ url: URL) throws -> String {
        try withUnzipped(url) { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("word/document.xml")) else {
                throw DocumentTextError.unreadable(url.lastPathComponent)
            }
            return OfficeXML.docxText(data)
        }
    }

    static func pdfPages(_ url: URL) throws -> [String] {
        guard let doc = PDFDocument(url: url) else { throw DocumentTextError.unreadable(url.lastPathComponent) }
        return (0..<doc.pageCount).map { doc.page(at: $0)?.string ?? "" }
    }

    static func plainText(_ url: URL) throws -> String {
        if let s = try? String(contentsOf: url, encoding: .utf8) { return s }
        if let s = try? String(contentsOf: url, encoding: .isoLatin1) { return s }
        throw DocumentTextError.unreadable(url.lastPathComponent)
    }

    /// Texto completo de qualquer formato suportado (para a base de conhecimento).
    static func fullText(_ url: URL) throws -> String {
        switch url.pathExtension.lowercased() {
        case "txt", "md", "markdown", "csv": return try plainText(url)
        case "pdf":
            return try pdfPages(url).enumerated()
                .map { "[Página \($0.offset + 1)]\n\($0.element)" }
                .joined(separator: "\n\n")
        case "docx": return try docxText(url)
        case "pptx": return try pptxFullText(url)
        case let ext: throw DocumentTextError.unsupported(ext)
        }
    }

    static let knowledgeExtensions: Set<String> = ["txt", "md", "markdown", "csv", "pdf", "docx", "pptx"]
}

/// Importa uma apresentação ou texto como roteiro do prompter.
enum ScriptImporter {
    static let allowedExtensions = ["pptx", "pdf", "txt", "md", "markdown"]

    static func script(from url: URL) throws -> String {
        switch url.pathExtension.lowercased() {
        case "pptx":
            return OfficeXML.buildScript(slides: try DocumentText.pptxSlides(url))
        case "pdf":
            let pages = try DocumentText.pdfPages(url)
            return OfficeXML.buildScript(slides: pages.enumerated().map { ($0.offset + 1, $0.element) })
        case "txt", "md", "markdown":
            return try DocumentText.plainText(url)
        case let ext:
            throw DocumentTextError.unsupported(ext)
        }
    }
}
