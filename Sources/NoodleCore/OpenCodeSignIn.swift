// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The private server OpenCode runs for one login while it signs in: on this computer only, behind a password
/// the Agent Host chose. It ends when the host stops holding its input open.
public struct OpenCodeSignInServer: Codable, Sendable, Equatable {
    public let url: URL
    public let password: String

    public init(url: URL, password: String) {
        self.url = url
        self.password = password
    }

    /// `serve --stdio` prints where it listens as its first line; any address off this computer is refused.
    public static func listening(_ line: String, password: String) -> OpenCodeSignInServer? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let text = object["url"] as? String, let url = URL(string: text), url.scheme == "http",
              ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "") else { return nil }
        return OpenCodeSignInServer(url: url, password: password)
    }

    public static let arguments = ["serve", "--stdio", "--hostname", "127.0.0.1", "--port", "0"]

    /// The password OpenCode reads before `--stdio` hides it from what the server starts; nothing watches files meanwhile.
    public static func environment(password: String, over base: [String: String]) -> [String: String] {
        base.merging(["OPENCODE_SERVER_PASSWORD": password, "OPENCODE_DISABLE_FILEWATCHER": "true",
                      "OPENCODE_DISABLE_AUTOUPDATE": "true"]) { _, new in new }
    }
}

/// A provider OpenCode can sign in to, with the ways this app offers: a key, or the provider's own page in the browser.
public struct OpenCodeIntegration: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let methods: [OpenCodeSignInMethod]
    public let isConnected: Bool

    private enum CodingKeys: String, CodingKey { case id, name, methods, connections }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        // Methods this app cannot offer, such as environment variables or another tool's credentials, are left out.
        methods = (try container.decodeIfPresent([Lenient<OpenCodeSignInMethod>].self, forKey: .methods) ?? [])
            .compactMap(\.value).filter { $0.type == "key" || ($0.type == "oauth" && $0.id != nil) }
        isConnected = !(try container.decodeIfPresent([Lenient<Ignored>].self, forKey: .connections) ?? []).isEmpty
    }
}

public struct OpenCodeSignInMethod: Decodable, Sendable, Hashable {
    public let type: String
    public let id: String?
    public let label: String?
    public let form: [OpenCodeFormField]

    private enum CodingKeys: String, CodingKey { case type, id, label, form }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        form = (try container.decodeIfPresent([Lenient<OpenCodeFormField>].self, forKey: .form) ?? []).compactMap(\.value)
    }

    public var title: String { label ?? (type == "key" ? "API key" : "Sign in in the browser") }
}

/// One question a provider asks before signing in, such as an account name or a server's address.
public struct OpenCodeFormField: Decodable, Sendable, Hashable {
    public struct Option: Decodable, Sendable, Hashable {
        public let value: String
        public let label: String
    }
    public struct Condition: Decodable, Sendable, Hashable {
        public let key: String
        public let op: String
        public let value: OpenCodeFormValue
    }

    public let key: String
    public let type: String
    public let title: String?
    public let description: String?
    public let required: Bool
    public let hidden: Bool
    public let placeholder: String?
    public let defaultValue: OpenCodeFormValue?
    public let options: [Option]
    public let custom: Bool
    public let conditions: [Condition]

    private enum CodingKeys: String, CodingKey {
        case key, type, title, description, required, hidden, placeholder, options, custom
        case defaultValue = "default", conditions = "when"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        type = try container.decode(String.self, forKey: .type)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? false
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        placeholder = try container.decodeIfPresent(String.self, forKey: .placeholder)
        defaultValue = try? container.decodeIfPresent(OpenCodeFormValue.self, forKey: .defaultValue)
        options = try container.decodeIfPresent([Option].self, forKey: .options) ?? []
        custom = try container.decodeIfPresent(Bool.self, forKey: .custom) ?? false
        conditions = try container.decodeIfPresent([Condition].self, forKey: .conditions) ?? []
    }

    func applies(_ answers: [String: OpenCodeFormValue]) -> Bool {
        conditions.allSatisfy { condition in
            let value = answers[condition.key]
            return condition.op == "neq" ? value != condition.value : value == condition.value
        }
    }

    /// The fields to ask, in order: not hidden, and their conditions met.
    public static func shown(_ fields: [OpenCodeFormField], answers: [String: OpenCodeFormValue]) -> [OpenCodeFormField] {
        fields.filter { !$0.hidden && $0.applies(answers) }
    }

    /// What is sent: each applying field's answer, or its default.
    public static func answer(_ fields: [OpenCodeFormField], answers: [String: OpenCodeFormValue]) -> [String: OpenCodeFormValue] {
        var answer: [String: OpenCodeFormValue] = [:]
        for field in fields where field.applies(answers) {
            if let value = answers[field.key].flatMap({ $0.isEmpty ? nil : $0 }) ?? field.defaultValue { answer[field.key] = value }
        }
        return answer
    }

    public static func isComplete(_ fields: [OpenCodeFormField], answers: [String: OpenCodeFormValue]) -> Bool {
        let answer = answer(fields, answers: answers)
        return fields.allSatisfy { !$0.required || !$0.applies(answers) || answer[$0.key] != nil }
    }
}

public enum OpenCodeFormValue: Codable, Sendable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case list([String])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else { self = .list(try container.decode([String].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .list(let value): try container.encode(value)
        }
    }

