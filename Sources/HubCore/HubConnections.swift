// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ComputerBridge
import HubWire
#if canImport(ImageIO)
import ImageIO
#endif
import NoodleCore
import NoodleToolConnections
import NoodleRuntime

/// The tool connections people keep on the Hub, kept in the shared `ToolConnections` that Noodle keeps its own in too.
/// What is only the Hub's is here: each connection belongs to one user, reaches a bot only when that user assigns it,
/// and can sign in through a connected device's browser or accept credentials from its administrator. Credentials
/// stay in the host's secure store, where bots never see them.
@MainActor public final class HubConnections {
    /// The providers the Hub's tool broker serves bots from.
    public let tools: ToolProviderRegistry
    /// What each bot is granted, read by the broker for every call.
    public let assignments: ToolAssignmentStore
    /// The connections, their grants and sign-ins, watching and activity, as every app and Hub keeps them.
    public let store: ToolConnections
    /// What each connection has done since the Hub started: bots' calls, sign-ins and checks, by connection.
    public let activity = ActivityStore()
    /// Called after grants change, so bots' skills follow.
    public var onAssignmentsChange: (() -> Void)?
    /// Called with the owner when a sign-in ends, whether it worked or not.
    public var onSignInEnded: ((UUID) -> Void)?
    /// Changes made locally also reach the owner’s connected devices.
    public var onChanged: ((UUID) -> Void)?
    /// Signs a connection in through `browser`, or finds it needs no sign-in, and checks it answers. Returns its icon, and
    /// whether it is open.
    public var signInFlow: (ToolConnection, URL, @escaping @Sendable (URL) async throws -> URL) async throws -> (icon: Data?, open: Bool)

    private let access: HubAccess
    private var registry: ToolConnectionRegistry { store.registry }
    private var signingIn: Set<UUID> = []
    /// Sign-ins waiting for the device's browser to come back.
    private var pages: [UUID: (token: UUID, reply: CheckedContinuation<URL, Error>)] = [:]

    public init(root: URL, access: HubAccess, service: ToolConnectionService,
                tools: ToolProviderRegistry = ToolProviderRegistry(), assignments: ToolAssignmentStore = ToolAssignmentStore()) {
        self.tools = tools
        self.assignments = assignments
        self.access = access
        store = ToolConnections(root: root, service: service)
        signInFlow = { record, redirect, browser in
            var record = record
            if record.open != true, try await service.signIn(record, redirectURI: redirect, browser: browser) == .open { record.open = true }
            _ = try await service.perform(MCPBridgeRequest(session: "", connectionID: record.id, action: .tools, tool: nil, arguments: nil),
                                          connection: record)
            return (await service.icon(for: record), record.open == true)
        }
        store.onActivity = { [activity] id, title, detail in activity.log(for: id).record(ActivityEvent(title: title, detail: detail)) }
        store.onGrantsChange = { [weak self, assignments] granted in
            assignments.replace(ConnectionToolProvider.grantKind, with: granted)
            self?.onAssignmentsChange?()
        }
        store.toolRegistry = tools
        store.start()
    }

    /// The user's connections as their devices see them.
    public func link(for user: HubUser) -> [LinkConnection] {
        connections(for: user).map { record in
            let bots = registry.assignments.compactMap { key, ids -> UUID? in
                guard ids.contains(record.id), let bot = UUID(uuidString: key), access.canAssignTools(to: bot, for: user) else { return nil }
                return bot
            }
            return LinkConnection(draft: LinkConnectionDraft(id: record.id, name: record.name, endpoint: record.endpoint,
                                                             description: record.description, instructions: record.instructions),
                                  iconData: record.iconData, botIDs: bots.sorted { $0.uuidString < $1.uuidString },
                                  signedIn: store.ready.contains(record.id), problem: store.problems[record.id])
        }
    }

    /// Signs one of the user's connections in, in the background. `show` hands the sign-in page
    /// to the device's browser; false when it cannot be reached.
    public func signIn(_ id: UUID, redirect: URL, for user: HubUser, show: @escaping (URL) -> Bool) throws {
        let record = try owned(id, by: user)
        guard !signingIn.contains(id) else { throw LinkError("This connection is already signing in.") }
        signingIn.insert(id)
        store.beginSignIn(id)
        Task {
            defer { signingIn.remove(id) }
            do {
                var signed = record
                let (icon, open) = try await signInFlow(record, redirect) { [weak self] url in
                    guard let self else { throw LinkError("Noodle Hub is stopping.") }
                    return try await self.page(url, for: id, show: show)
                }
                if open { signed.open = true }
                try? store.signedIn(signed, icon: icon)
            } catch {
                store.signInFailed(record, error)
            }
            onSignInEnded?(user.id)
        }
    }

