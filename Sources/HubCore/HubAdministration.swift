import ComputerBridge
import Foundation
import HubWire
import NoodleCore

/// Who acts as an admin: the Hub itself, through its own Settings or its admin's command line on its machine, or an
/// admin from one of their devices, who manages only people who are not admins.
public enum HubAdminRole: Sendable, Equatable {
    case hub
    case admin(UUID)
}

/// A person as an admin sees them.
public struct HubPerson: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var plan: String
    public var isAdmin: Bool
    public var isSuspended: Bool
    public var canPairDevices: Bool
    public var devices: Int
    public var bots: Int
}

/// Someone to add. Nil leaves the Hub's default: the Default plan, not an admin, pairing their own devices.
public struct HubPersonDraft: Codable, Equatable, Sendable {
    public var name: String
    public var plan: String?
    public var isAdmin: Bool?
    public var canPairDevices: Bool?
    /// A known ID, as a scripted setup gives the same person the same one each time.
    public var id: UUID?

    public init(name: String, plan: String? = nil, isAdmin: Bool? = nil, canPairDevices: Bool? = nil, id: UUID? = nil) {
        self.name = name; self.plan = plan; self.isAdmin = isAdmin; self.canPairDevices = canPairDevices; self.id = id
    }
}

/// The Hub's admin actions, one function each, for every place an admin works: Noodle Hub's Settings, noodlectl
/// through noodled, and an admin's devices over the link. The rules, and their refusals, are kept here alone: only
/// the Hub makes or unmakes admins, and an admin on a device manages only people who are not admins, never themself.
@MainActor public struct HubAdministration {
    public let role: HubAdminRole
    private let access: HubAccess
    /// What removes someone with everything they keep, and invites their devices.
    private let link: HubLinkService?
    private var hubName: String { link?.hubName ?? "this Hub" }

    /// Throws when the role is an admin on a device who is not, or is no longer, one.
    public init(_ link: HubLinkService, as role: HubAdminRole) throws {
        try self.init(access: link.access, link: link, as: role)
    }

    init(access: HubAccess, link: HubLinkService?, as role: HubAdminRole) throws {
        self.access = access
        self.link = link
        self.role = role
        try checkRole()
    }

    // MARK: People

    public func people() -> [HubPerson] { access.users.map(summary) }

    /// The person `typed` names, by ID or by name however it was typed.
    public func person(_ typed: String) throws -> HubUser {
        let matches = NameMatching.matches(access.users, named: typed, id: \.id, name: \.name)
        guard let found = matches.first else {
            throw LinkError(UUID(uuidString: typed) == nil ? "There is nobody called \(typed) on \(hubName)." : "That user is no longer on this Hub.")
        }
        guard matches.count == 1 else { throw LinkError("Several people are called \(typed); name them by their ID.") }
        return found
    }

    /// Adds someone. Asking again for someone already there, with the same ID if one is given and the same settings,
    /// changes nothing, so a scripted setup can be run again; anything that differs is refused.
    @discardableResult public func add(_ draft: HubPersonDraft) throws -> HubUser {
        try checkRole()
        if draft.isAdmin == true { try checkHub("Only the Hub itself makes admins.") }
        let plan = try draft.plan.map(self.plan)
        let existing = draft.id.flatMap { id in access.users.first { $0.id == id } }
            ?? access.users.first { NameMatching.same($0.name, draft.name) }
        if let existing {
            let same = NameMatching.same(existing.name, draft.name) && (draft.id == nil || draft.id == existing.id)
                && (plan == nil || plan?.id == existing.plan) && (draft.isAdmin == nil || draft.isAdmin == existing.isAdmin)
                && (draft.canPairDevices == nil || draft.canPairDevices == existing.canPairDevices)
            guard same else {
                throw LinkError("\(existing.name) is on \(hubName) already, with other settings; change them one at a time.")
            }
            return existing
        }
        let user = try access.addUser(named: draft.name, id: draft.id ?? UUID())
        if let plan { access.move(user, to: plan) }
        if let isAdmin = draft.isAdmin { access.setAdmin(isAdmin, for: user) }
        if let canPair = draft.canPairDevices { access.setCanPairDevices(canPair, for: user) }
        return try current(user.id)
    }

