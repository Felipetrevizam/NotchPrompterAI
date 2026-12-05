// Servidor MCP (stdio) do NotchPrompter.
//
// O Claude Desktop ou o Claude Code abre este executável e conversa por JSON-RPC, uma mensagem
// por linha. Cada chamada de ferramenta é repassada ao app pelo socket local
// (~/Library/Application Support/NotchPrompter/control.sock). Se o app estiver fechado, ele é aberto.
import Foundation
import PrompterCore

setvbuf(stdout, nil, _IOLBF, 0)

let bundleID = "io.github.felipetrevizam.notchprompter"

func log(_ message: String) {
    FileHandle.standardError.write(Data("[notchprompter-mcp] \(message)\n".utf8))
}

/// .app que contém este executável (Contents/MacOS/notchprompter-mcp), se houver.
func enclosingApp() -> URL? {
    var url = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    for _ in 0..<3 { url.deleteLastPathComponent() }
    return url.pathExtension == "app" ? url : nil
}

func launchApp() {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    if let app = enclosingApp() {
        open.arguments = ["-g", app.path]
    } else {
        open.arguments = ["-g", "-b", bundleID]
    }
    open.standardOutput = FileHandle.nullDevice
    open.standardError = FileHandle.nullDevice
    try? open.run()
    open.waitUntilExit()
}

func forward(tool: String, arguments: [String: Any]) -> (ok: Bool, text: String) {
    guard let request = try? ControlMessage.request(tool: tool, arguments: arguments) else {
        return (false, "Não consegui montar o pedido.")
    }
    if let reply = try? LocalSocket.send(request, timeout: 120) {
        return ControlMessage.parseResponse(reply)
    }
    // App fechado (ou ainda abrindo): abre e tenta por até 15 s.
    launchApp()
    let deadline = Date().addingTimeInterval(15)
    var lastError = ""
    while Date() < deadline {
        Thread.sleep(forTimeInterval: 0.5)
        do {
            return ControlMessage.parseResponse(try LocalSocket.send(request, timeout: 120))
        } catch {
            lastError = error.localizedDescription
        }
    }
    return (false, "O NotchPrompter AI não respondeu (\(lastError)). Abra o app NotchPrompter AI (~/Applications/NotchPrompter.app) e tente de novo.")
}

let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
let core = MCPServerCore(version: version, call: forward)

while let line = readLine(strippingNewline: true) {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { continue }
    if let response = core.handle(line: Data(trimmed.utf8)) {
        FileHandle.standardOutput.write(response + Data("\n".utf8))
    }
}
