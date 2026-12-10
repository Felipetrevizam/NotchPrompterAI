import Foundation
import Combine
import CoreVideo
import AVFoundation
import Accelerate
import SwiftUI
import HotKey
import PrompterCore

final class PrompterViewModel: ObservableObject {

    // MARK: User settings
    @Published var text: String = """
    This is a scrolling text test for NotchPrompter for macOS.
    The purpose of this demo is to check speed, readability, and smoothness. [pause]
    Adjust the font size, scroll speed, and window opacity to your preference.
    Keep your eyes on the notch and follow the moving line.

    Good morning everyone. [smile] Today I want to share a few key points about our upcoming product launch.
    First, we focused on reducing complexity and delivering a clean, intuitive user experience.
    Second, we significantly improved performance, ensuring that the application runs smoothly even under heavy load. [gesture to screen]
    Finally, we are excited to begin our rollout strategy and gather feedback from early adopters.
    Thank you for your time, and let's begin. [nod]

    You are capable of more than you think.
    Every step forward, no matter how small, builds momentum.
    Stay focused, stay consistent, and trust the process. [pause]
    Progress is progress, even if no one else sees it.
    Keep going — your future self will thank you.

    In the rapidly evolving world of technology, the ability to adapt and learn quickly has become more important than ever.
    Teams and individuals who embrace experimentation, curiosity, and continuous improvement tend to outperform those who rely on rigid structures and outdated processes.
    Innovation rarely comes from doing the same thing repeatedly. [emphasize] Instead, it thrives in environments where people feel safe to explore new ideas, challenge assumptions, and iterate rapidly.
    As we move into the next phase of development, our focus should remain on collaboration, communication, and execution.
    By aligning our goals and maintaining a clear vision, we can build products that not only solve real problems but also inspire and empower the people who use them.
    Let’s continue pushing boundaries and striving for excellence.
    """
    @Published var isPlaying: Bool = false
    /// Posição da rolagem. Fica num objeto à parte porque muda a cada quadro: assim só o texto
    /// do prompter é redesenhado, e não as Ajustes, a barra, o painel e o menu (que observam o view model).
    let scrollPosition = ScrollPosition()
    var offset: CGFloat {
        get { scrollPosition.offset }
        set { scrollPosition.offset = newValue }
    }
    @Published var speed: Double = 12.0
    @Published var fontSize: Double = 10.0
    @Published var lineHeight: Double = 8.0
    @Published var pauseOnHover: Bool = true
    @Published var prompterWidth: CGFloat = 184
    @Published var prompterHeight: CGFloat = 150
    @Published var voiceActivation: Bool = false
    @Published var autoGain: Bool = false
    @Published var isPrompterVisible: Bool = true
    @Published var fontDesign: Font.Design = .monospaced
    @Published var selectedScreenIndex: Int = 0
    @Published var enableTopFade: Bool = true
    @Published var enableBottomFade: Bool = true
    @Published var topFadeHeight: Double = 40.0
    @Published var bottomFadeHeight: Double = 40.0
    @Published var showHoverControls: Bool = true
    @Published var hideFromScreenRecording: Bool = true
    @Published var prompterTheme: PrompterTheme = .dark
    @Published var horizontalAlignment: PrompterHorizontalAlignment = .center
    @Published var textAlignment: PrompterTextAlignment = .center
    @Published var showProgressBar: Bool = true
    @Published var enableGlobalKeyboardShortcuts: Bool = false
    @Published var speedIncrement: Double = 2.0
    @Published var manualScrollAmount: Double = 50.0
    @Published var opacity: Double = 1.0
    /// Mostrar os comentários entre colchetes ([Slide N], [pausa], [notas]). Desligado: só o texto a ler.
    @Published var showAnnotations: Bool = UserDefaults.standard.object(forKey: "PrompterShowAnnotations") as? Bool ?? true
    /// Sensibilidade da roda do mouse/trackpad (1 = uma linha por clique da roda).
    @Published var scrollSensitivity: Double = {
        let v = UserDefaults.standard.double(forKey: "PrompterScrollSensitivity")
        return v == 0 ? 1.0 : v
    }()
    /// Painel lateral de navegação, ao lado do prompter.
    @Published var showSidePanel: Bool = UserDefaults.standard.object(forKey: "PrompterShowSidePanel") as? Bool ?? true
    @Published var sidePanelOnLeft: Bool = UserDefaults.standard.bool(forKey: "PrompterSidePanelOnLeft")

