import SwiftUI

struct PrompterView: View {
    @ObservedObject var viewModel: PrompterViewModel

    // Measure content height to stop appropriately
    @State private var contentHeight: CGFloat = 0

    // Tracks whether we paused due to hover and what the previous play state was
    @State private var wasPlayingBeforeHover: Bool = false
    @State private var isHovering: Bool = false

    var body: some View {
        ScrollablePrompterView(
            viewModel: viewModel,
            contentHeight: $contentHeight,
            isHovering: $isHovering,
            wasPlayingBeforeHover: $wasPlayingBeforeHover
        )
    }
}

// MARK: Scrollable Prompter View with NSView for scroll events
struct ScrollablePrompterView: NSViewRepresentable {
    @ObservedObject var viewModel: PrompterViewModel
    @Binding var contentHeight: CGFloat
    @Binding var isHovering: Bool
    @Binding var wasPlayingBeforeHover: Bool

    func makeNSView(context: Context) -> PrompterHostingView {
        let hostingView = PrompterHostingView(
            viewModel: viewModel,
            contentHeight: $contentHeight,
            isHovering: $isHovering,
            wasPlayingBeforeHover: $wasPlayingBeforeHover
        )
        return hostingView
    }

    func updateNSView(_ nsView: PrompterHostingView, context: Context) {
        nsView.updateContent()
    }
}

// MARK: - Custom NSView to handle scroll events
class PrompterHostingView: NSView {
    private let viewModel: PrompterViewModel
    private var hostingView: NSHostingView<PrompterContentView>!
    private var trackingArea: NSTrackingArea?
    @Binding var contentHeight: CGFloat
    @Binding var isHovering: Bool
    @Binding var wasPlayingBeforeHover: Bool

    init(viewModel: PrompterViewModel,
         contentHeight: Binding<CGFloat>,
         isHovering: Binding<Bool>,
         wasPlayingBeforeHover: Binding<Bool>) {
        self.viewModel = viewModel
        self._contentHeight = contentHeight
        self._isHovering = isHovering
        self._wasPlayingBeforeHover = wasPlayingBeforeHover
        super.init(frame: .zero)

        let contentView = PrompterContentView(
            viewModel: viewModel,
            scroll: viewModel.scrollPosition,
            contentHeight: contentHeight
        )
        hostingView = NSHostingView(rootView: contentView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)

        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateContent() {
        let contentView = PrompterContentView(
            viewModel: viewModel,
            scroll: viewModel.scrollPosition,
            contentHeight: $contentHeight
        )
        hostingView.rootView = contentView
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()

        if let trackingArea = trackingArea {
            removeTrackingArea(trackingArea)
        }

        let options: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .activeAlways,
            .inVisibleRect
        ]

        trackingArea = NSTrackingArea(
            rect: bounds,
            options: options,
            owner: self,
            userInfo: nil
        )

        if let trackingArea = trackingArea {
            addTrackingArea(trackingArea)
        }
    }

    /// O mouse está sobre o prompter (independe de "pausar ao passar o mouse").
    private var mouseInside = false

    override func mouseEntered(with event: NSEvent) {
        mouseInside = true
        handleHoverChange(hovering: true)
    }

    override func mouseExited(with event: NSEvent) {
        mouseInside = false
        handleHoverChange(hovering: false)
    }

    override func scrollWheel(with event: NSEvent) {
        // Só rola com o mouse sobre o prompter (o evento pode chegar de um gesto que começou fora).
        let point = convert(event.locationInWindow, from: nil)
        guard mouseInside || bounds.contains(point) else { return }
        // Fim da inércia do trackpad: ignora, para não continuar andando depois de soltar.
        if event.momentumPhase == .ended || event.momentumPhase == .cancelled { return }
        viewModel.handleScrollWheel(deltaY: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
    }

    private func handleHoverChange(hovering: Bool) {
        guard viewModel.pauseOnHover else {
            isHovering = false
            wasPlayingBeforeHover = false
            return
        }

        if hovering {
            isHovering = true
            wasPlayingBeforeHover = viewModel.isPlaying
            if viewModel.isPlaying {
                viewModel.pause()
            }
        } else {
            if isHovering, wasPlayingBeforeHover {
                viewModel.play()
            }
            isHovering = false
            wasPlayingBeforeHover = false
        }
    }
}

// MARK: - Content View (SwiftUI)
struct PrompterContentView: View {
    @ObservedObject var viewModel: PrompterViewModel
    /// Redesenha o texto a cada quadro da rolagem.
    @ObservedObject var scroll: ScrollPosition
    @Binding var contentHeight: CGFloat
    @State private var showControls = false

