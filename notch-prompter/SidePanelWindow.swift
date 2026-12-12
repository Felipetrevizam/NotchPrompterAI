import AppKit
import SwiftUI
import Combine

/// Painel vertical ao lado do prompter com botões grandes de navegação. Some das gravações de
/// tela como o prompter, é arrastável pela alça (duplo clique devolve para o lado do prompter)
/// e pode ficar à direita ou à esquerda.
final class SidePanelWindow {
    private let panel: NSPanel
    private let viewModel: PrompterViewModel
    private let prompterFrame: () -> NSRect
    private var cancellables: Set<AnyCancellable> = []
    private static let originKey = "SidePanelOrigin"
    /// Altura do painel quando a posição foi gravada: se o painel muda de altura numa versão nova,
    /// o topo fica onde estava (a origem do macOS é o canto de baixo).
    private static let heightKey = "SidePanelHeight"
    /// Altura das versões que ainda não gravavam a altura (4 linhas de botões).
    private static let legacyHeight: CGFloat = 183
    /// Evita gravar a posição quando é o próprio app que move o painel.
    private var placing = false

    init(viewModel: PrompterViewModel, prompterFrame: @escaping () -> NSRect) {
        self.viewModel = viewModel
        self.prompterFrame = prompterFrame
        panel = NonKeyPanel(contentRect: NSRect(x: 0, y: 0, width: 90, height: 400),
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

        let root = SidePanelView(viewModel: viewModel,
                                 onResetPosition: { [weak self] in self?.resetPosition() })
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)

        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel)
            .sink { [weak self] _ in
                guard let self, !self.placing else { return }
                UserDefaults.standard.set(NSStringFromPoint(self.panel.frame.origin), forKey: Self.originKey)
                UserDefaults.standard.set(Double(self.panel.frame.height), forKey: Self.heightKey)
            }
            .store(in: &cancellables)

        viewModel.$hideFromScreenRecording
            .receive(on: RunLoop.main)
            .sink { [weak self] hide in self?.panel.sharingType = hide ? .none : .readOnly }
            .store(in: &cancellables)

        viewModel.$showSidePanel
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

        // Trocar de lado devolve o painel para junto do prompter, do outro lado.
        viewModel.$sidePanelOnLeft
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.resetPosition() } }
            .store(in: &cancellables)

        // Prompter mudou de tamanho ou de lugar: o painel acompanha, se não foi arrastado.
        viewModel.$prompterWidth.combineLatest(viewModel.$prompterHeight, viewModel.$horizontalAlignment)
            .dropFirst()
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, UserDefaults.standard.string(forKey: Self.originKey) == nil else { return }
                self.placeBesidePrompter()
            }
            .store(in: &cancellables)
    }

    var nsWindow: NSWindow { panel }

    private func restorePosition() {
        if let saved = UserDefaults.standard.string(forKey: Self.originKey) {
            var origin = NSPointFromString(saved)
            let size = panel.frame.size
            let savedHeight = UserDefaults.standard.object(forKey: Self.heightKey) as? Double
            origin.y += (savedHeight.map { CGFloat($0) } ?? Self.legacyHeight) - size.height
            let frame = NSRect(origin: origin, size: size)
            func overlap(_ screen: NSScreen) -> CGFloat {
                let common = screen.frame.intersection(frame)
                return common.width * common.height
            }
            if let screen = NSScreen.screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 {
                // Inteiro dentro da tela, para nada ficar cortado.
                origin.x = min(max(origin.x, screen.frame.minX), screen.frame.maxX - size.width)
                origin.y = min(max(origin.y, screen.frame.minY), screen.frame.maxY - size.height)
                placing = true
                panel.setFrameOrigin(origin)
                placing = false
                return
            }
        }
        placeBesidePrompter()
    }

    func resetPosition() {
        UserDefaults.standard.removeObject(forKey: Self.originKey)
        UserDefaults.standard.removeObject(forKey: Self.heightKey)
        placeBesidePrompter()
    }

    /// Ao lado do prompter (direita ou esquerda), alinhado pelo topo, dentro da tela.
    private func placeBesidePrompter() {
        let prompter = prompterFrame()
        let size = panel.frame.size
        let screen = NSScreen.screens.first { $0.frame.intersects(prompter) } ?? NSScreen.main
        var x = viewModel.sidePanelOnLeft ? prompter.minX - size.width - 8 : prompter.maxX + 8
        var y = prompter.maxY - size.height
        if let visible = screen?.visibleFrame {
            x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
            y = min(max(y, visible.minY + 8), visible.maxY - size.height - 4)
        }
        placing = true
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        placing = false
    }
}