    // MARK: Rolagem e diagramação (PrompterNavigation.swift)
    let scriptLayout = ScriptLayout()
    /// Diagramação das respostas do Claude (modo Respostas, AnswerMode.swift).
    let answerLayout = ScriptLayout()
    /// Altura do topo do prompter que não aparece (câmera do MacBook e a borda acima da tela),
    /// medida pela janela na tela atual (PrompterWindow). Fonte única do espaço do topo.
    @Published var cameraHiddenHeight: CGFloat = 4
    /// Largura da câmera na tela do prompter (0 sem câmera), para o status.
    @Published var cameraWidth: CGFloat = 0
    /// O prompter mostra as respostas do Claude no lugar do roteiro.
    @Published var answerMode = false
    /// Resposta mostrada (0 = a mais recente).
    @Published var answerIndex = 0
    /// Posição do roteiro guardada ao abrir as respostas.
    var savedScriptOffset: CGFloat?
    var lastSeenAnswerID: UUID?
    var viewportWidth: CGFloat = 0
    var viewportHeight: CGFloat = 0
    /// Fim da animação de rolagem em curso.
    var scrollTarget: CGFloat?
    /// Offset a aplicar no próximo quadro (depois de uma nova diagramação).
    var pendingOffset: CGFloat?
    /// Até quando o "Seguir minha fala" espera, depois de uma rolagem manual.
    var followHoldUntil: CFTimeInterval?
    var paragraphCache: (script: String, starts: [Int])?
    /// Roteiro com que o alinhador foi montado.
    var alignerScript = ""
    private var lastFrame: CFTimeInterval?

    // MARK: Seguir a fala
    /// Nome da reunião/apresentação do roteiro atual (definido pelo MCP ou pela importação).
    @Published var scriptTitle: String = UserDefaults.standard.string(forKey: "PrompterScriptTitle") ?? ""
    /// Barra de ferramentas flutuante abaixo do prompter.
    @Published var showToolbar: Bool = UserDefaults.standard.object(forKey: "PrompterShowToolbar") as? Bool ?? true
    /// Nível do microfone (0…1) enquanto "Seguir minha fala" está ligado.
    @Published var micLevel: Float = 0
    /// Sincronizar com o slide aberto no PowerPoint/Keynote.
    @Published var slideSyncEnabled: Bool = UserDefaults.standard.object(forKey: "PrompterSlideSync") as? Bool ?? false
    /// Última leitura ("PowerPoint · slide 4/12").
    @Published var slideReading: SlideSync.Reading?
    /// Aviso da sincronização (permissão, contagem diferente, nenhuma apresentação aberta).
    @Published var slideSyncWarning: String = ""
    let slideSync = SlideSyncController()
    private var saveScheduled = false
    @Published var importStatus: String = ""
    @Published var isImporting = false
    @Published var followSpeech: Bool = false
    @Published var speechLocale: String = "pt-BR"
    /// Quantos caracteres do roteiro já foram lidos (para esmaecer e posicionar).
    @Published var readCharacterCount: Int = 0
    @Published var followStatus: String = ""
    /// Problema que impede seguir a fala (mostrado com botão para os Ajustes).
    @Published var followIssue: TranscriberIssue?
    /// Últimas palavras reconhecidas do microfone.
    @Published var lastHeard: String = ""
    /// Palavras ouvidas desde o último avanço do cursor (para avisar quando nada bate).
    @Published var wordsSinceAdvance: Int = 0
    var aligner = SpeechAligner(script: "")
    var carryWords: [String] = []
    let micTranscriber = LiveTranscriber()
    let micSource = MicrophoneSource()
    /// Gravar a pergunta da plateia/reunião (QuestionCapture.swift).
    let questionRecorder = QuestionRecorder()
    /// "Seguir minha fala" foi pausado para gravar a pergunta e volta depois.
    var followPausedForQuestion = false
    /// A gravação da pergunta abriu o modo Respostas (volta ao roteiro se nada for ouvido).
    var answerModeOpenedForQuestion = false

