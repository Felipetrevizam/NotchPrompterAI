import Foundation
import PrompterCore

/// Respostas pelo Claude Code (CLI `claude`) instalado e logado neste Mac, usando a assinatura
/// da pessoa em vez de créditos da API.
///
/// Mantém um processo `claude -p --input-format stream-json` aberto: cada pergunta é uma
/// mensagem nova no stdin e o texto chega em stream pelo stdout. Sem ferramentas (só texto),
/// numa pasta vazia, sem ANTHROPIC_API_KEY no ambiente. O processo é reiniciado quando a base
/// ou o modelo mudam, a cada `maxQuestionsPerSession` perguntas, ou se uma pergunta nova
/// chega enquanto a anterior ainda está sendo respondida.
final class ClaudeCodeClient {
    enum ClientError: LocalizedError {
        case notInstalled
        case failure(ClaudeCodeFailure)

        var errorDescription: String? {
            switch self {
            case .notInstalled:
                return "Não encontrei o Claude Code neste Mac. Instale-o e rode `claude` no Terminal para fazer login."
            case .failure(let failure):
                return failure.message()
            }
        }
    }

    enum Event {
        case text(String)
        case stop(String)
        /// Sem conexão: tentando de novo (o texto parcial, se havia, vai ser refeito).
        case reconnecting
        /// Nenhuma palavra ainda, sem erro.
        case slow
    }

    /// Aliases aceitos pelo `claude --model`.
    static let models: [(id: String, name: String)] = [
        ("sonnet", "Sonnet (rápido)"),
        ("haiku", "Haiku (mais leve)"),
        ("opus", "Opus (mais capaz)")
    ]
    static let defaultModel = "sonnet"

    private let maxQuestionsPerSession = 8
    private let queue = DispatchQueue(label: "notchprompter.claude-code")

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var buffer = Data()
    private var stderrTail = ""
    private var sessionKey = ""
    private var questionsInSession = 0
    private var busy = false
    private var onEvent: ((Event) -> Void)?
    private var onDone: ((Error?) -> Void)?
    private var sawText = false
    /// Pergunta em andamento, para reenviar a um processo novo.
    private var pending: (message: Data, model: String, systemPrompt: String)?
    private var askedAt = Date()
    private var retriedAfterCrash = false
    private var limitResetsAt: Date?
    /// Muda a cada pergunta: invalida os avisos de demora da anterior.
    private var askNumber = 0
    private let slowAfter: TimeInterval = 25
    private let giveUpAfter: TimeInterval = 75

    init() {
        // Escrever para um processo que acabou de morrer derrubaria o app com SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
    }

    // MARK: Localizar o binário

