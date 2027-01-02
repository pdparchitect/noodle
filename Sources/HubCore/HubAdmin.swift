// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import NoodleCore

/// What an admin may do from one of their devices, in the link's own terms: `HubAdministration` acting for them,
/// which keeps the rules, so a device is refused what the Hub's Settings and noodlectl would refuse it.
@MainActor struct HubAdmin {
    private let administration: HubAdministration
    private let access: HubAccess
    private let bots: HubBots?
    private let isConnected: (HubDevice) -> Bool

    init(_ user: HubUser, access: HubAccess, link: HubLinkService? = nil, isConnected: @escaping (HubDevice) -> Bool = { _ in false }) throws {
        administration = try HubAdministration(access: access, link: link, as: .admin(user.id))
        self.access = access
        bots = link?.bots
        self.isConnected = isConnected
    }

    func users() throws -> LinkUsers {
        try administration.checkRole()
        return usersList()
    }

    private func usersList() -> LinkUsers {
        // Read once for every plan and person. Only how many would stop, not which: another person's bots are theirs.
        let lent = bots?.lentBots()
        return LinkUsers(users: access.users.map(link), plans: access.plans.map { plan in
            var choice = LinkPlanChoice(id: plan.id, name: plan.name)
            choice.noHarness = plan.lendsHarness ? nil : true
            choice.stopsBots = lent.map { lent in
                let counts = access.users.filter { $0.plan != plan.id }.map { ($0.id, lent.stopping(of: $0.id, on: plan).count) }
                return Dictionary(uniqueKeysWithValues: counts.filter { $0.1 > 0 })
            }
            return choice
        })
    }

    func addUser(_ draft: LinkUserDraft) throws -> LinkUser {
        let user = try administration.add(HubPersonDraft(name: draft.name ?? "", plan: draft.plan?.uuidString,
                                                         canPairDevices: draft.canPairDevices))
        if let suspended = draft.isSuspended { try administration.setSuspended(suspended, for: user) }
        return try link(current(user.id))
    }

    /// Checks everything first, so a change is kept whole or not at all.
    func updateUser(_ id: UUID, with draft: LinkUserDraft) throws -> LinkUser {
        let user = try managedUser(id)
        let plan = try draft.plan.map { try administration.plan($0.uuidString) }
        let name = try draft.name.map(ConversationName.validated)
        if let name, name != user.name { try administration.rename(user, to: name) }
        if let plan, plan.id != user.plan { try administration.move(user, toPlan: plan.id.uuidString) }
        if let canPair = draft.canPairDevices { try administration.setCanPairDevices(canPair, for: user) }
        if let suspended = draft.isSuspended { try administration.setSuspended(suspended, for: user) }
        return try link(current(id))
    }

    /// A user an admin may remove or invite a device for.
    func managedUser(_ id: UUID) throws -> HubUser {
        try administration.checkRole()
        let user = try administration.person(id.uuidString)
        guard !user.isAdmin else { throw LinkError("“\(user.name)” is an admin. Admins are managed on the Hub itself.") }
        return user
    }

    /// A device an admin may unpair.
    func managedDevice(_ id: UUID) throws -> HubDevice {
        try administration.checkRole()
        guard let device = access.devices.first(where: { $0.id == id }), let user = access.user(for: device) else {
            throw LinkError("That device is no longer paired with this Hub.")
        }
        _ = try managedUser(user.id)
        return device
    }

    private func current(_ id: UUID) throws -> HubUser {
        guard let user = access.users.first(where: { $0.id == id }) else { throw LinkError("That user is no longer on this Hub.") }
        return user
    }

    private func link(_ user: HubUser) -> LinkUser {
        LinkUser(id: user.id, name: user.name, plan: user.plan, canPairDevices: user.canPairDevices, isAdmin: user.isAdmin,
                 devices: access.devices(of: user).map {
                     LinkUserDevice(id: $0.id, name: $0.name, paired: $0.paired, lastSeen: $0.lastSeen, isConnected: isConnected($0))
                 },
                 avatar: user.avatar, isSuspended: user.isSuspended)
    }
}