    // MARK: Reunião
    let meeting = MeetingAssistant()

    /// Altura do conteúdo do prompter (margem de cima + texto + margem de baixo), da diagramação.
    var contentHeight: CGFloat = 0
    /// Momento da última detecção de voz (ativação por voz).
    private var lastVoiceDetected: CFTimeInterval = 0
    private let voiceHoldSeconds: CFTimeInterval = 0.6

    var backScrollAmount: Double = 20.0 // pixels to scroll back


    private var timerCancellable: AnyCancellable?
    private var lastTick: CFTimeInterval?
    private var cancellables: Set<AnyCancellable> = []
    var cancellablesForFollowing: Set<AnyCancellable> = []

    /// ⌃⌥Q: começa/termina a gravação da pergunta, mesmo com o PowerPoint ou a reunião em foco.
    private func registerQuestionHotKey() {
        guard !ProcessInfo.processInfo.arguments.contains("--no-question-hotkey") else { return }
        questionHotKey = HotKey(key: .q, modifiers: [.control, .option])
        questionHotKey?.keyDownHandler = { [weak self] in self?.questionButtonTapped() }
    }

    // MARK: Global keyboard shortcuts
    private var playPauseHotKey: HotKey?
    private var showHideHotKey: HotKey?
    private var increaseSpeedHotKey: HotKey?
    private var decreaseSpeedHotKey: HotKey?
    private var scrollUpHotKey: HotKey?
    private var scrollDownHotKey: HotKey?
    /// ⌃⌥Q (gravar a pergunta) fica sempre ligado: é o comando principal na hora das perguntas.
    private var questionHotKey: HotKey?
    private var extraHotKeys: [HotKey] = []

    var audioMonitor: AudioMonitor?
    @Published var showMicrophoneAlert: Bool = false
    @Published var audioThreshold: Float = 0.01
    @Published var targetLevel: Double = 0.05  // default 5%


    // MARK: UserDefaults keys
    private enum Keys {
        static let text = "PrompterText"
        static let speed = "PrompterSpeed"
        static let fontSize = "PrompterFontSize"
        static let lineHeight = "PrompterLineHeight"
        static let pauseOnHover = "PrompterPauseOnHover"
        static let prompterWidth = "PrompterWidth"
        static let prompterHeight = "PrompterHeight"
        static let voiceActivation = "VoiceActivation"
        static let audioThreshold = "AudioThreshold"
        static let fontDesign = "FontDesign"
        static let selectedScreenIndex = "SelectedScreenIndex"
        static let opacity = "PrompterOpacity"
        static let speechLocale = "SpeechLocale"
        static let enableTopFade = "EnableTopFade"
        static let enableBottomFade = "EnableBottomFade"
        static let topFadeHeight = "TopFadeHeight"
        static let bottomFadeHeight = "BottomFadeHeight"
        static let showHoverControls = "ShowHoverControls"
        static let hideFromScreenRecording = "HideFromScreenRecording"
        static let prompterTheme = "PrompterTheme"
        static let horizontalAlignment = "HorizontalAlignment"
        static let textAlignment = "TextAlignment"
        static let showProgressBar = "ShowProgressBar"
        static let enableGlobalKeyboardShortcuts = "EnableGlobalKeyboardShortcuts"
        static let speedIncrement = "SpeedIncrement"
        static let manualScrollAmount = "ManualScrollAmount"
    }

    // MARK: Init
    init() {
        loadSettings()
        observeSettingsChanges()
        timerCancellable = CADisplayLinkPublisher()
            .sink { [weak self] timestamp in
                self?.tick(current: timestamp)
            }
        $voiceActivation
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self = self else { return }
                if enabled {
                    self.requestMicrophoneAccessAndStart()
                } else {
                    self.audioMonitor?.stopMonitoring()
                }
            }
            .store(in: &cancellables)

