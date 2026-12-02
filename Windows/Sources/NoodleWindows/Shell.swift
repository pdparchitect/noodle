import Foundation
import HubLink
import ProductIdentity
import WinSDK

/// The person's own browser.
enum Browser {
    /// Opens a web page; any other kind of link is left alone.
    static func open(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let result = Int(bitPattern: UnsafeRawPointer(ShellExecuteW(nil, "open".wide, url.absoluteString.wide, nil, nil, SW_SHOWNORMAL)))
        // ShellExecute's own way of failing: a value of 32 or less.
        if result <= 32 { NoodleApp.log.warning("Windows did not open a web page (\(result))") }
    }
}

/// Where a tool connection's sign-in comes back to this PC: a one-time web address on loopback, which the browser
/// opens at the end of signing in, as RFC 8252 has native apps do. It answers that one request with a page saying
/// to go back to Noodle, and hands over the address with the sign-in's answer.
final class LoopbackRedirect: @unchecked Sendable {
    private let listener: SOCKET
    let url: URL
    private static let path = "/mcp/oauth/callback"

    init() throws {
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { throw LoopbackError("Windows sockets did not start.") }
        let socket = WinSDK.socket(AF_INET, SOCK_STREAM, Int32(IPPROTO_TCP.rawValue))
        guard socket != INVALID_SOCKET else { throw LoopbackError("Noodle could not listen for the sign-in.") }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = 0
        // 127.0.0.1, in network order.
        address.sin_addr.S_un.S_addr = UInt32(0x0100_007F)
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) == 0 && listen(socket, 4) == 0
                && getsockname(socket, $0, &length) == 0 }
        }
        guard bound else {
            closesocket(socket)
            throw LoopbackError("Noodle could not listen for the sign-in.")
        }
        listener = socket
        url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))\(Self.path)")!
    }

    /// Stops waiting; `wait` fails.
    func cancel() { closesocket(listener) }

    /// The address the browser came back to, once it does, or a failure after five minutes.
    func wait(timeout: Duration = .seconds(300)) async throws -> URL {
        let listener = listener
        let closing = Task.detached {
            try? await Task.sleep(for: timeout)
            // Closing it ends the wait below.
            closesocket(listener)
        }
        defer { closing.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread { [self] in continuation.resume(with: Result { try accept() }) }
        }
    }

    /// Takes connections until one asks for the callback, as a browser may connect ahead without asking.
    private func accept() throws -> URL {
        defer { closesocket(listener) }
        while true {
            let connection = WinSDK.accept(listener, nil, nil)
            guard connection != INVALID_SOCKET else { throw LoopbackError("The sign-in did not come back in time.") }
            defer { closesocket(connection) }
            var buffer = [CChar](repeating: 0, count: 8192)
            let count = recv(connection, &buffer, Int32(buffer.count - 1), 0)
            guard count > 0 else { continue }
            let request = String(decoding: buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let words = request.split(separator: " ", maxSplits: 2)
            guard words.count >= 2, words[0] == "GET", words[1].hasPrefix(Self.path),
                  let callback = URL(string: "http://127.0.0.1:\(url.port ?? 0)\(words[1])") else {
                reply(connection, status: "404 Not Found", body: "")
                continue
            }
            reply(connection, status: "200 OK", body: Self.page)
            return callback
        }
    }

    private func reply(_ connection: SOCKET, status: String, body: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n\(body)"
        var bytes = Array(response.utf8).map { CChar(bitPattern: $0) }
        _ = send(connection, &bytes, Int32(bytes.count), 0)
    }

    private static let page = """
    <!doctype html><html><head><meta charset="utf-8"><title>Noodle</title></head>
    <body style="font-family: 'Segoe UI', sans-serif; margin: 4em; text-align: center">
    <h2>Back to Noodle</h2><p>You can close this tab. Noodle finishes signing in.</p></body></html>
    """
}

struct LoopbackError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Signing a harness in on a Hub that runs on this PC, with Noodle Server's own `noodlectl harness login`, in a
/// console of its own, as it asks its questions there. noodlectl answers only the account the server runs as.
@MainActor enum HarnessLogin {
    /// Whether this PC reaches the Hub over loopback, so it runs here.
    static func isLocal(_ pairing: HubPairing) -> Bool {
        guard let host = pairing.endpoint?.host else { return false }
        return host == "127.0.0.1" || host == "::1" || host == "localhost"
    }

    /// The noodlectl shipped with Noodle, installed separately, or available on PATH.
    static var noodlectl: URL? {
        if let programs = LocalServer.programs { return programs.noodlectl }
        let environment = ProcessInfo.processInfo.environment
        var candidates: [URL] = []
        if let local = environment["LOCALAPPDATA"] {
            candidates.append(URL(fileURLWithPath: local).appendingPathComponent("Programs/Noodle Server/noodlectl.exe"))
        }
        for folder in (environment["PATH"] ?? environment["Path"] ?? "").split(separator: ";") where !folder.isEmpty {
            candidates.append(URL(fileURLWithPath: String(folder)).appendingPathComponent("noodlectl.exe"))
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func run(_ noodlectl: URL, login: String) {
        let path = noodlectl.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? noodlectl.path
        // A login is a harness's name and profile, such as codex/Work: no quotes to escape.
        let safe = login.filter { $0.isLetter || $0.isNumber || "-_/. ".contains($0) }
        _ = ShellExecuteW(nil, "open".wide, "cmd.exe".wide, "/k \"\"\(path)\" harness login \"\(safe)\"\"".wide, nil, SW_SHOWNORMAL)
    }
}

/// Windows' own sounds.
enum Sound {
    /// The sound Windows plays for a new instant message, as the person set it in Sound settings.
    static func reply() {
        _ = PlaySoundW("Notification.IM".wide, nil, DWORD(SND_ALIAS | SND_ASYNC | SND_NODEFAULT))
    }
}