    var body: some View {
        ZStack {
            viewModel.prompterTheme.backgroundColor.opacity(viewModel.opacity)
            // Texto do roteiro, diagramado e posicionado pelo view model (ScriptLayout.swift).
            ScriptViewport(viewModel: viewModel, offset: scroll.offset)
                .allowsHitTesting(false)

            // Fade overlays
            VStack(spacing: 0) {
                // Faixa da câmera (e a borda acima da tela): fundo opaco, para nenhum texto ficar
                // atrás dela nem aparecer pelos lados; o degradê começa logo abaixo.
                viewModel.prompterTheme.backgroundColor
                    .frame(height: viewModel.topClearance)
                    .allowsHitTesting(false)
                if viewModel.enableTopFade && !viewModel.answerMode {
                    LinearGradient(
                        gradient: Gradient(colors: [viewModel.prompterTheme.fadeColor, .clear]),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: viewModel.effectiveTopFadeHeight)
                    .allowsHitTesting(false)
                }

                Spacer()

                if viewModel.enableBottomFade {
                    LinearGradient(
                        gradient: Gradient(colors: [.clear, viewModel.prompterTheme.fadeColor]),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: viewModel.bottomFadeHeight)
                    .allowsHitTesting(false)
                }
            }

            // Progress bar on the right side
            if viewModel.showProgressBar {
                HStack {
                    Spacer()
                    ProgressBarView(
                        currentOffset: viewModel.offset,
                        totalHeight: viewModel.maxOffset,
                        theme: viewModel.prompterTheme,
                        topInset: max(0, viewModel.topClearance - 8)
                    )
                }
            }

            // Modo Respostas: qual resposta (‹ 1/3 ›) e volta ao roteiro.
            if viewModel.answerMode {
                AnswerHeaderView(viewModel: viewModel, meeting: viewModel.meeting)
            }

            // Hover controls overlay
            if showControls && viewModel.showHoverControls {
                VStack {
                    Spacer()

                    HStack(spacing: 8) {
                        // Play
                        if viewModel.voiceActivation || viewModel.followSpeech {
                            Button(action: {
                                openSettingsWindow() // TODO: open voice settings
                            }) {
                                Image(systemName: "microphone.circle.fill")
                                    .font(.system(size: 22))
                                    .foregroundColor(.orange)
                                    .shadow(color: .black.opacity(0.5), radius: 4, x: 0, y: 2)
                            }
                            .disabled(true)
                            .buttonStyle(.plain)
                        } else {
                            Button(action: {
                                if viewModel.isPlaying {
                                    viewModel.pause()
                                } else {
                                    viewModel.play()
                                }
                            }) {
                                Image(systemName: viewModel.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                    .font(.system(size: 22))
                                    .foregroundColor(.white)
                                    .shadow(color: .black.opacity(0.5), radius: 4, x: 0, y: 2)
                            }
                            .buttonStyle(.plain)
                        }
                        // SCroll back
                        Button(action: {
                            viewModel.scrollBack()
                        }) {
                            Image(systemName: "backward.circle.fill")
                                .font(.system(size: 22))
                                .foregroundColor(.white)
                                .shadow(color: .black.opacity(0.5), radius: 4, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .help("Scroll back a few lines")

                        // Settings
                        Button(action: {
                            openSettingsWindow()
                        }) {
                            Image(systemName: "gearshape.circle.fill")
                                .font(.system(size: 22))
                                .foregroundColor(.white)
                                .shadow(color: .black.opacity(0.5), radius: 4, x: 0, y: 2)
                        }
                        .buttonStyle(.plain)
                        .help("Open Settings")
                    }
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.black.opacity(0.6))
                            .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 4)
                    )
                    .padding(.bottom, 2)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                .animation(.easeInOut(duration: 0.2), value: showControls)
            }
        }
//        .opacity(viewModel.opacity) TODO: it would be better to control background and text opacity separatly, or just background opacity
        .ignoresSafeArea()
        .onHover { hovering in
            withAnimation {
                showControls = hovering
            }
        }
    }

    private func openSettingsWindow() {
        // Activate the app
        NSApp.activate(ignoringOtherApps: true)

        // Try to find existing settings window first
        for window in NSApp.windows {
            if window.title == "NotchPrompter" {
                window.makeKeyAndOrderFront(nil)
                return
            }
        }

        // Simulate the Command+, keyboard shortcut which opens Settings
        let keyDown = NSEvent.keyEvent(
            with: .keyDown,
            location: NSPoint.zero,
            modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: ",",
            charactersIgnoringModifiers: ",",
            isARepeat: false,
            keyCode: 43 // Key code for comma
        )

        if let event = keyDown {
            NSApp.postEvent(event, atStart: true)
        }
    }
}

// MARK: - Cabeçalho do modo Respostas
struct AnswerHeaderView: View {
    @ObservedObject var viewModel: PrompterViewModel
    @ObservedObject var meeting: MeetingAssistant

