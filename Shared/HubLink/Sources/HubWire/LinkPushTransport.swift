// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where the Hub and its devices send requests: Noodle Push, or a stand-in in tests.
public protocol LinkPushTransport: Sendable {
    /// The HTTP status and body Push answered with. Throws when no answer came within `timeout`.
    func post(_ body: Data, to url: URL, timeout: TimeInterval) async throws -> (status: Int, body: Data)
}

/// Noodle Push over HTTPS, without cookies, caches or credentials.
public struct LinkPushHTTPS: LinkPushTransport {
    private static let session = URLSession(configuration: .ephemeral)

    public init() {}

    public func post(_ body: Data, to url: URL, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await Self.session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}
