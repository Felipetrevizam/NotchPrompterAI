import Foundation

/// Registra o servidor MCP do NotchPrompter no app Claude (Desktop) e no Claude Code.
enum MCPInstaller {
    static let serverName = "notchprompter"

    struct Status {
        var desktop: String
        var desktopOK: Bool
        var code: String
        var codeOK: Bool
    }

    /// Executável MCP dentro do .app.
    static var executable: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/notchprompter-mcp")
    }

    static var desktopConfig: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }

    // MARK: Estado

    static func status() -> Status {
        var status = Status(desktop: "", desktopOK: false, code: "", codeOK: false)
        if let entry = desktopEntry() {
            status.desktopOK = entry == executable.path
            status.desktop = status.desktopOK ? "Instalado no app Claude." : "Instalado no app Claude, mas apontando para outro caminho (\(entry))."
        } else {
            status.desktop = FileManager.default.fileExists(atPath: desktopConfig.deletingLastPathComponent().path)
                ? "Ainda não instalado no app Claude." : "App Claude (Desktop) não encontrado neste Mac."
        }
        if let claude = ClaudeCodeClient.locateBinary() {
            let (code, out) = run(claude, ["mcp", "get", serverName])
            status.codeOK = code == 0 && out.contains(executable.path)
            status.code = status.codeOK ? "Instalado no Claude Code (todas as pastas)."
                : (code == 0 ? "Instalado no Claude Code, mas com outro caminho." : "Ainda não instalado no Claude Code.")
        } else {
            status.code = "Claude Code não encontrado neste Mac."
        }
        return status
    }

    private static func desktopEntry() -> String? {
        guard let data = try? Data(contentsOf: desktopConfig),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = json["mcpServers"] as? [String: Any],
              let entry = servers[serverName] as? [String: Any] else { return nil }
        return entry["command"] as? String
    }

    // MARK: Instalação

    /// Instala nos dois. Devolve um relatório em texto.
    static func install() -> String {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            return "Não encontrei \(executable.path). Recompile o app com scripts/build-app.sh."
        }
        return [installDesktop(), installCode()].joined(separator: "\n")
    }

    /// Acrescenta "notchprompter" em mcpServers, com backup do arquivo antes, sem mexer nas outras entradas.
    static func installDesktop() -> String {
        let fm = FileManager.default
        let dir = desktopConfig.deletingLastPathComponent()
        guard fm.fileExists(atPath: dir.path) else {
            return "App Claude (Desktop): não encontrado (sem \(dir.path)); nada alterado."
        }
        var json: [String: Any] = [:]
        if let data = try? Data(contentsOf: desktopConfig) {
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "App Claude (Desktop): \(desktopConfig.lastPathComponent) não é um JSON válido; não alterei nada."
            }
            json = parsed
        }
        var servers = json["mcpServers"] as? [String: Any] ?? [:]
        let entry: [String: Any] = ["command": executable.path, "args": [String]()]
        if let current = servers[serverName] as? [String: Any], current["command"] as? String == executable.path {
            return "App Claude (Desktop): já estava instalado."
        }
        var backupNote = ""
        if fm.fileExists(atPath: desktopConfig.path) {
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyyMMdd-HHmmss"
            let backup = dir.appendingPathComponent("claude_desktop_config.backup-\(stamp.string(from: Date())).json")
            do {
                try fm.copyItem(at: desktopConfig, to: backup)
                backupNote = " Backup: \(backup.path)"
            } catch {
                return "App Claude (Desktop): não consegui fazer o backup (\(error.localizedDescription)); nada alterado."
            }
        }
        servers[serverName] = entry
        json["mcpServers"] = servers
        do {
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .withoutEscapingSlashes])
            try data.write(to: desktopConfig, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: desktopConfig.path)
        } catch {
            return "App Claude (Desktop): não consegui gravar a configuração (\(error.localizedDescription))."
        }
        return "App Claude (Desktop): instalado. Feche o app Claude (⌘Q) e abra de novo para ele carregar.\(backupNote)"
    }

    /// `claude mcp add --scope user notchprompter -- <executável>`.
    static func installCode() -> String {
        guard let claude = ClaudeCodeClient.locateBinary() else {
            return "Claude Code: não encontrado; nada alterado."
        }
        let (getCode, getOut) = run(claude, ["mcp", "get", serverName])
        if getCode == 0 {
            if getOut.contains(executable.path) { return "Claude Code: já estava instalado." }
            _ = run(claude, ["mcp", "remove", "--scope", "user", serverName])
        }
        let (code, out) = run(claude, ["mcp", "add", "--scope", "user", serverName, "--", executable.path])
        return code == 0
            ? "Claude Code: instalado para todas as pastas (sessões novas já enxergam)."
            : "Claude Code: falhou (\(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))."
    }

    // MARK: Processo

    @discardableResult
    static func run(_ binary: String, _ arguments: [String]) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDECODE" {
            env.removeValue(forKey: key)
        }
        env["PATH"] = [(binary as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin",
                       "/usr/bin", "/bin", env["PATH"] ?? ""].joined(separator: ":")
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
