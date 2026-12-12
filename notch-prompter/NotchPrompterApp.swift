import SwiftUI
import AppKit

@main
struct NotchPrompterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            SettingsView(viewModel: appDelegate.viewModel)
                .onAppear(perform: {
                    NSApp.setActivationPolicy(.regular)
                })
                .onDisappear(perform: {
                    NSApp.setActivationPolicy(.accessory)
                })
        }

        MenuBarExtra {
            MenuContent(viewModel: appDelegate.viewModel, meeting: appDelegate.viewModel.meeting)
        } label: {
            // O asset do Xcode não existe no build via SwiftPM/swiftc: usa SF Symbol como reserva.
            if let image = NSImage(named: "MenuBarIcon") {
                let _ = { image.size = NSSize(width: 12, height: 12) }()
                Image(nsImage: image)
                    .renderingMode(.template)
            } else {
                Image(systemName: "text.viewfinder")
            }
        }
        .menuBarExtraStyle(.menu)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let viewModel = PrompterViewModel()
    private var prompterWindow: PrompterWindow!
    private var toolbarWindow: ToolbarWindow!
    private var sidePanelWindow: SidePanelWindow!
    private var keyMonitor: Any?
    private var controlServer: ControlServer!

    func applicationDidFinishLaunching(_ notification: Notification) {
        prompterWindow = PrompterWindow(viewModel: viewModel)
        toolbarWindow = ToolbarWindow(viewModel: viewModel) { [weak self] in
            self?.prompterWindow.restingFrame ?? .zero
        }
        sidePanelWindow = SidePanelWindow(viewModel: viewModel) { [weak self] in
            self?.prompterWindow.restingFrame ?? .zero
        }
        // Atalhos locais (com o app em foco e fora de campos de texto): os mesmos do painel lateral.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.viewModel.handleLocalKey(event) else { return event }
            return nil
        }
        ScrollSelfTest.prompterWindow = prompterWindow.nsWindow
        ScrollSelfTest.sidePanelWindow = sidePanelWindow.nsWindow
        ScrollSelfTest.toolbarWindow = toolbarWindow.nsWindow
        ScrollSelfTest.runIfRequested(viewModel)
        controlServer = ControlServer(viewModel: viewModel)
        controlServer.start()
        NSApp.setActivationPolicy(.accessory)

        // Diagnóstico: `--install-mcp` faz o mesmo que o botão "Instalar no Claude" e grava o relatório no log.
        if ProcessInfo.processInfo.arguments.contains("--install-mcp") {
            DispatchQueue.global().async {
                let report = MCPInstaller.install()
                let status = MCPInstaller.status()
                let text = "[install-mcp]\n\(report)\n\(status.desktop)\n\(status.code)\n"
                let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("NotchPrompter/diagnostic.log")
                try? text.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controlServer?.stop()
    }
}

struct MenuContent: View {
    @ObservedObject var viewModel: PrompterViewModel
    @ObservedObject var meeting: MeetingAssistant



    var body: some View {
        Button {
            viewModel.isPrompterVisible.toggle()
        } label: {
            Label(viewModel.isPrompterVisible ? "Hide Prompter" : "Show Prompter",
                  systemImage: viewModel.isPrompterVisible ? "eye.slash" : "eye")
        }
        .keyboardShortcut("h", modifiers: [.command, .option])

        Divider()

        Button(viewModel.isPlaying ? "Pausar" : "Rolar") {
            viewModel.togglePlayPause()
        }
        .disabled(viewModel.voiceActivation || viewModel.followSpeech)
        .keyboardShortcut("p", modifiers: [.command, .option])

        Button("Slide anterior") { _ = viewModel.goToPreviousSlide() }
        Button("Próximo slide") { _ = viewModel.goToNextSlide() }

        Toggle("Seguir minha fala", isOn: $viewModel.followSpeech)

        Button(viewModel.questionRecorder.isActive ? "Parar e enviar a pergunta" : "Gravar a pergunta") {
            viewModel.questionButtonTapped()
        }

        Toggle("Sincronizar com o slide (PowerPoint/Keynote)", isOn: $viewModel.slideSyncEnabled)

        Toggle("Barra de ferramentas", isOn: $viewModel.showToolbar)

        Toggle("Painel lateral", isOn: $viewModel.showSidePanel)

        Toggle("Painel lateral à esquerda", isOn: $viewModel.sidePanelOnLeft)
            .disabled(!viewModel.showSidePanel)

        Toggle("Mostrar [comentários]", isOn: $viewModel.showAnnotations)

        Button(viewModel.answerMode ? "Voltar ao roteiro" : "Mostrar respostas no prompter") {
            viewModel.toggleAnswerMode()
        }

        Button("Importar apresentação…") {
            viewModel.chooseAndImportPresentation()
        }

        Divider()

        Button(meeting.isListening ? "Parar de ouvir a reunião" : "Ouvir a reunião") {
            meeting.toggleListening()
        }

        Button("Responder a última fala") {
            meeting.answerLastUtterance()
        }

        Button {
            viewModel.reset()
        } label: {
            Label("Reset", systemImage: "arrow.counterclockwise")
        }


        Divider()

        SettingsLink {
            Label("Settings", systemImage: "gearshape")
        }

        .keyboardShortcut(",", modifiers: [.command])

        Divider()

        Button("Feedback") {
            if let url = URL(string: "mailto:jakub@jpomykala.com?subject=NotchPrompter%20feedback") {
                NSWorkspace.shared.open(url)
            }
        }

        Button("Project page") {
            if let url = URL(string: "https://notchprompter.com") {
                NSWorkspace.shared.open(url)
            }
        }

       Button("Help translate") {
           if let url = URL(string: "https://simplelocalize.io/suggestions/?id=f1f11f9305dc44a2872b6a154dea6edc") {
               NSWorkspace.shared.open(url)
           }
       }
    
        Divider()

        Button(role: .destructive) {
            NSApp.terminate(nil)
        } label: {
            Label("Exit", systemImage: "xmark.circle")
        }
        .keyboardShortcut("q", modifiers: [.command])
    }
}
