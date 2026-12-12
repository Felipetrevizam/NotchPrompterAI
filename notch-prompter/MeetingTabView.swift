import SwiftUI
import PrompterCore

// MARK: - Aba Reunião
struct MeetingTabView: View {
    @ObservedObject var meeting: MeetingAssistant
    @ObservedObject var recorder: QuestionRecorder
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
                Toggle("Mostrar respostas no prompter", isOn: $meeting.showAnswerInPrompter)
                    .help("Quando chega uma resposta, o prompter mostra a pergunta e a resposta no lugar do roteiro (o roteiro volta à mesma posição pelo botão de respostas, pela tecla R ou por ⌃⌥R)")
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))

                QuestionCaptureSettings(recorder: recorder)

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

                // Claude
                Text("Respostas do Claude")
                    .font(.system(size: 13, weight: .medium))
                Picker("", selection: $meeting.provider) {
                    ForEach(MeetingAssistant.Provider.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: meeting.provider) { _, _ in meeting.warmCache() }

                if meeting.provider == .claudeCode {
                    Text("Padrão. Usa a sua assinatura do Claude por meio do Claude Code instalado e logado neste Mac. Não precisa de chave de API nem gasta créditos. Se aparecer erro de login, rode `claude` no Terminal e entre na sua conta.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text("Modelo")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $meeting.codeModel) {
                            ForEach(ClaudeCodeClient.models, id: \.id) { Text($0.name).tag($0.id) }
                        }
                        .labelsHidden()
                        .frame(width: 200)
                        .onChange(of: meeting.codeModel) { _, _ in meeting.warmCache() }
                    }
                } else {
                    Text("Opcional, só para quem prefere a API: usa uma chave da Anthropic e cada resposta gasta créditos da conta da API. Com a assinatura (opção padrão) nada disso é necessário.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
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

                Divider()

                // Base de conhecimento
                Text("Base de conhecimento")
                    .font(.system(size: 13, weight: .medium))
                Text("Escolha uma pasta com seus documentos (PDF, DOCX, PPTX, MD, TXT, CSV; subpastas também). O app lê o texto deles e manda junto com cada pergunta, para o Claude responder com base neles e citar o arquivo. Nada é enviado para treinamento.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
                    .font(.system(size: 12, weight: .medium))

                Divider()

                ContextSection(meeting: meeting)

                Divider()

                MCPSection()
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

// MARK: - Contexto: conversa do Claude Code e texto colado
private struct ContextSection: View {
    @ObservedObject var meeting: MeetingAssistant

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd/MM HH:mm"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Conversa de contexto")
                .font(.system(size: 13, weight: .medium))
            Text("Escolha uma conversa recente do Claude Code (app ou terminal) para o Claude já saber do que vocês falaram. O app só lê o texto (pedidos e respostas, sem ferramentas); a conversa original não é alterada nem recebe as perguntas da reunião.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("", selection: $meeting.contextSessionID) {
                    Text("Nenhuma").tag("")
                    ForEach(meeting.contextSessions) { session in
                        Text("\(Self.dateFormat.string(from: session.modified)) · \(session.folderName) · \(session.title)")
                            .tag(session.id)
                    }
                }
                .labelsHidden()
                Button {
                    meeting.refreshSessions()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Atualizar a lista de conversas")
            }
            if !meeting.contextSessionSummary.isEmpty {
                Text(meeting.contextSessionSummary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Text("Colar contexto")
                .font(.system(size: 13, weight: .medium))
                .padding(.top, 4)
            Text("As conversas do chat do Claude (app Claude ou claude.ai) ficam na nuvem; o Mac guarda só um cache interno, sem formato legível. Para trazê-las, use o MCP abaixo: num chat do app Claude, peça \"envie o contexto desta conversa para o teleprompter\". Ou copie o trecho que importa e cole aqui, ou importe um .md/.txt. O texto fica salvo só neste Mac e vai junto com a base de conhecimento.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $meeting.pastedContext)
                .font(.system(size: 12))
                .frame(minHeight: 90, maxHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack {
                Button("Importar .md/.txt…") { meeting.importContextFile() }
                Button("Limpar") { meeting.pastedContext = "" }
                    .disabled(meeting.pastedContext.isEmpty)
                Spacer()
                let words = meeting.pastedContext.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
                Text("\(words.formatted()) palavras")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: - MCP: preparar a reunião a partir de um chat do Claude
private struct MCPSection: View {
    @State private var status: MCPInstaller.Status?
    @State private var report = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Preparar pelo chat do Claude (MCP)")
                .font(.system(size: 13, weight: .medium))
            Text("Instala o NotchPrompter como ferramenta no app Claude (Desktop) e no Claude Code. Aí, em qualquer chat, você pode pedir: \"prepare o teleprompter para a reunião de amanhã com este roteiro e o contexto desta conversa\". O chat define o roteiro, envia o contexto, notas e perguntas previstas e controla o prompter. O claude.ai no navegador não acessa ferramentas locais.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(working ? "Instalando…" : "Instalar no Claude") {
                    working = true
                    Task.detached {
                        let text = MCPInstaller.install()
                        let newStatus = MCPInstaller.status()
                        await MainActor.run {
                            report = text
                            status = newStatus
                            working = false
                        }
                    }
                }
                .disabled(working)
                if working { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let status {
                Label(status.desktop, systemImage: status.desktopOK ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11))
                    .foregroundStyle(status.desktopOK ? Color.green : Color.secondary)
                Label(status.code, systemImage: status.codeOK ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11))
                    .foregroundStyle(status.codeOK ? Color.green : Color.secondary)
            }
            if !report.isEmpty {
                Text(report)
                    .font(.system(size: 11))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            let current = await Task.detached { MCPInstaller.status() }.value
            status = current
        }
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

/// Ajustes do botão de microfone que grava a pergunta (painel lateral, barra, ⌃⌥Q).
private struct QuestionCaptureSettings: View {
    @ObservedObject var recorder: QuestionRecorder

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Gravar a pergunta (microfone do painel, ⌃⌥Q)")
                .font(.system(size: 13, weight: .medium))
            Picker("Ouvir de", selection: $recorder.source) {
                ForEach(QuestionSource.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)
            .disabled(recorder.isActive)
            Text(recorder.source == .microphone
                 ? "O microfone ouve a sala. Numa reunião online com caixas de som, ele também capta a sua voz e o eco; o melhor é usar fone de ouvido e \"Áudio do computador\"."
                 : "Grava todo o som que sai do Mac (Teams, Meet, Zoom e também músicas, vídeos e avisos); o seu microfone não entra. Precisa da permissão de Gravação de Tela e Áudio do Sistema.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Toggle("Parar sozinho depois de silêncio", isOn: $recorder.autoStop)
                    .toggleStyle(.checkbox)
                Slider(value: $recorder.silenceSeconds, in: 0.8...4, step: 0.1)
                    .frame(width: 120)
                    .disabled(!recorder.autoStop)
                Text(String(format: "%.1f s", recorder.silenceSeconds))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 42, alignment: .leading)
            }
            .font(.system(size: 12))
            Toggle("Enviar a pergunta sem confirmar", isOn: $recorder.sendWithoutConfirm)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .help("Desligado: a pergunta transcrita aparece no campo da barra para conferir ou corrigir antes de teclar Enter.")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}
