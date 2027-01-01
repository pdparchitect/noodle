// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
#endif
import Foundation
import AppletBridge
import ProductIdentity

public struct MessengerBridgeRequest: Codable, Sendable {
    public let id: UUID
    public let session: String
    public let action: MessengerAction
    public let expiresAt: Date
    public init(id: UUID = UUID(), session: String, action: MessengerAction,
                expiresAt: Date = Date().addingTimeInterval(120)) {
        self.id = id; self.session = session; self.action = action; self.expiresAt = expiresAt
    }
}

public enum MessengerBridgeClient {
    public static let path = ".noodle/messenger-bridge"
    public static let maxRequestBytes = 1_048_576
    public static let maxResponseBytes = 64 * 1_048_576

    static func handlesToolRequests(workspace: URL) -> Bool {
        guard let mailbox = try? WorkspaceMailbox(workspace: workspace, path: path),
              let data = try? mailbox.read("session.json", limit: 4096) else { return false }
        return (try? JSONDecoder().decode(MCPBridgeSession.self, from: data))?.handlesToolRequests == true
    }

    public static func request(_ action: MessengerAction, workspace: URL) throws -> MessengerCommandResult {
        let mailbox: WorkspaceMailbox
        let session: MCPBridgeSession
        do {
            mailbox = try WorkspaceMailbox(workspace: workspace, path: path)
            session = try JSONDecoder().decode(MCPBridgeSession.self, from: mailbox.read("session.json", limit: 4096))
        } catch { throw HarnessSetupError("\(ProductIdentity.current.name)'s Messenger bridge is unavailable. Open \(ProductIdentity.current.name) and restart the bot.") }
        let request = MessengerBridgeRequest(session: session.token, action: action)
        let data = try JSONEncoder().encode(request)
        guard data.count <= maxRequestBytes else { throw HarnessSetupError("The Messenger request is too large.") }
        let stem = request.id.uuidString.lowercased()
        try mailbox.writeData(data, named: stem + ".request")
        defer { mailbox.remove(stem + ".request"); mailbox.remove(stem + ".response") }
        let deadline = ProcessInfo.processInfo.systemUptime + 125
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let data = try? mailbox.read(stem + ".response", limit: maxResponseBytes) {
                return try JSONDecoder().decode(MessengerCommandResult.self, from: data)
            }
            if session.appStopped {
                throw HarnessSetupError("\(ProductIdentity.current.name) stopped during the Messenger request. Check the conversation before retrying a send.")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw HarnessSetupError("Messenger timed out. Check the conversation before retrying a send.")
    }
}

/// Runs in the trusted app, never the harness. Identity comes from the app's
/// workspace/token registry, not an agent ID, repository path, or CLI flag.
public final class MessengerBroker: @unchecked Sendable {
    private let repository: WorkspaceRepository
    private let queue = DispatchQueue(label: "Noodle.messenger-broker")
    private var timer: DispatchSourceTimer?
    private var sessions: [UUID: String] = [:]
    private var agents: [AgentRecord] = []
    private var claimed: [UUID: Date] = [:]
    private let mailboxMonitor = WorkspaceMailboxMonitor()
    /// Called on the broker's queue when a bot changed its own record, such as its status.
    public var onAgentChanged: (@Sendable (UUID) -> Void)?
    /// Called on the broker's queue when a bot scheduled or cancelled one of its wakes.
    public var onWakesChanged: (@Sendable (UUID) -> Void)?
    /// Called on the broker's queue when a bot added or changed one of its tasks.
    public var onTasksChanged: (@Sendable (UUID) -> Void)?
    /// Called on the broker's queue when a bot withdrew one of its held calls.
    public var onApprovalsChanged: (@Sendable (UUID) -> Void)?
    /// Where bots reach what their person shares with them privately. Without one, nothing can be shared here.
    public var shares: PrivateShares?
    /// Called on the broker's queue when a bot placed a call, which then waits in its package for
    /// the app to ring it. Without one, nothing here can ring, so bots are told calls are unavailable.
    public var onCallRequested: (@Sendable (UUID) -> Void)?
    /// Whether a noodlet has a preview. Only `present` sets one, so a bot attaching a noodlet
    /// without is refused and told to present it rather than leave a plain icon in the conversation.
    public var noodletHasPreview: (@Sendable (URL) async -> Bool)?
    /// Keys for the Amazon Bedrock login a bot runs on, as its harness prints them. Without one, bots here cannot use Bedrock.
    public var awsCredentials: (@Sendable (UUID) async -> MessengerCommandResult)?
    /// Why a conversation takes nothing from bots, for one the app has closed to them; nil for one that takes posts.
    /// Bots can still read it.
    public var refusingPosts: (@Sendable (UUID) -> String?)?
    /// Called on the broker's queue once a group's lead added or removed a member, with the group before and after
    /// and the lead, so the app wakes the members and starts the new one. Without one, leads change no one here.
    public var onGroupMembersChanged: (@Sendable (BotConversation, BotConversation, UUID) -> Void)?