        setUpSpeechFollowing()
        setUpAnswerMode()
        // A faixa da câmera mudou (outra tela, outra altura): rediagrama com o novo espaço do topo.
        $cameraHiddenHeight.removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.scriptLayout.invalidateGeometry()
                    self?.answerLayout.invalidateGeometry()
                }
            }
            .store(in: &cancellables)
        setUpQuestionCapture()
        registerQuestionHotKey()

        $scriptTitle.dropFirst().sink { UserDefaults.standard.set($0, forKey: "PrompterScriptTitle") }.store(in: &cancellables)
        // Roteiro novo: a próxima leitura do slide salta de novo, mesmo sem o slide mudar.
        $text.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.slideReading = nil }
        }.store(in: &cancellables)
        $slideSyncEnabled.removeDuplicates().sink { [weak self] enabled in
            UserDefaults.standard.set(enabled, forKey: "PrompterSlideSync")
            DispatchQueue.main.async { self?.updateSlideSync() }
        }.store(in: &cancellables)
        $showToolbar.dropFirst().sink { UserDefaults.standard.set($0, forKey: "PrompterShowToolbar") }.store(in: &cancellables)
        $showAnnotations.dropFirst().sink { UserDefaults.standard.set($0, forKey: "PrompterShowAnnotations") }.store(in: &cancellables)
        $scrollSensitivity.dropFirst().sink { UserDefaults.standard.set($0, forKey: "PrompterScrollSensitivity") }.store(in: &cancellables)
        $showSidePanel.dropFirst().sink { UserDefaults.standard.set($0, forKey: "PrompterShowSidePanel") }.store(in: &cancellables)
        $sidePanelOnLeft.dropFirst().sink { UserDefaults.standard.set($0, forKey: "PrompterSidePanelOnLeft") }.store(in: &cancellables)
        // Roteiro novo: volta ao começo.
        $text.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.scrollTarget = nil
                self?.pendingOffset = nil
                self?.offset = 0
            }
        }.store(in: &cancellables)

        $enableGlobalKeyboardShortcuts
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self = self else { return }
                if enabled {
                    print("Global shortcuts enabled")
                    self.registerGlobalKeyboardShortcuts()
                } else {
                    print("Global shortcuts disabled")
                    self.unregisterGlobalKeyboardShortcuts()
                }
            }
            .store(in: &cancellables)
    }

    private func requestMicrophoneAccessAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            monitorAudio()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.monitorAudio()

                    } else {
                        self?.voiceActivation = false
                        self?.showMicrophoneAlert = true
                    }
                }
            }
        case .denied, .restricted:
            DispatchQueue.main.async {
                self.voiceActivation = false
                self.showMicrophoneAlert = true
            }
        @unknown default:
            break
        }
    }


    private var audioLevelCancellable: AnyCancellable?

    func monitorAudio(){
        if(audioMonitor == nil){
            audioMonitor = AudioMonitor()
        }

        audioLevelCancellable = audioMonitor!.$rmsLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] rmsLevel in
                guard let self = self else { return }
                let detected = rmsLevel > self.audioThreshold
