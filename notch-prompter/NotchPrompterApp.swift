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

    func applicationDidFinishLaunching(_ notification: Notification) {
        prompterWindow = PrompterWindow(viewModel: viewModel)
        NSApp.setActivationPolicy(.accessory)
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

        Button("Play") {
               viewModel.play()
        }

        .disabled(viewModel.voiceActivation || viewModel.followSpeech)
        .keyboardShortcut("p", modifiers: [.command, .option])

        Toggle("Seguir minha fala", isOn: $viewModel.followSpeech)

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