    /// The address the device's browser returned to, for a sign-in waiting on it.
    public func finishSignIn(_ id: UUID, callback: URL, for user: HubUser) throws {
        _ = try owned(id, by: user)
        guard let page = pages.removeValue(forKey: id) else { throw LinkError("No sign-in is waiting for this connection.") }
        page.reply.resume(returning: callback)
    }

    private func page(_ url: URL, for id: UUID, show: @escaping (URL) -> Bool) async throws -> URL {
        let token = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            pages[id] = (token, continuation)
            guard show(url) else {
                pages[id] = nil
                return continuation.resume(throwing: LinkError("The device that started signing in is not connected."))
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(300))
                guard let self, self.pages[id]?.token == token else { return }
                self.pages.removeValue(forKey: id)?.reply.resume(throwing: ToolConnectionServiceError.timedOut)
            }
        }
    }

    public func connections(for user: HubUser) -> [ToolConnection] {
        registry.connections.filter { access.owner(ofConnection: $0.id) == user.id }
    }

    /// Saves a new connection, or changes one of the user's own. It is not assigned to any bot.
    @discardableResult public func add(_ record: ToolConnection, for user: HubUser) throws -> ToolConnection {
        if registry.connections.contains(where: { $0.id == record.id }) { _ = try owned(record.id, by: user) }
        try store.save(record)
        access.setOwner(user, ofConnection: record.id)
        onChanged?(user.id)
        return registry.connections.first { $0.id == record.id }!
    }

    /// Reads the connections and grants again, after Noodle changed them in the same files on its owner's Mac.
    /// Throws rather than keep an older copy, which a later save would write over Noodle's. Noodle's own broker serves
    /// its bots, so the grants are not handed on: doing so would have Noodle read its files again on every request.
    public func reloadAssignments() throws {
        try store.reload(synchronizing: false)
    }

    /// Replaces which of the user's connections one of their bots may use.
    public func assign(_ ids: Set<UUID>, to bot: UUID, for user: HubUser) throws {
        guard access.canAssignTools(to: bot, for: user) else { throw LinkError("Choose one of your bots that runs here.") }
        for id in ids { _ = try owned(id, by: user) }
        try store.assign(ids, to: bot)
        onChanged?(user.id)
    }

    public func assigned(to bot: UUID, for user: HubUser) -> Set<UUID> {
        guard access.canAssignTools(to: bot, for: user) else { return [] }
        return Set(registry.assigned(to: bot).map(\.id))
    }

    /// Deletes a connection and its saved sign-in.
    public func remove(_ id: UUID, for user: HubUser) throws {
        _ = try owned(id, by: user)
        try remove([id])
    }

    /// Deletes every connection of a user who is being removed.
    public func removeConnections(of user: HubUser) {
        try? remove(Set(connections(for: user).map(\.id)))
    }

    /// Drops a deleted bot's grants.
    public func forget(bot: UUID) { store.forget(bot: bot) }

    private func remove(_ ids: Set<UUID>) throws {
        let owners = Set(ids.compactMap { access.owner(ofConnection: $0) })
        try store.remove(ids)
        activity.retain(Set(registry.connections.map(\.id)))
        ids.forEach { access.setOwner(nil, ofConnection: $0) }
        owners.forEach { onChanged?($0) }
    }

    private func owned(_ id: UUID, by user: HubUser) throws -> ToolConnection {
        guard access.owner(ofConnection: id) == user.id, let record = registry.connections.first(where: { $0.id == id }) else {
            throw LinkError("That connection is not yours or no longer exists.")
        }
        try store.validate([id])
        return record
    }
}

extension HubConnections {
    /// The catalogue's services as devices show them, icons as PNG from the app's `ToolIcons`.
    /// The paired app's picker offers browser sign-in; direct-input presets are administered separately.
    public static let catalogue: [LinkToolPreset] = ToolCatalog.matching("").compactMap { tool in
        guard case .connection(let configuration) = tool.configuration, !tool.staysOnThisMac else { return nil }
        return LinkToolPreset(id: tool.id, name: tool.name, summary: tool.summary, instructions: tool.defaultInstructions,
                              endpoint: configuration.endpoint, badge: tool.maturity.badge, icon: icon(named: tool.iconName))
    }

    private static func icon(named name: String) -> Data? {
        Bundle.main.url(forResource: name, withExtension: "icon", subdirectory: "ToolIcons").flatMap(largestPicture)
    }

