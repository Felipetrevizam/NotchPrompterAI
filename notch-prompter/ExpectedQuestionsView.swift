import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PrompterCore

/// Aba "Perguntas previstas": a mesma lista que o MCP preenche (`add_expected_qa`). Cada mudança é
/// salva na hora, só neste Mac.
struct ExpectedQuestionsTabView: View {
    @ObservedObject var meeting: MeetingAssistant
    @State private var search = ""
    @State private var selection: UUID?
    @State private var message = ""
    @State private var confirmingDelete = false
    @State private var pendingImport: ExpectedQuestions.ImportPlan?
    @FocusState private var questionFocused: Bool

    private var items: [MeetingPrep.ExpectedQA] { meeting.prep.expectedQA }

    private var visible: [MeetingPrep.ExpectedQA] {
        let words = TextNormalizer.words(search)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            let text = TextNormalizer.words([item.question, item.answer, item.source ?? "", item.keywords ?? ""].joined(separator: " "))
            return words.allSatisfy { word in text.contains { $0.hasPrefix(word) } }
        }
    }

    private var selectedIndex: Int? { items.firstIndex { $0.id == selection } }
    private var full: Bool { items.count >= ControlTools.maxQA }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quando a pergunta da reunião tem o mesmo sentido de uma destas, o prompter mostra a sua resposta quase ao pé da letra, com a marca [prevista].")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("Buscar", text: $search).textFieldStyle(.roundedBorder)
                Text(search.isEmpty ? "\(items.count) perguntas" : "\(visible.count) de \(items.count)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button("Importar…", action: chooseImport)
                Button("Exportar…", action: export).disabled(items.isEmpty)
            }

            List(selection: $selection) {
                ForEach(visible) { item in
                    HStack(spacing: 6) {
                        Text(item.question.isEmpty ? "Sem pergunta" : item.question)
                            .foregroundStyle(item.question.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer()
                        if incomplete(item) {
                            Text("incompleta").font(.system(size: 10)).foregroundStyle(.orange)
                        }
                    }
                    .font(.system(size: 12))
                    .tag(item.id)
                }
                // Com a busca ligada, a posição na tela não é a posição na lista.
                .onMove(perform: search.isEmpty ? { from, to in meeting.editExpected { $0.move(fromOffsets: from, toOffset: to) } } : nil)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 130)

            HStack(spacing: 8) {
                Button("Adicionar", action: add).disabled(full)
                Button("Duplicar", action: duplicate).disabled(selectedIndex == nil || full)
                Button("Excluir…") { confirmingDelete = true }.disabled(selectedIndex == nil)
                Spacer()
                Button { move(-1) } label: { Image(systemName: "chevron.up") }
                    .help("Subir a pergunta na lista")
                    .accessibilityLabel("Subir a pergunta na lista")
                    .disabled(!canMove(-1))
                Button { move(1) } label: { Image(systemName: "chevron.down") }
                    .help("Descer a pergunta na lista")
                    .accessibilityLabel("Descer a pergunta na lista")
                    .disabled(!canMove(1))
            }

            if let index = selectedIndex {
                editor(items[index])
            } else {
                Text(items.isEmpty ? "Adicione a primeira pergunta ou importe um arquivo." : "Escolha uma pergunta para editar.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 190)
            }

            let note = meeting.prepSaveError.isEmpty ? message : meeting.prepSaveError
            if !note.isEmpty {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(meeting.prepSaveError.isEmpty ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .confirmationDialog("Excluir esta pergunta prevista?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Excluir", role: .destructive, action: delete)
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(selectedIndex.map { items[$0].question } ?? "")
        }
        .confirmationDialog("Importar perguntas?", isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                            titleVisibility: .visible, presenting: pendingImport) { plan in
            Button("Importar") { apply(plan) }
            Button("Cancelar", role: .cancel) {}
        } message: { plan in
            Text("\(Self.summary(plan)). As atualizadas trocam a resposta atual pela do arquivo. Nenhuma pergunta é apagada, e uma cópia da lista atual é guardada antes.")
        }
    }

    private func editor(_ item: MeetingPrep.ExpectedQA) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Pergunta", text: binding(item.id, \.question), axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
                .focused($questionFocused)
            if items.contains(where: { $0.id != item.id && MeetingPrep.key($0.question) == MeetingPrep.key(item.question) && !item.question.isEmpty }) {
                Text("Já existe outra pergunta igual na lista.").font(.system(size: 11)).foregroundStyle(.orange)
            }
            TextEditor(text: binding(item.id, \.answer))
                .font(.system(size: 12))
                .frame(minHeight: 100)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                .accessibilityLabel("Resposta")
            HStack {
                TextField("Fonte (opcional)", text: optional(item.id, \.source))
                TextField("Palavras-chave (opcional)", text: optional(item.id, \.keywords))
            }
            .textFieldStyle(.roundedBorder)
            let words = item.answer.split(whereSeparator: \.isWhitespace).count
            Text("\(words) palavras na resposta. De 40 a 110 é bom de ler no prompter. Salva automaticamente.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .id(item.id)
    }

    // MARK: Edição

    private func binding(_ id: UUID, _ path: WritableKeyPath<MeetingPrep.ExpectedQA, String>) -> Binding<String> {
        Binding {
            items.first { $0.id == id }?[keyPath: path] ?? ""
        } set: { value in
            meeting.editExpected { list in
                if let i = list.firstIndex(where: { $0.id == id }) { list[i][keyPath: path] = value }
            }
        }
    }

    private func optional(_ id: UUID, _ path: WritableKeyPath<MeetingPrep.ExpectedQA, String?>) -> Binding<String> {
        Binding {
            items.first { $0.id == id }?[keyPath: path] ?? ""
        } set: { value in
            meeting.editExpected { list in
                if let i = list.firstIndex(where: { $0.id == id }) { list[i][keyPath: path] = value.isEmpty ? nil : value }
            }
        }
    }

    private func incomplete(_ item: MeetingPrep.ExpectedQA) -> Bool {
        MeetingPrep.key(item.question).isEmpty || item.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func add() {
        search = ""
        let item = MeetingPrep.ExpectedQA(question: "", answer: "")
        meeting.editExpected { $0.append(item) }
        selection = item.id
        DispatchQueue.main.async { questionFocused = true }
    }

    private func duplicate() {
        guard let index = selectedIndex else { return }
        var copy = items[index]
        copy.id = UUID()
        copy.question += " (cópia)"
        meeting.editExpected { $0.insert(copy, at: index + 1) }
        selection = copy.id
    }

    private func delete() {
        guard let index = selectedIndex else { return }
        let next = items.indices.contains(index + 1) ? items[index + 1].id : (index > 0 ? items[index - 1].id : nil)
        meeting.editExpected { $0.remove(at: index) }
        selection = next
    }

    private func canMove(_ step: Int) -> Bool {
        guard search.isEmpty, let index = selectedIndex else { return false }
        return items.indices.contains(index + step)
    }

    private func move(_ step: Int) {
        guard canMove(step), let index = selectedIndex else { return }
        meeting.editExpected { $0.swapAt(index, index + step) }
    }

    // MARK: Arquivo

    private static func summary(_ plan: ExpectedQuestions.ImportPlan) -> String {
        "\(plan.added.count) novas, \(plan.updated.count) atualizadas, \(plan.ignored) ignoradas"
            + (plan.ignored > 0 ? " (\(plan.unchanged) iguais às da lista, \(plan.invalid) incompletas, repetidas ou longas demais)" : "")
    }

    private static var markdownTypes: [UTType] { [UTType(filenameExtension: "md"), .plainText].compactMap { $0 } }

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.markdownTypes
        panel.message = "Escolha um arquivo com uma pergunta por bloco: \"## Pergunta?\", a resposta embaixo e, se quiser, \"Fonte: …\"."
        panel.prompt = "Abrir"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            message = "Não consegui ler \(url.lastPathComponent). Salve o arquivo como texto UTF-8."
            return
        }
        let parsed = ExpectedQuestions.parse(text)
        guard !parsed.isEmpty else {
            message = "Não achei perguntas em \(url.lastPathComponent). Cada uma começa com \"## \"."
            return
        }
        let plan = ExpectedQuestions.plan(importing: parsed, into: items)
        if plan.hasChanges { pendingImport = plan } else { message = "Nada a importar: \(Self.summary(plan))." }
    }

    private func apply(_ plan: ExpectedQuestions.ImportPlan) {
        message = meeting.importExpected(plan) ? "Importação concluída: \(Self.summary(plan))."
            : "Não importei: a cópia de segurança da lista atual falhou."
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = Array(Self.markdownTypes.prefix(1))
        panel.nameFieldStringValue = "perguntas-previstas.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ExpectedQuestions.markdown(items).write(to: url, atomically: true, encoding: .utf8)
            message = "\(items.count) perguntas exportadas para \(url.lastPathComponent)."
        } catch {
            message = "Não consegui exportar: \(error.localizedDescription)"
        }
    }
}
