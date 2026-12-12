import AppKit
import SwiftUI
import ScreenCaptureKit
import PrompterCore

/// Diagnóstico: `--self-test-scroll <arquivo.pptx>` importa a apresentação, exercita a rolagem
/// (linhas, parágrafos, slides, limites, roda, comentários, fonte) e grava um relatório e imagens
/// do prompter e do painel em ~/Library/Caches/NotchPrompter/self-test/. Não roda sem o argumento.
@MainActor
enum ScrollSelfTest {
    static weak var prompterWindow: NSWindow?
    static weak var sidePanelWindow: NSWindow?
    static weak var toolbarWindow: NSWindow?

    static func runIfRequested(_ vm: PrompterViewModel) {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--self-test-camera"), i + 1 < args.count {
            let deck = URL(fileURLWithPath: args[i + 1])
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runCamera(vm, deck: deck)
            }
            return
        }
        if let i = args.firstIndex(of: "--self-test-questions"), i + 1 < args.count {
            let plan = URL(fileURLWithPath: args[i + 1])
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runQuestions(vm, plan: plan)
            }
            return
        }
        if let i = args.firstIndex(where: { $0 == "--self-test-expected" || $0 == "--self-test-expected-reopen" }), i + 1 < args.count {
            let plan = URL(fileURLWithPath: args[i + 1])
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runExpected(vm, plan: plan, reopened: args[i] == "--self-test-expected-reopen")
            }
            return
        }
        if args.contains("--self-test-hide") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await runHide(vm)
            }
            return
        }
        if let i = args.firstIndex(of: "--self-test-rehearsal"), i + 2 < args.count {
            let deck = URL(fileURLWithPath: args[i + 1]), audio = URL(fileURLWithPath: args[i + 2], isDirectory: true)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runRehearsal(vm, deck: deck, audio: audio)
            }
            return
        }
        if args.contains("--self-test-system-audio") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runSystemAudio(vm)
            }
            return
        }
        if args.contains("--self-test-capture-follow") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runCaptureFollowLoop(vm)
            }
            return
        }
        if let i = args.firstIndex(of: "--self-test-capture"), i + 2 < args.count {
            let deck = URL(fileURLWithPath: args[i + 1])
            let folder = URL(fileURLWithPath: args[i + 2], isDirectory: true)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runCapture(vm, deck: deck, folder: folder)
            }
            return
        }
        if let i = args.firstIndex(of: "--self-test-answers"), i + 2 < args.count {
            let deck = URL(fileURLWithPath: args[i + 1])
            let folder = URL(fileURLWithPath: args[i + 2], isDirectory: true)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runAnswers(vm, deck: deck, folder: folder)
            }
            return
        }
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
        if let panel = sidePanelWindow, let view = panel.contentView {
            note("painel: \(NSStringFromRect(panel.frame))")
            check(panel.frame.height < 150, "painel com 3 linhas de botões: \(Int(panel.frame.width)) × \(Int(panel.frame.height))")
            check(NSScreen.screens.contains { $0.frame.contains(panel.frame) }, "painel inteiro dentro da tela")
            // A alça fica nos 14 pt de cima (a janela conta de baixo para cima).
            let hit = view.hitTest(NSPoint(x: view.frame.midX, y: view.isFlipped ? 9 : view.frame.height - 9))
            check(hit.map { String(describing: type(of: $0)).contains("HandleView") } == true, "alça do topo recebe o arraste")
        }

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
        check(lineAtReading(vm).contains("perguntas") || lineAtReading(vm).contains("presentes"), "fim mostra a última fala: \"\(lineAtReading(vm))\"")
        vm.perform(action: "reset"); await settle(0.6)
        _ = vm.perform(action: "go_to_end"); await settle(1.5)
        check(lineAtReading(vm).contains("perguntas") || lineAtReading(vm).contains("presentes"), "MCP go_to_end: \"\(lineAtReading(vm))\"")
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
        // Com outra fonte a quebra de linha muda: o trecho tem de continuar na linha de leitura.
        let after = lineAtReading(vm)
        check(after == anchor || after.contains(anchor.prefix(12)) || anchor.contains(after.prefix(12)), "fonte maior + comentários: \"\(anchor)\" → \"\(after)\"")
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

    /// `--self-test-answers <deck.pptx> <pasta>`: perguntas reais pelo Claude Code com a pasta
    /// como base, respostas no prompter, navegação entre respostas, volta ao roteiro e erro.
    static func runAnswers(_ vm: PrompterViewModel, deck: URL, folder: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meeting = vm.meeting
        vm.followSpeech = false
        vm.slideSyncEnabled = false
        vm.showAnnotations = true
        vm.fontSize = 14
        vm.prompterHeight = 150
        meeting.showAnswerInPrompter = true
        meeting.provider = .claudeCode
        do { note(try await vm.importPresentation(from: deck)) } catch { check(false, "importar: \(error)") }
        meeting.setKnowledgeFolder(folder)
        await settle(4)
        note("base: \(meeting.knowledgeSummary)")
        vm.moveLines(9); await settle(1)
        let scriptOffset = vm.offset
        let scriptLine = lineAtReading(vm)
        note(String(format: "roteiro na linha \"%@\" (offset %.1f)", scriptLine, scriptOffset))
        snapshot(prompterWindow, "a0-roteiro")

        // 1) Pergunta digitada: o prompter vira respostas sozinho, com "Pensando…" e depois o texto.
        meeting.ask("Quanto caíram as paradas no piloto e em quanto tempo?")
        await settle(0.4)
        check(vm.answerMode, "pergunta abre o modo respostas")
        check(vm.answerDisplayText.contains("Pensando…") || !(vm.shownAnswer?.text.isEmpty ?? true), "mostra Pensando… antes da primeira palavra")
        snapshot(prompterWindow, "a1-pensando")
        var sawStreaming = false
        for i in 0..<120 {
            await settle(0.5)
            if let a = vm.shownAnswer, a.isStreaming, !a.text.isEmpty, !sawStreaming {
                sawStreaming = true
                snapshot(prompterWindow, "a2-chegando")
                note("chegando aos \(Double(i + 1) * 0.5) s: \(a.text.count) caracteres")
            }
            if vm.shownAnswer?.isStreaming == false { break }
        }
        let first = vm.shownAnswer
        note("resposta 1: aviso=\(first?.warning ?? "-") texto=\(first?.text.prefix(300) ?? "")")
        check(first?.warning == nil && (first?.text.contains("32") == true || first?.text.lowercased().contains("trinta") == true),
              "resposta 1 usa a base (32%)")
        check(sawStreaming, "texto chegou em streaming no prompter")
        snapshot(prompterWindow, "a3-resposta1")

        // Rolar uma resposta longa no prompter pequeno.
        vm.moveLines(3); await settle(0.8)
        check(vm.offset > 0 && vm.offset <= vm.maxOffset + 0.01, String(format: "rola a resposta: offset %.1f de %.1f", vm.offset, vm.maxOffset))
        snapshot(prompterWindow, "a4-resposta1-rolada")

        // 2) Pergunta prevista (como o MCP add_expected_qa) e depois perguntada.
        meeting.addExpectedQA(question: "Qual é o próximo passo do projeto?",
                              answer: "Levar o sistema para as outras três fábricas até o fim do ano que vem.")
        await settle(1)
        meeting.ask("Qual é o próximo passo do projeto?")
        await settle(0.5)
        check(vm.answerIndex == 0 && vm.offset == 0, "resposta nova vem no topo")
        for _ in 0..<120 { await settle(0.5); if vm.shownAnswer?.isStreaming == false { break } }
        let second = vm.shownAnswer
        note("resposta 2: aviso=\(second?.warning ?? "-") texto=\(second?.text.prefix(300) ?? "")")
        check(second?.text.lowercased().contains("fábricas") == true || second?.text.lowercased().contains("fabricas") == true,
              "resposta prevista usada")
        snapshot(prompterWindow, "a5-resposta2")

        // Navegar entre respostas.
        vm.showOlderAnswer(1); await settle(0.4)
        check(vm.shownAnswer?.id == first?.id, "‹ volta para a resposta anterior")
        snapshot(prompterWindow, "a6-anterior")
        vm.showOlderAnswer(-1); await settle(0.4)
        check(vm.shownAnswer?.id == second?.id, "› vai para a mais nova")

        // Voltar ao roteiro, exatamente onde estava.
        vm.showScript(); await settle(0.6)
        check(!vm.answerMode && abs(vm.offset - scriptOffset) < 0.6 && lineAtReading(vm) == scriptLine,
              String(format: "volta ao roteiro: offset %.1f (antes %.1f), \"%@\"", vm.offset, scriptOffset, lineAtReading(vm)))
        snapshot(prompterWindow, "a7-roteiro-de-volta")

        // 3) Erro do provedor aparece no prompter.
        if APIKeyStore.load() == nil {
            meeting.provider = .api
            meeting.ask("Pergunta sem chave")
            await settle(0.6)
            check(vm.answerMode && vm.answerDisplayText.contains("Não consegui responder"), "erro aparece no prompter: \(vm.answerDisplayText.suffix(120))")
            snapshot(prompterWindow, "a8-erro")
            meeting.provider = .claudeCode
        } else {
            note("há chave da API: teste de erro sem chave pulado")
        }
        vm.toggleAnswerMode(); await settle(0.3)
        check(!vm.answerMode, "R volta ao roteiro")
        snapshot(sidePanelWindow, "a9-painel")

        note(failures == 0 ? "TUDO OK" : "\(failures) FALHA(S)")
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("relatorio-respostas.txt"), atomically: true, encoding: .utf8)
        if args.contains("--quit-after-test") { NSApp.terminate(nil) }
    }

    // MARK: Gravar a pergunta

    /// Fala `text` pelas caixas de som com uma voz pt-BR (como alguém da banca).
    private static func speak(_ text: String) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            p.arguments = ["-v", "Luciana", "-r", "170", text]
            p.terminationHandler = { _ in done.resume() }
            do { try p.run() } catch { done.resume() }
        }
    }

    private static func waitAnswer(_ vm: PrompterViewModel, _ tag: String) async -> MeetingAssistant.Answer? {
        var snapped = false
        for _ in 0..<160 {
            await settle(0.5)
            if !snapped, vm.questionButtonState == .answering {
                snapped = true
                snapshot(sidePanelWindow, "\(tag)-painel-respondendo")
                snapshot(prompterWindow, "\(tag)-prompter-respondendo")
            }
            if vm.meeting.answers.first?.isStreaming == false { break }
        }
        let a = vm.meeting.answers.first
        note("\(tag) pergunta=\"\(a?.question ?? "-")\" aviso=\(a?.warning ?? "-") resposta=\(a?.text.prefix(220) ?? "")")
        return a
    }

    /// Grava uma pergunta falada pelo `say`: confere a transcrição ao vivo, a parada e o envio.
    private static func recordSpoken(_ vm: PrompterViewModel, _ text: String, tag: String,
                                     clickStop: Bool, expectLive: Bool = true) async -> Bool {
        let recorder = vm.questionRecorder
        vm.questionButtonTapped()
        for _ in 0..<20 where recorder.phase != .recording { await settle(0.25) }
        check(recorder.phase == .recording, "\(tag): botão começa a gravar (\(recorder.phase))")
        check(vm.answerMode && vm.answerDisplayText.hasPrefix("Ouvindo a pergunta"), "\(tag): prompter mostra Ouvindo a pergunta…")
        snapshot(sidePanelWindow, "\(tag)-painel-gravando")
        snapshot(prompterWindow, "\(tag)-prompter-ouvindo")
        var maxLevel: Float = 0
        var liveSnap = false
        let flag = SpeakFlag()
        let speaking = Task { await speak(text); flag.done = true }
        while !flag.done {
            await settle(0.2)
            maxLevel = max(maxLevel, recorder.level)
            if !liveSnap, recorder.transcript.split(separator: " ").count >= 3 {
                liveSnap = true
                note("\(tag): ao vivo \"\(recorder.transcript)\"")
                snapshot(prompterWindow, "\(tag)-prompter-ao-vivo")
                snapshot(sidePanelWindow, "\(tag)-painel-gravando-nivel")
            }
            if !clickStop, recorder.phase != .recording { break }
        }
        await speaking.value
        if expectLive { check(liveSnap, "\(tag): transcrição ao vivo no prompter") }
        note(String(format: "%@: nível máximo %.2f", tag, maxLevel))
        if clickStop {
            await settle(0.6)
            check(recorder.phase == .recording, "\(tag): sem parada automática, continua gravando")
            vm.questionButtonTapped()
        } else {
            for _ in 0..<60 where recorder.isActive { await settle(0.25) }
        }
        await settle(0.3)
        note("\(tag): trechos " + recorder.events.suffix(6).joined(separator: " | ")
             + " · buffers \(recorder.transcriber.appendedBuffers), respostas \(recorder.transcriber.recognitionCallbacks)")
        note("\(tag): parou por \(recorder.lastStopReason); fase \(recorder.phase); texto \"\(recorder.transcript)\"")
        check(recorder.lastStopReason == (clickStop ? "clique" : "silêncio"), "\(tag): parou por \(clickStop ? "clique" : "silêncio")")
        return liveSnap
    }

    private final class SpeakFlag { var done = false }

    /// `--self-test-capture <deck.pptx> <pasta>`: grava perguntas reais faladas pelo `say` nas
    /// caixas de som, com parada por silêncio e por clique, confirmação, resposta no prompter,
    /// volta ao roteiro, pausa do "Seguir minha fala" e os estados do botão.
    static func runCapture(_ vm: PrompterViewModel, deck: URL, folder: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meeting = vm.meeting
        let recorder = vm.questionRecorder
        vm.slideSyncEnabled = false
        vm.showAnnotations = true
        vm.fontSize = 14
        vm.prompterHeight = 150
        meeting.showAnswerInPrompter = true
        meeting.provider = .claudeCode
        meeting.locale = "pt-BR"
        recorder.source = .microphone
        recorder.autoStop = true
        recorder.silenceSeconds = 1.5
        recorder.sendWithoutConfirm = true
        do { note(try await vm.importPresentation(from: deck)) } catch { check(false, "importar: \(error)") }
        meeting.setKnowledgeFolder(folder)
        await settle(4)
        vm.moveLines(9); await settle(1)
        let scriptOffset = vm.offset
        let scriptLine = lineAtReading(vm)
        note(String(format: "roteiro na linha \"%@\" (offset %.1f)", scriptLine, scriptOffset))

        // Seguir minha fala ligado antes: deve pausar e voltar.
        vm.followSpeech = true
        for _ in 0..<20 where vm.listenState != .listening { await settle(0.5) }
        check(vm.listenState == .listening, "seguir minha fala ligado: \(vm.followStatus)")
        check(vm.questionButtonState == .ready, "botão pronto (cinza)")
        snapshot(sidePanelWindow, "q0-painel-pronto")
        snapshot(toolbarWindow, "q0-barra")

        // 1) Parada por silêncio, envio automático.
        let ok1 = await recordSpoken(vm, "Professor, quanto caíram as paradas não planejadas no projeto piloto?",
                                     tag: "q1", clickStop: false)
        _ = ok1
        let a1 = await waitAnswer(vm, "q1")
        check(a1.map { $0.question.lowercased().contains("parada") || $0.question.lowercased().contains("planejad") } == true,
              "q1: pergunta transcrita foi enviada")
        check(a1?.warning == nil && a1?.text.contains("32") == true, "q1: resposta usa a base (32%)")
        snapshot(prompterWindow, "q1-prompter-resposta")
        for _ in 0..<16 where vm.listenState != .listening { await settle(0.5) }
        check(vm.followSpeech && vm.listenState == .listening && !vm.followPausedForQuestion,
              "seguir minha fala voltou: \(vm.followStatus)")

        // Durante a gravação, o seguir fica pausado (verificado no início da próxima gravação).
        // 2) Parada por clique.
        recorder.autoStop = false
        vm.questionButtonTapped()
        for _ in 0..<20 where recorder.phase != .recording { await settle(0.25) }
        check(vm.followStatus.hasPrefix("Pausado") && !vm.micTranscriber.isRunning && vm.micSource.isRunning,
              "seguir pausado durante a gravação, um microfone só: \(vm.followStatus)")
        vm.questionButtonTapped() // cancela essa (vazia)
        await settle(0.5)
        _ = await recordSpoken(vm, "Quanto tempo durou o piloto?", tag: "q2", clickStop: true)
        let a2 = await waitAnswer(vm, "q2")
        check(a2?.question.lowercased().contains("piloto") == true, "q2: pergunta enviada pelo clique")
        snapshot(prompterWindow, "q2-prompter-resposta")
        recorder.autoStop = true
        // Daqui em diante sem seguir a fala, para a posição do roteiro não mudar com o que o mic ouve.
        vm.followSpeech = false
        vm.showScript(); await settle(0.6)
        let scriptOffset2 = vm.offset
        let scriptLine2 = lineAtReading(vm)

        // 3) Confirmar antes de enviar.
        recorder.sendWithoutConfirm = false
        let before = meeting.answers.count
        _ = await recordSpoken(vm, "Em qual fábrica foi feito o piloto?", tag: "q3", clickStop: false)
        check(recorder.phase == .confirming && !recorder.draft.isEmpty, "q3: espera confirmação com \"\(recorder.draft)\"")
        check(meeting.answers.count == before, "q3: nada enviado antes de confirmar")
        await settle(0.4)
        snapshot(sidePanelWindow, "q3-painel-confirmar")
        snapshot(toolbarWindow, "q3-barra-confirmar")
        snapshot(prompterWindow, "q3-prompter-confirmar")
        recorder.draft = recorder.draft + " (editada)"
        vm.questionButtonTapped()
        let a3 = await waitAnswer(vm, "q3")
        check(a3?.question.hasSuffix("(editada)") == true, "q3: envia a pergunta editada")
        check(a3?.text.lowercased().contains("sorocaba") == true, "q3: resposta cita Sorocaba")
        recorder.sendWithoutConfirm = true

        // 4) Volta ao roteiro na mesma posição.
        vm.showScript(); await settle(0.6)
        check(!vm.answerMode && abs(vm.offset - scriptOffset2) < 0.6 && lineAtReading(vm) == scriptLine2,
              String(format: "volta ao roteiro: offset %.1f (antes %.1f)", vm.offset, scriptOffset2))
        snapshot(prompterWindow, "q4-roteiro-de-volta")
        _ = scriptOffset; _ = scriptLine

        // 5) Nada ouvido: volta sozinho ao roteiro.
        vm.questionButtonTapped()
        for _ in 0..<20 where recorder.phase != .recording { await settle(0.25) }
        await settle(0.5)
        vm.questionButtonTapped(); await settle(0.5)
        check(recorder.lastStopReason == "vazia" && !vm.answerMode && abs(vm.offset - scriptOffset2) < 0.6,
              "gravação vazia volta ao roteiro (\(recorder.lastStopReason))")

        // 5b) Reconhecimento mudo (simulado): recomeça sozinho pelo servidor da Apple.
        recorder.transcriber.dropAudioUntilRestart = true
        _ = await recordSpoken(vm, "Quanto tempo durou o piloto de manutenção preditiva na fábrica?", tag: "q4b", clickStop: false, expectLive: false)
        check(recorder.events.contains { $0.contains("recomeçando") } && !recorder.transcript.isEmpty,
              "reconhecimento mudo recomeça e transcreve: \"\(recorder.transcript)\"")
        _ = await waitAnswer(vm, "q4b")
        vm.showScript(); await settle(0.4)

        // 6) Áudio da reunião (ScreenCaptureKit): real se houver permissão; senão o aviso.
        recorder.source = .meetingAudio
        if CGPreflightScreenCaptureAccess() {
            _ = await recordSpoken(vm, "Quantos sensores de vibração foram usados?", tag: "q5", clickStop: false)
            _ = await waitAnswer(vm, "q5")
            vm.showScript(); await settle(0.4)
        } else {
            vm.questionButtonTapped()
            for _ in 0..<20 where recorder.issue == nil { await settle(0.25) }
            check(recorder.issue == .screenRecordingDenied, "sem permissão de Gravação de Tela: aviso claro")
            note("aviso: \(vm.questionButtonHelp)")
            snapshot(sidePanelWindow, "q5-painel-sem-permissao")
            snapshot(prompterWindow, "q5-prompter-sem-permissao")
            recorder.clearProblem()
            vm.showScript(); await settle(0.4)
        }
        recorder.source = .microphone

        // 7) Microfone negado (simulado, sem mexer nas permissões do sistema).
        recorder.fail(.transcriber(.micDenied)); await settle(0.4)
        check(vm.questionButtonState == .problem && vm.questionButtonHelp.contains("Microfone")
              && recorder.issue?.settingsURL != nil, "problema de permissão: laranja, dica e Ajustes")
        snapshot(sidePanelWindow, "q6-painel-problema")
        recorder.clearProblem(); await settle(0.3)
        check(vm.questionButtonState == .ready, "volta ao cinza")

        await settle(0.5)
        note(failures == 0 ? "TUDO OK" : "\(failures) FALHA(S)")
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("relatorio-pergunta.txt"), atomically: true, encoding: .utf8)
        if args.contains("--quit-after-test") { NSApp.terminate(nil) }
    }

    /// `--self-test-capture-follow`: repete gravar com "Seguir minha fala" ligado (o caso que falhava).
    static func runCaptureFollowLoop(_ vm: PrompterViewModel) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let recorder = vm.questionRecorder
        vm.meeting.showAnswerInPrompter = false
        recorder.source = .microphone
        recorder.autoStop = false
        recorder.sendWithoutConfirm = false
        for round in 1...4 {
            vm.followSpeech = true
            for _ in 0..<20 where vm.listenState != .listening { await settle(0.5) }
            await settle(round == 1 ? 3 : 1.5)
            check(vm.listenState == .listening, "r\(round): seguindo: \(vm.followStatus)")
            _ = await recordSpoken(vm, "Professor, quanto caíram as paradas não planejadas no projeto piloto?",
                                   tag: "r\(round)", clickStop: true)
            check(recorder.phase == .confirming && recorder.draft.lowercased().contains("parada"), "r\(round): \"\(recorder.draft)\"")
            recorder.cancel()
            vm.showScript()
            for _ in 0..<16 where vm.listenState != .listening { await settle(0.5) }
            check(vm.listenState == .listening, "r\(round): seguir voltou")
            vm.followSpeech = false
            await settle(1)
        }
        note(failures == 0 ? "TUDO OK" : "\(failures) FALHA(S)")
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("relatorio-pergunta-seguir.txt"), atomically: true, encoding: .utf8)
        if args.contains("--quit-after-test") { NSApp.terminate(nil) }
    }

    // MARK: Câmera (notch)

    /// Faixa da câmera em coordenadas da janela do prompter (origem no topo, em pontos).
    private static func cameraBand(_ vm: PrompterViewModel) -> CGRect? {
        guard let window = prompterWindow, let screen = window.screen ?? NSScreen.main else { return nil }
        let frame = window.frame
        let height = vm.cameraHiddenHeight
        var minX: CGFloat = 0, maxX = frame.width
        if vm.cameraWidth > 0 {
            let camMin = screen.frame.midX - vm.cameraWidth / 2
            minX = max(0, camMin - frame.minX)
            maxX = min(frame.width, camMin + vm.cameraWidth - frame.minX)
        }
        return CGRect(x: minX, y: 0, width: max(0, maxX - minX), height: height)
    }

    /// Imagem do prompter com a faixa da câmera desenhada por cima (vermelha), e quantos pixels
    /// claros (texto) há dentro da faixa.
    @discardableResult
    private static func snapshotWithCamera(_ vm: PrompterViewModel, _ name: String) -> Int {
        guard let view = prompterWindow?.contentView, let band = cameraBand(vm),
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return -1 }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / view.bounds.height
        var bright = 0
        let y0 = 0, y1 = Int(band.height * scale)
        let x0 = Int(band.minX * scale), x1 = Int(band.maxX * scale)
        for y in y0..<max(y0, y1) {
            for x in stride(from: x0, to: x1, by: 1) {
                guard let c = rep.colorAt(x: x, y: y) else { continue } // y = 0 é o topo no NSBitmapImageRep
                if c.brightnessComponent > 0.35 { bright += 1 }
            }
        }
        let image = NSImage(size: view.bounds.size)
        image.lockFocus()
        rep.draw(in: NSRect(origin: .zero, size: view.bounds.size))
        NSColor.systemRed.withAlphaComponent(0.55).setFill()
        NSRect(x: band.minX, y: view.bounds.height - band.height, width: band.width, height: band.height).fill()
        image.unlockFocus()
        if let tiff = image.tiffRepresentation, let out = NSBitmapImageRep(data: tiff) {
            try? out.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        return bright
    }

    /// Confere um estado: nada de texto dentro da faixa da câmera e as contas do topo.
    private static func checkCamera(_ vm: PrompterViewModel, _ name: String, expectEmptyBand: Bool = true) async {
        await settle(0.6)
        vm.preparedLayout()
        let hidden = vm.cameraHiddenHeight
        let bright = snapshotWithCamera(vm, name)
        if vm.answerMode {
            check(vm.topClearance >= hidden + 4 && vm.textTopInset >= vm.topClearance + PrompterViewModel.answerHeaderHeight,
                  String(format: "%@: cabeçalho em %.0f e texto em %.0f, abaixo da câmera (%.0f)", name, vm.topClearance, vm.textTopInset, hidden))
            check(vm.offset >= -0.01 && vm.offset <= vm.maxOffset + 0.01, String(format: "%@: rolagem %.1f dentro de [0, %.1f]", name, vm.offset, vm.maxOffset))
        } else {
            check(vm.readingLineY >= vm.topClearance && vm.topClearance + vm.effectiveTopFadeHeight <= vm.readingLineY,
                  String(format: "%@: linha de leitura em %.0f (topo livre %.0f, degradê %.0f)", name, vm.readingLineY, vm.topClearance, vm.effectiveTopFadeHeight))
        }
        if expectEmptyBand {
            check(bright == 0, "\(name): nenhum texto na faixa da câmera (\(bright) pixels claros)")
        } else {
            note("\(name): \(bright) pixels claros na faixa (linhas já lidas, esperado)")
        }
    }

    /// `--self-test-camera <deck.pptx>`: roteiro e respostas em vários estados, alturas e fontes,
    /// com a faixa real da câmera desenhada nas imagens; confere que nada fica atrás dela.
    static func runCamera(_ vm: PrompterViewModel, deck: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meeting = vm.meeting
        vm.followSpeech = false
        vm.slideSyncEnabled = false
        vm.showAnnotations = true
        vm.prompterTheme = .dark
        meeting.showAnswerInPrompter = true
        do { note(try await vm.importPresentation(from: deck)) } catch { check(false, "importar: \(error)") }
        if let screen = prompterWindow?.screen {
            note(String(format: "tela %@: safeAreaInsets.top %.0f, áreas %.0f e %.0f; câmera %.0f px de largura; escondido no topo do prompter %.0f px; topo livre %.0f px",
                        screen.localizedName, screen.safeAreaInsets.top,
                        screen.auxiliaryTopLeftArea?.width ?? 0, screen.auxiliaryTopRightArea?.width ?? 0,
                        vm.cameraWidth, vm.cameraHiddenHeight, vm.topClearance))
        }
        let longText = (1...14).map { "• Ponto \($0) da resposta longa, com texto suficiente para ocupar mais de uma linha no prompter." }
            .joined(separator: "\n")
        for (height, font) in [(180.0, 12.0), (110.0, 12.0), (300.0, 20.0)] {
            vm.prompterHeight = CGFloat(height)
            vm.fontSize = font
            await settle(1.2)
            let tag = "c\(Int(height))-f\(Int(font))"
            note("\(tag): altura útil mínima \(Int(vm.minimumUsefulPrompterHeight)) px")
            vm.showScript()
            vm.goToTop(); await settle(0.8)
            await checkCamera(vm, "\(tag)-roteiro-topo")
            vm.moveLines(6); await settle(0.8)
            await checkCamera(vm, "\(tag)-roteiro-meio")
            vm.goToEnd(); await settle(1)
            await checkCamera(vm, "\(tag)-roteiro-fim")

            meeting.insertAnswerForTest(question: "Qual foi a redução das paradas?", text: "As paradas caíram 32% em seis meses.")
            await checkCamera(vm, "\(tag)-resposta-curta")
            meeting.insertAnswerForTest(question: "Explique o método inteiro, passo a passo, com detalhes", text: longText)
            await checkCamera(vm, "\(tag)-resposta-longa-topo")
            vm.moveLines(4); await settle(0.6)
            await checkCamera(vm, "\(tag)-resposta-longa-meio")
            vm.goToEnd(); await settle(0.8)
            let layout = vm.preparedLayout()
            let lastBottom = vm.textTopInset + layout.textHeight - vm.offset
            check(lastBottom <= vm.visibleHeight + 0.5 && lastBottom > vm.textTopInset,
                  String(format: "%@: fim da resposta longa visível (%.0f de %.0f)", tag, lastBottom, vm.visibleHeight))
            await checkCamera(vm, "\(tag)-resposta-longa-fim")
            meeting.insertAnswerForTest(question: "Pergunta ainda sendo respondida", text: "", streaming: true)
            await checkCamera(vm, "\(tag)-pensando")
            meeting.insertAnswerForTest(question: "Pergunta com erro", text: "", warning: "Sem conexão com o Claude.")
            await checkCamera(vm, "\(tag)-erro")
            vm.questionRecorder.setStateForTest(.recording, transcript: "Professor, quanto caíram as paradas não planejadas no piloto")
            await checkCamera(vm, "\(tag)-gravando")
            vm.questionRecorder.setStateForTest(.confirming, draft: "Em qual fábrica foi feito o piloto?")
            await checkCamera(vm, "\(tag)-confirmar")
            vm.questionRecorder.setStateForTest(.idle)
            vm.showScript(); await settle(0.8)
            await checkCamera(vm, "\(tag)-roteiro-de-volta")
        }
        meeting.clearHistory()
        note(failures == 0 ? "TUDO OK" : "\(failures) FALHA(S)")
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("relatorio-camera.txt"), atomically: true, encoding: .utf8)
        if args.contains("--quit-after-test") { NSApp.terminate(nil) }
    }

    // MARK: Áudio do computador

    private static func shell(_ path: String, _ arguments: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        try? p.run()
        p.waitUntilExit()
    }

    /// Grava enquanto este próprio app toca uma fala nas caixas de som. O microfone ouve esse som na
    /// sala; a captura do computador exclui o som deste app. Devolve o que foi transcrito.
    private static func recordOwnSound(_ vm: PrompterViewModel, file: URL, tag: String) async -> String {
        let recorder = vm.questionRecorder
        vm.questionButtonTapped()
        for _ in 0..<20 where recorder.phase != .recording { await settle(0.25) }
        check(recorder.phase == .recording, "\(tag): gravando")
        note("\(tag): microfone do app ligado: \(vm.micSource.isRunning)")
        if recorder.source == .meetingAudio { check(!vm.micSource.isRunning, "\(tag): microfone desligado") }
        let sound = NSSound(contentsOf: file, byReference: true)
        var before: Float = 0
        for _ in 0..<10 { await settle(0.2); before = max(before, recorder.level) }
        // Alto-falantes do MacBook, mesmo com fone: o microfone precisa ouvir o som na sala.
        sound?.playbackDeviceIdentifier = "BuiltInSpeakerDevice"
        note("\(tag): tocando \(sound?.play() == true), \(sound?.duration ?? 0) s")
        var maxLevel: Float = 0
        for _ in 0..<20 { await settle(0.2); maxLevel = max(maxLevel, recorder.level) }
        sound?.stop()
        // Para e usa a leitura final, como num clique.
        recorder.stop()
        for _ in 0..<40 where recorder.isActive { await settle(0.2) }
        // `transcript`, e não `draft`: o campo da barra ganha o foco e aceita o que for digitado.
        let heard = recorder.lastStopReason == "vazia" ? "" : recorder.transcript
        note(String(format: "%@: nível antes %.2f, tocando %.2f; ouvido \"%@\"", tag, before, maxLevel, heard))
        note("\(tag): " + recorder.events.suffix(6).joined(separator: " | "))
        recorder.cancel()
        await settle(0.5)
        return heard
    }

    /// `--self-test-system-audio`: com a fonte "Áudio do computador", o som de outro app entra (até
    /// com o Mac sem som), o microfone e o som deste app não entram, e a resposta chega ao prompter.
    static func runSystemAudio(_ vm: PrompterViewModel) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let recorder = vm.questionRecorder
        note("fonte ao abrir: \(recorder.source.label)")
        check(CGPreflightScreenCaptureAccess(), "permissão de Gravação de Tela e Áudio do Sistema")
        vm.followSpeech = false
        recorder.autoStop = true
        recorder.sendWithoutConfirm = false
        recorder.source = .meetingAudio
        check(vm.questionButtonHelp.contains("áudio do computador"), "dica do botão: \(vm.questionButtonHelp)")

        for _ in 0..<120 where vm.meeting.isLoadingKnowledge { await settle(0.5) }
        note("base: \(vm.meeting.knowledgeSummary.prefix(60))")

        // 1) Outro app falando.
        let questions = ["Quantos sensores de vibração foram usados?",
                         "Por que você escolheu o acelerômetro de baixo custo, e quais foram as principais limitações que encontrou nos ensaios de fresamento?",
                         "Gostaria de entender melhor a sua metodologia. Como você garantiu que os dois sensores medissem a mesma vibração durante a usinagem?"]
        for (i, question) in questions.enumerated() {
            _ = await recordSpoken(vm, question, tag: "s\(i + 1)", clickStop: false, expectLive: false)
            let heard = Set(TextNormalizer.words(recorder.draft)), said = TextNormalizer.words(question)
            let hits = said.filter { heard.contains($0) }.count
            check(hits * 10 >= said.count * 7, "s\(i + 1): \(hits) de \(said.count) palavras: \"\(recorder.draft)\"")
            // A voz sintética às vezes troca letras no fim ("freamento"); o começo da palavra basta.
            check(said.last.map { last in heard.contains { $0.hasPrefix(last.prefix(3)) } } == true, "s\(i + 1): a última palavra entrou")
            recorder.cancel(); await settle(0.5)
        }

        // 2) Mac sem som (como com fone): o microfone não tem o que ouvir, e a captura continua.
        shell("/usr/bin/osascript", ["-e", "set volume output muted true"])
        _ = await recordSpoken(vm, questions[0], tag: "s4-mudo", clickStop: false, expectLive: false)
        shell("/usr/bin/osascript", ["-e", "set volume output muted false"])
        check(recorder.draft.lowercased().contains("vibra"), "s4: com o Mac sem som, ouviu \"\(recorder.draft)\"")
        recorder.cancel(); await settle(0.5)

        // 3) O mesmo som na sala: pelo microfone entra; pelo áudio do computador, não.
        let file = dir.appendingPathComponent("fala.aiff")
        shell("/usr/bin/say", ["-v", "Luciana", "-o", file.path, questions[0]])
        recorder.source = .microphone
        let byMic = await recordOwnSound(vm, file: file, tag: "controle-microfone")
        check(!byMic.isEmpty, "controle: o microfone ouve esse som na sala")
        recorder.source = .meetingAudio
        let bySystem = await recordOwnSound(vm, file: file, tag: "so-microfone")
        check(bySystem.isEmpty, "com Áudio do computador, o som que só o microfone ouve não entra")

        // 4) De ponta a ponta, com a base configurada.
        recorder.sendWithoutConfirm = true
        _ = await recordSpoken(vm, "Qual é o objetivo principal da sua dissertação?", tag: "s5", clickStop: false)
        let answer = await waitAnswer(vm, "s5")
        check(answer?.warning == nil && answer?.text.isEmpty == false && vm.answerMode, "s5: resposta no prompter")
        snapshot(prompterWindow, "s5-prompter-resposta")
        // Com outra resposta na lista, o cabeçalho da gravação precisa caber.
        vm.meeting.insertAnswerForTest(question: "Outra", text: "Outra")
        recorder.setStateForTest(.recording); await settle(0.5)
        snapshot(prompterWindow, "s6-prompter-ouvindo")
        recorder.setStateForTest(.problem(.screenRecordingDenied)); await settle(0.5)
        check(vm.questionButtonState == .problem && recorder.issue?.settingsURL != nil, "sem permissão: \(vm.questionButtonHelp)")
        snapshot(sidePanelWindow, "s7-painel-sem-permissao")
        recorder.clearProblem()
        vm.showScript()

        note(failures == 0 ? "TUDO OK" : "\(failures) FALHA(S)")
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("relatorio-audio-computador.txt"), atomically: true, encoding: .utf8)
        if args.contains("--quit-after-test") { NSApp.terminate(nil) }
    }

    // MARK: Perguntas longas

    /// Uma pergunta do plano (JSON fora do repositório, para não trazer dados de ninguém).
    private struct PlannedQuestion: Decodable {
        let tag: String
        let say: String          // aceita [[slnc 2000]] para as pausas
        var source: String?      // "system" (padrão) ou "mic"
        var ask: Bool?           // envia ao Claude (padrão: não)
        var rate: Int?
        var event: String?       // dropCapture, dropLive, output, offline, online
        var at: Double?          // segundos depois de começar a falar
        var snap: Bool?
        var external: Bool?      // outro app já está falando: só grava
        var typed: Bool?         // campo de pergunta, sem voz
        var micFile: String?     // toca este arquivo no lugar do microfone (com source "mic" e external)
        var preroll: Double?     // a fala começa N segundos antes do clique (a chamada já está tocando)
        var clickAfter: Double?  // clica para parar N segundos depois da fala
    }
    private struct QuestionPlan: Decodable {
        var device: String?      // saída de som do `say` (outro app, para não tocar na sala)
        var silence: Double?
        var items: [PlannedQuestion]
    }

    /// Memória do app em MB (a mesma do Monitor de Atividade).
    static func memoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// Tempo de CPU usado pelo app até agora, em segundos.
    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    /// `--self-test-questions <plano.json>`: fala cada pergunta, grava pelo botão, e registra o que
    /// foi ouvido, os tempos, a resposta, a memória e a CPU em perguntas.jsonl.
    static func runQuestions(_ vm: PrompterViewModel, plan url: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("perguntas.jsonl")
        try? Data().write(to: out)
        guard let data = try? Data(contentsOf: url), let plan = try? JSONDecoder().decode(QuestionPlan.self, from: data) else {
            return NSApp.terminate(nil)
        }
        for _ in 0..<240 where vm.meeting.isLoadingKnowledge { await settle(0.5) }
        vm.followSpeech = false
        for item in plan.items {
            let result = await runQuestion(vm, item, plan: plan)
            if let line = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
               let handle = try? FileHandle(forWritingTo: out) {
                handle.seekToEndOfFile()
                handle.write(line + Data("\n".utf8))
                try? handle.close()
            }
        }
        vm.showScript()
        if args.contains("--quit-after-test") { NSApp.terminate(nil) }
    }

    private static func runQuestion(_ vm: PrompterViewModel, _ item: PlannedQuestion, plan: QuestionPlan) async -> [String: Any] {
        if item.typed == true {
            let sentAt = Date()
            vm.meeting.ask(item.say)
            var result: [String: Any] = ["tag": item.tag, "said": item.say, "heard": item.say, "speech": 0, "cutEarly": false, "stop": "digitada", "endToQuestion": 0]
            await collectAnswer(vm, item, sentAt: sentAt, into: &result)
            result["memoryMB"] = memoryMB()
            result["cpuPercent"] = 0
            return result
        }
        let recorder = vm.questionRecorder
        recorder.source = item.source == "mic" ? .microphone : .meetingAudio
        if let file = item.micFile { MicrophoneSource.testFile = URL(fileURLWithPath: file) }
        recorder.autoStop = item.clickAfter == nil
        recorder.silenceSeconds = plan.silence ?? QuestionRecorder.defaultSilence
        recorder.sendWithoutConfirm = true
        let realHandler = recorder.onQuestion
        defer { recorder.onQuestion = realHandler }
        var heard = ""
        var heardAt: Date?
        recorder.onQuestion = { text in
            heard = text
            heardAt = Date()
            if item.ask == true { realHandler?(text) }
        }
        let cpu0 = cpuSeconds(), t0 = Date()
        var started = false
        func press() async {
            vm.questionButtonTapped()
            for _ in 0..<40 where recorder.phase != .recording { await settle(0.1) }
            started = recorder.phase == .recording
        }
        if item.preroll == nil {
            await press()
            // O ScreenCaptureKit exclui o som dos processos abertos por este app que já existem quando
            // a captura começa. Com o `say` logo em seguida, às vezes ele ficava de fora.
            await settle(1)
        }

        let flag = SpeakFlag()
        var speechEnd = Date()
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = (item.source == "mic" ? [] : plan.device.map { ["-a", $0] } ?? [])
            + ["-v", "Luciana", "-r", "\(item.rate ?? 170)", item.say]
        say.terminationHandler = { _ in DispatchQueue.main.async { speechEnd = Date(); flag.done = true } }
        let speechStart = Date()
        if item.external == true { flag.done = true } else {
            do { try say.run() } catch { flag.done = true }
        }
        if let wait = item.preroll {
            await settle(wait)
            await press()
        }
        var eventDone = item.event == nil
        var maxLive = 0
        var snapped = false
        while !flag.done || recorder.isActive {
            await settle(0.2)
            maxLive = max(maxLive, recorder.transcript.count)
            if !eventDone, Date().timeIntervalSince(speechStart) >= (item.at ?? 2) {
                eventDone = true
                switch item.event {
                case "dropCapture": await recorder.dropCaptureForTest()
                case "dropLive": recorder.dropLiveRecognitionForTest()
                case "offline": ClaudeCodeClient.simulateOffline = true; vm.meeting.restartClaudeForTest()
                case "online": ClaudeCodeClient.simulateOffline = false
                default: break
                }
            }
            if item.snap == true, !snapped, recorder.transcript.count > 250 {
                snapped = true
                await settle(0.8)
                snapshot(prompterWindow, "\(item.tag)-gravando")
            }
            if let wait = item.clickAfter, flag.done, recorder.phase == .recording,
               Date().timeIntervalSince(speechEnd) >= wait { recorder.stop() }
            if item.external == true, Date().timeIntervalSince(t0) > 260 { recorder.stop(reason: "limite do teste") }
            if Date().timeIntervalSince(t0) > 900 { break }
        }
        let cut = !flag.done || (heardAt.map { $0 < speechEnd } ?? false)
        var result: [String: Any] = [
            "tag": item.tag, "said": item.say, "heard": heard, "started": started, "cutEarly": cut,
            "stop": recorder.lastStopReason, "speech": speechEnd.timeIntervalSince(speechStart),
            "endToQuestion": heardAt.map { $0.timeIntervalSince(speechEnd) } ?? -1,
            "liveChars": maxLive, "issue": recorder.issue?.message ?? "",
            "events": Array(recorder.events.filter { $0.contains("[") || $0.contains("leitura") }.suffix(12))
        ]
        if item.ask == true, let sentAt = heardAt { await collectAnswer(vm, item, sentAt: sentAt, into: &result) }
        recorder.clearProblem()
        result["memoryMB"] = memoryMB()
        result["cpuPercent"] = (cpuSeconds() - cpu0) / Date().timeIntervalSince(t0) * 100
        await settle(0.5)
        return result
    }

    private static func collectAnswer(_ vm: PrompterViewModel, _ item: PlannedQuestion, sentAt: Date, into result: inout [String: Any]) async {
        var first: Double?
        var notices: [String] = []
        for _ in 0..<1200 {
            await settle(0.1)
            guard let answer = vm.meeting.answers.first else { continue }
            if first == nil, !answer.text.isEmpty { first = Date().timeIntervalSince(sentAt) }
            if let n = answer.notice, notices.last != n {
                notices.append(n)
                snapshot(prompterWindow, "\(item.tag)-aviso-\(notices.count)")
            }
            if notices.count == 1, item.event == "offline", item.tag.hasSuffix("volta") { ClaudeCodeClient.simulateOffline = false }
            if !answer.isStreaming { break }
        }
        let answer = vm.meeting.answers.first
        result["first"] = first ?? -1
        result["total"] = Date().timeIntervalSince(sentAt)
        result["answer"] = answer?.text ?? ""
        result["warning"] = answer?.warning ?? ""
        result["notices"] = notices
        result["answerMode"] = vm.answerMode
        if item.snap == true || answer?.warning != nil {
            await settle(0.5)
            snapshot(prompterWindow, "\(item.tag)-resposta")
        }
    }

    // MARK: Perguntas previstas

    private struct ExpectedPlan: Decodable {
        struct Item: Decodable { let question: String; let answer: String; let source: String }
        let items: [Item]
    }

    /// Posição horizontal de cada botão na janela do teste.
    private enum Button: Double { case add = 56, duplicate = 142, up = 428, down = 474 }

    private static func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// `--self-test-expected <plano.json>`: cadastra perguntas digitando na aba, edita, ordena, duplica
    /// e confere o arquivo salvo. `--self-test-expected-reopen`: confere depois de reabrir e apaga só elas.
    static func runExpected(_ vm: PrompterViewModel, plan url: URL, reopened: Bool) async {
        log = []; failures = 0
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: url), let plan = try? JSONDecoder().decode(ExpectedPlan.self, from: data) else { return NSApp.terminate(nil) }
        let meeting = vm.meeting
        func current() -> [MeetingPrep.ExpectedQA] { meeting.prep.expectedQA }
        func index(_ question: String) -> Int? { current().firstIndex { $0.question == question } }
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 510, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Autoteste"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ExpectedQuestionsTabView(meeting: meeting)
            .frame(width: 510, height: 640).background(Color(nsColor: .windowBackgroundColor)))
        window.makeKeyAndOrderFront(nil)
        await settle(1)
        let edited = plan.items[0].answer + " Editada."

        func type(_ text: String, into view: NSView?) async {
            guard let view else { return check(false, "campo não encontrado") }
            window.makeFirstResponder(view)
            await settle(0.2)
            guard let editor = (view as? NSTextView) ?? (view as? NSTextField)?.currentEditor() as? NSTextView else { return check(false, "campo sem edição") }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            await settle(0.3)
        }
        func field(_ placeholder: String) -> NSView? { views(NSTextField.self, in: window.contentView).first { $0.placeholderString == placeholder } }
        func answerEditor() -> NSView? { views(NSTextView.self, in: window.contentView).first { !$0.isFieldEditor } }
        // Os botões do SwiftUI não são NSView: o clique vai na posição deles, na linha logo abaixo da lista.
        func click(_ button: Button) async {
            guard let list = views(NSScrollView.self, in: window.contentView).first(where: { $0.documentView is NSTableView }) else {
                return check(false, "lista não encontrada")
            }
            let point = NSPoint(x: button.rawValue, y: list.convert(list.bounds, to: nil).minY - 20)
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                NSApp.postEvent(event, atStart: false)
            }
            await settle(0.7)
        }

        if !reopened {
            let before = current()
            for item in plan.items {
                await click(.add)
                await type(item.question, into: field("Pergunta"))
                await type(item.answer, into: answerEditor())
                await type(item.source, into: field("Fonte (opcional)"))
            }
            check(Array(current().dropLast(plan.items.count)) == before, "as \(before.count) perguntas que já existiam continuam iguais")
            check(current().suffix(plan.items.count).map(\.answer) == plan.items.map(\.answer), "\(plan.items.count) perguntas cadastradas pela tela")
            snapshot(window, "previstas-tela")
            // Ordenar, duplicar e excluir a cópia (a última cadastrada está escolhida).
            let last = plan.items[plan.items.count - 1].question
            await click(.up)
            check(index(last) == current().count - 2, "ordenou")
            await click(.down)
            check(index(last) == current().count - 1, "voltou à ordem")
            await click(.duplicate)
            check(current().count == before.count + plan.items.count + 1, "duplicou")
            meeting.editExpected { $0.removeAll { $0.question == last + " (cópia)" } }
            // Editar pela tela: a lista mostra só a encontrada na busca.
            await type(plan.items[0].question, into: field("Buscar"))
            snapshot(window, "previstas-busca")
            if let table = views(NSTableView.self, in: window.contentView).first {
                check(table.numberOfRows == 1, "busca encontrou \(table.numberOfRows)")
                table.selectRowIndexes([0], byExtendingSelection: false)
                await settle(0.5)
                await type(edited, into: answerEditor())
            } else { check(false, "lista não encontrada") }
            check(index(plan.items[0].question).map { current()[$0].answer } == edited, "editou pela tela")
            // Importação: uma nova, uma atualizada, uma igual.
            let file = ExpectedQuestions.markdown([.init(question: "Pergunta nova do arquivo de teste?", answer: "Resposta nova."),
                                                   .init(question: plan.items[1].question, answer: plan.items[1].answer + " Do arquivo."),
                                                   .init(question: last, answer: plan.items[plan.items.count - 1].answer)])
            let plan2 = ExpectedQuestions.plan(importing: ExpectedQuestions.parse(file), into: current())
            check(plan2.added.count == 1 && plan2.updated.count == 1 && plan2.unchanged == 1, "resumo da importação")
            check(meeting.importExpected(plan2), "importou com cópia de segurança")
            check(Array(current().prefix(before.count)) == before, "importar não mexeu nas que já existiam")
            let all = current()
            check(ExpectedQuestions.plan(importing: ExpectedQuestions.parse(ExpectedQuestions.markdown(all)), into: all).unchanged == all.count,
                  "exportar e importar devolve a mesma lista (\(all.count))")
            meeting.editExpected { $0.removeAll { $0.question == "Pergunta nova do arquivo de teste?" } }
        } else {
            check(index(plan.items[0].question).map { current()[$0].answer } == edited, "edição continua depois de reabrir")
            check(index(plan.items[1].question).map { current()[$0].answer } == plan.items[1].answer + " Do arquivo.", "importada continua depois de reabrir")
            check(plan.items.allSatisfy { item in index(item.question).map { current()[$0].source } == item.source }, "fontes continuam")
            meeting.editExpected { list in list.removeAll { item in plan.items.contains { $0.question == item.question } } }
            check(plan.items.allSatisfy { index($0.question) == nil }, "apagou só as de teste; ficaram \(current().count)")
        }
        note(failures == 0 ? "TUDO OK" : "\(failures) FALHA(S)")
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("relatorio-previstas\(reopened ? "-reabrir" : "").txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    // MARK: Esconder das gravações

    /// `--self-test-hide`: fotografa a região do prompter como o Teams, o Meet e o Zoom fazem ao
    /// compartilhar a tela inteira, com a opção "Esconder" desligada e ligada. Guarda só o recorte.
    static func runHide(_ vm: PrompterViewModel) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let window = prompterWindow, let screen = window.screen else { return NSApp.terminate(nil) }
        for hide in [false, true] {
            vm.hideFromScreenRecording = hide
            await settle(1.5)
            let seen = await prompterVisibleToCapture(window, screen: screen, name: hide ? "esconder-ligado" : "esconder-desligado")
            note("esconder=\(hide): prompter aparece na captura=\(seen.map(String.init) ?? "falhou")")
            check(seen == !hide, hide ? "com Esconder ligado, quem vê a tela compartilhada não vê o prompter"
                                      : "com Esconder desligado, o prompter aparece (controle)")
        }
        note(failures == 0 ? "TUDO OK" : "\(failures) FALHA(S)")
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("relatorio-esconder.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    private static func prompterVisibleToCapture(_ window: NSWindow, screen: NSScreen, name: String) async -> Bool? {
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == id }) else { return nil }
        // Compartilhar a tela inteira: um filtro do monitor, sem excluir nada.
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: window.frame.minX - screen.frame.minX, y: 0, width: window.frame.width, height: window.frame.height)
        config.width = Int(window.frame.width) * 2
        config.height = Int(window.frame.height) * 2
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: config) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        // O fundo do prompter é preto: se quase todo o miolo é preto, ele está lá.
        var dark = 0, total = 0
        for x in stride(from: 20, to: bitmap.pixelsWide - 40, by: 6) {
            for y in stride(from: 90, to: bitmap.pixelsHigh - 40, by: 6) {
                total += 1
                if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.brightnessComponent < 0.06 { dark += 1 }
            }
        }
        note("\(name): \(dark * 100 / max(total, 1))% do miolo é preto")
        return dark * 100 / max(total, 1) > 45
    }

    // MARK: Ensaio completo

    /// `--self-test-rehearsal <deck.pptx ou -> <pasta>`: importa a apresentação e "lê" o roteiro com
    /// slide-001.wav, slide-002.wav… no lugar do microfone, avisando a troca de slide como o
    /// PowerPoint faria. Registra a posição, a memória e a CPU a cada slide em ensaio.jsonl.
    static func runRehearsal(_ vm: PrompterViewModel, deck: URL, audio: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("ensaio.jsonl")
        try? Data().write(to: out)
        func write(_ object: [String: Any]) {
            guard let line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
                  let handle = try? FileHandle(forWritingTo: out) else { return }
            handle.seekToEndOfFile()
            handle.write(line + Data("\n".utf8))
            try? handle.close()
        }
        // "-": usa o roteiro que já está no prompter.
        if deck.lastPathComponent != "-" {
            do { write(["import": try await vm.importPresentation(from: deck)]) } catch { write(["import": "erro: \(error)"]) }
        }
        for _ in 0..<240 where vm.meeting.isLoadingKnowledge { await settle(0.5) }
        vm.slideSyncEnabled = false // o PowerPoint de verdade pode estar aberto em outro slide
        await settle(1)
        vm.goToTop()
        let slides = ScriptMarkers.slideOffsets(in: vm.scriptBaseText)
        let wholeFile = audio.appendingPathComponent("tudo.wav")
        struct Cue: Decodable { let slide: Int; let start: Double; let end: Double }
        guard let data = try? Data(contentsOf: audio.appendingPathComponent("marcas.json")),
              let cues = try? JSONDecoder().decode([Cue].self, from: data) else {
            write(["erro": "sem marcas.json"])
            return NSApp.terminate(nil)
        }
        let start0 = Date(), cpu0 = cpuSeconds()
        write(["inicio": true, "slides": slides.count, "memoryMB": memoryMB()])
        MicrophoneSource.testFile = wholeFile
        vm.followSpeech = true
        for _ in 0..<40 where vm.listenState != .listening { await settle(0.25) }
        let begin = Date()
        var cpuLast = cpuSeconds(), timeLast = Date()
        for cue in cues {
            // Amostra perto do fim da fala do slide: o prompter precisa estar no fim do trecho dele.
            while Date().timeIntervalSince(begin) < cue.end - 1 { await settle(0.2) }
            let position = vm.readCharacterCount
            let from = slides.first { $0.number == cue.slide }?.offset ?? 0
            let to = slides.first { $0.offset > from }?.offset ?? vm.scriptBaseText.count
            let now = Date(), cpu = cpuSeconds()
            write(["slide": cue.slide, "t": now.timeIntervalSince(begin), "pos": position, "from": from, "to": to,
                   "status": vm.followStatus, "issue": vm.followIssue?.message ?? "", "memoryMB": memoryMB(),
                   "cpuPercent": (cpu - cpuLast) / now.timeIntervalSince(timeLast) * 100,
                   "atReadingLine": vm.characterAtReadingLine, "heard": vm.lastHeard])
            cpuLast = cpu
            timeLast = now
        }
        await settle(3)
        snapshot(prompterWindow, "ensaio-fim")
        write(["fimDoRoteiro": true, "offset": vm.offset, "max": vm.maxOffset, "minutos": Date().timeIntervalSince(begin) / 60,
               "cpuMedia": (cpuSeconds() - cpu0) / Date().timeIntervalSince(start0) * 100, "memoryMB": memoryMB()])
        let before = vm.offset
        MicrophoneSource.testFile = audio.appendingPathComponent("silencio.wav")
        // Perguntas no fim, com "Seguir minha fala" ainda ligado, como na defesa.
        if let i = args.firstIndex(of: "--then-questions"), i + 1 < args.count,
           let data = try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])),
           let plan = try? JSONDecoder().decode(QuestionPlan.self, from: data) {
            let questions = dir.appendingPathComponent("perguntas.jsonl")
            try? Data().write(to: questions)
            for item in plan.items {
                let result = await runQuestion(vm, item, plan: plan)
                if let line = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
                   let handle = try? FileHandle(forWritingTo: questions) {
                    handle.seekToEndOfFile()
                    handle.write(line + Data("\n".utf8))
                    try? handle.close()
                }
            }
        }
        vm.showScript()
        await settle(1)
        write(["voltaAoRoteiro": abs(vm.offset - before) < 1, "offset": vm.offset, "antes": before,
               "seguindo": vm.followSpeech, "status": vm.followStatus, "memoryMB": memoryMB()])
        vm.followSpeech = false
        if args.contains("--quit-after-test") { NSApp.terminate(nil) }
    }
}