    /// The largest picture in an icon file, as PNG, which every device reads.
    static func largestPicture(in url: URL) -> Data? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let largest = (0..<CGImageSourceGetCount(source)).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }
            .max { $0.width < $1.width }
        guard let largest else { return nil }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, largest, nil)
        return CGImageDestinationFinalize(destination) ? png as Data : nil
        #else
        return nil
        #endif
    }
}

extension HubConnections {
    /// List the product's complete shared catalogue. Configuration, runtime availability and authentication are independent.
    func administrativeCatalog() async -> [HubToolPreset] {
        var result: [HubToolPreset] = []
        for preset in ToolCatalog.matching("") {
            switch preset.configuration {
            case .connection(let configuration):
                let available: Bool
                if let adapter = configuration.adapter { available = await store.service.hasAdapter(adapter) }
                else { available = true }
                result.append(HubToolPreset(id: preset.id, name: preset.name, fields: configuration.fields.map(\.key),
                    kind: preset.kind.rawValue, authentication: configuration.authentication.rawValue,
                    adapter: configuration.adapter, runtimeAvailable: available))
            }
        }
        return result
    }

    func named(_ typed: String, for user: HubUser) throws -> ToolConnection {
        let matches = NameMatching.matches(connections(for: user), named: typed, id: \.id, name: \.name)
        guard let found = matches.first else { throw LinkError("That tool connection is not yours or no longer exists.") }
        guard matches.count == 1 else { throw LinkError("Several tool connections have that name; use its ID.") }
        return found
    }

    func summaries(for user: HubUser) async -> [HubToolSummary] {
        var result: [HubToolSummary] = []
        for record in connections(for: user) {
            result.append(HubToolSummary(id: record.id, name: record.name, person: user.name, personID: user.id,
                endpoint: record.endpoint, authentication: record.authentication.rawValue, credentialsStored: await store.service.hasCredentials(record),
                botIDs: link(for: user).first { $0.id == record.id }?.botIDs ?? [], tokenHeader: record.tokenHeader,
                tokenParameter: record.tokenParameter, tokenScheme: record.tokenScheme, tokenEndpoint: record.clientCredentials?.tokenEndpoint,
                scope: record.clientCredentials?.scope, preset: record.catalogueID, fields: record.settings, problem: store.problems[record.id]))
        }
        return result
    }

    /// A device editing public text preserves authentication configured by the owner or local administrator.
    public func saveMetadata(_ draft: LinkConnectionDraft, for user: HubUser) async throws -> ToolConnection {
        var settings = HubToolSettings(name: draft.name, endpoint: draft.endpoint)
        settings.description = draft.description; settings.instructions = draft.instructions
        return try await configure(settings, id: draft.id, for: user)
    }

