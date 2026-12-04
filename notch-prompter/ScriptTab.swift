import SwiftUI
import UniformTypeIdentifiers

struct ScriptTabView: View {
    @ObservedObject var viewModel: PrompterViewModel
    @FocusState private var isTextEditorFocused: Bool

    @State private var importStatus = ""
    @State private var isImporting = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    importPresentation()
                } label: {
                    Label("Importar apresentação…", systemImage: "square.and.arrow.down")
                }
                .disabled(isImporting)
                .help("PPTX (notas do orador ou texto do slide), PDF (texto por página), TXT ou MD")

                if isImporting { ProgressView().controlSize(.small) }

                Text(importStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            ZStack(alignment: .topLeading) {
                // Background
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .textBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(
                                isTextEditorFocused ? Color.accentColor : Color(nsColor: .separatorColor),
                                lineWidth: isTextEditorFocused ? 2 : 1
                            )
                    )
                    .shadow(color: .black.opacity(0.03), radius: 1, x: 0, y: 1)

                // Placeholder
                if viewModel.text.isEmpty {
                    Text("Type your script here...\n\nUse [brackets] for stage directions like [pause], [smile], etc.")
                        .font(.system(size: 15))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }

                HighlightingTextEditor(
                    text: $viewModel.text,
                    font: .systemFont(ofSize: 15, weight: .regular),
                    isFocused: $isTextEditorFocused
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 16)
            .frame(maxHeight: .infinity)
        }
    }

    private func importPresentation() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ScriptImporter.allowedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = "Escolha a apresentação (PPTX, PDF) ou um texto (TXT, MD)"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isImporting = true
        importStatus = "Lendo \(url.lastPathComponent)…"
        Task.detached(priority: .userInitiated) {
            let result = Result { try ScriptImporter.script(from: url) }
            await MainActor.run {
                isImporting = false
                switch result {
                case .success(let script):
                    let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        importStatus = "Nenhum texto encontrado em \(url.lastPathComponent)."
                    } else {
                        viewModel.text = trimmed
                        viewModel.reset()
                        let slides = trimmed.components(separatedBy: "[Slide ").count - 1
                        importStatus = slides > 0
                            ? "\(url.lastPathComponent): \(slides) slide(s) importado(s)."
                            : "\(url.lastPathComponent) importado."
                    }
                case .failure(let error):
                    importStatus = error.localizedDescription
                }
            }
        }
    }
}
