// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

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
    let access: HubAccess
    /// What removes someone with everything they keep, and invites their devices.
    let link: HubLinkService?
    var hubName: String { link?.hubName ?? "this Hub" }

    /// Throws when the role is an admin on a device who is not, or is no longer, one.
    public init(_ link: HubLinkService, as role: HubAdminRole) throws {
        try self.init(access: link.access, link: link, as: role)
    }

    /// On the Hub's records alone, before or without its link: removing someone then takes only them, not what
    /// they keep, and nobody can be invited.
    public init(access: HubAccess, link: HubLinkService?, as role: HubAdminRole) throws {
        self.access = access
        self.link = link
        self.role = role
        try checkRole()
    }

    // MARK: Alerts

    /// Turns alerts for sleeping phones on or off, or says how they are. Only the Hub's own admin: it lets another service
    /// see when something waits for anyone here.
    func alerts(_ on: Bool?) throws -> String {
        guard role == .hub, let link else { throw LinkError("Only the Hub's own admin turns alerts on or off.") }
        if let on, on != link.alertsThroughPush {
            try link.setAlertsThroughPush(on)
            access.note("Turned alerts for sleeping phones \(on ? "on" : "off")", about: [])
        } else if on == nil, !link.canAlertThroughPush {
            return "This Hub does not alert phones through Noodle Push."
        }
        guard link.alertsThroughPush else {
            return "Alerts for sleeping phones are off." + (on == nil ? " Turn them on with: noodlectl alerts on" : "")
        }
        let phones = access.devices.filter { $0.replyPush != nil }.count
        return "Alerts for sleeping phones are on. " + (phones == 0 ? "Each phone joins when Noodle next connects on it."
            : "\(phones) \(phones == 1 ? "phone takes" : "phones take") them.")
            + (on == true ? " Noodle Push sees this server's address, device and Hub identifiers, and when something waits, but not who wrote or what." : "")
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
        return try link.invite(user)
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

    func summary(_ user: HubUser) -> HubPerson {
        HubPerson(id: user.id, name: user.name, plan: access.plans.first { $0.id == user.plan }?.name ?? "Default",
                  isAdmin: user.isAdmin, isSuspended: user.isSuspended, canPairDevices: user.canPairDevices,
                  devices: access.devices(of: user).count, bots: access.bots(of: user).count)
    }

    /// Throws when the role is an admin on a device who is no longer one, checked afresh before each action.
    func checkRole() throws {
        guard case .admin(let id) = role else { return }
        guard !access.isPersonal, access.users.first(where: { $0.id == id })?.isAdmin == true else {
            throw LinkError("Only an admin of this Hub can do that.")
        }
    }

    func checkHub(_ refusal: String) throws {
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

/// One admin action asked for from outside the Hub's own process, as noodlectl asks noodled, with people, plans
/// and bots named as typed. `HubAdministration.perform` answers it with the same rules as everywhere else.
public enum HubAdminCommand: Codable, Equatable, Sendable {
    case people
    case tools(HubToolCommand)
    case addPerson(HubPersonDraft)
    case renamePerson(String, to: String)
    case suspendPerson(String, Bool)
    case movePerson(String, plan: String)
    /// Which of someone's bots would stop on a plan, to say before they move there.
    case botsStopping(String, plan: String)
    case setAdmin(String, Bool)
    case setPairing(String, Bool)
    case removePerson(String)
    case invite(String)
    /// Bots, with `person` narrowing them to one person's and a bot's name to theirs.
    case bots(person: String?, archived: Bool)
    case setHeartbeat(bot: String, person: String?, on: Bool)
    case setAccess(bot: String, person: String?, extended: Bool)
    case setArchived(bot: String, person: String?, archived: Bool)
    case deleteBot(bot: String, person: String?)
    /// A bot for `person`, who keeps it as if they had made it.
    case createBot(person: String, HubBotSettings)
    case editBot(bot: String, person: String?, HubBotSettings)
    /// Gives a bot to the person `to` names, with `settings` for what their plan lends.
    case transferBot(bot: String, person: String?, to: String, HubBotSettings)
    /// Takes the bots and groups exported on another machine, at `path` where the Hub reads it, for the person named.
    case importExport(path: String, person: String, HubBotSettings)
    /// Exports the bots the Hub runs for the person named, with their groups, into the folder at `path`, and archives
    /// them here.
    case export(path: String, person: String)
    /// What a bot has been doing since the server started, as Show Activity shows it; `folded` folds a line repeated
    /// with nothing under it into one.
    case botLog(bot: String, person: String?, folded: Bool)
    case notify(HubNotice)
    /// Turns alerts for sleeping phones through Noodle Push on or off, or with nil says whether they are on.
    case alerts(Bool?)
    /// Usage over a period: everyone's, or one person's.
    case usage(LinkUsageQuery)
}

/// What the Hub's admin sets on a bot, as typed: its harness as the server's file writes a login, `codex` or
/// `codex/Work`, and its model and effort by ID or name. Nil keeps what the bot has; a new bot needs a name and a
/// harness.
public struct HubBotSettings: Codable, Equatable, Sendable {
    public var name: String?
    public var harness: String?
    public var model: String?
    public var effort: String?
    public var description: String?

    public init(name: String? = nil, harness: String? = nil, model: String? = nil, effort: String? = nil, description: String? = nil) {
        self.name = name; self.harness = harness; self.model = model; self.effort = effort; self.description = description
    }

    public var isEmpty: Bool { self == HubBotSettings() }
}

/// A line of a bot's activity, as devices read it too; named here for what uses HubCore without the link's types.
public typealias HubActivityLine = HubWire.HubActivityLine

/// What an admin action did: a sentence for people, and the records it listed or changed.
public struct HubAdminAnswer: Codable, Equatable, Sendable {
    public var message: String?
    public var people: [HubPerson]?
    public var person: HubPerson?
    /// An invitation's link.
    public var link: String?
    public var bots: [HubBotSummary]?
    public var usage: LinkUsageSummary?
    public var activity: [HubActivityLine]?
    public var tools: [HubToolSummary]?
    public var functions: [HubToolFunction]?
    public var toolPresets: [HubToolPreset]?

    public init(message: String? = nil, people: [HubPerson]? = nil, person: HubPerson? = nil, link: String? = nil,
                bots: [HubBotSummary]? = nil, usage: LinkUsageSummary? = nil, activity: [HubActivityLine]? = nil,
                tools: [HubToolSummary]? = nil, functions: [HubToolFunction]? = nil, toolPresets: [HubToolPreset]? = nil) {
        self.message = message; self.people = people; self.person = person; self.link = link; self.bots = bots; self.usage = usage
        self.activity = activity
        self.tools = tools; self.functions = functions; self.toolPresets = toolPresets
    }
}

extension HubAdministration {
    public func perform(_ command: HubAdminCommand) async throws -> HubAdminAnswer {
        switch command {
        case .tools(let command): return try await performTools(command)
        case .people:
            return HubAdminAnswer(people: people())
        case .addPerson(let draft):
            let before = access.users.contains { NameMatching.same($0.name, draft.name) || $0.id == draft.id }
            let user = try add(draft)
            return HubAdminAnswer(message: before ? "\(user.name) is on \(hubName) already." : "Added \(user.name).", person: summary(user))
        case .renamePerson(let typed, let name):
            let user = try person(typed)
            try rename(user, to: name)
            return HubAdminAnswer(message: "\(user.name) is \(name) now, with the same devices, bots and computers.",
                                  person: summary(try person(user.id.uuidString)))
        case .suspendPerson(let typed, let suspended):
            let user = try person(typed)
            try setSuspended(suspended, for: user)
            return HubAdminAnswer(message: suspended ? "Suspended \(user.name): their devices and bots stop until resumed."
                                                     : "Resumed \(user.name).", person: summary(try person(typed)))
        case .movePerson(let typed, let planName):
            let user = try person(typed), plan = try plan(planName)
            try move(user, toPlan: plan.id.uuidString)
            return HubAdminAnswer(message: "\(user.name) is on the \(plan.name) plan now.", person: summary(try person(typed)))
        case .botsStopping(let typed, let planName):
            let user = try person(typed), plan = try plan(planName)
            let names = try hubBots().lentBots().stopping(of: user.id, on: plan).map(\.displayName)
            return HubAdminAnswer(message: names.isEmpty ? nil : "\(user.name)'s \(names.count == 1 ? "bot" : "bots") \(Self.listed(names)) would stop "
                                  + "on the \(plan.name) plan, as it does not lend what \(names.count == 1 ? "it runs" : "they run") on. "
                                  + "Chats stay, and messages wait until a plan lends it again.")
        case .setAdmin(let typed, let isAdmin):
            let user = try person(typed)
            try setAdmin(isAdmin, for: user)
            return HubAdminAnswer(message: isAdmin ? "\(user.name) is an admin now." : "\(user.name) is no longer an admin.",
                                  person: summary(try person(typed)))
        case .setPairing(let typed, let canPair):
            let user = try person(typed)
            try setCanPairDevices(canPair, for: user)
            return HubAdminAnswer(message: canPair ? "\(user.name) can pair their own devices now." : "\(user.name) can no longer pair devices.",
                                  person: summary(try person(typed)))
        case .removePerson(let typed):
            let user = try person(typed)
            try remove(user)
            return HubAdminAnswer(message: "Removed \(user.name), with their devices, bots and computers.")
        case .invite(let typed):
            let user = try person(typed)
            return HubAdminAnswer(person: summary(user), link: try invite(user).url().absoluteString)
        case .bots(let typed, let archived):
            return HubAdminAnswer(bots: try hubBots().everyBot(of: try typed.map(person), archived: archived))
        case .setHeartbeat(let bot, let whose, let on):
            let (bots, agent) = try namedBot(bot, of: whose)
            try bots.setHeartbeat(on, of: agent)
            return HubAdminAnswer(message: on ? "\(agent.displayName)'s heartbeat is on." : "\(agent.displayName)'s heartbeat is off.")
        case .setAccess(let bot, let whose, let extended):
            let (bots, agent) = try namedBot(bot, of: whose)
            try bots.setExtendedAccess(extended, of: agent)
            return HubAdminAnswer(message: extended ? "\(agent.displayName) has extended access now, and starts again with it."
                                                    : "\(agent.displayName) runs in its sandbox now, and starts again in it.")
        case .setArchived(let bot, let whose, let archived):
            let (bots, agent) = try namedBot(bot, of: whose)
            try bots.adminSetArchived(archived, of: agent)
            return HubAdminAnswer(message: archived ? "Archived \(agent.displayName)." : "Brought back \(agent.displayName).")
        case .deleteBot(let bot, let whose):
            let (bots, agent) = try namedBot(bot, of: whose)
            try await bots.adminDelete(agent)
            return HubAdminAnswer(message: "Deleted \(agent.displayName), with its workspace and conversations.")
        case .createBot(let typed, let settings):
            let bots = try hubBots()
            let owner = try person(typed)
            guard let name = settings.name, settings.harness != nil else { throw LinkError("A new bot needs a name and a harness.") }
            var draft = LinkBotDraft(name: name, provider: "")
            // Nobody is asked for its icon here.
            draft.hubPicksFace = true
            let harness = try configure(&draft, with: settings, for: owner)
            let bot = try bots.adminCreate(draft, for: owner)
            return HubAdminAnswer(message: "Created \(bot.name) for \(owner.name), on \(Self.login(harness)).", bots: [bot])
        case .editBot(let typed, let whose, let settings):
            let (bots, agent) = try namedBot(typed, of: whose)
            let owner = try bots.adminOwner(of: agent)
            var draft = try bots.adminDraft(of: agent)
            let harness = try configure(&draft, with: settings, for: owner)
            let bot = try bots.adminUpdate(agent, with: draft)
            return HubAdminAnswer(message: "Saved \(bot.name), \(owner.name)'s bot, on \(Self.login(harness)).", bots: [bot])
        case .transferBot(let typed, let whose, let recipient, let settings):
            let (bots, agent) = try namedBot(typed, of: whose)
            let previous = try bots.adminOwner(of: agent)
            let owner = try person(recipient)
            guard previous.id != owner.id else { throw LinkError("\(agent.displayName) is \(owner.name)'s already.") }
            var draft = try bots.adminDraft(of: agent)
            let harness = try configure(&draft, with: settings, for: owner)
            let bot = try bots.adminTransfer(agent, to: owner, with: draft)
            return HubAdminAnswer(message: "Gave \(bot.name) to \(owner.name), on \(Self.login(harness)). It is no longer \(previous.name)'s.",
                                  bots: [bot])
        case .importExport(let path, let typed, let settings):
            let owner = try person(typed)
            var harnesses: [String] = []
            let imported = try hubBots().adminImport(URL(fileURLWithPath: path), for: owner) { draft in
                let login = Self.login(try configure(&draft, with: settings, for: owner))
                if !harnesses.contains(login) { harnesses.append(login) }
            }
            return HubAdminAnswer(message: "Imported \(imported.contents.summary) for \(owner.name)"
                                      + "\(harnesses.isEmpty ? "" : ", on \(Self.listed(harnesses))").",
                                  bots: imported.bots)
        case .export(let path, let typed):
            let owner = try person(typed), bots = try hubBots()
            let mine = try bots.botsRunHere().filter { $0.archivedAt == nil && access.owner(ofBot: $0.id) == owner.id }
            guard !mine.isEmpty else { throw LinkError("\(owner.name) has no bots this Hub runs.") }
            let groups = try bots.exportableGroups(of: owner.id)
            let bundle = try bots.moveOut(bots: mine.map(\.id), groups: groups.map(\.id), into: URL(fileURLWithPath: path))
            let contents = NoodleExport.Contents(bots: mine, groups: groups)
            return HubAdminAnswer(message: "Exported \(contents.summary) to \(bundle.path). They are archived here.")
        case .botLog(let typed, let whose, let folded):
            let (bots, agent) = try namedBot(typed, of: whose)
            let activity = bots.activity(of: agent, folded: folded)
            return HubAdminAnswer(message: activity.isEmpty ? "\(agent.displayName) has done nothing since the server started." : nil,
                                  activity: activity)
        case .usage(let query):
            guard query.from < query.to else { throw LinkError("The period ends before it starts.") }
            return HubAdminAnswer(usage: try await hubBots().usage(query, only: try query.person.map(person)))
        case .alerts(let on):
            return HubAdminAnswer(message: try alerts(on))
        case .notify(let notice):
            let bots = try hubBots()
            let reached = try bots.notify(notice.text, bots: try notice.bots.map { try bots.adminBot($0, of: nil) },
                                          groups: try notice.groups.map(bots.adminGroup), people: try notice.people.map(person),
                                          everyone: notice.everyone)
            return HubAdminAnswer(message: "Sent to \(reached.bots) \(reached.bots == 1 ? "bot" : "bots") and posted in "
                                  + "\(reached.conversations) \(reached.conversations == 1 ? "conversation" : "conversations").")
        }
    }

    /// Bots are the Hub itself's to manage, never a device admin's.
    func hubBots() throws -> HubBots {
        try checkHub("Only the Hub itself manages people's bots.")
        guard let bots = link?.bots else { throw LinkError("This Hub keeps no bots.") }
        return bots
    }

    /// Puts `settings` on `draft`, on a harness and model the owner's plan lends, as their bot editor offers them.
    /// Returns the harness it runs on.
    private func configure(_ draft: inout LinkBotDraft, with settings: HubBotSettings, for owner: HubUser) throws -> LinkHarness {
        guard !owner.isSuspended else { throw LinkError("\(owner.name) is suspended; resume them first.") }
        guard !access.lendsNoHarness(to: owner) else { throw LinkError("\(owner.name)'s plan has no harness, so bots can't run here for them.") }
        let lent = link?.harnesses(for: owner) ?? []
        let lends = lent.isEmpty ? "" : " It lends \(Self.listed(lent.map(Self.login)))."
        if let name = settings.name { draft.name = name }
        if let description = settings.description { draft.publicDescription = description }
        let harness: LinkHarness
        if let typed = settings.harness {
            guard let found = lent.first(where: { NameMatching.same(Self.login($0), typed) }) else {
                throw LinkError("\(owner.name)'s plan does not lend \(typed).\(lends)")
            }
            if found.provider != draft.provider || found.profile != draft.profile {
                draft.provider = found.provider
                draft.profile = found.profile
                // A model, and its effort, belong to a harness.
                draft.setModel(nil, on: found)
            }
            harness = found
        } else {
            guard let found = lent.first(where: { $0.provider == draft.provider && $0.profile == draft.profile }) else {
                throw LinkError("\(owner.name)'s plan does not lend the harness \(draft.name) runs on; give it one with --harness.\(lends)")
            }
            harness = found
        }
        if let typed = settings.model {
            if let model = harness.models.first(where: { NameMatching.same($0.id, typed) || NameMatching.same($0.name, typed) }) {
                draft.setModel(model.id, on: harness)
            } else if harness.restrictsModels {
                throw LinkError("\(owner.name)'s plan does not lend \(typed) on \(Self.login(harness)). It lends "
                                + "\(Self.listed(harness.models.map(\.id))).")
            } else {
                // A model the Hub does not list yet, as the harness may know more.
                draft.setModel(typed, on: harness)
            }
        } else if harness.restrictsModels, !harness.models.contains(where: { $0.id == draft.model }) {
            // Only the plan's models may be used, so the bot is not left on the harness's own.
            draft.setModel(harness.models.first?.id, on: harness)
        }
        if let typed = settings.effort {
            if let model = harness.models.first(where: { $0.id == draft.model }) {
                guard let effort = model.efforts.first(where: { NameMatching.same($0.id, typed) || NameMatching.same($0.name, typed) }) else {
                    throw LinkError(model.efforts.isEmpty ? "\(model.name) has no efforts to choose from."
                                    : "\(model.name) offers the efforts \(Self.listed(model.efforts.map(\.id))).")
                }
                draft.reasoningEffort = effort.id
            } else {
                draft.reasoningEffort = typed
            }
        }
        return harness
    }

    /// A harness as the server's file writes a login: `codex`, or `codex/Work`.
    private static func login(_ harness: LinkHarness) -> String {
        harness.provider + (harness.profileName.map { "/\($0)" } ?? "")
    }

    private static func listed(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    private func namedBot(_ typed: String, of whose: String?) throws -> (HubBots, AgentRecord) {
        let bots = try hubBots()
        return (bots, try bots.adminBot(typed, of: try whose.map(person)))
    }
}