    func configure(_ settings: HubToolSettings, id: UUID, for user: HubUser) async throws -> ToolConnection {
        let previous = registry.connections.contains { $0.id == id } ? try owned(id, by: user) : nil
        let name = settings.name ?? previous?.name ?? ""
        let presetID = settings.preset ?? previous?.catalogueID
        let fresh: ToolConnection
        if let presetID {
            guard settings.endpoint == nil || settings.endpoint == previous?.endpoint,
                  settings.authentication == nil, settings.tokenHeader == nil, settings.tokenParameter == nil,
                  settings.tokenScheme == nil, settings.tokenEndpoint == nil, settings.scope == nil, settings.parameters == nil else {
                throw LinkError("Change a preset's connection details with --field.")
            }
            // Preparing an instance for its owner does not require credentials or a loaded adapter.
            let matches = ToolCatalog.entries.filter { $0.id == presetID || NameMatching.same($0.name, presetID) }
            guard matches.count == 1, let preset = matches.first else { throw LinkError("Choose a tool preset from tool catalog.") }
            let fields = (previous?.settings ?? [:]).merging(settings.fields ?? [:]) { _, new in new }
            fresh = try preset.makeConnection(id: id, name: name, values: fields)
        } else {
            guard settings.fields == nil else { throw LinkError("--field needs a preset.") }
            guard let endpoint = settings.endpoint ?? previous?.endpoint else { throw LinkError("A new tool connection needs --url or --preset.") }
            guard settings.tokenHeader == nil || settings.tokenParameter == nil else {
                throw LinkError("Choose a token header or query parameter, not both.")
            }
            let mode = settings.authentication
            let token = mode == .token || mode == nil && previous?.usesToken == true
            let client = mode == .client || mode == nil && previous?.clientCredentials != nil
            guard token || (settings.tokenHeader == nil && settings.tokenParameter == nil && settings.tokenScheme == nil) else {
                throw LinkError("Header, parameter and scheme options need token authentication.")
            }
            guard client || (settings.tokenEndpoint == nil && settings.scope == nil && settings.parameters == nil) else {
                throw LinkError("Token URL, scope and token fields need client authentication.")
            }
            let exchange: ConnectionClientCredentials?
            if client {
                guard let tokenEndpoint = settings.tokenEndpoint ?? previous?.clientCredentials?.tokenEndpoint else {
                    throw LinkError("Client authentication needs --token-url.")
                }
                exchange = ConnectionClientCredentials(tokenEndpoint: tokenEndpoint, scope: settings.scope ?? previous?.clientCredentials?.scope,
                    parameters: settings.parameters ?? previous?.clientCredentials?.parameters,
                    jsonBody: previous?.clientCredentials?.jsonBody == true)
            } else { exchange = nil }
            let parameter = token ? settings.tokenParameter ?? (settings.tokenHeader == nil ? previous?.tokenParameter : nil) : nil
            let header = token && parameter == nil ? settings.tokenHeader ?? previous?.tokenHeader ?? "Authorization" : nil
            var custom = try ToolConnection(id: id, name: name, endpoint: endpoint,
                tokenHeader: header, tokenScheme: token ? settings.tokenScheme ?? previous?.tokenScheme : nil,
                tokenParameter: parameter, clientCredentials: exchange,
                awsIdentityCenter: mode == nil ? previous?.awsIdentityCenter : nil, adapter: previous?.adapter)
            if mode == HubToolAuthentication.none {
                custom.open = true
            } else if mode == nil, endpoint == previous?.endpoint {
                custom.open = previous?.open
            }
            fresh = custom
        }
        var record = previous?.remade(as: fresh) ?? fresh
        if let name = settings.name { record.name = name }
        if let description = settings.description { record.description = description }
        if let instructions = settings.instructions { record.instructions = instructions }
        let changedLogin = previous.map {
            $0.endpoint != record.endpoint || $0.tokenHeader != record.tokenHeader || $0.tokenParameter != record.tokenParameter
                || $0.tokenScheme != record.tokenScheme || $0.clientCredentials != record.clientCredentials
                || $0.awsIdentityCenter != record.awsIdentityCenter || $0.open != record.open
        } ?? false
        if changedLogin {
            guard signingIn.insert(id).inserted else { throw LinkError("This connection is already signing in.") }
            defer { signingIn.remove(id) }
            // Do not publish a new destination until the old credentials are gone.
            try await store.service.disconnect(id)
            guard try owned(id, by: user) == previous else {
                throw LinkError("This connection changed while its credentials were being cleared. Try again.")
            }
        }
        _ = try add(record, for: user)
        await store.readSignIns()
        onChanged?(user.id)
        return record
    }

    func saveCredentials(_ secret: HubToolCredential, for id: UUID, user: HubUser) async throws {
        let record = try owned(id, by: user)
        guard signingIn.insert(id).inserted else { throw LinkError("This connection is already signing in.") }
        defer { signingIn.remove(id) }
        do {
            switch secret {
            case .token(let token): try await store.service.saveToken(token, for: record)
            case .client(let clientID, let value): try await store.service.saveClientCredentials(clientID: clientID, secret: value, for: record)
            case .pair(let first, let second):
                guard case .connection(let configuration)? = ToolCatalog.definition(for: record)?.configuration,
                      let composed = configuration.composedToken else { throw LinkError("This connection does not use a credential pair.") }
                try await store.service.saveToken(composed.compose(first, second), for: record)
            }
        } catch let error as LinkError { throw error }
        catch { throw LinkError(ToolConnectionProviders.safeError(error)) }
        await store.readSignIns()
        activity.log(for: id).record(ActivityEvent(title: "Credentials saved"))
        onChanged?(user.id)
    }

    func forgetCredentials(for id: UUID, user: HubUser) async throws {
        let record = try owned(id, by: user)
        try await store.service.disconnect(record.id)
        await store.readSignIns()
        activity.log(for: id).record(ActivityEvent(title: "Credentials removed"))
        onChanged?(user.id)
    }

    func check(_ id: UUID, for user: HubUser) async throws -> [HubToolFunction] {
        let record = try owned(id, by: user)
        do {
            let data = try await store.service.perform(MCPBridgeRequest(session: "", connectionID: id, action: .tools, tool: nil, arguments: nil), connection: record)
            struct Tools: Decodable { var tools: [HubToolFunction] }
            let result = try JSONDecoder().decode(Tools.self, from: data)
            try store.signedIn(record, icon: nil)
            onChanged?(user.id)
            return result.tools
        } catch {
            store.signInFailed(record, error)
            throw LinkError(ToolConnectionProviders.safeError(error))
        }
    }
}