    var isEmpty: Bool {
        switch self {
        case .string(let value): value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .list(let value): value.isEmpty
        case .number, .bool: false
        }
    }
}

/// A browser sign-in OpenCode started: the page to open, what it says to do there, and whether
/// the page ends by showing a code to paste back here rather than returning by itself.
public struct OpenCodeSignInAttempt: Decodable, Sendable, Equatable {
    public let id: String
    public let url: URL
    public let instructions: String
    public let needsCode: Bool

    private enum CodingKeys: String, CodingKey { case attemptID, url, instructions, mode }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .attemptID)
        guard let url = URL(string: try container.decode(String.self, forKey: .url)), url.scheme == "https" || url.scheme == "http" else {
            throw HarnessSetupError("OpenCode returned a sign-in page that cannot be opened.")
        }
        self.url = url
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        needsCode = try container.decodeIfPresent(String.self, forKey: .mode) == "code"
    }
}

/// Signs a login in through OpenCode's own server, as OpenCode's `auth login` does.
public struct OpenCodeSignIn: Sendable {
    let server: OpenCodeSignInServer
    let transport: any RemoteTransport
    let pause: @Sendable (Duration) async throws -> Void

    /// Waits with `Task.sleep` unless `pause` is given; the default is made here, not as a default argument, so a
    /// debug build does not copy it into each calling module (see `AgentRuntimeCoordinator.init`).
    public init(server: OpenCodeSignInServer, transport: any RemoteTransport = URLSessionRemoteTransport(),
                pause: (@Sendable (Duration) async throws -> Void)? = nil) {
        self.server = server
        self.transport = transport
        self.pause = pause ?? { try await Task.sleep(for: $0) }
    }

    /// OpenCode answers with an empty list until it has loaded its providers, which takes a moment.
    public func integrations() async throws -> [OpenCodeIntegration] {
        for _ in 0..<60 {
            let list = try decode([Lenient<OpenCodeIntegration>].self, try await send("GET", "")).compactMap(\.value)
            if !list.isEmpty {
                return list.filter { !$0.methods.isEmpty }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
            try await pause(.milliseconds(500))
        }
        throw HarnessSetupError("OpenCode did not list the providers it can sign in to.")
    }

    public func connect(_ integration: String, key: String, answers: [String: OpenCodeFormValue]) async throws {
        _ = try await send("POST", "/\(path(integration))/connect/key", body: Body(key: key, methodID: nil, answer: answers.isEmpty ? nil : answers))
    }

    public func begin(_ integration: String, method: String, answers: [String: OpenCodeFormValue]) async throws -> OpenCodeSignInAttempt {
        try decode(OpenCodeSignInAttempt.self, try await send("POST", "/\(path(integration))/connect/oauth",
                                                              body: Body(key: nil, methodID: method, answer: answers.isEmpty ? nil : answers)))
    }

    /// Returns once OpenCode has the sign-in; throws OpenCode's reason when it failed or expired.
    public func wait(_ integration: String, attempt: OpenCodeSignInAttempt) async throws {
        while true {
            let status = try decode(Status.self, try await send("GET", "/\(path(integration))/connect/oauth/\(path(attempt.id))"))
            switch status.status {
            case "complete": return
            case "pending": try await pause(.seconds(1))
            default: throw HarnessSetupError(status.message ?? "The sign-in did not finish. Sign in again.")
            }
        }
    }

    /// The code the provider's page showed, for a sign-in that does not return by itself.
    public func complete(_ integration: String, attempt: OpenCodeSignInAttempt, code: String) async throws {
        _ = try await send("POST", "/\(path(integration))/connect/oauth/\(path(attempt.id))/complete", body: ["code": code])
    }

    public func cancel(_ integration: String, attempt: OpenCodeSignInAttempt) async {
        _ = try? await send("DELETE", "/\(path(integration))/connect/oauth/\(path(attempt.id))")
    }

    private struct Body: Encodable {
        let key: String?
        let methodID: String?
        let answer: [String: OpenCodeFormValue]?
    }

    private struct Status: Decodable {
        let status: String
        let message: String?
    }

    private struct Envelope<Value: Decodable>: Decodable { let data: Value }

    private func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        do { return try JSONDecoder().decode(Envelope<Value>.self, from: data).data }
        catch { throw HarnessSetupError("OpenCode answered the sign-in in a way this app does not understand.") }
    }

    private func path(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? component
    }

    private func send(_ method: String, _ path: String, body: (some Encodable)? = Optional<String>.none) async throws -> Data {
        guard let url = URL(string: server.url.absoluteString + "/api/integration" + path) else {
            throw HarnessSetupError("OpenCode’s sign-in address is not valid.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Basic " + Data("opencode:\(server.password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let response = try await transport.send(request)
        var text = ""
        for try await line in response.lines { text += line + "\n"; if text.utf8.count > 16_777_216 { break } }
        guard (200..<300).contains(response.status) else {
            let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["message"] as? String
            throw HarnessSetupError(message ?? "OpenCode refused the sign-in (HTTP \(response.status)).")
        }
        return Data(text.utf8)
    }
}

/// Skips an entry OpenCode adds later in a shape this app does not know, instead of failing the whole list.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

private struct Ignored: Decodable {}
