import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Canal local entre o servidor MCP (`notchprompter-mcp`) e o app: um socket Unix numa pasta
/// só do usuário (permissão 700), com o socket em 600 e conferência do uid de quem conecta.
/// Nada escuta em rede. Cada conexão leva uma linha JSON e recebe uma linha JSON.
public enum LocalSocket {
    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/NotchPrompter", isDirectory: true)
    }

    public static var path: String { directory.appendingPathComponent("control.sock").path }

    /// Tamanho máximo de uma mensagem (roteiro, contexto…): 2 MB.
    public static let maxMessageBytes = 2 * 1024 * 1024

    public enum SocketError: LocalizedError {
        case system(String, Int32)
        case pathTooLong
        case tooLarge
        case closed

        public var errorDescription: String? {
            switch self {
            case .system(let call, let code): return "\(call) falhou: \(String(cString: strerror(code)))"
            case .pathTooLong: return "Caminho do socket longo demais."
            case .tooLarge: return "Mensagem grande demais."
            case .closed: return "Conexão fechada sem resposta."
            }
        }
    }

    static func address(for path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { throw SocketError.pathTooLong }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    // MARK: Leitura/escrita de uma linha

    static func readLine(_ fd: Int32) throws -> Data {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw SocketError.system("read", errno)
            }
            if n == 0 { break }
            data.append(contentsOf: chunk[0..<n])
            if data.count > maxMessageBytes { throw SocketError.tooLarge }
            if let newline = data.firstIndex(of: UInt8(ascii: "\n")) { return data[data.startIndex..<newline] }
        }
        if data.isEmpty { throw SocketError.closed }
        return data
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        var payload = data
        payload.append(UInt8(ascii: "\n"))
        try payload.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw SocketError.system("write", errno)
                }
                sent += n
            }
        }
    }

    // MARK: Cliente

    /// Envia uma linha e espera a resposta.
    public static func send(_ message: Data, path: String = LocalSocket.path, timeout: TimeInterval = 30) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var nosig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        var addr = try address(for: path)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw SocketError.system("connect", errno) }
        try writeAll(fd, message)
        return try readLine(fd)
    }

    // MARK: Servidor

    /// Servidor de linha única por conexão. `handler` roda numa fila de fundo e devolve a resposta.
    public final class Server {
        private let path: String
        private var fd: Int32 = -1
        private let handler: (Data) -> Data
        private let queue = DispatchQueue(label: "notchprompter.control-socket", attributes: .concurrent)

        public init(path: String = LocalSocket.path, handler: @escaping (Data) -> Data) {
            self.path = path
            self.handler = handler
        }

        public func start() throws {
            let dir = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            chmod(dir, 0o700)
            unlink(path)
            fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw SocketError.system("socket", errno) }
            var addr = try address(for: path)
            let previousMask = umask(0o177) // socket nasce com 600
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            umask(previousMask)
            guard bound == 0 else { let e = errno; close(fd); throw SocketError.system("bind", e) }
            chmod(path, 0o600)
            guard listen(fd, 16) == 0 else { let e = errno; close(fd); throw SocketError.system("listen", e) }
            let listener = fd
            Thread.detachNewThread { [weak self] in
                while true {
                    let client = accept(listener, nil, nil)
                    if client < 0 {
                        if errno == EINTR { continue }
                        return
                    }
                    self?.serve(client)
                }
            }
        }

        private func serve(_ client: Int32) {
            queue.async { [handler] in
                defer { close(client) }
                var nosig: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
                // Só aceita processos do mesmo usuário.
                var uid: uid_t = 0, gid: gid_t = 0
                guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { return }
                var tv = timeval(tv_sec: 30, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                guard let request = try? LocalSocket.readLine(client) else { return }
                try? LocalSocket.writeAll(client, handler(request))
            }
        }

        public func stop() {
            if fd >= 0 { close(fd); fd = -1 }
            unlink(path)
        }
    }
}
