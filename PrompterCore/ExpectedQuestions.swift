import Foundation

/// Perguntas previstas em Markdown simples, para editar fora do app:
///
///     ## Pergunta aqui?
///     Resposta aqui, em quantos parágrafos quiser.
///     Fonte: relatório, cap. 5
///     Palavras-chave: prazo, entrega
public enum ExpectedQuestions {
    /// Resultado de comparar um arquivo com a lista atual. Nada some da lista: o que não está no
    /// arquivo continua nela.
    public struct ImportPlan: Equatable, Sendable {
        public var added: [MeetingPrep.ExpectedQA] = []
        public var updated: [MeetingPrep.ExpectedQA] = []
        /// Já estavam iguais na lista.
        public var unchanged = 0
        /// Sem pergunta ou sem resposta, longas demais, repetidas no arquivo ou além do limite.
        public var invalid = 0
        public var ignored: Int { unchanged + invalid }
        public var hasChanges: Bool { !added.isEmpty || !updated.isEmpty }
    }

    private static let sourceLabel = "Fonte:"
    private static let keywordsLabel = "Palavras-chave:"

    public static func markdown(_ items: [MeetingPrep.ExpectedQA]) -> String {
        items.map { item in
            // "## " no começo de uma linha da resposta abriria outra pergunta ao importar.
            let answer = item.answer.components(separatedBy: "\n")
                .map { $0.hasPrefix("## ") ? "#" + $0 : $0 }.joined(separator: "\n")
            var lines = ["## " + oneLine(item.question), answer.trimmingCharacters(in: .whitespacesAndNewlines)]
            if let source = item.source, !source.isEmpty { lines.append("\(sourceLabel) \(oneLine(source))") }
            if let keywords = item.keywords, !keywords.isEmpty { lines.append("\(keywordsLabel) \(oneLine(keywords))") }
            return lines.joined(separator: "\n")
        }
        .joined(separator: "\n\n") + (items.isEmpty ? "" : "\n")
    }

    /// Blocos do arquivo, inclusive os incompletos (o plano de importação conta como ignorados).
    public static func parse(_ markdown: String) -> [MeetingPrep.ExpectedQA] {
        let text = markdown.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var items: [MeetingPrep.ExpectedQA] = []
        var question: String?
        var body: [String] = []
        func close() {
            guard let title = question else { return }
            var lines = body
            var source: String?, keywords: String?
            // Só as últimas linhas do bloco: "Fonte:" no meio da resposta é texto dela.
            while let last = lines.last {
                let line = last.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { lines.removeLast() }
                else if source == nil, let value = value(of: sourceLabel, in: line) { source = value; lines.removeLast() }
                else if keywords == nil, let value = value(of: keywordsLabel, in: line) { keywords = value; lines.removeLast() }
                else { break }
            }
            items.append(.init(question: title, answer: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                               source: source, keywords: keywords))
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## ") || line == "##" {
                close()
                question = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                body = []
            } else if question != nil {
                body.append(line)
            }
        }
        close()
        return items
    }

    public static func plan(importing items: [MeetingPrep.ExpectedQA], into current: [MeetingPrep.ExpectedQA]) -> ImportPlan {
        var plan = ImportPlan()
        var seen: Set<String> = []
        for item in items {
            let key = MeetingPrep.key(item.question)
            guard !key.isEmpty, !item.answer.isEmpty, item.question.count <= ControlTools.maxQACharacters,
                  item.answer.count <= ControlTools.maxQACharacters, seen.insert(key).inserted else {
                plan.invalid += 1
                continue
            }
            if let old = current.first(where: { MeetingPrep.key($0.question) == key }) {
                // O arquivo sem fonte ou palavras-chave não apaga as que já estavam na lista.
                var merged = item
                merged.source = item.source ?? old.source
                merged.keywords = item.keywords ?? old.keywords
                if merged == old { plan.unchanged += 1 } else { plan.updated.append(merged) }
            } else if current.count + plan.added.count < ControlTools.maxQA {
                plan.added.append(item)
            } else {
                plan.invalid += 1
            }
        }
        return plan
    }

    private static func value(of label: String, in line: String) -> String? {
        guard let range = line.range(of: label, options: [.caseInsensitive, .anchored]) else { return nil }
        let value = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }
}