    /// Apps abertos pelo Finder não herdam o PATH do terminal: pergunta ao shell de login
    /// e tenta os caminhos comuns.
    static func locateBinary() -> String? {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", "command -v claude"]
        let pipe = Pipe()
        shell.standardOutput = pipe
        shell.standardError = FileHandle.nullDevice
        if (try? shell.run()) != nil {
            shell.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let path = out.split(separator: "\n").last.map(String.init), path.hasPrefix("/"),
               FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for path in ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                     "\(home)/.claude/local/claude"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private lazy var binary: String? = Self.locateBinary()

    /// Autoteste: processos novos ficam sem internet.
    static var simulateOffline = false

    var isAvailable: Bool { binary != nil }

    // MARK: Pastas fora do iCloud

    private static var workDir: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotchPrompter/claude-code", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("cwd"), withIntermediateDirectories: true)
        return dir
    }

    // MARK: API pública (main thread)

    /// Abre o processo antes da primeira pergunta, para ela já sair rápida.
    func prewarm(model: String, systemPrompt: String) {
        queue.async { [self] in
            // Base nova no meio de uma resposta: não derruba a resposta. A próxima pergunta já troca.
            guard !busy else { return }
            _ = try? ensureSession(model: model, systemPrompt: systemPrompt, forceRestart: false)
        }
    }

    func ask(model: String, systemPrompt: String, userText: String,
             onEvent: @escaping (Event) -> Void, onDone: @escaping (Error?) -> Void) {
        queue.async { [self] in
            // Pergunta nova durante uma resposta: encerra a antiga e começa de novo.
            if busy { finish(error: nil); terminate() }
            let restart = questionsInSession >= maxQuestionsPerSession
            do {
                try ensureSession(model: model, systemPrompt: systemPrompt, forceRestart: restart)
            } catch {
                DispatchQueue.main.async { onDone(error) }
                return
            }
            self.onEvent = onEvent
            self.onDone = onDone
            busy = true
            sawText = false
            retriedAfterCrash = false
            askedAt = Date()
            askNumber += 1
            watch(askNumber)
            questionsInSession += 1
            let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": userText]]
            guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
            let line = data + Data("\n".utf8)
            pending = (line, model, systemPrompt)
            do {
                try stdinHandle?.write(contentsOf: line)
            } catch {
                resendOrFail(.other("não recebeu a pergunta"))
            }
        }
    }

    /// Reenvia a pergunta a um processo novo. Devolve false se não deu para abrir.
    private func resend() -> Bool {
        guard busy, let pending else { return false }
        do {
            try ensureSession(model: pending.model, systemPrompt: pending.systemPrompt, forceRestart: true)
            try stdinHandle?.write(contentsOf: pending.message)
            questionsInSession = 1
            return true
        } catch { return false }
    }

    private func resendOrFail(_ failure: ClaudeCodeFailure) {
        if failure.isTransient, !sawText, !retriedAfterCrash {
            retriedAfterCrash = true
            if resend() { return }
        }
        finish(error: ClientError.failure(failure))
        terminate()
    }

    /// Sem isto, uma rede que não responde deixava "Pensando…" por minutos.
    private func watch(_ number: Int) {
        queue.asyncAfter(deadline: .now() + slowAfter) { [weak self] in
            guard let self, self.busy, self.askNumber == number, !self.sawText else { return }
            self.emit(.slow)
        }
        queue.asyncAfter(deadline: .now() + giveUpAfter) { [weak self] in
            guard let self, self.busy, self.askNumber == number, !self.sawText else { return }
            self.finish(error: ClientError.failure(.offline))
            self.terminate()
        }
    }

    func restartForTest() { queue.async { [self] in terminate() } }

    func cancel() {
        queue.async { [self] in
            if busy { finish(error: nil); terminate() }
        }
    }

    // MARK: Processo

    private func ensureSession(model: String, systemPrompt: String, forceRestart: Bool) throws {
        let key = model + "|" + String(systemPrompt.hashValue)
        if let process, process.isRunning, key == sessionKey, !forceRestart { return }
        terminate()
        guard let binary else { throw ClientError.notInstalled }

        let dir = Self.workDir
        let promptFile = dir.appendingPathComponent("system-prompt.txt")
        try systemPrompt.write(to: promptFile, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--model", model,
            "--tools", "",                       // só texto: nada de ler/editar arquivos ou rodar comandos
            "--system-prompt-file", promptFile.path,
            "--no-session-persistence",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--effort", "low"
        ]
        process.currentDirectoryURL = dir.appendingPathComponent("cwd")

        // Garante o uso da assinatura (login do Claude Code), nunca créditos de API.
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDECODE" {
            env.removeValue(forKey: key)
        }
        let binDir = (binary as NSString).deletingLastPathComponent
        env["PATH"] = [binDir, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", env["PATH"] ?? ""]
            .joined(separator: ":")
        // Autotestes: sem internet (proxy que não existe) e sem login (configuração vazia).
        let args = ProcessInfo.processInfo.arguments
        if Self.simulateOffline { env["HTTPS_PROXY"] = "http://127.0.0.1:9" }
        if args.contains("--fake-logout") { env["CLAUDE_CONFIG_DIR"] = dir.appendingPathComponent("sem-login").path }
        process.environment = env

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        buffer = Data()
        stderrTail = ""
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { self?.consume(stdout: data) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            self?.queue.async {
                guard let self else { return }
                self.stderrTail = String((self.stderrTail + text).suffix(2000))
            }
        }
        process.terminationHandler = { [weak self] proc in
            self?.queue.async {
                guard let self, self.process === proc else { return }
                self.process = nil
                self.stdinHandle = nil
                if self.busy {
                    let detail = self.stderrTail.isEmpty ? "o processo terminou (código \(proc.terminationStatus))" : self.stderrTail
                    self.resendOrFail(ClaudeCodeFailure.classify(detail, resetsAt: self.limitResetsAt))
                }
            }
        }

        try process.run()
        self.process = process
        self.stdinHandle = stdin.fileHandleForWriting
        sessionKey = key
        questionsInSession = 0
    }

    private func terminate() {
        guard let process else { return }
        self.process = nil
        stdinHandle = nil
        (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        (process.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }

    private func consume(stdout data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            handle(line: Data(line))
        }
    }

    private func handle(line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = json["type"] as? String else { return }
        switch type {
        case "stream_event":
            guard busy, let event = json["event"] as? [String: Any] else { return }
            if event["type"] as? String == "content_block_delta",
               let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
               let text = delta["text"] as? String {
                sawText = true
                emit(.text(text))
            } else if event["type"] as? String == "message_delta",
                      let delta = event["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String {
                emit(.stop(reason))
            }
        case "assistant":
            // Sem stream parcial (versões antigas do CLI): usa a mensagem completa.
            guard busy, !sawText, let message = json["message"] as? [String: Any],
                  // "<synthetic>" é o próprio CLI avisando um erro (login, limite); o "result" traz a falha.
                  message["model"] as? String != "<synthetic>",
                  let content = message["content"] as? [[String: Any]] else { return }
            let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            if !text.isEmpty { sawText = true; emit(.text(text)) }
        case "system":
            guard busy, json["subtype"] as? String == "api_retry" else { return }
            let attempt = json["attempt"] as? Int ?? 1
            guard json["error_status"] as? Int == nil || attempt > 1 else { return }
            sawText = false
            emit(.reconnecting)
            // O CLI espera cada vez mais entre as tentativas. Um processo novo volta logo que a
            // internet voltar.
            if attempt >= 5 {
                if Date().timeIntervalSince(askedAt) > giveUpAfter || !resend() {
                    finish(error: ClientError.failure(.offline))
                    terminate()
                }
            }
        case "rate_limit_event":
            if let info = json["rate_limit_info"] as? [String: Any], let at = info["resetsAt"] as? Double {
                limitResetsAt = Date(timeIntervalSince1970: at)
            }
        case "result":
            guard busy else { return }
            if json["is_error"] as? Bool == true {
                let detail = (json["result"] as? String) ?? (json["subtype"] as? String) ?? "erro"
                resendOrFail(ClaudeCodeFailure.classify(detail, resetsAt: limitResetsAt))
            } else {
                finish(error: nil)
            }
        default:
            break
        }
    }

    private func emit(_ event: Event) {
        guard let onEvent else { return }
        DispatchQueue.main.async { onEvent(event) }
    }

    private func finish(error: Error?) {
        busy = false
        // Sessão cheia: já abre a próxima, para a pergunta seguinte não esperar o processo.
        if error == nil, questionsInSession >= maxQuestionsPerSession, let pending {
            let number = askNumber
            queue.async { [self] in
                guard !busy, askNumber == number else { return }
                try? ensureSession(model: pending.model, systemPrompt: pending.systemPrompt, forceRestart: true)
            }
        }
        pending = nil
        let done = onDone
        onEvent = nil
        onDone = nil
        if let done { DispatchQueue.main.async { done(error) } }
    }
}
