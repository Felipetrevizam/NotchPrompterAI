import Foundation
import AppKit
import UniformTypeIdentifiers
import PrompterCore
import AVFoundation
import Speech

/// Ações do app usadas pela barra de ferramentas, pelo menu e pelo servidor MCP.
extension PrompterViewModel {

    // MARK: Importar apresentação

    /// Lê a apresentação e põe no prompter. Devolve um resumo ("12 slide(s) importado(s)").
    @MainActor
    func importPresentation(from url: URL) async throws -> String {
        isImporting = true
        importStatus = "Lendo \(url.lastPathComponent)…"
        defer { isImporting = false }
        let script = try await Task.detached(priority: .userInitiated) { try ScriptImporter.script(from: url) }.value
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            importStatus = "Nenhum texto encontrado em \(url.lastPathComponent)."
            throw ControlTools.InvalidArgument(message: importStatus)
        }
        text = trimmed
        scriptTitle = url.deletingPathExtension().lastPathComponent
        reset()
        let slides = ScriptMarkers.slideOffsets(in: trimmed).count
        importStatus = slides > 0
            ? "\(url.lastPathComponent): \(slides) slide(s) importado(s)."
            : "\(url.lastPathComponent) importado."
        return importStatus
    }

    /// Abre o seletor de arquivos e importa.
    @MainActor
    func chooseAndImportPresentation() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ScriptImporter.allowedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = "Escolha a apresentação (PPTX, PDF) ou um texto (TXT, MD)"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do { _ = try await importPresentation(from: url) } catch { importStatus = error.localizedDescription }
        }
    }

    // MARK: Fonte

    func increaseFont() { fontSize = min(48, fontSize + 1) }
    func decreaseFont() { fontSize = max(8, fontSize - 1) }

    // MARK: Roteiro definido de fora

    func setScript(_ newText: String, title: String?) {
        text = newText
        scriptTitle = title ?? ""
        reset()
    }

    // MARK: Estado (get_status)

    var statusReport: String {
        let script = scriptBaseText
        let slides = ScriptMarkers.slideOffsets(in: script)
        let position = characterAtReadingLine
        let currentSlide = ScriptMarkers.current(at: position, in: script)
        let words = script.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        let preview = script.prefix(300).replacingOccurrences(of: "\n", with: " ")
        let percent = script.isEmpty ? 0 : min(100, position * 100 / max(script.count, 1))

        var lines: [String] = []
        lines.append("ROTEIRO")
        lines.append("- Título: \(scriptTitle.isEmpty ? "(sem título)" : scriptTitle)")
        lines.append("- \(words) palavras, \(slides.count) slide(s) marcados com [Slide N]")
        lines.append("- Posição: ~\(percent)% do texto" + (currentSlide.map { ", slide \($0)" } ?? ""))
        lines.append("- Início: \(preview)\(script.count > 300 ? "…" : "")")
        lines.append("")
        lines.append("MODOS")
        lines.append("- Prompter: \(isPrompterVisible ? "visível" : "oculto"); rolagem: \(isPlaying ? "rolando" : "parada")")
        lines.append("- Seguir minha fala: \(followSpeech ? "ligado" : "desligado")"
                     + (followStatus.isEmpty ? "" : "; \(followStatus)")
                     + (followIssue.map { "; problema: \($0.message)" } ?? "")
                     + "; permissões: microfone \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue), fala \(SFSpeechRecognizer.authorizationStatus().rawValue)"
                     + (followSpeech ? "; palavra \(aligner.position) de \(aligner.wordCount); ouvido: \"\(lastHeard)\"; nível do microfone \(Int(micLevel * 100))%" : ""))
        if slideSyncEnabled {
            let reading = slideReading.map { "\($0.label)\($0.presenting ? " (apresentando)" : " (edição)")" } ?? "nenhuma apresentação lida"
            lines.append("- Sincronizar com o slide: ligado; \(reading)" + (slideSyncWarning.isEmpty ? "" : ". Aviso: \(slideSyncWarning)"))
        } else {
            lines.append("- Sincronizar com o slide (PowerPoint/Keynote): desligado")
        }
        lines.append("- Ouvir a reunião: \(meeting.isListening ? "ligado" : "desligado"); responder sozinho: \(meeting.autoAnswer ? "sim" : "não")")
        let recorder = questionRecorder
        let phase: String
        switch recorder.phase {
        case .idle: phase = "pronto"
        case .starting: phase = "começando"
        case .recording: phase = "gravando; ouvido: \"\(recorder.transcript)\""
        case .confirming: phase = "esperando confirmação: \"\(recorder.draft)\""
        case .problem(let issue): phase = "problema: \(issue.message)"
        }
        lines.append("- Gravar a pergunta (⌃⌥Q, ask_start/ask_stop): \(phase); fonte \(recorder.source.label)"
                     + "; parar no silêncio: \(recorder.autoStop ? String(format: "%.1f s", recorder.silenceSeconds) : "não")"
                     + "; enviar sem confirmar: \(recorder.sendWithoutConfirm ? "sim" : "não")"
                     + (recorder.lastStopReason.isEmpty ? "" : "; última parada: \(recorder.lastStopReason)"))
        lines.append("- Prompter mostra: \(answerMode ? "respostas" : "roteiro")"
                     + "; topo livre \(Int(topClearance)) px (câmera e borda escondem \(Int(cameraHiddenHeight)) px"
                     + (cameraWidth > 0 ? ", câmera de \(Int(cameraWidth)) px de largura)" : ", tela sem câmera)"))
        lines.append("- Barra de ferramentas: \(showToolbar ? "visível" : "oculta")")
        lines.append("- Respostas: \(meeting.provider.name)")
        lines.append("")
        lines.append("PREPARAÇÃO DA REUNIÃO")
        let context = meeting.pastedContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let contextWords = context.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        lines.append("- Contexto: \(context.isEmpty ? "vazio" : "\(contextWords) palavras")")
        if let session = meeting.contextSessions.first(where: { $0.id == meeting.contextSessionID }) {
            lines.append("- Conversa do Claude Code: \(session.title)")
        }
        lines.append("- Pasta de documentos: \(meeting.knowledgeFolder?.path ?? "nenhuma") (\(meeting.knowledgeSummary))")
        lines.append("- Notas: \(meeting.prep.notes.count)" + (meeting.prep.notes.isEmpty ? "" : " (" + meeting.prep.notes.map(\.title).joined(separator: ", ") + ")"))
        lines.append("- Perguntas previstas: \(meeting.prep.expectedQA.count)")
        return lines.joined(separator: "\n")
    }

    // MARK: Ferramentas do MCP

    /// Executa uma ferramenta pedida pelo servidor MCP. Roda na main thread.
    @MainActor
    func handleControl(tool: String, arguments args: [String: Any]) async -> (ok: Bool, text: String) {
        do {
            switch tool {
            case "get_status":
                return (true, statusReport)

            case "set_script":
                let text = try ControlTools.string(args, "text", max: ControlTools.maxScriptCharacters)!
                let title = try ControlTools.string(args, "title", required: false, max: ControlTools.maxTitleCharacters)
                setScript(text, title: title)
                isPrompterVisible = true
                let slides = ScriptMarkers.slideOffsets(in: text).count
                return (true, "Roteiro definido\(title.map { " (\($0))" } ?? ""): \(text.count) caracteres, \(slides) slide(s). O prompter voltou ao início.")

            case "import_presentation":
                let url = try ControlTools.existingPath(args, "path", directory: false,
                                                        extensions: ScriptImporter.allowedExtensions)
                let summary = try await importPresentation(from: url)
                isPrompterVisible = true
                return (true, summary)

            case "set_meeting_context":
                let text = try ControlTools.string(args, "text", max: ControlTools.maxContextCharacters)!
                let title = try ControlTools.string(args, "title", required: false, max: ControlTools.maxTitleCharacters)
                let replace = ControlTools.bool(args, "replace")
                meeting.setContext(text, title: title, replace: replace)
                let words = meeting.pastedContext.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
                return (true, (replace ? "Contexto substituído" : "Contexto acrescentado") + ". Agora são \(words) palavras de contexto.")

            case "set_knowledge_folder":
                let url = try ControlTools.existingPath(args, "path", directory: true)
                meeting.setKnowledgeFolder(url)
                // Espera a leitura terminar (até 60 s) para devolver o resumo.
                for _ in 0..<600 where meeting.isLoadingKnowledge { try await Task.sleep(nanoseconds: 100_000_000) }
                return (true, "Pasta de documentos: \(url.path). \(meeting.knowledgeSummary)")

            case "add_knowledge_note":
                let title = try ControlTools.string(args, "title", max: ControlTools.maxTitleCharacters)!
                let text = try ControlTools.string(args, "text", max: ControlTools.maxNoteCharacters)!
                meeting.addNote(title: title, text: text)
                return (true, "Nota \"\(title)\" salva. Total de notas: \(meeting.prep.notes.count).")

            case "add_expected_qa":
                let question = try ControlTools.string(args, "question", max: ControlTools.maxQACharacters)!
                let answer = try ControlTools.string(args, "answer", max: ControlTools.maxQACharacters)!
                guard meeting.addExpectedQA(question: question, answer: answer) else {
                    return (false, "A lista está cheia (\(ControlTools.maxQA) perguntas previstas). Apague alguma no app antes.")
                }
                return (true, "Pergunta prevista salva. Total: \(meeting.prep.expectedQA.count).")

            case "clear_meeting_prep":
                let includeContext = ControlTools.bool(args, "include_context")
                meeting.clearPrep(includeContext: includeContext)
                return (true, "Notas e perguntas previstas apagadas" + (includeContext ? ", e o contexto também." : ". O contexto foi mantido."))

            case "prompter_control":
                let action = try ControlTools.string(args, "action", max: 40)!
                guard ControlTools.controlActions.contains(action) else {
                    throw ControlTools.InvalidArgument(message: "Ação desconhecida: \(action). Use: \(ControlTools.controlActions.joined(separator: ", ")).")
                }
                return (true, perform(action: action))

            default:
                return (false, "Ferramenta desconhecida: \(tool)")
            }
        } catch {
            return (false, error.localizedDescription)
        }
    }

    @MainActor
    func perform(action: String) -> String {
        switch action {
        case "play":
            if followSpeech { return "Seguir minha fala está ligado: o prompter acompanha a sua voz e não rola por tempo." }
            isPrompterVisible = true
            play()
            return "Rolando."
        case "pause":
            pause()
            return "Pausado."
        case "reset":
            reset()
            return "Voltou ao início."
        case "show":
            isPrompterVisible = true
            return "Prompter visível."
        case "hide":
            isPrompterVisible = false
            return "Prompter oculto."
        case "next_slide":
            return goToNextSlide().map { "Slide \($0)." } ?? "Não há próximo [Slide N] no roteiro."
        case "previous_slide":
            return goToPreviousSlide().map { "Slide \($0)." } ?? "Não há [Slide N] anterior."
        case "slide_sync_on":
            slideSyncEnabled = true
            return "Sincronização com o PowerPoint/Keynote ligada."
        case "slide_sync_off":
            slideSyncEnabled = false
            return "Sincronização com o PowerPoint/Keynote desligada."
        case "go_to_end":
            isPrompterVisible = true
            goToEnd()
            return "Na última linha do roteiro."
        case "follow_speech_on":
            isPrompterVisible = true
            followSpeech = true
            return "Seguir minha fala: ligando (o macOS pode pedir permissão de microfone e de reconhecimento de fala). Veja o resultado em get_status."
        case "follow_speech_off":
            followSpeech = false
            return "Seguir minha fala desligado."
        case "show_answers":
            showAnswers(index: 0)
            return meeting.answers.isEmpty ? "Modo respostas aberto (ainda não há respostas)." : "Mostrando a resposta mais recente no prompter."
        case "ask_start":
            isPrompterVisible = true
            if questionRecorder.isActive { return "Já estou gravando a pergunta." }
            startQuestionCapture()
            return "Gravando a pergunta (\(questionRecorder.source.label)). Termina sozinha depois do silêncio ou com ask_stop; a resposta aparece no prompter."
        case "ask_stop":
            guard questionRecorder.isActive || questionRecorder.phase == .confirming else {
                return "Não há pergunta sendo gravada."
            }
            stopQuestionCapture()
            return "Gravação encerrada; a pergunta foi enviada ao Claude (ou ficou na barra para confirmar)."
        case "show_script":
            showScript()
            return "De volta ao roteiro, na posição em que estava."
        case "toggle_side_panel":
            showSidePanel.toggle()
            return showSidePanel ? "Painel lateral visível." : "Painel lateral oculto."
        case "show_comments":
            showAnnotations = true
            return "[Comentários] visíveis."
        case "hide_comments":
            showAnnotations = false
            return "[Comentários] escondidos: só o texto a ler."
        case "toggle_toolbar":
            showToolbar.toggle()
            return showToolbar ? "Barra de ferramentas visível." : "Barra de ferramentas oculta."
        default:
            return "Ação desconhecida."
        }
    }
}

/// Recebe as chamadas do `notchprompter-mcp` pelo socket local.
final class ControlServer {
    private var server: LocalSocket.Server?
    private weak var viewModel: PrompterViewModel?
    private(set) var error: String?

    init(viewModel: PrompterViewModel) {
        self.viewModel = viewModel
    }

    func start() {
        let server = LocalSocket.Server { [weak self] data in
            guard let request = ControlMessage.parseRequest(data) else {
                return ControlMessage.response(ok: false, text: "Pedido inválido.")
            }
            let semaphore = DispatchSemaphore(value: 0)
            var outcome: (ok: Bool, text: String) = (false, "O NotchPrompter não respondeu.")
            Task { @MainActor in
                if let viewModel = self?.viewModel {
                    outcome = await viewModel.handleControl(tool: request.tool, arguments: request.arguments)
                }
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 120)
            return ControlMessage.response(ok: outcome.ok, text: outcome.text)
        }
        do {
            try server.start()
            self.server = server
        } catch {
            self.error = error.localizedDescription
            NSLog("[control] não consegui abrir o socket: %@", error.localizedDescription)
        }
    }

    func stop() {
        server?.stop()
    }
}
