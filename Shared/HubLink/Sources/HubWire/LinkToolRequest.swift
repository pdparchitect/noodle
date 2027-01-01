// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

public struct LinkToolRequest: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case waiting, connected, declined, withdrawn, expired }
    public let id: UUID
    public let botID: UUID
    public let conversationID: UUID
    public let catalogueID: String
    public let name: String
    public let summary: String
    public let iconName: String
    public let reason: String
    public let createdAt: Date
    public let expiresAt: Date
    public let state: State

    public init(id: UUID, botID: UUID, conversationID: UUID, catalogueID: String, name: String, summary: String,
                iconName: String, reason: String, createdAt: Date, expiresAt: Date, state: State) {
        self.id = id
        self.botID = botID
        self.conversationID = conversationID
        self.catalogueID = catalogueID
        self.name = name
        self.summary = summary
        self.iconName = iconName
        self.reason = reason
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.state = state
    }
}

/// Only returned to the owner. Never included in a conversation or a bot wake.
public struct LinkToolRequestOptions: Codable, Equatable, Sendable {
    public let choices: [LinkToolChoice]
    public let preset: LinkToolPreset?
    public let setupHint: String?
    public let connectionName: String?

    public init(choices: [LinkToolChoice], preset: LinkToolPreset? = nil, setupHint: String? = nil, connectionName: String? = nil) {
        self.choices = choices
        self.preset = preset
        self.setupHint = setupHint
        self.connectionName = connectionName
    }
}

public struct LinkToolChoice: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}