    public init(repository: WorkspaceRepository) { self.repository = repository }
    deinit { timer?.cancel() }

    public func start(agents: [AgentRecord]) throws {
        try queue.sync {
            mailboxMonitor.reset()
            self.agents = agents
            sessions = sessions.filter { id, _ in agents.contains { $0.id == id } }
            for agent in agents where sessions[agent.id] == nil {
                let mailbox = try WorkspaceMailbox(workspace: repository.directory(for: agent),
                                                   path: MessengerBridgeClient.path, create: true)
                let token = UUID().uuidString + UUID().uuidString
                var session = MCPBridgeSession(token: token, processID: getpid())
                session.handlesToolRequests = repository.handlesToolRequests
                try mailbox.write(session, named: "session.json")
                sessions[agent.id] = token
            }
            if timer == nil {
                let source = DispatchSource.makeTimerSource(queue: queue)
                source.schedule(deadline: .now(), repeating: .milliseconds(100))
                source.setEventHandler { [weak self] in self?.scan() }
                timer = source
                source.resume()
            }
        }
    }

    public func stop() {
        queue.sync { timer?.cancel(); timer = nil; mailboxMonitor.reset(); sessions.removeAll(); agents.removeAll() }
    }

    private func scan() {
        shares?.endExpired()
        guard mailboxMonitor.hasChanges() else { return }
        claimed = claimed.filter { $0.value > Date() }
        for agent in agents {
            guard mailboxMonitor.needsScan(workspace: repository.directory(for: agent), path: MessengerBridgeClient.path) else { continue }
            guard let mailbox = try? WorkspaceMailbox(workspace: repository.directory(for: agent), path: MessengerBridgeClient.path),
                  let names = try? mailbox.names() else { continue }
            for name in names where name.hasSuffix(".request") {
                let stem = String(name.dropLast(".request".count))
                guard let id = UUID(uuidString: stem), stem == id.uuidString.lowercased() else { continue }
                let request: MessengerBridgeRequest
                do {
                    request = try JSONDecoder().decode(MessengerBridgeRequest.self,
                        from: mailbox.read(name, limit: MessengerBridgeClient.maxRequestBytes))
                    guard request.id == id, request.session == sessions[agent.id],
                          request.expiresAt > Date(), request.expiresAt.timeIntervalSinceNow <= 125,
                          claimed[id] == nil else { throw HarnessSetupError("Invalid or expired Messenger session.") }
                    try mailbox.claim(name, as: stem + ".running")
                    claimed[id] = request.expiresAt
                } catch {
                    HarnessLoginLog.logger.notice("messenger request refused bot=\(agent.id.uuidString, privacy: .public) \(error.localizedDescription, privacy: .public)")
                    respond(.init(exitCode: 2, standardError: "messenger: \(error.localizedDescription)\n"), stem: stem, in: mailbox)
                    continue
                }
                if case .awsCredentials = request.action, let awsCredentials {
                    // Minting can take a network round trip; the claimed request waits for it.
                    Task { [agent] in
                        let result = await awsCredentials(agent.id)
                        queue.async { self.respond(result, stem: stem, in: mailbox) }
                    }
                    continue
                }
                guard case .send(_, _, let urls) = request.action, let hasPreview = noodletHasPreview,
                      case let noodlets = urls.filter({ NoodletLink.canonical($0) != nil }), !noodlets.isEmpty else {
                    respond(perform(request, for: agent), stem: stem, in: mailbox); continue
                }
                // The request is claimed, so later scans leave it alone while Applet answers.
                Task { [agent] in
                    var missing: [URL] = []
                    for url in noodlets where !(await hasPreview(url)) { missing.append(url) }
                    queue.async {
                        guard missing.isEmpty else {
                            let refusal = missing.map {
                                "messenger: \($0.absoluteString) has no preview, so nothing was sent. Share it with the applet tool's present command once it shows something worth seeing; it sets the preview and attaches the \(AppletFormat.noun).\n"
                            }.joined()
                            self.respond(.init(exitCode: 2, standardError: refusal), stem: stem, in: mailbox); return
                        }
                        self.respond(self.perform(request, for: agent), stem: stem, in: mailbox)
                    }
                }
            }
        }
    }