//                print("Audio monitor - activation: \(detected) rms: \(rmsLevel) threshold: \(self.audioThreshold)")
                if detected {
                    self.lastVoiceDetected = CFAbsoluteTimeGetCurrent()
                }
                self.objectWillChange.send() // atualiza o medidor de nível na aba Voice
            }

        audioMonitor!.startMonitoring()
    }


    // MARK: Play/Pause
    func play() {
        lastTick = nil
        isPlaying = true
    }

    func pause() {
        isPlaying = false
        lastTick = nil
    }

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    func reset() {
        isPlaying = false
        lastTick = nil
        scrollTarget = nil
        pendingOffset = nil
        offset = 0
        resetSpeechPosition()
    }

    func scrollBack() {
        moveLines(-2)
    }

    // MARK: Manual Scroll Control
    func scrollUp() {
        moveLines(-1)
    }

    func scrollDown() {
        moveLines(1)
    }

    // MARK: Speed Control
    func increaseSpeed() {
        speed = min(40, speed + speedIncrement)
    }

    func decreaseSpeed() {
        speed = max(1, speed - speedIncrement)
    }

    private func tick(current: CFTimeInterval) {
        // Seguir a fala controla o offset por conta própria (não rola por tempo).
        let voiceActive = voiceActivation && (current - lastVoiceDetected) < voiceHoldSeconds
        let autoScroll = (isPlaying || voiceActive) && !followSpeech
        // Evita saltos depois de pausas do display link.
        let dt = lastFrame.map { min(max(current - $0, 0), 0.1) } ?? 0
        lastFrame = current
        advanceScroll(dt: dt, autoScroll: autoScroll, now: current)
    }

    // MARK: Global keyboard shortcuts
    private func registerGlobalKeyboardShortcuts() {
        unregisterGlobalKeyboardShortcuts()
        let modifiers: NSEvent.ModifierFlags = [.control, .option]

        playPauseHotKey = HotKey(key: .p, modifiers: modifiers)
        playPauseHotKey?.keyDownHandler = { [weak self] in self?.togglePlayPause() }

        showHideHotKey = HotKey(key: .h, modifiers: modifiers)
        showHideHotKey?.keyDownHandler = { [weak self] in self?.isPrompterVisible.toggle() }

        decreaseSpeedHotKey = HotKey(key: .leftArrow, modifiers: modifiers)
        decreaseSpeedHotKey?.keyDownHandler = { [weak self] in self?.decreaseSpeed() }

        increaseSpeedHotKey = HotKey(key: .rightArrow, modifiers: modifiers)
        increaseSpeedHotKey?.keyDownHandler = { [weak self] in self?.increaseSpeed() }

        scrollUpHotKey = HotKey(key: .upArrow, modifiers: modifiers)
        scrollUpHotKey?.keyDownHandler = { [weak self] in self?.moveLines(-1) }

        scrollDownHotKey = HotKey(key: .downArrow, modifiers: modifiers)
        scrollDownHotKey?.keyDownHandler = { [weak self] in self?.moveLines(1) }

        // Os mesmos comandos do painel lateral.
        func add(_ key: Key, _ mods: NSEvent.ModifierFlags, _ action: @escaping (PrompterViewModel) -> Void) {
            let hotKey = HotKey(key: key, modifiers: mods)
            hotKey.keyDownHandler = { [weak self] in if let self { action(self) } }
            extraHotKeys.append(hotKey)
        }
        add(.upArrow, [.control, .option, .shift]) { $0.moveLines(-5) }
        add(.downArrow, [.control, .option, .shift]) { $0.moveLines(5) }
        add(.upArrow, [.control, .option, .command]) { $0.moveParagraph(forward: false) }
        add(.downArrow, [.control, .option, .command]) { $0.moveParagraph(forward: true) }
        add(.leftBracket, modifiers) { _ = $0.goToPreviousSlide() }
        add(.rightBracket, modifiers) { _ = $0.goToNextSlide() }
        add(.zero, modifiers) { $0.goToTop() }
        add(.e, modifiers) { $0.goToEnd() }
        add(.c, modifiers) { $0.showAnnotations.toggle() }
        add(.r, modifiers) { $0.toggleAnswerMode() }
        add(.minus, modifiers) { $0.decreaseFont() }
        add(.equal, modifiers) { $0.increaseFont() }
    }

    private func unregisterGlobalKeyboardShortcuts() {
        playPauseHotKey = nil
        showHideHotKey = nil
        increaseSpeedHotKey = nil
        decreaseSpeedHotKey = nil
        scrollUpHotKey = nil
        scrollDownHotKey = nil
        extraHotKeys = []
    }

    // MARK: Settings persistence
    private func observeSettingsChanges() {
        $text.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $speed.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $fontSize.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $lineHeight.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $pauseOnHover.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $prompterWidth.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $prompterHeight.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $voiceActivation.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $audioThreshold.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $fontDesign.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $selectedScreenIndex.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $enableTopFade.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $enableBottomFade.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $topFadeHeight.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $bottomFadeHeight.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $opacity.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $speechLocale.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $showHoverControls.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $hideFromScreenRecording.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $prompterTheme.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $horizontalAlignment.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $textAlignment.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $showProgressBar.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $enableGlobalKeyboardShortcuts.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $speedIncrement.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
        $manualScrollAmount.sink { [weak self] _ in self?.saveSettings() }.store(in: &cancellables)
    }

    private func loadSettings() {
        let defaults = UserDefaults.standard

        text = defaults.string(forKey: Keys.text) ?? text
        speed = defaults.double(forKey: Keys.speed)
        if speed == 0 { speed = 12.0 }
        fontSize = defaults.double(forKey: Keys.fontSize)
        if fontSize == 0 { fontSize = 12.0 }
        lineHeight = defaults.double(forKey: Keys.lineHeight)
        if lineHeight == 0 { lineHeight = 8.0 }
        pauseOnHover = defaults.object(forKey: Keys.pauseOnHover) as? Bool ?? true
        prompterWidth = CGFloat(defaults.double(forKey: Keys.prompterWidth))
        if prompterWidth == 0 { prompterWidth = 184 }
        prompterHeight = CGFloat(defaults.double(forKey: Keys.prompterHeight))
        if prompterHeight == 0 { prompterHeight = 150 }
        voiceActivation = defaults.object(forKey: Keys.voiceActivation) as? Bool ?? false
        let threshold = defaults.double(forKey: Keys.audioThreshold)
        audioThreshold = threshold == 0 ? 0.01 : Float(threshold)

        if let fontDesignRaw = defaults.string(forKey: Keys.fontDesign) {
            fontDesign = Font.Design(rawValue: fontDesignRaw) ?? .default
        }

        selectedScreenIndex = defaults.integer(forKey: Keys.selectedScreenIndex)

        enableTopFade = defaults.object(forKey: Keys.enableTopFade) as? Bool ?? true
        enableBottomFade = defaults.object(forKey: Keys.enableBottomFade) as? Bool ?? true
        topFadeHeight = defaults.double(forKey: Keys.topFadeHeight)
        if topFadeHeight == 0 { topFadeHeight = 40.0 }
        bottomFadeHeight = defaults.double(forKey: Keys.bottomFadeHeight)
        if bottomFadeHeight == 0 { bottomFadeHeight = 40.0 }
        showHoverControls = defaults.object(forKey: Keys.showHoverControls) as? Bool ?? true
        hideFromScreenRecording = defaults.object(forKey: Keys.hideFromScreenRecording) as? Bool ?? true

        if let themeRaw = defaults.string(forKey: Keys.prompterTheme) {
            prompterTheme = PrompterTheme(rawValue: themeRaw) ?? .dark
        }

        if let horizontalAlignRaw = defaults.string(forKey: Keys.horizontalAlignment) {
            horizontalAlignment = PrompterHorizontalAlignment(rawValue: horizontalAlignRaw) ?? .center
        }

        if let textAlignRaw = defaults.string(forKey: Keys.textAlignment) {
            textAlignment = PrompterTextAlignment(rawValue: textAlignRaw) ?? .center
        }

        showProgressBar = defaults.object(forKey: Keys.showProgressBar) as? Bool ?? true

        enableGlobalKeyboardShortcuts = defaults.object(forKey: Keys.enableGlobalKeyboardShortcuts) as? Bool ?? false
        speedIncrement = defaults.double(forKey: Keys.speedIncrement)
        if speedIncrement == 0 { speedIncrement = 2.0 }
        manualScrollAmount = defaults.double(forKey: Keys.manualScrollAmount)
        if manualScrollAmount == 0 { manualScrollAmount = 50.0 }
        let savedOpacity = defaults.double(forKey: Keys.opacity)
        opacity = savedOpacity == 0 ? 1.0 : savedOpacity
        speechLocale = defaults.string(forKey: Keys.speechLocale) ?? "pt-BR"
    }

    /// Os sinks de @Published rodam antes do valor novo ser gravado na propriedade (willSet):
    /// salvar na hora gravaria o valor antigo (e a última edição do roteiro se perdia ao fechar).
    /// Por isso salva no próximo ciclo da main thread, juntando várias mudanças numa gravação.
    private func saveSettings() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.saveScheduled = false
            self?.saveSettingsNow()
        }
    }

    private func saveSettingsNow() {
        let defaults = UserDefaults.standard
        defaults.set(text, forKey: Keys.text)
        defaults.set(speed, forKey: Keys.speed)
        defaults.set(fontSize, forKey: Keys.fontSize)
        defaults.set(lineHeight, forKey: Keys.lineHeight)
        defaults.set(pauseOnHover, forKey: Keys.pauseOnHover)
        defaults.set(Double(prompterWidth), forKey: Keys.prompterWidth)
        defaults.set(Double(prompterHeight), forKey: Keys.prompterHeight)
        defaults.set(voiceActivation, forKey: Keys.voiceActivation)
        defaults.set(Double(audioThreshold), forKey: Keys.audioThreshold)
        defaults.set(fontDesign.rawValue, forKey: Keys.fontDesign)
        defaults.set(selectedScreenIndex, forKey: Keys.selectedScreenIndex)
        defaults.set(enableTopFade, forKey: Keys.enableTopFade)
        defaults.set(enableBottomFade, forKey: Keys.enableBottomFade)
        defaults.set(topFadeHeight, forKey: Keys.topFadeHeight)
        defaults.set(bottomFadeHeight, forKey: Keys.bottomFadeHeight)
        defaults.set(showHoverControls, forKey: Keys.showHoverControls)
        defaults.set(hideFromScreenRecording, forKey: Keys.hideFromScreenRecording)
        defaults.set(prompterTheme.rawValue, forKey: Keys.prompterTheme)
        defaults.set(horizontalAlignment.rawValue, forKey: Keys.horizontalAlignment)
        defaults.set(textAlignment.rawValue, forKey: Keys.textAlignment)
        defaults.set(showProgressBar, forKey: Keys.showProgressBar)
        defaults.set(enableGlobalKeyboardShortcuts, forKey: Keys.enableGlobalKeyboardShortcuts)
        defaults.set(speedIncrement, forKey: Keys.speedIncrement)
        defaults.set(manualScrollAmount, forKey: Keys.manualScrollAmount)
        defaults.set(opacity, forKey: Keys.opacity)
        defaults.set(speechLocale, forKey: Keys.speechLocale)
    }

    // MARK: Connector for display refresh
    private final class CADisplayLinkProxy {
        let subject = PassthroughSubject<CFTimeInterval, Never>()
        var link: CVDisplayLink?

        init() {
            var link: CVDisplayLink?
            CVDisplayLinkCreateWithActiveCGDisplays(&link)
            self.link = link
            if let l = link {
                CVDisplayLinkSetOutputCallback(l, { (_, _, _, _, _, userInfo) -> CVReturn in
                    let ref = Unmanaged<CADisplayLinkProxy>.fromOpaque(userInfo!).takeUnretainedValue()
                    let ts = CFAbsoluteTimeGetCurrent()
                    DispatchQueue.main.async {
                        ref.subject.send(ts)
                    }
                    return kCVReturnSuccess
                }, UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()))
                CVDisplayLinkStart(l)
            }
        }

        deinit {
            if let l = link {
                CVDisplayLinkStop(l)
            }
        }
    }

    private struct CADisplayLinkPublisher: Publisher {
        typealias Output = CFTimeInterval
        typealias Failure = Never

        func receive<S>(subscriber: S) where S : Subscriber, Never == S.Failure, CFTimeInterval == S.Input {
            let proxy = CADisplayLinkProxy()
            subscriber.receive(subscription: SubscriptionImpl(subscriber: subscriber, proxy: proxy))
        }

        private final class SubscriptionImpl<S: Subscriber>: Subscription where S.Input == CFTimeInterval, S.Failure == Never {
            private var subscriber: S?
            private var proxy: CADisplayLinkProxy?
            private var cancellables: Set<AnyCancellable> = []

            init(subscriber: S, proxy: CADisplayLinkProxy) {
                self.subscriber = subscriber
                self.proxy = proxy

                proxy.subject
                    .sink { [weak self] value in
                        _ = self?.subscriber?.receive(value)
                    }
                    .store(in: &cancellables)
            }

            func request(_ demand: Subscribers.Demand) {
                // demand not used
            }

            func cancel() {
                subscriber = nil
                proxy = nil
                cancellables.removeAll()
            }
        }
    }
}
/// Posição da rolagem do prompter (ver `PrompterViewModel.offset`).
final class ScrollPosition: ObservableObject {
    @Published var offset: CGFloat = 0
}

