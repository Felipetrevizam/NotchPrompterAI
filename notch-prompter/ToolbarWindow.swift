import AppKit
import SwiftUI
import Combine

/// Painel que aceita foco (para o campo de pergunta) sem ativar o app nem roubar o foco da reunião
/// ao clicar nos botões.
private final class ToolbarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Barra de ferramentas flutuante, logo abaixo do prompter. Arrastável pela alça; um duplo clique
/// na alça a devolve para baixo do prompter. Some das gravações de tela como o prompter.
final class ToolbarWindow {
    private let panel: ToolbarPanel
    private let viewModel: PrompterViewModel
    private let prompterFrame: () -> NSRect
    private var cancellables: Set<AnyCancellable> = []
    private static let originKey = "ToolbarOrigin"

    init(viewModel: PrompterViewModel, prompterFrame: @escaping () -> NSRect) {
        self.viewModel = viewModel
        self.prompterFrame = prompterFrame
        panel = ToolbarPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 40),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false

        let root = ToolbarView(viewModel: viewModel, meeting: viewModel.meeting,
                               onResetPosition: { [weak self] in self?.placeBelowPrompter(save: true) })
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)

        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel)
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                UserDefaults.standard.set(NSStringFromPoint(self.panel.frame.origin), forKey: Self.originKey)
            }
            .store(in: &cancellables)

        viewModel.$hideFromScreenRecording
            .receive(on: RunLoop.main)
            .sink { [weak self] hide in self?.panel.sharingType = hide ? .none : .readOnly }
            .store(in: &cancellables)

        // Pergunta gravada esperando confirmação: o campo da barra recebe o foco para editar e teclar Enter.
        viewModel.questionRecorder.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                guard let self, phase == .confirming else { return }
                if !self.viewModel.showToolbar { self.viewModel.showToolbar = true }
                self.panel.orderFrontRegardless()
                self.panel.makeKey()
            }
            .store(in: &cancellables)

        viewModel.$showToolbar
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] show in
                guard let self else { return }
                if show {
                    self.restorePosition()
                    self.panel.orderFrontRegardless()
                } else {
                    self.panel.orderOut(nil)
                }
            }
            .store(in: &cancellables)
    }

    var nsWindow: NSWindow { panel }

    private func restorePosition() {
        if let saved = UserDefaults.standard.string(forKey: Self.originKey) {
            let origin = NSPointFromString(saved)
            let frame = NSRect(origin: origin, size: panel.frame.size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
                panel.setFrameOrigin(origin)
                return
            }
        }
        placeBelowPrompter(save: false)
    }

    func placeBelowPrompter(save: Bool) {
        let prompter = prompterFrame()
        let size = panel.frame.size
        let screen = NSScreen.screens.first { $0.frame.intersects(prompter) } ?? NSScreen.main
        var x = prompter.midX - size.width / 2
        var y = prompter.minY - size.height - 8
        if let visible = screen?.visibleFrame {
            x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
            y = min(max(y, visible.minY + 8), visible.maxY - size.height)
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        if save {
            UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: Self.originKey)
        }
    }
}

// MARK: - Conteúdo

struct ToolbarView: View {
    @ObservedObject var viewModel: PrompterViewModel
    @ObservedObject var meeting: MeetingAssistant
    let onResetPosition: () -> Void
    @State private var question = ""
    @FocusState private var questionFocused: Bool
    @Environment(\.openSettings) private var openSettings

    private enum Mode { case idle, listening, recording, answering, error }

    private var state: Mode {
        if viewModel.questionRecorder.isActive { return .recording }
        if meeting.isAnswering { return .answering }
        if viewModel.followIssue != nil || (meeting.answers.first?.warning != nil) { return .error }
        if meeting.isListening || viewModel.followSpeech { return .listening }
        return .idle
    }

    private var stateColor: Color {
        switch state {
        case .idle: return .gray
        case .listening: return .green
        case .recording: return .red
        case .answering: return .blue
        case .error: return .orange
        }
    }

