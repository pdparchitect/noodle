// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import struct HubWire.ReactionPart
import ProductIdentity

public struct MessengerCommandResult: Codable, Sendable {
    public let exitCode: Int32
    public let standardOutput: String
    public let standardError: String

    public init(exitCode: Int32, standardOutput: String = "", standardError: String = "") {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

public enum MessengerCLI {
    /// What a harness on an Amazon Bedrock login runs for its keys. It is not for bots, so their reference leaves it out.
    public static let awsCredentialsCommand = "--aws-credentials"

    /// How many messages --list-messages returns at a time, the newest first page.
    public static let messagePageSize = 100

    /// What the command is called in a bot's workspace: on Windows, a program needs its extension to run.
    public static var executableName: String {
        #if os(Windows)
        "messenger.exe"
        #else
        "messenger"
        #endif
    }

    static func isMessenger(_ url: URL) -> Bool {
        url.lastPathComponent == "messenger" || url.lastPathComponent.lowercased() == "messenger.exe"
    }

    public static func shouldHandle(arguments: [String] = CommandLine.arguments) -> Bool {
        guard let executable = arguments.first else { return false }
        return isMessenger(URL(fileURLWithPath: executable)) || arguments.dropFirst().first == "messenger"
    }

    public static func run(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> MessengerCommandResult {
        do {
            let invocation = try Invocation(arguments: arguments, environment: environment)
            switch invocation.action {
            case .help:
                let enabled = MessengerBridgeClient.handlesToolRequests(workspace: invocation.workspace)
                return MessengerCommandResult(exitCode: 0, standardOutput: MessengerDocumentation.cliHelp(handlesToolRequests: enabled) + "\n")
            case .listEffects: return .json(ConversationEffectKind.allCases.map(\.rawValue))
            case .tool(let arguments):
                return ToolCLI.run(arguments, workspace: invocation.workspace,
                                   currentDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
            case .awsCredentials:
                let result = try MessengerBridgeClient.request(invocation.action, workspace: invocation.workspace)
                if result.exitCode != 0 {
                    HarnessLoginLog.logger.notice("bedrock messenger exit=\(result.exitCode) \(result.standardError, privacy: .public)")
                }
                return result
            case .withShare(let id, let command):
                return try ShareCommand.run(command, share: id, workspace: invocation.workspace, environment: environment)
            default: return try MessengerBridgeClient.request(invocation.action, workspace: invocation.workspace)
            }
        } catch {
            if arguments.contains(awsCredentialsCommand) {
                HarnessLoginLog.logger.notice("bedrock messenger failed \(error.localizedDescription, privacy: .public)")
            }
            return MessengerCommandResult(
                exitCode: 2,
                standardError: "messenger: \(error.localizedDescription)\n\n\(help)\n"
            )
        }
    }

    /// The `tool` arguments and the bot workspace they apply to, when this invocation is a
    /// tool command. The executable uses it to run scripts itself; see `ToolCLI.script`.
    public static func toolInvocation(arguments: [String] = CommandLine.arguments,
                                      environment: [String: String] = ProcessInfo.processInfo.environment) throws -> (workspace: URL, arguments: [String])? {
        var values = Array(arguments.dropFirst())
        if values.first == "messenger" { values.removeFirst() }
        if values.first == "--agent-directory", values.count >= 2 { values.removeFirst(2) }
        guard values.first == MessengerCommandKind.tool.rawValue else { return nil }
        guard case .tool(let rest) = try Invocation(arguments: arguments, environment: environment).action else { return nil }
        return (try Invocation(arguments: arguments, environment: environment).workspace, rest)
    }

    /// Trusted in-process entry point for app operations and repository tests.
    /// The shipped CLI always uses the bot-bound bridge, without a disk fallback.
    public static func runDirect(arguments: [String], environment: [String: String] = [:]) -> MessengerCommandResult {
        do {
            let invocation = try Invocation(arguments: arguments, environment: environment)
            return perform(invocation.action, repository: WorkspaceRepository(rootURL: invocation.repositoryRoot),
                           agentID: invocation.agentID)
        } catch { return .init(exitCode: 2, standardError: "messenger: \(error.localizedDescription)\n") }
    }

    public static func perform(_ action: MessengerAction, repository: WorkspaceRepository, agentID: UUID,
                               brokered: Bool = false) -> MessengerCommandResult {
        do {
            switch action {
            case .listEffects:
                return .json(ConversationEffectKind.allCases.map(\.rawValue))

            case .effect(let conversationID, let kind, let requestID):
                let event = try repository.sendEffect(agentID: agentID,
                    conversationID: conversationID, kind: kind, requestID: requestID)
                return .json(MessengerEffectReceipt(effect: event))

            case .getLatest(let consumes):
                return try readInbox(for: agentID, repository: repository, consuming: consumes, brokered: brokered,
                                     responseLimit: MessengerBridgeClient.maxResponseBytes)

            case .listConversations:
                let conversations = try repository.loadConversations()
                    .filter { $0.participantIDs.contains(agentID) }
                return .json(conversations)

            case .listParticipants(let conversationID):
                return .json(try repository.participantRoster(
                    for: agentID,
                    conversationID: conversationID
                ))

            case .listMessages(let conversationID, let before):
                let all = try repository.latestMessages(
                    for: agentID, consuming: false, in: conversationID, includingRead: true
                )
                // One page, ending before the given message or at the newest. Only its attachments are copied.
                var end = all.endIndex
                if let before {
                    guard let index = all.firstIndex(where: { $0.message.id == before }) else { throw WorkspaceError.missingMessage(before) }
                    end = index
                }
                let deliveries = Array(all[max(0, end - messagePageSize)..<end])
                return .json(try brokered ? project(deliveries, repository: repository, agentID: agentID) : deliveries)

            case .react(let conversationID, let messageID, let emoji, let present, let part):
                return .json(try repository.setReaction(
                    conversationID: conversationID, messageID: messageID,
                    author: .agent(agentID), emoji: emoji, present: present, part: part
                ))

            case .send(let conversationID, let body, let attachmentURLs):
                // Check membership before importing anything, including URLs.
                _ = try repository.participantRoster(for: agentID, conversationID: conversationID)
                var importedAttachments: [ConversationAttachment] = []
                let message: ChatMessage
                do {
                    for sourceURL in attachmentURLs {
                        let mediaType = Pictures.mediaType(forFilenameExtension: sourceURL.pathExtension)
                            ?? "application/octet-stream"
                        if brokered, sourceURL.isFileURL {
                            let workspace = repository.directory(forAgentID: agentID)
                            let relative = try ComputerWorkspaceFiles.relativePath(sourceURL.path, currentDirectory: workspace, workspace: workspace)
                            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-messenger-" + UUID().uuidString)
                            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                                   attributes: [.posixPermissions: 0o700])
                            defer { try? FileManager.default.removeItem(at: staging) }
                            let file = staging.appendingPathComponent(sourceURL.lastPathComponent)
                            _ = try ComputerWorkspaceFiles.upload(workspace: workspace, path: relative, to: file)
                            importedAttachments.append(try repository.importAttachment(from: file, into: conversationID, mediaType: mediaType))
                        } else {
                            importedAttachments.append(try repository.importAttachment(from: sourceURL, into: conversationID, mediaType: mediaType))
                        }
                    }
                    message = try repository.sendAgentMessage(
                        agentID: agentID,
                        conversationID: conversationID,
                        body: body,
                        attachmentIDs: importedAttachments.map(\.id)
                    )
                } catch {
                    for attachment in importedAttachments {
                        try? repository.removeAttachment(attachment)
                    }
                    throw error
                }
                // The send is committed. Reading the inbox only supplies the next-step hint.
                let unread = try? repository.latestMessages(for: agentID, consuming: false)
                return .json(MessengerSendReceipt(message: message, unread: unread))

            case .scheduleWake(let dueAt, let delay, let note):
                let now = Date()
                return .json(try repository.scheduleWake(agentID: agentID, at: dueAt ?? now.addingTimeInterval(delay ?? 0),
                                                         note: note, now: now))

            case .scheduleRecurringWake(let schedule, let note):
                return .json(try repository.scheduleWake(agentID: agentID, every: schedule, note: note))

            case .listWakes:
                return .json(try repository.listWakes(agentID: agentID))

            case .cancelWake(let id):
                return .json(try repository.cancelWake(agentID: agentID, id: id))

            case .requestCall(let reason):
                return .json(try repository.requestCall(agentID: agentID, reason: reason))

            case .addTask(let title, let conversationID, let messageID, let note, let priority):
                return .json(try repository.addTask(agentID: agentID, title: title, conversationID: conversationID,
                                                    messageID: messageID, note: note, priority: priority))

            case .updateTask(let id, let state, let waitingOn, let title, let note, let priority, let messageID):
                return .json(try repository.updateTask(agentID: agentID, id: id, state: state, waitingOn: waitingOn,
                                                       title: title, note: note, priority: priority, messageID: messageID))

            case .listTasks:
                return .json(try repository.listTasks(agentID: agentID))

            case .listApprovals:
                return .json(try repository.currentApprovals(agentID: agentID))

            case .withdrawApproval(let id):
                return .json(try repository.withdrawApproval(agentID: agentID, id: id))

            case .requestTool where !repository.handlesToolRequests,
                 .listToolRequests where !repository.handlesToolRequests,
                 .withdrawToolRequest where !repository.handlesToolRequests:
                return .init(exitCode: 2, standardError: "messenger: Tool requests are not available here.\n")
            case .requestTool(let name, let reason, let conversationID, let userRequested):
                return .json(try repository.requestTool(agentID: agentID, name: name, reason: reason,
                                                       conversationID: conversationID, userRequested: userRequested))
            case .listToolRequests:
                return .json(try repository.toolRequests(agentID: agentID))
            case .withdrawToolRequest(let id):
                return .json(try repository.withdrawToolRequest(agentID: agentID, requestID: id))
            case .listToolCatalogue:
                return .json(try ToolCatalogueListing.rows(repository: repository, agentID: agentID))

            case .listBots:
                return .json(try repository.knownBots(for: agentID))

            case .addParticipant(let conversationID, let bot):
                _ = try repository.changeGroupMembers(conversationID: conversationID, by: agentID, adding: bot)
                return .json(try repository.participantRoster(for: agentID, conversationID: conversationID))

            case .removeParticipant(let conversationID, let bot):
                _ = try repository.changeGroupMembers(conversationID: conversationID, by: agentID, removing: bot)
                return .json(try repository.participantRoster(for: agentID, conversationID: conversationID))

            case .setStatus(let status):
                return .json(MessengerStatus(status: try repository.setAgentStatus(status, agentID: agentID).status))

            case .help:
                return MessengerCommandResult(exitCode: 0, standardOutput: MessengerDocumentation.cliHelp(handlesToolRequests: repository.handlesToolRequests) + "\n")

            case .tool:
                throw HarnessSetupError("Tool commands use \(ProductIdentity.current.name)'s tool bridge, not the Messenger broker.")

            case .requestShare, .listShares, .withdrawShare, .useShare, .withShare:
                throw HarnessSetupError("Private shares are not available where this bot runs.")

            case .awsCredentials:
                throw HarnessSetupError("Amazon Bedrock is not available where this bot runs.")
            }
        } catch { return .init(exitCode: 2, standardError: "messenger: \(error.localizedDescription)\n") }
    }

    static func readInbox(for agentID: UUID, repository: WorkspaceRepository, consuming consumes: Bool,
                          brokered: Bool, responseLimit: Int) throws -> MessengerCommandResult {
        struct OversizedBatch: Error { let count: Int }
        var limit = Int.max
        var partial = false
        var delivered: Int?
        defer {
            RuntimeDiagnostics.inboxRead(agentID: agentID, workspace: repository.directory(forAgentID: agentID),
                                         count: delivered, consuming: consumes)
        }
        while true {
            var response = MessengerCommandResult.json([MessengerDelivery]())
            do {
                let deliveries = try repository.latestMessages(for: agentID, consuming: consumes, deliveryLimit: limit) { original in
                    let visible = try brokered ? project(original, repository: repository, agentID: agentID) : original
                    response = .json(visible, prettyPrinted: limit == .max)
                    guard response.exitCode == 0 else { throw HarnessSetupError(response.standardError) }
                    if partial {
                        response = MessengerCommandResult(exitCode: 0, standardOutput: response.standardOutput,
                            standardError: "Partial inbox. Run --get-latest to read the remaining deliveries.\n")
                    }
                    if brokered {
                        let bytes = response.standardOutput.utf8.count
                        if bytes * 2 + 1024 > responseLimit,
                           try bytes > responseLimit || JSONEncoder().encode(response).count > responseLimit {
                            throw OversizedBatch(count: original.count)
                        }
                    }
                }
                delivered = deliveries.count
                return response
            } catch let batch as OversizedBatch {
                guard limit > 1, batch.count > 0 else {
                    throw HarnessSetupError("A single inbox delivery exceeds the Messenger response limit. It remains unread.")
                }
                // The failed preparation advanced no cursors. Retry a smaller prefix of the stored messages and reactions.
                partial = partial || batch.count > 1
                limit = max(1, batch.count / 2)
            }
        }
    }

    private static func project(_ deliveries: [MessengerDelivery], repository: WorkspaceRepository,
                                agentID: UUID) throws -> [MessengerDelivery] {
        let workspace = repository.directory(forAgentID: agentID)
        var copies: [UUID: [UUID: String]] = [:]
        return try deliveries.map { original in
            var delivery = original
            delivery.attachments = try original.attachments.map { attachment in
                var item = attachment
                if let path = copies[item.conversationID]?[item.id] { item.absolutePath = path; return item }
                let folder = try WorkspaceMailbox(workspace: workspace,
                    path: ".noodle/messenger-attachments/" + item.conversationID.uuidString.lowercased(), create: true)
                let source = repository.attachmentsDirectory(conversationID: item.conversationID).appendingPathComponent(item.storedFilename)
                guard source.standardizedFileURL.deletingLastPathComponent() == repository.attachmentsDirectory(conversationID: item.conversationID).standardizedFileURL,
                      source.resolvingSymlinksInPath() == source.standardizedFileURL else { throw WorkspaceError.invalidAttachment }
                try folder.copyUnlessPresent(from: source, named: item.storedFilename)
                item.absolutePath = folder.url.appendingPathComponent(item.storedFilename).path
                copies[item.conversationID, default: [:]][item.id] = item.absolutePath
                return item
            }
            return delivery
        }
    }

    private struct Invocation {
        let repositoryRoot: URL
        let agentID: UUID
        let workspace: URL
        let action: MessengerAction

        init(arguments: [String], environment: [String: String]) throws {
            guard let executable = arguments.first else { throw WorkspaceError.invalidAgentDirectory }
            var values = Array(arguments.dropFirst())
            if values.first == "messenger" { values.removeFirst() }
            // What follows -- is a command of the bot's own, whose options are not Messenger's.
            var shareCommand: [String]?
            if values.first == MessengerCommandKind.useShare.rawValue || values.first == "--agent-directory" && values.dropFirst(2).first == MessengerCommandKind.useShare.rawValue,
               let end = values.firstIndex(of: "--") {
                shareCommand = Array(values[(end + 1)...])
                values.removeSubrange(end...)
            }

            // A quoted bubble can itself be a command such as "--get-latest". Keep it out of option lookup.
            var partText: String?
            let first = values.dropFirst(values.first == "--agent-directory" ? 2 : 0).first
            if first == "--react" || first == "--unreact", let index = values.firstIndex(of: "--part") {
                guard values.indices.contains(index + 1) else { throw MessengerCLIError.invalidArguments }
                partText = values[index + 1]
                values.removeSubrange(index...index + 1)
            }

            let explicitDirectory = Self.option("--agent-directory", in: values).map {
                URL(fileURLWithPath: $0, isDirectory: true)
            }
            let environmentDirectory = environment["NOODLE_WORKSPACE"].map {
                URL(fileURLWithPath: $0, isDirectory: true)
            }
            let resolvedWorkspace = try explicitDirectory ?? environmentDirectory ?? Self.agentDirectory(from: executable)
            let layout = try AgentStorageLayout.containing(resolvedWorkspace)
            workspace = layout.workspace
            guard let id = UUID(uuidString: layout.package.lastPathComponent) else {
                throw WorkspaceError.invalidAgentDirectory
            }
            let agentsDirectory = layout.package.deletingLastPathComponent()
            repositoryRoot = agentsDirectory.deletingLastPathComponent()
            agentID = id

            if values.drop(while: { $0 != MessengerCLI.awsCredentialsCommand }) == [MessengerCLI.awsCredentialsCommand],
               values.count == 1 || values.count == 3 && values.first == "--agent-directory" {
                action = .awsCredentials
                return
            }
            let command: MessengerCommandKind
            var toolValues = values
            if let index = toolValues.firstIndex(of: "--agent-directory"), index == 0, toolValues.count >= 2 { toolValues.removeFirst(2) }
            if toolValues.first == MessengerCommandKind.tool.rawValue {
                command = .tool
            } else if values.contains("-h") || values.isEmpty {
                command = .help
            } else if let matched = MessengerCommandKind.allCases.first(where: { $0 != .tool && values.contains($0.rawValue) }) {
                command = matched
            } else {
                throw MessengerCLIError.invalidArguments
            }

            switch command {
            case .help:
                action = .help
            case .tool:
                action = .tool(arguments: Array(toolValues.dropFirst()))
            case .effect:
                let options = try Self.pairs(values, allowed: ["--effect", "--conversation", "--request-id", "--agent-directory"])
                guard let rawConversation = options["--conversation"],
                      let conversationID = UUID(uuidString: rawConversation),
                      let kind = options["--effect"] else { throw MessengerCLIError.invalidArguments }
                let requestID: UUID
                if let rawID = options["--request-id"] {
                    guard let id = UUID(uuidString: rawID) else { throw MessengerCLIError.invalidArguments }
                    requestID = id
                } else { requestID = UUID() }
                action = .effect(conversationID: conversationID, kind: kind, requestID: requestID)
            case .listEffects:
                var rest = values
                rest.removeAll { $0 == "--list-effects" }
                guard rest.isEmpty || (rest.count == 2 && rest[0] == "--agent-directory") else {
                    throw MessengerCLIError.invalidArguments
                }
                action = .listEffects
            case .getLatest:
                action = .getLatest(consumes: !values.contains("--peek"))
            case .listConversations:
                action = .listConversations
            case .listParticipants:
                guard let raw = Self.option("--conversation", in: values),
                      let id = UUID(uuidString: raw) else { throw MessengerCLIError.invalidArguments }
                action = .listParticipants(conversationID: id)
            case .listMessages:
                guard let raw = Self.option("--conversation", in: values),
                      let id = UUID(uuidString: raw) else { throw MessengerCLIError.invalidArguments }
                var before: UUID?
                if values.contains("--before") {
                    guard let rawBefore = Self.option("--before", in: values),
                          let id = UUID(uuidString: rawBefore) else { throw MessengerCLIError.invalidArguments }
                    before = id
                }
                action = .listMessages(conversationID: id, before: before)
            case .react, .unreact:
                guard let index = values.firstIndex(of: command.rawValue) else { throw MessengerCLIError.invalidArguments }
                values.remove(at: index)
                let options = try Self.pairs(values, allowed: ["--agent-directory", "--conversation", "--message", "--emoji",
                                                              "--occurrence", "--attachment"])
                guard let rawConversation = options["--conversation"], let conversationID = UUID(uuidString: rawConversation),
                      let rawMessage = options["--message"], let messageID = UUID(uuidString: rawMessage),
                      let emoji = options["--emoji"] else { throw MessengerCLIError.invalidArguments }
                let part: ReactionPart?
                if let partText {
                    guard options["--attachment"] == nil, partText.count <= ReactionPart.maximumTextLength,
                          let occurrence = Int(options["--occurrence"] ?? "1"), occurrence > 0 else {
                        throw MessengerCLIError.invalidArguments
                    }
                    part = ReactionPart(text: partText, occurrence: occurrence)
                } else {
                    guard options["--occurrence"] == nil else { throw MessengerCLIError.invalidArguments }
                    part = try options["--attachment"].map {
                        guard let id = UUID(uuidString: $0) else { throw MessengerCLIError.invalidArguments }
                        return ReactionPart(attachmentID: id)
                    }
                }
                action = .react(conversationID: conversationID, messageID: messageID,
                                emoji: emoji, present: command == .react, part: part)
            case .setStatus:
                guard let status = Self.option("--set-status", in: values) else { throw MessengerCLIError.invalidArguments }
                action = .setStatus(status)
            case .clearStatus:
                action = .setStatus(nil)
            case .wakeIn, .wakeAt:
                guard let note = Self.option("--note", in: values) else { throw MessengerCLIError.invalidArguments }
                if let raw = Self.option("--wake-in", in: values) {
                    guard let delay = Self.duration(raw) else { throw MessengerCLIError.invalidArguments }
                    action = .scheduleWake(dueAt: nil, delay: delay, note: note)
                } else {
                    guard let raw = Self.option("--wake-at", in: values), let date = Self.date(raw) else {
                        throw MessengerCLIError.invalidArguments
                    }
                    action = .scheduleWake(dueAt: date, delay: nil, note: note)
                }
            case .wakeEvery:
                guard let schedule = Self.option("--wake-every", in: values),
                      let note = Self.option("--note", in: values) else { throw MessengerCLIError.invalidArguments }
                action = .scheduleRecurringWake(schedule: schedule, note: note)
            case .listWakes:
                action = .listWakes
            case .cancelWake:
                guard let raw = Self.option("--cancel-wake", in: values), let id = UUID(uuidString: raw) else {
                    throw MessengerCLIError.invalidArguments
                }
                action = .cancelWake(id)
            case .call:
                guard let reason = Self.option("--reason", in: values) else { throw MessengerCLIError.invalidArguments }
                action = .requestCall(reason: reason)
            case .addTask:
                guard let title = Self.option("--add-task", in: values) else { throw MessengerCLIError.invalidArguments }
                var conversationID: UUID?
                if let raw = Self.option("--conversation", in: values) {
                    guard let id = UUID(uuidString: raw) else { throw MessengerCLIError.invalidArguments }
                    conversationID = id
                }
                action = .addTask(title: title, conversationID: conversationID, messageID: try Self.taskMessage(in: values),
                                  note: Self.option("--note", in: values), priority: try Self.taskPriority(in: values))
            case .updateTask:
                guard let raw = Self.option("--update-task", in: values), let id = UUID(uuidString: raw) else {
                    throw MessengerCLIError.invalidArguments
                }
                var state: AgentTask.State?
                if let rawState = Self.option("--state", in: values) {
                    guard let value = AgentTask.State(rawValue: rawState) else { throw MessengerCLIError.invalidArguments }
                    state = value
                }
                var waitingOn: MessageAuthor?
                if let rawOn = Self.option("--on", in: values) {
                    if rawOn == "user" { waitingOn = .user }
                    else if let bot = UUID(uuidString: rawOn) { waitingOn = .agent(bot) }
                    else { throw MessengerCLIError.invalidArguments }
                }
                let title = Self.option("--title", in: values), note = Self.option("--note", in: values)
                let priority = try Self.taskPriority(in: values), messageID = try Self.taskMessage(in: values)
                guard state != nil || waitingOn != nil || title != nil || note != nil || priority != nil || messageID != nil else {
                    throw MessengerCLIError.invalidArguments
                }
                action = .updateTask(id: id, state: state, waitingOn: waitingOn, title: title, note: note, priority: priority,
                                     messageID: messageID)
            case .listTasks:
                action = .listTasks
            case .listApprovals:
                action = .listApprovals
            case .withdrawApproval:
                guard let raw = Self.option("--withdraw-approval", in: values), let id = UUID(uuidString: raw) else {
                    throw MessengerCLIError.invalidArguments
                }
                action = .withdrawApproval(id)
            case .requestShare:
                var items: [ShareItemRequest] = []
                for index in values.indices where values[index] == "--file" || values[index] == "--secret" {
                    guard values.indices.contains(index + 1), !values[index + 1].hasPrefix("--") else { throw MessengerCLIError.invalidArguments }
                    items.append(ShareItemRequest(name: values[index + 1], kind: values[index] == "--file" ? .file : .secret))
                }
                guard !items.isEmpty, let reason = Self.option("--reason", in: values) else { throw MessengerCLIError.invalidArguments }
                action = .requestShare(items, reason: reason)
            case .listShares:
                action = .listShares
            case .useShare:
                guard let raw = Self.option("--use-share", in: values), let id = UUID(uuidString: raw),
                      let shareCommand, !shareCommand.isEmpty else { throw MessengerCLIError.invalidArguments }
                action = .withShare(id, command: shareCommand)
            case .openShare:
                guard let raw = Self.option("--open-share", in: values), let id = UUID(uuidString: raw) else {
                    throw MessengerCLIError.invalidArguments
                }
                action = .withShare(id, command: nil)
            case .withdrawShare:
                guard let raw = Self.option("--withdraw-share", in: values), let id = UUID(uuidString: raw) else {
                    throw MessengerCLIError.invalidArguments
                }
                action = .withdrawShare(id)
            case .requestTool:
                guard let name = Self.option("--request-tool", in: values),
                      let reason = Self.option("--reason", in: values) else { throw MessengerCLIError.invalidArguments }
                var conversationID: UUID?
                if let raw = Self.option("--conversation", in: values) {
                    guard let id = UUID(uuidString: raw) else { throw MessengerCLIError.invalidArguments }
                    conversationID = id
                }
                action = .requestTool(name, reason: reason, conversationID: conversationID, userRequested: values.contains("--user-requested"))
            case .listToolRequests:
                action = .listToolRequests
            case .withdrawToolRequest:
                guard let raw = Self.option("--withdraw-tool-request", in: values),
                      let id = UUID(uuidString: raw) else { throw MessengerCLIError.invalidArguments }
                action = .withdrawToolRequest(id)
            case .listToolCatalogue:
                action = .listToolCatalogue
            case .listBots:
                action = .listBots
            case .addParticipant, .removeParticipant:
                let adding = command == .addParticipant
                guard let rawBot = Self.option(command.rawValue, in: values), let bot = UUID(uuidString: rawBot),
                      let rawConversation = Self.option("--conversation", in: values),
                      let conversationID = UUID(uuidString: rawConversation) else { throw MessengerCLIError.invalidArguments }
                action = adding ? .addParticipant(conversationID: conversationID, agentID: bot)
                    : .removeParticipant(conversationID: conversationID, agentID: bot)
            case .send:
                guard let rawConversation = Self.option("--conversation", in: values),
                      let conversationID = UUID(uuidString: rawConversation) else {
                    throw MessengerCLIError.invalidArguments
                }
                let currentDirectory = URL(
                    fileURLWithPath: FileManager.default.currentDirectoryPath,
                    isDirectory: true
                )
                let attachmentURLs = try Self.options("--attach", in: values).map {
                    try AttachmentSource.resolve($0, relativeTo: currentDirectory)
                }
                let suppliedBody = try Self.messageBody(in: values)
                let body: String
                if let suppliedBody,
                   !suppliedBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    body = suppliedBody
                } else if !attachmentURLs.isEmpty {
                    body = "Sent \(attachmentURLs.count) attachment\(attachmentURLs.count == 1 ? "" : "s")"
                } else {
                    throw MessengerCLIError.invalidArguments
                }
                action = .send(
                    conversationID: conversationID,
                    body: body,
                    attachmentURLs: attachmentURLs
                )
            }
        }

        private static func agentDirectory(from executable: String) throws -> URL {
            let currentDirectory = URL(
                fileURLWithPath: FileManager.default.currentDirectoryPath,
                isDirectory: true
            )
            let executableURL = URL(fileURLWithPath: executable, relativeTo: currentDirectory)
                .standardizedFileURL
            guard MessengerCLI.isMessenger(executableURL) else {
                throw WorkspaceError.invalidAgentDirectory
            }
            return executableURL
                .deletingLastPathComponent() // messenger skill
                .deletingLastPathComponent() // skills
                .deletingLastPathComponent() // .agents
                .deletingLastPathComponent() // opaque agent workspace
        }

        private static func pairs(_ arguments: [String], allowed: Set<String>) throws -> [String: String] {
            guard arguments.count.isMultiple(of: 2) else { throw MessengerCLIError.invalidArguments }
            var options: [String: String] = [:]
            for index in stride(from: 0, to: arguments.count, by: 2) {
                let key = arguments[index]
                let value = arguments[index + 1]
                guard allowed.contains(key), options[key] == nil, !value.hasPrefix("--") else {
                    throw MessengerCLIError.invalidArguments
                }
                options[key] = value
            }
            return options
        }

        /// A whole number of minutes, hours or days, such as 20m, 2h or 1d.
        private static func duration(_ raw: String) -> TimeInterval? {
            guard let unit = raw.last, let count = Int(raw.dropLast()), count > 0 else { return nil }
            switch unit {
            case "m": return TimeInterval(count) * 60
            case "h": return TimeInterval(count) * 3_600
            case "d": return TimeInterval(count) * 86_400
            default: return nil
            }
        }

        /// ISO 8601 with a time zone, or a local date and time such as 2026-10-13T09:00.
        private static func date(_ raw: String) -> Date? {
            if let date = ISO8601DateFormatter().date(from: raw) { return date }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss"] {
                formatter.dateFormat = format
                if let date = formatter.date(from: raw) { return date }
            }
            return nil
        }

        private static func option(_ name: String, in arguments: [String]) -> String? {
            guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else {
                return nil
            }
            return arguments[index + 1]
        }

        /// `--priority high|normal|low`; nil when it is not given.
        private static func taskPriority(in arguments: [String]) throws -> AgentTask.Priority? {
            guard arguments.contains("--priority") else { return nil }
            guard let raw = option("--priority", in: arguments), let priority = AgentTask.Priority(rawValue: raw) else {
                throw MessengerCLIError.invalidArguments
            }
            return priority
        }

        /// `--message <message-uuid>`; nil when it is not given.
        private static func taskMessage(in arguments: [String]) throws -> UUID? {
            guard arguments.contains("--message") else { return nil }
            guard let raw = option("--message", in: arguments), let id = UUID(uuidString: raw) else {
                throw MessengerCLIError.invalidArguments
            }
            return id
        }

        private static func options(_ name: String, in arguments: [String]) throws -> [String] {
            var values: [String] = []
            for index in arguments.indices where arguments[index] == name {
                guard arguments.indices.contains(index + 1) else {
                    throw MessengerCLIError.invalidArguments
                }
                values.append(arguments[index + 1])
            }
            return values
        }

        private static func messageBody(in arguments: [String]) throws -> String? {
            if let encoded = option("--body-percent-encoded", in: arguments) {
                guard let body = encoded.removingPercentEncoding else {
                    throw MessengerCLIError.invalidArguments
                }
                return body
            }
            if let encoded = option("--body-base64", in: arguments) {
                guard let data = Data(base64Encoded: encoded),
                      let body = String(data: data, encoding: .utf8) else {
                    throw MessengerCLIError.invalidArguments
                }
                return body
            }
            return option("--body", in: arguments)
        }
    }

    private static var help: String { MessengerDocumentation.cliHelp }
}

private struct MessengerStatus: Encodable {
    let status: String?

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(["status": status])
    }
}

