// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import NoodleCore
import NoodleToolConnections

/// Custom MCP authentication choices; configuring them never starts browser or device sign-in.
public enum HubToolAuthentication: String, Codable, Sendable { case none, token, client, oauth }

/// Only public configuration goes into a connection record. Secrets travel in a separate command and reply with no values.
public struct HubToolSettings: Codable, Equatable, Sendable {
    public var name: String?
    public var endpoint: URL?
    public var authentication: HubToolAuthentication?
    public var description: String?
    public var instructions: String?
    public var tokenHeader: String?
    public var tokenParameter: String?
    public var tokenScheme: String?
    public var tokenEndpoint: URL?
    public var scope: String?
    public var parameters: [String: String]?
    public var preset: String?
    public var fields: [String: String]?
    public init(name: String? = nil, endpoint: URL? = nil, authentication: HubToolAuthentication? = nil) {
        self.name = name; self.endpoint = endpoint; self.authentication = authentication
    }
}

public enum HubToolCredential: Codable, Equatable, Sendable {
    case token(String)
    case client(id: String, secret: String)
    case pair(first: String, second: String)
}

public enum HubToolCommand: Codable, Equatable, Sendable {
    case list(person: String?)
    case catalog
    case create(person: String, settings: HubToolSettings)
    case edit(tool: String, person: String, settings: HubToolSettings)
    case show(tool: String, person: String)
    case credentials(tool: String, person: String, secret: HubToolCredential)
    case logout(tool: String, person: String)
    case check(tool: String, person: String)
    case assign(tool: String, person: String, bot: String, on: Bool)
    case delete(tool: String, person: String)
}

public struct HubToolSummary: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var person: String
    public var personID: UUID
    public var endpoint: URL
    public var authentication: String
    public var credentialsStored: Bool
    public var botIDs: [UUID]
    public var tokenHeader: String?
    public var tokenParameter: String?
    public var tokenScheme: String?
    public var tokenEndpoint: URL?
    public var scope: String?
    public var preset: String?
    public var fields: [String: String]?
    public var problem: String?
}
public struct HubToolFunction: Codable, Equatable, Sendable {
    public var name: String
    public var description: String?
}
public struct HubToolPreset: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var fields: [String]
    /// Optional for older administrative replies. Availability says nothing about the owner's sign-in.
    public var kind: String?
    public var authentication: String?
    public var adapter: String?
    public var runtimeAvailable: Bool?
}

extension HubAdministration {
    func performTools(_ command: HubToolCommand) async throws -> HubAdminAnswer {
        try checkHub("Only the Hub itself manages people's tool connections.")
        guard let connections = link?.connections else { throw LinkError("This Hub keeps no tool connections.") }
        if case .catalog = command {
            return HubAdminAnswer(toolPresets: await connections.administrativeCatalog())
        }
        if case .list(let typed) = command {
            var summaries: [HubToolSummary] = []
            for owner in try typed.map({ [try person($0)] }) ?? access.users {
                summaries += await connections.summaries(for: owner)
            }
            return HubAdminAnswer(tools: summaries)
        }
        let owner: HubUser
        let record: ToolConnection
        switch command {
        case .create(let typed, let settings):
            owner = try person(typed)
            record = try await connections.configure(settings, id: UUID(), for: owner)
        case .edit(let typed, let whose, let settings):
            owner = try person(whose)
            record = try await connections.configure(settings, id: connections.named(typed, for: owner).id, for: owner)
        case .show(let typed, let whose):
            owner = try person(whose); record = try connections.named(typed, for: owner)
        case .credentials(let typed, let whose, let secret):
            owner = try person(whose); record = try connections.named(typed, for: owner)
            try await connections.saveCredentials(secret, for: record.id, user: owner)
        case .logout(let typed, let whose):
            owner = try person(whose); record = try connections.named(typed, for: owner)
            try await connections.forgetCredentials(for: record.id, user: owner)
        case .check(let typed, let whose):
            owner = try person(whose); record = try connections.named(typed, for: owner)
            let functions = try await connections.check(record.id, for: owner)
            return HubAdminAnswer(message: "\(record.name) offers \(functions.count) \(functions.count == 1 ? "tool" : "tools").",
                                  tools: await connections.summaries(for: owner).filter { $0.id == record.id }, functions: functions)
        case .assign(let typed, let whose, let bot, let on):
            owner = try person(whose); record = try connections.named(typed, for: owner)
            let agent = try hubBots().adminBot(bot, of: owner)
            var ids = connections.assigned(to: agent.id, for: owner)
            if on { ids.insert(record.id) } else { ids.remove(record.id) }
            try connections.assign(ids, to: agent.id, for: owner)
        case .delete(let typed, let whose):
            owner = try person(whose); record = try connections.named(typed, for: owner)
            try connections.remove(record.id, for: owner)
            return HubAdminAnswer(message: "Deleted \(record.name) for \(owner.name), with its saved credentials and bot assignments.")
        case .list, .catalog: preconditionFailure("Handled above")
        }
        return HubAdminAnswer(message: "Saved \(record.name) for \(owner.name).",
                              tools: await connections.summaries(for: owner).filter { $0.id == record.id })
    }
}
