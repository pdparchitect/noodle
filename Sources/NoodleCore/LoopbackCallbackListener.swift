// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Network)
import Foundation
import Network
import ProductIdentity

/// Takes a sign-in's result at a loopback address, on the loopback interface alone, and answers the browser
/// with a page saying whether it was taken. Its handlers run on the main queue; it listens until cancelled.
public final class LoopbackCallbackListener: @unchecked Sendable {
    private let listener: NWListener
    private let path: String
    private let deliver: @MainActor (String?) -> Bool

    /// Nil when `address` names no port or the listener cannot be made; `failed` runs when it cannot listen there.
    public init?(address: URL, ready: @escaping @MainActor () -> Void, failed: @escaping @MainActor () -> Void,
          deliver: @escaping @MainActor (_ percentEncodedQuery: String?) -> Bool) {
        guard let number = address.port, let port = NWEndpoint.Port(rawValue: UInt16(clamping: number)) else { return nil }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        path = address.path
        self.deliver = deliver
        var reported = false
        listener.stateUpdateHandler = { state in
            MainActor.assumeIsolated {
                guard !reported else { return }
                switch state {
                case .ready: reported = true; ready()
                case .failed, .waiting: reported = true; failed()
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            self?.read(connection, Data())
        }
        listener.start(queue: .main)
    }

    public func cancel() {
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
    }

    private func read(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, complete, error in
            guard let self else { return connection.cancel() }
            let buffer = received + (data ?? Data())
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                // A request line and headers fit in a few kilobytes; anything else is not a browser returning.
                if complete || error != nil || buffer.count > 16_384 { connection.cancel() } else { self.read(connection, buffer) }
                return
            }
            let line = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).split(separator: "\r\n").first ?? ""
            let parts = line.split(separator: " ")
            guard parts.count == 3, parts[0] == "GET", let target = URLComponents(string: String(parts[1])), target.path == path else {
                return self.respond(connection, status: "404 Not Found", message: "Nothing is here.")
            }
            let taken = MainActor.assumeIsolated { self.deliver(target.percentEncodedQuery) }
            let app = ProductIdentity.current.name
            if taken {
                self.respond(connection, status: "200 OK", message: "Signed in. You can close this tab and return to \(app).")
            } else {
                self.respond(connection, status: "400 Bad Request", message: "This sign-in has ended. Start it again in \(app).")
            }
        }
    }

    private func respond(_ connection: NWConnection, status: String, message: String) {
        let body = Data("<!doctype html><meta charset=utf-8><title>\(message)</title><p style=\"font: 15px -apple-system, sans-serif; margin: 3em\">\(message)</p>".utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\n" +
            "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\n" +
            "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
#endif