    /// Their ID stays, so their devices, bots, computers and usage stay theirs.
    public func rename(_ user: HubUser, to name: String) throws {
        let user = try managed(user)
        let name = try ConversationName.validated(name)
        if let other = access.users.first(where: { $0.id != user.id && NameMatching.same($0.name, name) }) {
            throw LinkError("\(other.name) is on \(hubName) already.")
        }
        try access.rename(user, to: name)
    }

    public func setSuspended(_ suspended: Bool, for user: HubUser) throws {
        access.setSuspended(suspended, for: try managed(user))
    }

    public func move(_ user: HubUser, toPlan typed: String) throws {
        access.move(try managed(user), to: try plan(typed))
    }

    public func setAdmin(_ isAdmin: Bool, for user: HubUser) throws {
        try checkHub("Only the Hub itself makes admins or unmakes them.")
        access.setAdmin(isAdmin, for: try current(user.id))
    }

    public func setCanPairDevices(_ canPair: Bool, for user: HubUser) throws {
        access.setCanPairDevices(canPair, for: try managed(user))
    }

    /// As the Hub removes someone: their devices, bots, connections, computers and browsers go with them.
    public func remove(_ user: HubUser) throws {
        let user = try managed(user)
        if let link { link.remove(user) } else { access.remove(user) }
    }

    /// A link that pairs one device for them, which only their account's devices may use.
    public func invite(_ user: HubUser) throws -> LinkInvitation {
        let user = try managed(user)
        guard !user.isSuspended else { throw LinkError("\(user.name) is suspended; resume them first.") }
        guard let link else { throw LinkError("This Hub is not taking devices.") }
        return link.invite(user)
    }

    // MARK: Plans

    /// The plan `typed` names, by ID or by name however it was typed.
    public func plan(_ typed: String) throws -> HubPlan {
        let matches = NameMatching.matches(access.plans, named: typed, id: \.id, name: \.name)
        guard let found = matches.first else {
            throw LinkError(UUID(uuidString: typed) == nil ? "There is no plan called \(typed) on \(hubName)." : "That plan is no longer on this Hub.")
        }
        guard matches.count == 1 else { throw LinkError("Several plans are called \(typed); name it by its ID.") }
        return found
    }

    // MARK: Rules

    private func summary(_ user: HubUser) -> HubPerson {
        HubPerson(id: user.id, name: user.name, plan: access.plans.first { $0.id == user.plan }?.name ?? "Default",
                  isAdmin: user.isAdmin, isSuspended: user.isSuspended, canPairDevices: user.canPairDevices,
                  devices: access.devices(of: user).count, bots: access.bots(of: user).count)
    }

    private func checkRole() throws {
        guard case .admin(let id) = role else { return }
        guard !access.isPersonal, access.users.first(where: { $0.id == id })?.isAdmin == true else {
            throw LinkError("Only an admin of this Hub can do that.")
        }
    }

    private func checkHub(_ refusal: String) throws {
        try checkRole()
        guard role == .hub else { throw LinkError(refusal) }
    }

    /// Someone this role may change: anyone for the Hub itself; for an admin on a device, someone who is not an admin.
    private func managed(_ user: HubUser) throws -> HubUser {
        try checkRole()
        let user = try current(user.id)
        if role != .hub, user.isAdmin { throw LinkError("“\(user.name)” is an admin. Admins are managed on the Hub itself.") }
        return user
    }

    private func current(_ id: UUID) throws -> HubUser {
        guard let user = access.users.first(where: { $0.id == id }) else { throw LinkError("That user is no longer on this Hub.") }
        return user
    }
}
