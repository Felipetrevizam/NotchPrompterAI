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
            let origin = NSPointFromString(saved)
            let frame = NSRect(origin: origin, size: panel.frame.size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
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

struct SidePanelView: View {
    @ObservedObject var viewModel: PrompterViewModel
    let onResetPosition: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            PanelDragHandle(onDoubleClick: onResetPosition)
                .frame(width: 60, height: 12)
                .help("Arraste para mover. Duplo clique: volta para o lado do prompter.")

            row {
                PanelButton("chevron.up", "Subir 1 linha (↑)", repeats: true) { viewModel.moveLines(-1) }
                PanelButton("chevron.down", "Descer 1 linha (↓)", repeats: true) { viewModel.moveLines(1) }
            }
            row {
                PanelButton("chevron.up.2", "Subir 5 linhas (⇧↑)", repeats: true) { viewModel.moveLines(-5) }
                PanelButton("chevron.down.2", "Descer 5 linhas (⇧↓)", repeats: true) { viewModel.moveLines(5) }
            }
            row {
                PanelButton("arrow.up.to.line", "Parágrafo anterior (⌥↑)", repeats: true) { viewModel.moveParagraph(forward: false) }
                PanelButton("arrow.down.to.line", "Próximo parágrafo (⌥↓)", repeats: true) { viewModel.moveParagraph(forward: true) }
            }
            row {
                PanelButton("backward.frame.fill", "Slide anterior ([)") { _ = viewModel.goToPreviousSlide() }
                PanelButton("forward.frame.fill", "Próximo slide (])") { _ = viewModel.goToNextSlide() }
            }
            row {
                PanelButton("backward.end.fill", "Voltar ao início (Home ou 0)") { viewModel.goToTop() }
                PanelButton(viewModel.isPlaying ? "pause.fill" : "play.fill",
                            viewModel.followSpeech ? "Desligue \"Seguir minha fala\" para rolar por tempo"
                                                   : (viewModel.isPlaying ? "Pausar (espaço)" : "Rolar (espaço)"),
                            active: viewModel.isPlaying) { viewModel.togglePlayPause() }
                    .disabled(viewModel.followSpeech)
            }

            Divider().frame(width: 64)

            PanelButton(viewModel.showAnnotations ? "text.bubble.fill" : "text.bubble",
                        viewModel.showAnnotations ? "Esconder os [comentários] (C)" : "Mostrar os [comentários] (C)",
                        label: "[ ]", active: viewModel.showAnnotations, wide: true) {
                viewModel.showAnnotations.toggle()
            }
            row {
                PanelButton("textformat.size.smaller", "Diminuir a fonte (−)", repeats: true) { viewModel.decreaseFont() }
                PanelButton("textformat.size.larger", "Aumentar a fonte (=)", repeats: true) { viewModel.increaseFont() }
            }
            row {
                PanelButton("tortoise.fill", "Velocidade − (\(Int(viewModel.speed)) pt/s)", repeats: true) { viewModel.decreaseSpeedStep() }
                PanelButton("hare.fill", "Velocidade + (\(Int(viewModel.speed)) pt/s)", repeats: true) { viewModel.increaseSpeedStep() }
            }
            row {
                PanelButton("rectangle.compress.vertical", "Prompter mais baixo (\(Int(viewModel.prompterHeight)) px)", repeats: true) { viewModel.decreasePrompterHeight() }
                PanelButton("rectangle.expand.vertical", "Prompter mais alto (\(Int(viewModel.prompterHeight)) px)", repeats: true) { viewModel.increasePrompterHeight() }
            }

            Divider().frame(width: 64)

            row {
                PanelButton("arrow.left.arrow.right", "Trocar o painel de lado", small: true) { viewModel.sidePanelOnLeft.toggle() }
                PanelButton("xmark", "Ocultar o painel (volte a mostrar pela barra ou pelo menu)", small: true) { viewModel.showSidePanel = false }
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
        )
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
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
        .frame(width: wide ? 76 : 35, height: small ? 26 : 35)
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

/// Alça para arrastar o painel sem borda.
private struct PanelDragHandle: NSViewRepresentable {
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
            NSBezierPath(roundedRect: NSRect(x: bounds.midX - 14, y: bounds.midY - 2, width: 28, height: 4),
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