/// Clicar nos botões não tira o foco do app em uso (PowerPoint, Keynote, a reunião).
private final class NonKeyPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Conteúdo

/// Os quatro comandos de linha (subir/descer 1 e 5), o microfone que grava a pergunta e o
/// balão que alterna roteiro ⇄ respostas, sem texto. O painel se arrasta
/// pelo fundo (as bordas e os vãos entre os botões); duplo clique no fundo devolve para o lado do
/// prompter. Trocar de lado e ocultar ficam nas Ajustes, no menu e na barra de ferramentas.
struct SidePanelView: View {
    @ObservedObject var viewModel: PrompterViewModel
    let onResetPosition: () -> Void

    var body: some View {
        VStack(spacing: 4) {
        // Alça: arrastar move o painel; duplo clique devolve para o lado do prompter.
        PanelDragHandle(onDoubleClick: onResetPosition, drawsGrabber: true)
            .frame(width: 77, height: 10)
            .help("Arraste para mover. Duplo clique: volta para o lado do prompter.")
        Grid(horizontalSpacing: 5, verticalSpacing: 5) {
            GridRow {
                PanelButton("chevron.up", "Subir 1 linha (↑)", repeats: true) { viewModel.moveLines(-1) }
                PanelButton("chevron.down", "Descer 1 linha (↓)", repeats: true) { viewModel.moveLines(1) }
            }
            GridRow {
                PanelButton("chevron.up.2", "Subir 5 linhas (⇧↑)", repeats: true) { viewModel.moveLines(-5) }
                PanelButton("chevron.down.2", "Descer 5 linhas (⇧↓)", repeats: true) { viewModel.moveLines(5) }
            }
            GridRow {
                QuestionButton(viewModel: viewModel, recorder: viewModel.questionRecorder,
                               meeting: viewModel.meeting)
                PanelButton(viewModel.answerMode ? "doc.plaintext" : "text.bubble",
                            viewModel.answerMode ? "Voltar ao roteiro, onde estava (R)"
                                                 : "Mostrar as respostas do Claude no prompter (R)",
                            active: viewModel.answerMode) { viewModel.toggleAnswerMode() }
            }
        }
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .background(
            PanelDragHandle(onDoubleClick: onResetPosition)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.ultraThinMaterial)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .help("Arraste pelo fundo para mover. Duplo clique: volta para o lado do prompter.")
        )
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }
}

/// Gravar a pergunta: cinza pronto, vermelho pulsando gravando (com o nível do áudio), azul
/// enquanto o Claude responde, amarelo esperando confirmação, laranja com problema (clicar abre os
/// Ajustes certos). "Seguir minha fala" fica na barra, no menu e nos atalhos.
struct QuestionButton: View {
    @ObservedObject var viewModel: PrompterViewModel
    @ObservedObject var recorder: QuestionRecorder
    @ObservedObject var meeting: MeetingAssistant
    var size: CGFloat = 36
    @State private var pressed = false
    @State private var blink = false

    private var state: PrompterViewModel.QuestionButtonState { viewModel.questionButtonState }