/// The sent message plus `next`, a hint that keeps the bot going after a reply instead of
/// ending its turn with work still waiting in the inbox.
private struct MessengerSendReceipt: Encodable {
    let message: ChatMessage
    let next: String

    init(message: ChatMessage, unread: [MessengerDelivery]?) {
        self.message = message
        guard let unread else {
            next = "Message sent. The inbox could not be checked. Run --get-latest before finishing."
            return
        }
        let here = unread.filter { $0.conversation.id == message.conversationID }.count
        let conversations = Set(unread.map(\.conversation.id)).count
        next = unread.isEmpty
            ? "Inbox empty. Before finishing, check whether anything you promised or started in this cycle is still open; if so, continue it now, or schedule a wake with --wake-in if you have to wait for something. Otherwise finish without sending another message."
            : "\(unread.count) unread message\(unread.count == 1 ? "" : "s") in \(conversations) conversation\(conversations == 1 ? "" : "s") (\(here) in this one). Run --get-latest and handle them before finishing."
    }

    func encode(to encoder: Encoder) throws {
        try message.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(next, forKey: .next)
    }

    private enum Key: CodingKey { case next }
}

private struct MessengerEffectReceipt: Encodable {
    let effect: ConversationEffect
    let status: String

    init(effect: ConversationEffect) {
        self.effect = effect
        status = effect.consumedAt != nil ? "consumed" : (effect.expiresAt <= Date() ? "expired" : "queued")
    }
}

