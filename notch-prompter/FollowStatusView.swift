import SwiftUI
import AVFoundation
import Speech

/// Painel de status de "Seguir minha fala": permissões, problemas e o que está sendo ouvido.
struct FollowStatusView: View {
    @ObservedObject var viewModel: PrompterViewModel
    @State private var simulated = ""
    // Lidos no onAppear: o valor inicial de um @State é recalculado a cada vez que a view é
    // recriada, e cada leitura é uma consulta ao TCC (dezenas por segundo com as Ajustes abertas).
    @State private var micStatus: AVAuthorizationStatus = .notDetermined
    @State private var speechStatus: SFSpeechRecognizerAuthorizationStatus = .notDetermined

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let issue = viewModel.followIssue {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(issue.message)
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            if let url = issue.settingsURL {
                                Button("Abrir Ajustes do Sistema") { NSWorkspace.shared.open(url) }
                                    .controlSize(.small)
                            }
                            Button("Tentar de novo") {
                                viewModel.followIssue = nil
                                viewModel.followSpeech = true
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }

            if viewModel.followSpeech {
                HStack(spacing: 6) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text(viewModel.followStatus.isEmpty ? "Ouvindo…" : viewModel.followStatus)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(viewModel.lastHeard.isEmpty ? "Ainda não ouvi nada. Fale perto do microfone." : "Ouvindo: “…\(viewModel.lastHeard)”")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text("No roteiro: palavra \(viewModel.aligner.position) de \(viewModel.aligner.wordCount)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if viewModel.wordsSinceAdvance >= 12 {
                    Text("O que eu ouço não está batendo com o roteiro. Confira se o idioma da fala (\(viewModel.speechLocale)) é o do texto e se você está lendo o roteiro carregado.")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Permissões atuais
            HStack(spacing: 12) {
                permission("Microfone", ok: micStatus == .authorized, unknown: micStatus == .notDetermined)
                permission("Reconhecimento de fala", ok: speechStatus == .authorized, unknown: speechStatus == .notDetermined)
            }

            // Teste sem microfone
            HStack {
                TextField("Testar sem microfone: digite um trecho do roteiro", text: $simulated)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .onSubmit(simulate)
                Button("Simular", action: simulate)
                    .controlSize(.small)
                    .disabled(simulated.split(separator: " ").count < 3)
            }
            .help("Mostra se o prompter anda até o trecho digitado, sem usar o microfone")
        }
        .onAppear(perform: refreshPermissions)
        .onChange(of: viewModel.followSpeech) { _, _ in refreshPermissions() }
        .onChange(of: viewModel.followIssue) { _, _ in refreshPermissions() }
    }

    private func permission(_ name: String, ok: Bool, unknown: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: ok ? "checkmark.circle.fill" : (unknown ? "questionmark.circle" : "xmark.circle.fill"))
                .foregroundStyle(ok ? .green : (unknown ? .secondary : .red))
            Text(name + (unknown ? " (ainda não pedido)" : ""))
        }
        .font(.system(size: 11))
    }

    private func refreshPermissions() {
        micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        speechStatus = SFSpeechRecognizer.authorizationStatus()
    }

    private func simulate() {
        let phrase = simulated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phrase.split(separator: " ").count >= 3 else { return }
        viewModel.simulateSpeech(phrase)
        simulated = ""
    }
}