// MARK: - Font.Design Extension for UserDefaults
extension Font.Design: @retroactive RawRepresentable {
    public init?(rawValue: String) {
        switch rawValue {
        case "default": self = .default
        case "serif": self = .serif
        case "rounded": self = .rounded
        case "monospaced": self = .monospaced
        default: return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .default: return "default"
        case .serif: return "serif"
        case .rounded: return "rounded"
        case .monospaced: return "monospaced"
        @unknown default: return "default"
        }
    }

    var displayName: String {
        switch self {
        case .default: return "Default"
        case .serif: return "Serif"
        case .rounded: return "Rounded"
        case .monospaced: return "Monospaced"
        @unknown default: return "Default"
        }
    }

    var icon: String {
        switch self {
        case .default: return "Aa"
        case .serif: return "Aa"
        case .rounded: return "Aa"
        case .monospaced: return "Aa"
        @unknown default: return "Aa"
        }
    }

    var previewFont: Font {
        switch self {
        case .default: return .system(size: 20, weight: .medium, design: .default)
        case .serif: return .system(size: 20, weight: .medium, design: .serif)
        case .rounded: return .system(size: 20, weight: .medium, design: .rounded)
        case .monospaced: return .system(size: 20, weight: .medium, design: .monospaced)
        @unknown default: return .system(size: 20, weight: .medium, design: .default)
        }
    }
}

