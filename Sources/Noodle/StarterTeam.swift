// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleBrand
import NoodleCore

extension NoodleStore {
    /// The welcome makes the team only for someone with no bots yet. Shown again from the Help menu,
    /// it only sets up the account chosen, and returns nil.
    func createStarterTeamIfFirst(on provider: HarnessProvider, style: BotNameStyle) -> [AgentRecord]? {
        agents.isEmpty ? createStarterTeam(on: provider, style: style) : nil
    }

    /// Makes the team and their group, then opens the group. Returns the bots made, which are
    /// fewer than the team when one could not be; the error is then in `errorMessage`.
    func createStarterTeam(on provider: HarnessProvider, style: BotNameStyle) -> [AgentRecord] {
        var team: [AgentRecord] = []
        let names = StarterTeam.names(style: style, avoiding: Set(agents.map(\.displayName)))
        let faces = StarterTeam.faces(for: names, avoiding: Set(agents.compactMap(\.avatarImageData)))
        for (member, (name, face)) in zip(StarterTeam.members, zip(names, faces)) {
            guard createAgent(named: name, harnessIdentifier: provider.rawValue, modelIdentifier: nil, reasoningEffort: nil,
                              avatarSymbolName: member.symbol, avatarColorIndex: member.colorIndex, avatarImageData: face,
                              publicDescription: member.publicDescription, backstory: member.backstory, introduces: false),
                  let bot = agents.last else { return team }
            team.append(bot)
        }
        _ = createGroup(named: StarterTeam.groupName, publicDescription: StarterTeam.groupDescription,
                        participantIDs: Set(team.map(\.id)))
        return team
    }

    /// Opens the team's group, where they introduce themselves.
    func introduceStarterTeam(in groupID: UUID) {
        selectedConversationID = groupID
        guard let group = conversations.first(where: { $0.id == groupID }) else { return }
        runtime.introduce(group.participantIDs, in: groupID, repository: repository)
    }
}
