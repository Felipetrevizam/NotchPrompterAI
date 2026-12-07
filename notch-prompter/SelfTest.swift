import AppKit
import PrompterCore

/// Diagnóstico: `--self-test-scroll <arquivo.pptx>` importa a apresentação, exercita a rolagem
/// (linhas, parágrafos, slides, limites, roda, comentários, fonte) e grava um relatório e imagens
/// do prompter e do painel em ~/Library/Caches/NotchPrompter/self-test/. Não roda sem o argumento.
@MainActor
enum ScrollSelfTest {
    static weak var prompterWindow: NSWindow?
    static weak var sidePanelWindow: NSWindow?

    static func runIfRequested(_ vm: PrompterViewModel) {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--self-test-scroll"), i + 1 < args.count else { return }
        let url = URL(fileURLWithPath: args[i + 1])
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await run(vm, file: url)
        }
    }

    private static var log: [String] = []
    private static var failures = 0
    private static let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NotchPrompter/self-test", isDirectory: true)

    private static func note(_ s: String) { log.append(s); NSLog("[self-test] %@", s) }
    private static func check(_ ok: Bool, _ s: String) {
        if !ok { failures += 1 }
        note((ok ? "✓ " : "✗ ") + s)
    }

    private static func settle(_ seconds: Double = 0.9) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func snapshot(_ window: NSWindow?, _ name: String) {
        guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
    }

    /// Texto que está na linha de leitura (para o relatório).
    private static func lineAtReading(_ vm: PrompterViewModel) -> String {
        let layout = vm.preparedLayout()
        let start = layout.scriptOffset(atY: vm.offset)
        let chars = Array(vm.scriptBaseText)
        guard start < chars.count else { return "(fim)" }
        let end = chars[start...].firstIndex(of: "\n") ?? chars.count
        return String(chars[start..<min(end, start + 60)])
    }

    private static func isAnnotationLine(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).hasPrefix("[") }

    static func run(_ vm: PrompterViewModel, file: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        vm.followSpeech = false
        vm.slideSyncEnabled = false
        vm.showAnnotations = true
        vm.fontSize = 14
        vm.prompterHeight = 150
        await settle()
        do {
            note(try await vm.importPresentation(from: file))
        } catch {
            check(false, "importar: \(error.localizedDescription)")
        }
        await settle()
        vm.reset()
        await settle(0.5)
        let layout = vm.preparedLayout()
        let lineHeight = layout.lineHeight
        note(String(format: "altura da linha %.1f, texto %.1f, offset máximo %.1f", lineHeight, layout.textHeight, vm.maxOffset))
        snapshot(prompterWindow, "01-inicio")
        snapshot(sidePanelWindow, "00-painel")

        // Linhas: cada passo anda uma linha real.
        let tops = layout.lineTops
        vm.moveLines(1); await settle(0.6)
        check(abs(vm.offset - tops[1]) < 0.6, String(format: "1 linha para baixo: offset %.1f (topo da linha 2: %.1f)", vm.offset, tops[1]))
        vm.moveLines(5); await settle(0.6)
        check(abs(vm.offset - tops[6]) < 0.6, String(format: "+5 linhas: offset %.1f (esperado %.1f)", vm.offset, tops[6]))
        vm.moveLines(-1); await settle(0.6)
        check(abs(vm.offset - tops[5]) < 0.6, String(format: "1 linha para cima: offset %.1f (esperado %.1f)", vm.offset, tops[5]))
        snapshot(prompterWindow, "02-linhas")

        // Limites.
        vm.goToTop(); await settle(0.6)
        vm.moveLines(-3); await settle(0.6)
        check(vm.offset == 0, "não passa do começo: offset \(vm.offset)")
        vm.moveLines(100_000); await settle(1.2)
        check(abs(vm.offset - vm.maxOffset) < 0.6, String(format: "vai até o fim: offset %.1f de %.1f", vm.offset, vm.maxOffset))
        vm.moveLines(3); await settle(0.6)
        check(vm.offset <= vm.maxOffset + 0.01, String(format: "não passa do fim: offset %.1f de %.1f", vm.offset, vm.maxOffset))
        note("no fim, linha de leitura: \(lineAtReading(vm))")
        vm.goToTop(); await settle(1.2)
        vm.goToEnd(); await settle(1.5)
        check(vm.offset > 0 && vm.offset <= vm.maxOffset + 0.01, String(format: "botão fim: offset %.1f de %.1f", vm.offset, vm.maxOffset))
        vm.goToEnd(); await settle(0.6)
        check(vm.offset <= vm.maxOffset + 0.01, "fim duas vezes não passa do conteúdo")
        check(lineAtReading(vm).contains("perguntas"), "fim mostra a última fala: \"\(lineAtReading(vm))\"")
        vm.perform(action: "reset"); await settle(0.6)
        _ = vm.perform(action: "go_to_end"); await settle(1.5)
        check(lineAtReading(vm).contains("perguntas"), "MCP go_to_end: \"\(lineAtReading(vm))\"")
        snapshot(prompterWindow, "03-fim")
        for _ in 0..<40 { vm.handleScrollWheel(deltaY: -60, precise: true) }
        await settle(1.2)
        check(vm.offset <= vm.maxOffset + 0.01, "roda além do fim fica no fim")
        vm.handleScrollWheel(deltaY: 1, precise: false); await settle(0.6)
        check(abs((vm.maxOffset - vm.offset) - lineHeight * CGFloat(vm.scrollSensitivity)) < 1.5,
              String(format: "1 clique da roda do mouse = %.1f pt (linha %.1f)", vm.maxOffset - vm.offset, lineHeight))
        let before = vm.offset
        vm.handleScrollWheel(deltaY: 10, precise: true); await settle(0.6)
        check(abs((before - vm.offset) - 5 * CGFloat(vm.scrollSensitivity)) < 1, String(format: "trackpad 10 pt de gesto = %.1f pt", before - vm.offset))
        for _ in 0..<60 { vm.handleScrollWheel(deltaY: 80, precise: true) }
        await settle(1.5)
        check(vm.offset == 0, "roda além do começo fica no começo")

        // Slides, rápido, com comentários visíveis e escondidos.
        for show in [true, false] {
            vm.showAnnotations = show
            vm.goToTop(); await settle(0.8)
            var n = 0
            while let slide = vm.goToNextSlide() {
                n += 1
                try? await Task.sleep(nanoseconds: 120_000_000) // troca rápida
                if n > 20 { break }
                await settle(0.7)
                let line = lineAtReading(vm)
                let markerOnly = ScriptMarkers.slideOffsets(in: vm.scriptBaseText).first { $0.number == slide }
                    .map { vm.speechStart(ofMarkerAt: $0.offset) == $0.offset } ?? false
                check(!isAnnotationLine(line) || markerOnly,
                      "comentários \(show ? "visíveis" : "escondidos"), slide \(slide): \"\(line)\"" + (markerOnly ? " (slide sem fala)" : ""))
                snapshot(prompterWindow, "04-slide\(slide)-\(show ? "com" : "sem")-comentarios")
            }
            while vm.goToPreviousSlide() != nil, n < 40 { n += 1; try? await Task.sleep(nanoseconds: 80_000_000) }
            await settle(0.8)
            note("depois de voltar os slides: \"\(lineAtReading(vm))\"")
        }

        // Comentários escondidos: nada entre colchetes no texto exibido.
        vm.showAnnotations = false
        await settle()
        check(!vm.preparedLayout().display.text.contains("["), "sem [ no texto exibido com comentários desligados")
        snapshot(prompterWindow, "05-sem-comentarios")

        // Parágrafos.
        vm.goToTop(); await settle(0.6)
        var paragraphs: [String] = []
        for _ in 0..<4 { vm.moveParagraph(forward: true); await settle(0.6); paragraphs.append(lineAtReading(vm)) }
        check(paragraphs.allSatisfy { !isAnnotationLine($0) }, "parágrafos: " + paragraphs.map { "\"\($0.prefix(30))\"" }.joined(separator: ", "))

        // Trocar fonte e comentários mantém o trecho na linha de leitura.
        vm.moveLines(4); await settle(0.6)
        let anchor = lineAtReading(vm)
        vm.fontSize = 18; await settle()
        vm.showAnnotations = true; await settle()
        check(lineAtReading(vm) == anchor, "fonte maior + comentários: \"\(anchor)\" → \"\(lineAtReading(vm))\"")
        vm.fontSize = 14

        // Altura do prompter.
        vm.increasePrompterHeight(); await settle()
        check(vm.prompterHeight == 170, "altura do prompter +20 → \(vm.prompterHeight)")
        snapshot(prompterWindow, "06-mais-alto")
        vm.decreasePrompterHeight(); await settle()
        snapshot(sidePanelWindow, "07-painel")

        // Botão de escutar: problema (laranja), ouvindo de verdade (verde) e desligado.
        vm.followIssue = .micDenied; await settle(0.5)
        check(vm.listenState == .problem, "escutar com problema: \(vm.listenState)")
        snapshot(sidePanelWindow, "08-painel-problema")
        vm.followIssue = nil
        vm.listenButtonTapped()
        for _ in 0..<16 where vm.listenState != .listening { await settle(0.5) }
        note("escutar ligado: estado \(vm.listenState), \"\(vm.followStatus)\", problema: \(vm.followIssue?.message ?? "nenhum")")
        check(vm.listenState == .listening || vm.followIssue != nil, "escutar liga ou explica o problema")
        await settle(2.5)
        note(String(format: "nível do microfone %.2f", vm.micLevel))
        snapshot(sidePanelWindow, "09-painel-ouvindo")
        vm.listenButtonTapped(); await settle(0.8)
        check(!vm.followSpeech && vm.listenState == .off, "escutar desliga: \(vm.listenState)")
        snapshot(sidePanelWindow, "10-painel-desligado")

        note(failures == 0 ? "TUDO OK" : "\(failures) FALHA(S)")
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("relatorio.txt"), atomically: true, encoding: .utf8)
        if args.contains("--quit-after-test") { NSApp.terminate(nil) }
    }

    private static var args: [String] { ProcessInfo.processInfo.arguments }
}