// MARK: - PrompterTheme Enum
enum PrompterTheme: String, CaseIterable {
    case dark = "dark"
    case light = "light"

    var displayName: LocalizedStringKey {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .dark: return .black
        case .light: return .white
        }
    }

    var textColor: Color {
        switch self {
        case .dark: return .white
        case .light: return .black
        }
    }

    var fadeColor: Color {
        switch self {
        case .dark: return .black
        case .light: return .white
        }
    }
}

// MARK: - PrompterHorizontalAlignment Enum
enum PrompterHorizontalAlignment: String, CaseIterable {
    case left = "left"
    case center = "center"
    case right = "right"

    var displayName: LocalizedStringKey {
        switch self {
        case .left: return "Left"
        case .center: return "Center"
        case .right: return "Right"
        }
    }

    var icon: String {
        switch self {
        case .left: return "arrow.left.to.line"
        case .center: return "arrow.left.and.right"
        case .right: return "arrow.right.to.line"
        }
    }
}

// MARK: - PrompterTextAlignment Enum
enum PrompterTextAlignment: String, CaseIterable {
    case left = "left"
    case center = "center"
    case right = "right"

    var displayName: LocalizedStringKey {
        switch self {
        case .left: return "Left"
        case .center: return "Center"
        case .right: return "Right"
        }
    }

    var icon: String {
        switch self {
        case .left: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .right: return "text.alignright"
        }
    }

    var swiftUIAlignment: TextAlignment {
        switch self {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    var frameAlignment: Alignment {
        switch self {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}

extension Font.Design {
    var displayLocalizedName: LocalizedStringKey {
        switch self {
        case .default: return "Default"
        case .serif: return "Serif"
        case .rounded: return "Rounded"
        case .monospaced: return "Monospaced"
        @unknown default: return "Default"
        }
    }
}