    private func perform(_ request: MessengerBridgeRequest, for agent: AgentRecord) -> MessengerCommandResult {
        let posting: UUID? = switch request.action {
        case .requestTool(_, _, let id, _) where repository.handlesToolRequests: id
        case .send(let id, _, _), .react(let id, _, _, _, _), .effect(let id, _, _),
             .addParticipant(let id, _), .removeParticipant(let id, _): id
        default: nil
        }
        if let posting, let reason = refusingPosts?(posting) {
            return .init(exitCode: 2, standardError: "messenger: \(reason)\n")
        }
        if case .requestCall = request.action, onCallRequested == nil {
            return .init(exitCode: 2, standardError: "messenger: Calls are not available where you run. Send a message instead.\n")
        }
        switch request.action {
        case .listBots, .addParticipant, .removeParticipant:
            guard let onGroupMembersChanged else {
                return .init(exitCode: 2, standardError: "messenger: Leads cannot change a group's members where you run. Ask the person instead.\n")
            }
            return changeMembers(request.action, for: agent, then: onGroupMembersChanged)
        case .requestShare, .listShares, .withdrawShare, .useShare:
            guard let shares else {
                return .init(exitCode: 2, standardError: "messenger: Private shares are not available where you run.\n")
            }
            return share(request.action, for: agent, in: shares)
        default: break
        }
        let response = MessengerCLI.perform(request.action, repository: repository, agentID: agent.id, brokered: true)
        if case .setStatus = request.action, response.exitCode == 0 { onAgentChanged?(agent.id) }
        switch request.action {
        case .scheduleWake, .scheduleRecurringWake, .cancelWake: if response.exitCode == 0 { onWakesChanged?(agent.id) }
        case .requestCall: if response.exitCode == 0 { onCallRequested?(agent.id) }
        case .addTask, .updateTask: if response.exitCode == 0 { onTasksChanged?(agent.id) }
        case .withdrawApproval: if response.exitCode == 0 { onApprovalsChanged?(agent.id) }
        default: break
        }
        return response
    }

    /// Done here rather than in `MessengerCLI.perform`, which cannot hand the app the group as it was.
    private func changeMembers(_ action: MessengerAction, for agent: AgentRecord,
                               then changed: @Sendable (BotConversation, BotConversation, UUID) -> Void) -> MessengerCommandResult {
        do {
            let edit: (before: BotConversation, after: BotConversation)
            switch action {
            case .addParticipant(let id, let bot): edit = try repository.changeGroupMembers(conversationID: id, by: agent.id, adding: bot)
            case .removeParticipant(let id, let bot): edit = try repository.changeGroupMembers(conversationID: id, by: agent.id, removing: bot)
            default: return MessengerCLI.perform(action, repository: repository, agentID: agent.id, brokered: true)
            }
            if edit.before.participantIDs != edit.after.participantIDs { changed(edit.before, edit.after, agent.id) }
            return .json(try repository.participantRoster(for: agent.id, conversationID: edit.after.id))
        } catch { return .init(exitCode: 2, standardError: "messenger: \(error.localizedDescription)\n") }
    }

    private func share(_ action: MessengerAction, for agent: AgentRecord, in shares: PrivateShares) -> MessengerCommandResult {
        do {
            switch action {
            case .requestShare(let items, let reason): return .json(try shares.request(items.map { ($0.name, $0.kind) }, reason: reason, by: agent.id))
            case .withdrawShare(let id): return .json(try shares.withdraw(id, by: agent.id))
            case .useShare(let id, let opening, let key):
                return .json(try shares.use(id, by: agent.id, opening: opening, sealedFor: key), prettyPrinted: false)
            default: return .json(shares.shares(of: agent.id))
            }
        } catch { return .init(exitCode: 2, standardError: "messenger: \(error.localizedDescription)\n") }
    }

    private func respond(_ response: MessengerCommandResult, stem: String, in mailbox: WorkspaceMailbox) {
        if let data = try? JSONEncoder().encode(response), data.count <= MessengerBridgeClient.maxResponseBytes {
            try? mailbox.writeData(data, named: stem + ".response")
        } else {
            try? mailbox.write(MessengerCommandResult(exitCode: 2, standardError: "Messenger response is too large. Read one conversation at a time.\n"), named: stem + ".response")
        }
        mailbox.remove(stem + ".request"); mailbox.remove(stem + ".running")
    }
}
