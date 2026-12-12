import Foundation

/// Conversas salvas pelo Claude Code em `~/.claude/projects/<pasta>/<id>.jsonl`.
///
/// Só lê: a lista usa o começo e o fim de cada arquivo (data, pasta, título), e o texto da
/// conversa escolhida é extraído (mensagens da pessoa e do Claude, sem chamadas de ferramenta)
/// para entrar como contexto. O arquivo original nunca é alterado.
public enum ClaudeCodeSessions {
    public struct Session: Identifiable, Equatable, Sendable {
        public let id: String
        public let file: URL
        public let modified: Date
        /// Pasta em que a conversa aconteceu (cwd).
        public let folder: String
        public let title: String

        public var folderName: String { (folder as NSString).lastPathComponent }
    }

    public enum Role: String, Sendable { case user, assistant }

    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects", isDirectory: true)
    }

    // MARK: Leitura de uma linha

    /// Mensagem de texto de uma linha do JSONL, ou nil para tudo que não é conversa
    /// (ferramentas, metadados, subagentes, lembretes do sistema, comandos).
    public static func message(fromLine line: Data) -> (role: Role, text: String)? {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = json["type"] as? String, let role = Role(rawValue: type),
              json["isSidechain"] as? Bool != true, json["isMeta"] as? Bool != true,
              let message = json["message"] as? [String: Any] else { return nil }
        var text: String
        if let string = message["content"] as? String {
            text = string
        } else if let blocks = message["content"] as? [[String: Any]] {
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
        } else {
            return nil
        }
        text = stripTag("system-reminder", from: text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              !text.hasPrefix("<command-"), !text.hasPrefix("<local-command"),
              !text.hasPrefix("[Request interrupted") else { return nil }
        return (role, text)
    }

    static func stripTag(_ tag: String, from text: String) -> String {
        var result = text
        while let open = result.range(of: "<\(tag)>"),
              let close = result.range(of: "</\(tag)>", range: open.upperBound..<result.endIndex) {
            result.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return result
    }

    /// Título de uma linha: título definido na conversa (custom-title / ai-title), se houver.
    static func explicitTitle(fromLine line: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = json["type"] as? String else { return nil }
        let value: String?
        switch type {
        case "custom-title": value = json["customTitle"] as? String
        case "ai-title": value = json["aiTitle"] as? String ?? json["title"] as? String
        case "summary": value = json["summary"] as? String
        default: value = nil
        }
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// Primeira linha útil de uma mensagem, sem marcações, com até `limit` caracteres.
    public static func shortTitle(_ text: String, limit: Int = 80) -> String {
        var cleaned = text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"^[#>*\-\s]+"#, with: "", options: .regularExpression)
        let firstLine = cleaned.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#*>- ")) }
            .first { !$0.isEmpty } ?? ""
        let collapsed = firstLine.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return collapsed.count > limit ? String(collapsed.prefix(limit - 1)) + "…" : collapsed
    }

    // MARK: Lista

    /// Conversas mais recentes primeiro. Lê só o começo e o fim de cada arquivo.
    public static func list(root: URL = defaultRoot, excluding excluded: Set<String> = [], limit: Int = 25) -> [Session] {
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                         options: [.skipsHiddenFiles]) else { return [] }
        var files: [(URL, Date)] = []
        for project in projects {
            guard let entries = try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey],
                                                            options: [.skipsHiddenFiles]) else { continue }
            for file in entries where file.pathExtension == "jsonl" {
                let id = file.deletingPathExtension().lastPathComponent
                guard !excluded.contains(id) else { continue }
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                files.append((file, date))
            }
        }
        files.sort { $0.1 > $1.1 }
        return files.prefix(limit).compactMap { session(file: $0.0, modified: $0.1) }
    }

    /// Metadados de uma conversa (data, pasta, título).
    public static func session(file: URL, modified: Date? = nil) -> Session? {
        let modified = modified
            ?? (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 512 * 1024)) ?? Data()
        let size = (try? handle.seekToEnd()) ?? 0
        var tail = Data()
        if size > UInt64(head.count) {
            let start = max(UInt64(head.count), size > 128 * 1024 ? size - 128 * 1024 : 0)
            try? handle.seek(toOffset: start)
            tail = (try? handle.readToEnd()) ?? Data()
        }

        var folder = ""
        var firstUser: String?
        var firstAny: String?
        var title: String?
        for line in lines(head) {
            if folder.isEmpty,
               let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
               let cwd = json["cwd"] as? String {
                folder = cwd
            }
            if title == nil, let explicit = explicitTitle(fromLine: line) { title = explicit }
            if firstUser == nil, let message = message(fromLine: line) {
                if firstAny == nil { firstAny = message.text }
                if message.role == .user { firstUser = message.text }
            }
            if !folder.isEmpty, firstUser != nil, title != nil { break }
        }
        // Títulos mais novos ficam no fim do arquivo.
        for line in lines(tail).reversed() {
            if let explicit = explicitTitle(fromLine: line) { title = explicit; break }
        }
        guard let name = title ?? (firstUser ?? firstAny).map({ shortTitle($0) }) else { return nil }
        return Session(id: file.deletingPathExtension().lastPathComponent, file: file, modified: modified,
                       folder: folder, title: name.isEmpty ? "(sem título)" : shortTitle(name))
    }

    static func lines(_ data: Data) -> [Data] {
        data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true).map { Data($0) }
    }

    // MARK: Texto da conversa

    /// Texto da conversa ("Pessoa:" / "Claude:"). Se passar de `maxCharacters`, mantém o
    /// primeiro pedido da pessoa e a parte mais recente.
    public static func transcript(of file: URL, maxCharacters: Int = 120_000) throws -> String {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        return transcript(fromJSONL: data, maxCharacters: maxCharacters)
    }

    public static func transcript(fromJSONL data: Data, maxCharacters: Int = 120_000) -> String {
        var turns: [String] = []
        for line in lines(data) {
            guard let message = message(fromLine: line) else { continue }
            turns.append((message.role == .user ? "Pessoa: " : "Claude: ") + message.text)
        }
        let full = turns.joined(separator: "\n\n")
        guard full.count > maxCharacters, let first = turns.first else { return full }
        let opening = String(first.prefix(maxCharacters / 5))
        let marker = "\n\n[… trecho do meio omitido …]\n\n"
        let budget = max(0, maxCharacters - opening.count - marker.count)
        return opening + marker + String(full.suffix(budget))
    }
}