    private var color: Color {
        switch state {
        case .ready: return Color.primary.opacity(0.6)
        case .recording: return .red
        case .confirming: return .yellow
        case .answering: return .blue
        case .problem: return .orange
        }
    }

    private var symbol: String {
        switch state {
        case .ready: return "mic.fill"
        case .recording: return recorder.phase == .starting ? "mic.fill" : "waveform"
        case .confirming: return "checkmark.bubble.fill"
        case .answering: return "ellipsis.bubble.fill"
        case .problem: return "exclamationmark.triangle.fill"
        }
    }

    var body: some View {
        let level = state == .recording ? CGFloat(recorder.level) : 0
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(pressed ? 0.28 : 0.08))
            switch state {
            case .recording:
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.red.opacity((blink ? 0.22 : 0.12) + 0.35 * level))
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.red.opacity(0.5 + 0.5 * level), lineWidth: 1.5 + 2.5 * level)
            case .answering:
                RoundedRectangle(cornerRadius: 8).fill(Color.blue.opacity(0.22))
            case .confirming:
                RoundedRectangle(cornerRadius: 8).fill(Color.yellow.opacity(0.18))
            case .problem:
                RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.2))
            case .ready:
                EmptyView()
            }
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(color)
                .scaleEffect(1 + 0.18 * level)
                .opacity(recorder.phase == .starting ? 0.6 : 1)
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.12), value: level)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in pressed = true }
                .onEnded { _ in
                    pressed = false
                    viewModel.questionButtonTapped()
                }
        )
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            if state == .recording { blink.toggle() } else if blink { blink = false }
        }
        .help(viewModel.questionButtonHelp)
        .accessibilityLabel("Gravar a pergunta")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { viewModel.questionButtonTapped() }
    }
}

/// Botão grande do painel. Com `repeats`, segurar repete a ação (depois de 0,4 s, a cada 0,12 s).
private struct PanelButton: View {
    let systemImage: String
    let help: String
    var label: String? = nil
    var repeats = false
    var active = false
    var wide = false
    var small = false
    let action: () -> Void

    @State private var pressed = false
    @State private var timer: Timer?
    @Environment(\.isEnabled) private var isEnabled

    init(_ systemImage: String, _ help: String, label: String? = nil, repeats: Bool = false,
         active: Bool = false, wide: Bool = false, small: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.help = help
        self.label = label
        self.repeats = repeats
        self.active = active
        self.wide = wide
        self.small = small
        self.action = action
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: small ? 12 : 16, weight: .semibold))
            if let label {
                Text(label).font(.system(size: 12, weight: .bold, design: .monospaced))
            }
        }
        .frame(width: wide ? 76 : 36, height: small ? 26 : 36)
        .foregroundStyle(active ? Color.accentColor : Color.primary)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(pressed ? 0.28 : (active ? 0.16 : 0.08)))
        )
        .opacity(isEnabled ? 1 : 0.35)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard isEnabled, !pressed else { return }
                    pressed = true
                    action()
                    guard repeats else { return }
                    timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in
                        timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { _ in action() }
                    }
                }
                .onEnded { _ in
                    pressed = false
                    timer?.invalidate()
                    timer = nil
                }
        )
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

/// Fundo do painel: arrastar move o painel, duplo clique devolve para o lado do prompter.
private struct PanelDragHandle: NSViewRepresentable {
    let onDoubleClick: () -> Void
    var drawsGrabber = false

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.onDoubleClick = onDoubleClick
        view.drawsGrabber = drawsGrabber
        return view
    }

    func updateNSView(_ nsView: HandleView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }

    final class HandleView: NSView {
        var onDoubleClick: (() -> Void)?
        var drawsGrabber = false

        override func draw(_ dirtyRect: NSRect) {
            guard drawsGrabber else { return }
            NSColor.white.withAlphaComponent(0.45).setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.midX - 16, y: bounds.midY - 2, width: 32, height: 4),
                         xRadius: 2, yRadius: 2).fill()
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
