import SwiftUI
import PrompterCore

// MARK: - Aba Reunião
struct MeetingTabView: View {
    @ObservedObject var meeting: MeetingAssistant
    @State private var typedQuestion = ""
    @State private var apiKeyInput = ""
    private let locales = ["pt-BR", "pt-PT", "en-US", "en-GB", "es-ES", "es-MX", "fr-FR", "de-DE", "it-IT"]

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                // Ouvir
                HStack(spacing: 8) {
                    Button {
                        meeting.toggleListening()
                    } label: {
                        Label(meeting.isListening ? "Parar de ouvir" : "Ouvir a reunião",
                              systemImage: meeting.isListening ? "stop.circle.fill" : "waveform.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(meeting.isListening ? .red : .accentColor)

                    Button {
                        meeting.answerLastUtterance()
                    } label: {
                        Label("Responder a última fala", systemImage: "sparkles")
                    }

                    Spacer()

                    Picker("", selection: $meeting.locale) {
                        ForEach(locales, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 90)
                    .disabled(meeting.isListening)
                    .help("Idioma dos outros participantes")
                }

                if !meeting.status.isEmpty {
                    Text(meeting.status)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Toggle("Responder automaticamente quando detectar uma pergunta", isOn: $meeting.autoAnswer)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                Toggle("Mostrar a resposta no prompter", isOn: $meeting.showAnswerInPrompter)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))

                // Pergunta digitada
                HStack {
                    TextField("Digite uma pergunta e tecle Enter", text: $typedQuestion)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(askTyped)
                    Button("Perguntar", action: askTyped)
                        .disabled(typedQuestion.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                // Respostas
                if !meeting.answers.isEmpty {
                    HStack {
                        Text("Respostas")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Button("Limpar") { meeting.clearHistory() }
                            .controlSize(.small)
                    }
                    ForEach(meeting.answers) { answer in
                        AnswerCard(answer: answer)
                    }
                }

                // Transcrição
                if !meeting.transcript.isEmpty || !meeting.livePartial.isEmpty {
                    Divider()
                    Text("Transcrição recente")
                        .font(.system(size: 13, weight: .medium))
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(meeting.transcript.suffix(12)) { line in
                            HStack(alignment: .top, spacing: 6) {
                                Text(line.speaker.rawValue)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(line.speaker == .me ? Color.secondary : Color.accentColor)
                                    .frame(width: 30, alignment: .leading)
                                Text(line.text)
                                    .font(.system(size: 12))
                                    .fontWeight(line.isQuestion ? .semibold : .regular)
                                if line.isQuestion {
                                    Button {
                                        meeting.ask(line.text)
                                    } label: {
                                        Image(systemName: "sparkles")
                                    }
                                    .buttonStyle(.plain)
                                    .help("Responder esta pergunta")
                                }
                            }
                        }
                        if !meeting.livePartial.isEmpty {
                            Text(meeting.livePartial)
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 36)
                        }
                    }
                }

                Divider()

                // Base de conhecimento
                Text("Base de conhecimento")
                    .font(.system(size: 13, weight: .medium))
                HStack {
                    Button("Escolher pasta…") { meeting.chooseKnowledgeFolder() }
                    Button("Recarregar") { meeting.reloadKnowledge() }
                        .disabled(meeting.knowledgeFolder == nil || meeting.isLoadingKnowledge)
                    if meeting.isLoadingKnowledge { ProgressView().controlSize(.small) }
                    Spacer()
                }
                if let folder = meeting.knowledgeFolder {
                    Text(folder.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(meeting.knowledgeSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("Lê .txt .md .csv .pdf .docx .pptx (inclusive em subpastas). As respostas citam o arquivo de origem.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)

                Divider()

                // Claude
                Text("Claude")
                    .font(.system(size: 13, weight: .medium))
                HStack {
                    SecureField(meeting.apiKeySource.isEmpty ? "Chave da API (sk-ant-…)" : "Chave configurada (\(meeting.apiKeySource))",
                                text: $apiKeyInput)
                        .textFieldStyle(.roundedBorder)
                    Button("Salvar no Keychain") {
                        meeting.saveAPIKey(apiKeyInput)
                        apiKeyInput = ""
                    }
                    .disabled(apiKeyInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    if meeting.apiKeySource == "Keychain" {
                        Button("Remover") { meeting.saveAPIKey("") }
                    }
                }
                Text("A chave fica só no Keychain deste Mac (ou na variável de ambiente ANTHROPIC_API_KEY).")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                HStack {
                    Text("Modelo")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $meeting.model) {
                        ForEach(ClaudeProtocol.models) { model in
                            Text(model.name).tag(model.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    .onChange(of: meeting.model) { _, _ in meeting.warmCache() }
                }
            }
            .padding(16)
        }
    }

    private func askTyped() {
        let question = typedQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        meeting.ask(question)
        typedQuestion = ""
    }
}

private struct AnswerCard: View {
    let answer: MeetingAssistant.Answer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(answer.question)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if answer.isStreaming { ProgressView().controlSize(.mini) }
                Text(answer.date, style: .time)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            if let warning = answer.warning {
                Text(warning)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
            if !answer.text.isEmpty {
                Text(answer.text)
                    .font(.system(size: 12))
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }
}