private enum MessengerCLIError: LocalizedError {
    case invalidArguments

    var errorDescription: String? {
        "The command arguments are incomplete or invalid."
    }
}

extension MessengerCommandResult {
    static func json<Value: Encodable>(_ value: Value, prettyPrinted: Bool = true) -> MessengerCommandResult {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            if prettyPrinted { encoder.outputFormatting.insert(.prettyPrinted) }
            let data = try encoder.encode(value)
            return MessengerCommandResult(
                exitCode: 0,
                standardOutput: String(decoding: data, as: UTF8.self) + "\n"
            )
        } catch {
            return MessengerCommandResult(exitCode: 1, standardError: "messenger: \(error)\n")
        }
    }
}

public enum MessengerAction: Codable, Sendable {
        case listEffects
        case effect(conversationID: UUID, kind: String, requestID: UUID)
        case getLatest(consumes: Bool)
        case listConversations
        case listParticipants(conversationID: UUID)
        /// Nil `before` reads the newest page.
        case listMessages(conversationID: UUID, before: UUID? = nil)
        case react(conversationID: UUID, messageID: UUID, emoji: String, present: Bool, part: ReactionPart? = nil)
        case send(conversationID: UUID, body: String, attachmentURLs: [URL])
        /// Nil clears it.
        case setStatus(String?)
        /// `delay` is measured when Noodle receives the request, so 5m meets the five-minute minimum.
        case scheduleWake(dueAt: Date?, delay: TimeInterval?, note: String)
        case scheduleRecurringWake(schedule: String, note: String)
        case listWakes
        case cancelWake(UUID)
        /// Rings the bot's person; see `AgentCallLimits`.
        case requestCall(reason: String)
        case addTask(title: String, conversationID: UUID?, messageID: UUID?, note: String?, priority: AgentTask.Priority?)
        /// Nil fields stay as they are; see `WorkspaceRepository.updateTask`.
        case updateTask(id: UUID, state: AgentTask.State?, waitingOn: MessageAuthor?, title: String?, note: String?,
                        priority: AgentTask.Priority?, messageID: UUID?)
        case listTasks
        case listApprovals
        case withdrawApproval(UUID)
        /// The app's whole tool catalogue, each entry only as set up and given out as the bot may know; see `ToolCatalogueListing`.
        case requestTool(String, reason: String, conversationID: UUID?, userRequested: Bool)
        case listToolRequests
        case withdrawToolRequest(UUID)
        case listToolCatalogue
        /// The bots a lead knows; see `WorkspaceRepository.knownBots`.
        case listBots
        /// A lead changing a group it leads; see `WorkspaceRepository.changeGroupMembers`.
        case addParticipant(conversationID: UUID, agentID: UUID)
        case removeParticipant(conversationID: UUID, agentID: UUID)
        case requestShare([ShareItemRequest], reason: String)
        case listShares
        case withdrawShare(UUID)
        /// `key` is the public key the answer is sealed for; see `PrivateShares.use`.
        case useShare(UUID, opening: Bool, key: Data)
        /// Handled by the CLI, which asks with `useShare`: runs a command with a share, or with none opens its files.
        case withShare(UUID, command: [String]?)
        /// Handled by the CLI through the tool bridge; never sent to the Messenger broker.
        case tool(arguments: [String])
        /// Keys for the bot's Amazon Bedrock login, which its harness asks for; see `MessengerCLI.awsCredentialsCommand`.
        case awsCredentials
        case help
    }