    private var stateHelp: String {
        switch state {
        case .idle: return "Parado"
        case .listening:
            return [meeting.isListening ? "Ouvindo a reunião" : nil, viewModel.followSpeech ? "Seguindo a sua fala" : nil]
                .compactMap { $0 }.joined(separator: " · ")
        case .recording: return "Gravando a pergunta"
        case .answering: return "O Claude está respondendo"
        case .error:
            return viewModel.followIssue?.message ?? meeting.answers.first?.warning ?? meeting.status
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            DragHandle(onDoubleClick: onResetPosition)
                .frame(width: 14, height: 26)
                .help("Arraste para mover. Duplo clique: volta para baixo do prompter.")

            Circle()
                .fill(stateColor)
                .frame(width: 8, height: 8)
                .padding(.horizontal, 4)
                .help(stateHelp)

            group {
                icon(viewModel.isPrompterVisible ? "eye" : "eye.slash",
                     help: viewModel.isPrompterVisible ? "Esconder o prompter" : "Mostrar o prompter") {
                    viewModel.isPrompterVisible.toggle()
                }
                icon("backward.end.fill", help: "Voltar ao início") { viewModel.reset() }
                icon("chevron.left.2", help: "Slide anterior ([Slide N])") { _ = viewModel.goToPreviousSlide() }
                icon(viewModel.isPlaying ? "pause.fill" : "play.fill",
                     help: viewModel.followSpeech ? "Desligue \"Seguir minha fala\" para rolar por tempo" : (viewModel.isPlaying ? "Pausar" : "Rolar"),
                     active: viewModel.isPlaying) {
                    viewModel.togglePlayPause()
                }
                .disabled(viewModel.followSpeech)
                icon("chevron.right.2", help: "Próximo slide ([Slide N])") { _ = viewModel.goToNextSlide() }
            }

            divider

            SlideSyncButton(viewModel: viewModel)

            divider

            Button {
                viewModel.listenButtonTapped()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: viewModel.listenState == .problem ? "mic.slash.fill"
                          : (viewModel.followSpeech ? "mic.fill" : "mic"))
                    if viewModel.followSpeech { LevelBar(level: viewModel.micLevel) }
                }
                .frame(minWidth: 24, minHeight: 24)
                .foregroundStyle(viewModel.listenState == .problem ? Color.orange
                                 : (viewModel.followSpeech ? Color.green : Color.primary))
            }
            .buttonStyle(.plain)
            .help(viewModel.listenHelp)

            icon(meeting.isListening ? "ear.fill" : "ear",
                 help: meeting.isListening ? "Parar de ouvir a reunião" : "Ouvir a reunião",
                 active: meeting.isListening, activeColor: .green) {
                meeting.toggleListening()
            }
            icon("sparkles", help: "Responder a última fala", active: meeting.isAnswering, activeColor: .blue) {
                meeting.answerLastUtterance()
            }

            QuestionButton(viewModel: viewModel, recorder: viewModel.questionRecorder,
                           meeting: meeting, size: 24)

            TextField(viewModel.questionRecorder.phase == .confirming ? "Confira e tecle Enter…" : "Pergunta rápida…",
                      text: $question)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .frame(width: viewModel.questionRecorder.phase == .confirming ? 260 : 150)
                .focused($questionFocused)
                .onSubmit(ask)
                .onExitCommand {
                    if viewModel.questionRecorder.phase == .confirming {
                        viewModel.questionRecorder.cancel()
                        question = ""
                    }
                }
                .onChange(of: viewModel.questionRecorder.phase) { _, phase in
                    if phase == .confirming {
                        question = viewModel.questionRecorder.draft
                        questionFocused = true
                    } else if question == viewModel.questionRecorder.transcript {
                        question = ""
                    }
                }
                .onChange(of: question) { _, text in
                    if viewModel.questionRecorder.phase == .confirming { viewModel.questionRecorder.draft = text }
                }
                .help("Digite uma pergunta e tecle Enter: a resposta aparece no prompter. Esc descarta a pergunta gravada.")

            divider

            icon("textformat.size.smaller", help: "Diminuir a fonte") { viewModel.decreaseFont() }
            icon("textformat.size.larger", help: "Aumentar a fonte") { viewModel.increaseFont() }
            icon(viewModel.showAnnotations ? "text.bubble.fill" : "text.bubble",
                 help: viewModel.showAnnotations ? "Esconder os [comentários] e deixar só o texto a ler"
                                                 : "Mostrar os [comentários]",
                 active: viewModel.showAnnotations) {
                viewModel.showAnnotations.toggle()
            }
            icon("rectangle.compress.vertical", help: "Prompter mais baixo (\(Int(viewModel.prompterHeight)) px)") {
                viewModel.decreasePrompterHeight()
            }
            icon("rectangle.expand.vertical", help: "Prompter mais alto (\(Int(viewModel.prompterHeight)) px)") {
                viewModel.increasePrompterHeight()
            }
            icon("sidebar.right", help: viewModel.showSidePanel ? "Ocultar o painel lateral" : "Mostrar o painel lateral",
                 active: viewModel.showSidePanel) {
                viewModel.showSidePanel.toggle()
            }