    var body: some View {
        let count = meeting.answers.count
        let index = min(viewModel.answerIndex, max(count - 1, 0))
        VStack {
            HStack(spacing: 2) {
                Text(viewModel.shownQuestion.isEmpty ? "Respostas" : viewModel.shownQuestion)
                    .font(.system(size: max(9, viewModel.fontSize * 0.75), weight: .medium, design: viewModel.fontDesign).italic())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(viewModel.questionRecorder.isActive ? Color.red : Color.primary)
                    .opacity(viewModel.questionRecorder.isActive ? 1 : 0.75)
                    .help(viewModel.shownQuestion)
                Spacer(minLength: 4)
                if count > 1, !viewModel.questionRecorder.isActive {
                    button("chevron.left", help: "Resposta anterior (mais antiga)") { viewModel.showOlderAnswer(1) }
                        .disabled(index >= count - 1)
                    Text("\(count - index)/\(count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    button("chevron.right", help: "Resposta seguinte (mais nova)") { viewModel.showOlderAnswer(-1) }
                        .disabled(index == 0)
                }
                if let answer = viewModel.shownAnswer, answer.warning != nil, !answer.isStreaming,
                   viewModel.questionRecorder.phase == .idle {
                    button("arrow.clockwise", help: "Tentar de novo a mesma pergunta") { meeting.retry(answer) }
                }
                if viewModel.shownAnswer?.isStreaming == true {
                    ProgressView().controlSize(.mini).padding(.horizontal, 2)
                }
                button("doc.plaintext", help: "Voltar ao roteiro, onde estava (R)") { viewModel.showScript() }
            }
            .padding(.leading, 12)
            .padding(.trailing, 14)
            .frame(height: PrompterViewModel.answerHeaderHeight)
            .foregroundStyle(viewModel.prompterTheme.textColor.opacity(0.85))
            // A faixa da câmera fica acima do cabeçalho; o fundo opaco cobre as duas, para o texto
            // que rola para cima sumir ali e não aparecer pelos lados da câmera.
            .padding(.top, viewModel.topClearance)
            .background(viewModel.prompterTheme.backgroundColor)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func button(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Progress bar
struct ProgressBarView: View {
    let currentOffset: CGFloat
    let totalHeight: CGFloat
    let theme: PrompterTheme
    var topInset: CGFloat = 0

    private var progress: Double {
        guard totalHeight > 0 else { return 0 }
        return min(max(Double(currentOffset / totalHeight), 0), 1.0)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.textColor.opacity(0.15))
                    .frame(width: 4)
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.textColor.opacity(0.6))
                    .frame(width: 4, height: geo.size.height * progress)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: 4)
        .padding(.trailing, 6)
        .padding(.bottom, 8)
        .padding(.vertical, 8)
        .padding(.top, topInset)
        .allowsHitTesting(false)
    }
}