            divider

            icon("square.and.arrow.down", help: "Importar apresentação (PPTX, PDF, TXT, MD)") {
                viewModel.chooseAndImportPresentation()
            }
            .disabled(viewModel.isImporting)
            icon("gearshape", help: "Abrir Ajustes") {
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            icon("xmark", help: "Ocultar a barra (volte a mostrar pelo menu da barra de menus)") {
                viewModel.showToolbar = false
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(stateColor.opacity(state == .idle ? 0.15 : 0.6), lineWidth: 1))
        )
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    private var divider: some View {
        Divider().frame(height: 18).padding(.horizontal, 3)
    }

    @ViewBuilder
    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 2) { content() }
    }

    private func icon(_ name: String, help: String, active: Bool = false, activeColor: Color = .accentColor,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .foregroundStyle(active ? activeColor : Color.primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func ask() {
        let recorder = viewModel.questionRecorder
        if recorder.phase == .confirming {
            recorder.draft = question
            question = ""
            recorder.confirm()
            return
        }
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        meeting.ask(text)
        question = ""
    }
}

/// Liga/desliga a sincronização com o PowerPoint/Keynote e mostra a fonte ("Keynote · slide 4/12").
private struct SlideSyncButton: View {
    @ObservedObject var viewModel: PrompterViewModel

    private var color: Color {
        guard viewModel.slideSyncEnabled else { return .primary }
        if !viewModel.slideSyncWarning.isEmpty { return .orange }
        return viewModel.slideReading == nil ? .secondary : .green
    }

    var body: some View {
        Button {
            if viewModel.slideSyncWarning.contains("Automação") {
                NSWorkspace.shared.open(PrompterViewModel.automationSettingsURL)
            } else {
                viewModel.slideSyncEnabled.toggle()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: viewModel.slideSyncEnabled ? "rectangle.stack.fill.badge.person.crop" : "rectangle.stack")
                    .font(.system(size: 12, weight: .medium))
                if viewModel.slideSyncEnabled {
                    Text(viewModel.slideReading?.label ?? (viewModel.slideSyncWarning.isEmpty ? "procurando…" : "atenção"))
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                    if !viewModel.slideSyncWarning.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9))
                    }
                }
            }
            .foregroundStyle(color)
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Toggle("Sincronizar com o slide", isOn: $viewModel.slideSyncEnabled)
            Button("Abrir Ajustes de Automação") { NSWorkspace.shared.open(PrompterViewModel.automationSettingsURL) }
        }
        .help(viewModel.slideSyncEnabled
              ? (viewModel.slideSyncWarning.isEmpty
                 ? "Sincronizando com o slide aberto. Clique para desligar."
                 : viewModel.slideSyncWarning + (viewModel.slideSyncWarning.contains("Automação") ? " (Clique para abrir os Ajustes; botão direito para desligar.)" : " Clique para desligar."))
              : "Sincronizar com o slide aberto no PowerPoint ou no Keynote")
    }
}

/// Indicador de nível do microfone.
private struct LevelBar: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.primary.opacity(0.2))
                Capsule().fill(Color.green)
                    .frame(height: max(2, geo.size.height * CGFloat(level)))
            }
        }
        .frame(width: 4, height: 16)
        .animation(.linear(duration: 0.1), value: level)
    }
}

/// Alça para arrastar o painel sem borda.
private struct DragHandle: NSViewRepresentable {
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: HandleView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class HandleView: NSView {
        var onDoubleClick: (() -> Void)?

        override func draw(_ dirtyRect: NSRect) {
            NSColor.secondaryLabelColor.setFill()
            for row in 0..<3 {
                for column in 0..<2 {
                    let dot = NSRect(x: bounds.midX - 3 + CGFloat(column) * 4, y: bounds.midY - 5 + CGFloat(row) * 4,
                                     width: 2, height: 2)
                    NSBezierPath(ovalIn: dot).fill()
                }
            }
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                onDoubleClick?()
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}
