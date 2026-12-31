// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Files and secrets a person shares with one bot for a while, without posting them. The person starts one, already
/// filled, or the bot asks for one, empty until they fill it; from there both go the same way. A message carries only
/// its ID, so what was shared is in no conversation, attachment or backup of one, and goes when the share ends.
public struct PrivateShare: Codable, Hashable, Identifiable, Sendable {
    public enum State: String, Codable, CaseIterable, Sendable {
        /// `waiting` is a bot's request the person has not answered. Only `shared` holds anything.
        case waiting, shared, used, expired, declined, removed, withdrawn

        public var isFinished: Bool { self != .waiting && self != .shared }
    }

    public enum Kind: String, Codable, Sendable { case file, secret }

    /// How long the person shares for.
    public enum Expiry: String, Codable, CaseIterable, Sendable {
        case once, hour, day

        var seconds: TimeInterval {
            switch self {
            case .hour: 3_600
            // One the bot never uses still goes.
            case .once, .day: 86_400
            }
        }
    }

    public struct Item: Codable, Hashable, Identifiable, Sendable {
        public let id: UUID
        /// What the person or the bot called it.
        public let name: String
        public let kind: Kind
        /// The environment variable a command finds it in: a secret's value, or a file's path.
        public let variable: String
        /// The shared file's own name; nil for a secret, and until a file is chosen.
        public var filename: String?

        public init(id: UUID, name: String, kind: Kind, variable: String, filename: String? = nil) {
            self.id = id; self.name = name; self.kind = kind; self.variable = variable; self.filename = filename
        }
    }

    public let id: UUID
    /// The person's own conversation with the bot; nobody else sees it.
    public let conversationID: UUID
    /// Whether the bot asked for it.
    public let requested: Bool
    public var items: [Item]
    /// Why the bot asks, in its own words, or what the person said it is for.
    public let note: String?
    public var state: State
    /// Gone once the bot used it.
    public var once: Bool
    public var expiresAt: Date?
    /// For a used one: until when files it held may still be in the bot's workspace.
    public var openedUntil: Date?
    public let createdAt: Date
    public var updatedAt: Date

    public init(id: UUID, conversationID: UUID, requested: Bool, items: [Item], note: String?, state: State, once: Bool,
                expiresAt: Date? = nil, createdAt: Date, updatedAt: Date) {
        self.id = id; self.conversationID = conversationID; self.requested = requested; self.items = items; self.note = note
        self.state = state; self.once = once; self.expiresAt = expiresAt; self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    /// What its message says where the card cannot be drawn. It names nothing that was shared.
    public static func messageBody(count: Int) -> String { "Shared \(count) item\(count == 1 ? "" : "s") privately" }

    /// The wake note the bot gets once the person answered its request.
    public var outcomeNote: String? {
        switch state {
        case .shared: "<share id=\"\(id.uuidString)\">Your person shared what you asked for. --list-shares shows it and --use-share uses it.</share>"
        case .declined: "<share id=\"\(id.uuidString)\">Your person declined to share what you asked for. Do not ask again for the same thing; carry on without it or say what you cannot do.</share>"
        default: nil
        }
    }
}

public enum PrivateShareLimits {
    public static let items = 8
    public static let nameLength = 80
    public static let noteLength = 500
    public static let secretBytes = 65_536
    /// Everything in one share, which reaches the bot in one Messenger answer.
    public static let bytes = 25 * 1_048_576
    /// Requests one bot can have waiting, so a runaway bot cannot flood the person.
    public static let waiting = 5
    public static let waitingKept: TimeInterval = 86_400
    /// How long files opened from a single-use share stay in the workspace.
    public static let openedKept: TimeInterval = 3_600
    /// How long an ended one stays listed, without what it held.
    public static let finishedKept: TimeInterval = 7 * 86_400
}

public struct PrivateShareError: LocalizedError, Equatable {
    public let errorDescription: String?
    public init(_ description: String) { errorDescription = description }
}

/// Something the person puts in a share.
public struct PrivateShareContent: Sendable {
    public let name: String
    public let kind: PrivateShare.Kind
    public let filename: String?
    public let data: Data

    public init(name: String, secret: String) { self.name = name; kind = .secret; filename = nil; data = Data(secret.utf8) }
    public init(name: String, filename: String, data: Data) { self.name = name; kind = .file; self.filename = filename; self.data = data }
}

/// Keeps every bot's private shares for one app or server. Both the records and what they hold stay outside the bots'
/// packages, which a restricted bot can read; what they hold is encrypted, and deleted as soon as the share ends.
public final class PrivateShares: @unchecked Sendable {
    private let repository: WorkspaceRepository
    private let loadKey: @Sendable () throws -> Data
    private let lock = NSRecursiveLock()
    private var loadedKey: SymmetricKey?
    private var nextSweep = Date.distantPast
    /// Called from any thread when a bot's shares changed.
    public var onChanged: (@Sendable (UUID) -> Void)?
    /// Called from any thread when the person answered a bot's request, to wake it.
    public var onAnswered: (@Sendable (UUID, PrivateShare) -> Void)?

    /// `key` gives 32 bytes this host keeps safe, asked for only once something is shared.
    public init(repository: WorkspaceRepository, key: @escaping @Sendable () throws -> Data) {
        self.repository = repository
        loadKey = key
        // TODO(Noodle 0.120.0, Hub 0.81.0): remove this first sweep with the fallback in change and
        // PrivateSharesTests.testExistingIndefiniteSharesGetOneDayFromTheUpdateOnlyOnce. Milestones: Noodle 0.119.0, Hub 0.80.0.
        let now = Date()
        for id in storedAgents { try? change(id, now: now) { _ in } }
    }

    /// A key only this run has, for a host with nowhere safe to keep one: its shares end when it quits.
    public static func temporaryKey() -> @Sendable () throws -> Data {
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        return { key }
    }

    #if canImport(Security)
    /// The key in the login Keychain, made the first time.
    public static func keychainKey() -> @Sendable () throws -> Data {
        {
            let keychain = RemoteModelKeychain(service: "\(ProductIdentity.current.name) private shares")
            let account = UUID(uuidString: "5A6E9F10-7D0B-4C5B-9C55-0F4B0E0B7C11")!
            if let saved = try keychain.read(account) {
                guard let key = Data(base64Encoded: saved), key.count == 32 else { throw PrivateShareError("The key for private shares cannot be read.") }
                return key
            }
            let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try keychain.write(key.base64EncodedString(), account: account)
            return key
        }
    }
    #endif

    // MARK: The person

    /// The bot's shares, oldest first.
    public func shares(of agentID: UUID) -> [PrivateShare] {
        lock.withLock { (try? load(agentID)) ?? [] }
    }

    /// Shares something the bot did not ask for, and posts the message its card is drawn on.
    public func share(_ contents: [PrivateShareContent], with agentID: UUID, note: String? = nil, for expiry: PrivateShare.Expiry,
                      messageID: UUID = UUID(), now: Date = Date()) throws -> (share: PrivateShare, message: ChatMessage) {
        let conversation = try direct(agentID)
        try Self.check(contents)
        let note = try Self.checkedNote(note)
        let share: PrivateShare = try change(agentID, now: now) { shares in
            var share = PrivateShare(id: UUID(), conversationID: conversation, requested: false,
                                     items: Self.items(contents.map { ($0.name, $0.kind) }), note: note, state: .shared,
                                     once: false, createdAt: Self.seconds(now), updatedAt: Self.seconds(now))
            try fill(&share, with: contents, for: expiry, agentID: agentID, now: now)
            shares.append(share)
            return share
        }
        do {
            let message = try repository.sendUserMessage(conversationID: conversation, body: PrivateShare.messageBody(count: contents.count),
                                                         share: share.id, id: messageID, now: now)
            onChanged?(agentID)
            return (share, message)
        } catch {
            // Without its message nobody could find it to remove it.
            try? change(agentID, now: now) { shares in
                shares.removeAll { $0.id == share.id }
                try? FileManager.default.removeItem(at: folder(share.id, of: agentID))
            }
            throw error
        }
    }

    /// Answers a bot's request with everything it asked for, in the order it asked.
    @discardableResult
    public func answer(_ id: UUID, of agentID: UUID, with contents: [PrivateShareContent], for expiry: PrivateShare.Expiry,
                       now: Date = Date()) throws -> PrivateShare {
        try Self.check(contents)
        let answered = try change(agentID, now: now) { shares in
            let index = try Self.index(of: id, in: shares)
            guard shares[index].state == .waiting else { throw PrivateShareError(Self.reason(shares[index].state)) }
            guard contents.map(\.kind) == shares[index].items.map(\.kind) else { throw PrivateShareError("Add everything the bot asked for.") }
            try fill(&shares[index], with: contents, for: expiry, agentID: agentID, now: now)
            return shares[index]
        }
        onChanged?(agentID); onAnswered?(agentID, answered)
        return answered
    }

    /// Declines a request, or takes back what was shared.
    @discardableResult
    public func end(_ id: UUID, of agentID: UUID, now: Date = Date()) throws -> PrivateShare {
        let ended = try change(agentID, now: now) { shares in
            let index = try Self.index(of: id, in: shares)
            guard !shares[index].state.isFinished || shares[index].openedUntil != nil else {
                throw PrivateShareError(Self.reason(shares[index].state))
            }
            finish(&shares[index], as: shares[index].state == .waiting ? .declined : .removed, of: agentID, now: now)
            return shares[index]
        }
        onChanged?(agentID)
        if ended.state == .declined { onAnswered?(agentID, ended) }
        return ended
    }

    // MARK: The bot

    /// The bot asks its person for files and secrets; the message says why.
    public func request(_ wanted: [(name: String, kind: PrivateShare.Kind)], reason: String, by agentID: UUID,
                        now: Date = Date()) throws -> PrivateShare {
        let conversation = try direct(agentID)
        guard let reason = try Self.checkedNote(reason) else { throw PrivateShareError("Say what you need it for in --reason.") }
        try Self.check(names: wanted.map(\.name))
        let share: PrivateShare = try change(agentID, now: now) { shares in
            guard shares.filter({ $0.state == .waiting }).count < PrivateShareLimits.waiting else {
                throw PrivateShareError("You already have \(PrivateShareLimits.waiting) requests waiting. Wait for the person to answer them.")
            }
            let share = PrivateShare(id: UUID(), conversationID: conversation, requested: true, items: Self.items(wanted), note: reason,
                                     state: .waiting, once: false, expiresAt: Self.seconds(now).addingTimeInterval(PrivateShareLimits.waitingKept),
                                     createdAt: Self.seconds(now), updatedAt: Self.seconds(now))
            shares.append(share)
            return share
        }
        do {
            _ = try repository.sendAgentMessage(agentID: agentID, conversationID: conversation, body: reason, share: share.id)
        } catch {
            try? change(agentID, now: now) { $0.removeAll { $0.id == share.id } }
            throw error
        }
        onChanged?(agentID)
        return share
    }

    /// The bot takes back a request still waiting.
    public func withdraw(_ id: UUID, by agentID: UUID, now: Date = Date()) throws -> PrivateShare {
        let withdrawn = try change(agentID, now: now) { shares in
            let index = try Self.index(of: id, in: shares)
            guard shares[index].state == .waiting else {
                throw PrivateShareError("Only a request still waiting can be withdrawn; this one is \(shares[index].state.rawValue).")
            }
            finish(&shares[index], as: .withdrawn, of: agentID, now: now)
            return shares[index]
        }
        onChanged?(agentID)
        return withdrawn
    }

    /// Hands a share to the bot's Messenger, sealed for the key it made for this one answer, because answers pass
    /// through the workspace. `opening` leaves its files there until it ends, and hands over no secret.
    func use(_ id: UUID, by agentID: UUID, opening: Bool, sealedFor publicKey: Data, now: Date = Date()) throws -> SealedShare {
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        let handover: ShareHandover = try change(agentID, now: now) { shares in
            let index = try Self.index(of: id, in: shares)
            guard shares[index].state == .shared else { throw PrivateShareError(Self.reason(shares[index].state)) }
            let items = shares[index].items.filter { !opening || $0.kind == .file }
            guard !items.isEmpty else {
                throw PrivateShareError("This share holds only secrets, which cannot be opened. Run a command with them: --use-share \(id.uuidString) -- <command>.")
            }
            let contents = try items.map { ShareHandover.Content(item: $0, data: try read($0.id, share: id, of: agentID)) }
            if shares[index].once {
                finish(&shares[index], as: .used, of: agentID, now: now)
                // Set for a command too: one that is killed leaves its files behind.
                if items.contains(where: { $0.kind == .file }) {
                    shares[index].openedUntil = Self.seconds(now).addingTimeInterval(PrivateShareLimits.openedKept)
                }
            }
            shares[index].updatedAt = Self.seconds(now)
            return ShareHandover(contents: contents, until: shares[index].openedUntil ?? shares[index].expiresAt)
        }
        onChanged?(agentID)
        return try SealedShare(handover, for: recipient, id: id)
    }

    // MARK: Ending

    /// Ends what is due, across the bots. Cheap until something is; the app's Messenger broker calls it all the time.
    public func endExpired(now: Date = Date()) {
        guard lock.withLock({ now >= nextSweep }) else { return }
        guard let bots = try? repository.loadAgentsSettingAside() else { return }
        // A bot that cannot be loaded for now keeps what was shared with it, as it keeps everything else.
        let known = Set(bots.agents.map(\.id) + bots.setAside.compactMap(\.id))
        lock.withLock { nextSweep = now.addingTimeInterval(60) }
        for id in storedAgents {
            guard known.contains(id) else { try? FileManager.default.removeItem(at: directory(id)); continue }
            let changed: Bool? = try? lock.withLock {
                let before = try load(id)
                try change(id, now: now) { _ in }
                return try load(id) != before
            }
            if changed == true { onChanged?(id) }
            closeLeftovers(of: id, now: now)
        }
    }

    /// Files a killed command left behind, and those opened just as their share ended.
    private func closeLeftovers(of agentID: UUID, now: Date) {
        lock.withLock {
            guard let shares = try? load(agentID) else { return }
            ShareFiles.sweep(keeping: Set(shares.filter { $0.state == .shared || $0.openedUntil != nil }.map(\.id)),
                             workspace: repository.directory(forAgentID: agentID), now: now)
        }
    }

    /// Deletes everything shared with a bot and all it asked for, such as when it is given to someone else.
    public func forget(_ agentID: UUID) throws {
        try lock.withLock {
            ShareFiles.removeAll(workspace: repository.directory(forAgentID: agentID))
            guard FileManager.default.fileExists(atPath: directory(agentID).path) else { return }
            try FileManager.default.removeItem(at: directory(agentID))
        }
        onChanged?(agentID)
    }

    // MARK: Storage

    private var root: URL { repository.rootURL.appendingPathComponent("PrivateShares", isDirectory: true) }
    private var storedAgents: [UUID] {
        ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
    }

    private func directory(_ agentID: UUID) -> URL { root.appendingPathComponent(agentID.uuidString, isDirectory: true) }
    private func folder(_ share: UUID, of agentID: UUID) -> URL { directory(agentID).appendingPathComponent(share.uuidString, isDirectory: true) }
    private func records(_ agentID: UUID) -> URL { directory(agentID).appendingPathComponent("shares.json") }

    private func load(_ agentID: UUID) throws -> [PrivateShare] {
        guard FileManager.default.fileExists(atPath: records(agentID).path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode([PrivateShare].self, from: Data(contentsOf: records(agentID)))
    }

    private func change<Value>(_ agentID: UUID, now: Date, _ body: (inout [PrivateShare]) throws -> Value) throws -> Value {
        try lock.withLock {
            let original = try load(agentID)
            var shares = original.filter { !($0.state.isFinished && $0.openedUntil == nil && now.timeIntervalSince($0.updatedAt) > PrivateShareLimits.finishedKept) }
            for index in shares.indices {
                // TODO(Noodle 0.120.0, Hub 0.81.0): remove with the first sweep in init. Milestones: Noodle 0.119.0, Hub 0.80.0.
                // When Removed was saved as a live share without a date. Save its new end before handing it out.
                if shares[index].state == .shared, shares[index].expiresAt == nil {
                    shares[index].expiresAt = Self.seconds(now).addingTimeInterval(PrivateShare.Expiry.day.seconds)
                    shares[index].updatedAt = Self.seconds(now)
                }
                if !shares[index].state.isFinished, let end = shares[index].expiresAt, now >= end {
                    finish(&shares[index], as: .expired, of: agentID, now: now)
                } else if shares[index].state.isFinished, let until = shares[index].openedUntil, now >= until {
                    shares[index].openedUntil = nil
                    closeFiles(shares[index].id, of: agentID)
                }
            }
            // What ended has ended, whatever becomes of the change asked for.
            if shares != original { try save(shares, of: agentID) }
            let current = shares
            let value = try body(&shares)
            if shares != current { try save(shares, of: agentID) }
            return value
        }
    }

    private func save(_ shares: [PrivateShare], of agentID: UUID) throws {
        try FileManager.default.createDirectory(at: directory(agentID), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AtomicFile.write(encoder.encode(shares), to: records(agentID))
        for end in shares.flatMap({ [$0.state.isFinished ? nil : $0.expiresAt, $0.openedUntil] }).compactMap({ $0 }) { nextSweep = min(nextSweep, end) }
    }

    /// Ends a share and deletes what it held, here and in the bot's workspace.
    private func finish(_ share: inout PrivateShare, as state: PrivateShare.State, of agentID: UUID, now: Date) {
        share.state = state
        share.updatedAt = Self.seconds(now)
        share.openedUntil = nil
        for index in share.items.indices { share.items[index].filename = nil }
        try? FileManager.default.removeItem(at: folder(share.id, of: agentID))
        if state != .used { closeFiles(share.id, of: agentID) }
    }

    private func closeFiles(_ share: UUID, of agentID: UUID) {
        ShareFiles.remove(share, workspace: repository.directory(forAgentID: agentID))
    }

    private func fill(_ share: inout PrivateShare, with contents: [PrivateShareContent], for expiry: PrivateShare.Expiry, agentID: UUID, now: Date) throws {
        let folder = folder(share.id, of: agentID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            for (index, content) in contents.enumerated() {
                let id = share.items[index].id
                let sealed = try AES.GCM.seal(content.data, using: key(), authenticating: Self.context(id, share: share.id, of: agentID))
                try AtomicFile.write(sealed.combined!, to: folder.appendingPathComponent(id.uuidString))
                share.items[index].filename = content.filename.map(Self.safeFilename)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        share.state = .shared
        share.once = expiry == .once
        share.expiresAt = Self.seconds(now).addingTimeInterval(expiry.seconds)
        share.updatedAt = Self.seconds(now)
    }

    private func read(_ item: UUID, share: UUID, of agentID: UUID) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: folder(share, of: agentID).appendingPathComponent(item.uuidString)))
            return try AES.GCM.open(box, using: key(), authenticating: Self.context(item, share: share, of: agentID))
        } catch let error as PrivateShareError { throw error } catch {
            throw PrivateShareError("What was shared can no longer be read. Ask for it again.")
        }
    }

    private func key() throws -> SymmetricKey {
        if let loadedKey { return loadedKey }
        let data = try loadKey()
        guard data.count == 32 else { throw PrivateShareError("The key for private shares cannot be read.") }
        let key = SymmetricKey(data: data)
        loadedKey = key
        return key
    }

    private static func context(_ item: UUID, share: UUID, of agentID: UUID) -> Data {
        Data("noodle-private-share:v1:\(agentID.uuidString):\(share.uuidString):\(item.uuidString)".utf8)
    }

    // MARK: Checks

    private func direct(_ agentID: UUID) throws -> UUID {
        guard let conversation = try repository.loadConversations().first(where: {
            $0.kind == .direct && $0.participantIDs == [agentID] && $0.guest == nil
        }) else { throw PrivateShareError("This bot has no conversation of its own with you.") }
        return conversation.id
    }

    private static func index(of id: UUID, in shares: [PrivateShare]) throws -> Int {
        guard let index = shares.firstIndex(where: { $0.id == id }) else { throw PrivateShareError("This share is no longer listed.") }
        return index
    }

    private static func reason(_ state: PrivateShare.State) -> String {
        switch state {
        case .waiting: "The person has not answered this request yet."
        case .shared: "This was already shared."
        case .used: "This share could be used once, and was."
        case .expired: "This share expired."
        case .declined: "This request was declined."
        case .removed: "This share was removed."
        case .withdrawn: "The bot withdrew this request."
        }
    }

    private static func check(_ contents: [PrivateShareContent]) throws {
        try check(names: contents.map(\.name))
        for content in contents {
            guard !content.data.isEmpty else { throw PrivateShareError("\(content.name) is empty.") }
            if content.kind == .secret {
                guard content.data.count <= PrivateShareLimits.secretBytes else { throw PrivateShareError("\(content.name) is too long for a secret. Share it as a file.") }
                guard !content.data.contains(0) else { throw PrivateShareError("\(content.name) is not text. Share it as a file.") }
            }
        }
        guard contents.reduce(0, { $0 + $1.data.count }) <= PrivateShareLimits.bytes else {
            throw PrivateShareError("A private share holds at most \(PrivateShareLimits.bytes / 1_048_576) MB.")
        }
    }

    private static func check(names: [String]) throws {
        guard (1...PrivateShareLimits.items).contains(names.count) else { throw PrivateShareError("A private share holds 1 to \(PrivateShareLimits.items) items.") }
        for name in names {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= PrivateShareLimits.nameLength, !name.contains(where: \.isNewline) else {
                throw PrivateShareError("Name each item in at most \(PrivateShareLimits.nameLength) characters.")
            }
        }
    }

    private static func checkedNote(_ note: String?) throws -> String? {
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard note.count <= PrivateShareLimits.noteLength else { throw PrivateShareError("A note is at most \(PrivateShareLimits.noteLength) characters.") }
        return note.isEmpty ? nil : note
    }

    private static func items(_ wanted: [(name: String, kind: PrivateShare.Kind)]) -> [PrivateShare.Item] {
        var taken = Set<String>()
        return wanted.map { name, kind in
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = variable(for: name)
            var variable = base, count = 2
            while !taken.insert(variable).inserted { variable = "\(base)_\(count)"; count += 1 }
            return PrivateShare.Item(id: UUID(), name: name, kind: kind, variable: variable)
        }
    }

    /// `Signing certificate` is SIGNING_CERTIFICATE. Names a command relies on, such as PATH, get SHARE_ in front.
    static func variable(for name: String) -> String {
        let words = name.uppercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let variable = words.joined(separator: "_")
        guard let first = variable.first else { return "SHARE_ITEM" }
        let reserved = ["PATH", "HOME", "SHELL", "USER", "LOGNAME", "PWD", "TERM", "LANG", "IFS", "ENV", "TMPDIR", "TEMP", "TMP", "COMSPEC", "SYSTEMROOT"]
        let prefixes = ["DYLD_", "LD_", "LC_", "NOODLE_", "BASH_"]
        return first.isNumber || reserved.contains(variable) || prefixes.contains(where: variable.hasPrefix) ? "SHARE_" + variable : variable
    }

    /// The last part of a file's name, which can lead nowhere else and which every system takes.
    static func safeFilename(_ name: String) -> String {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let safe = String(last.map { "<>:\"|?*".contains($0) || $0.unicodeScalars.contains { $0.value < 32 } ? "_" : $0 }.prefix(120))
        return safe.isEmpty || safe.allSatisfy { $0 == "." } ? "file" : safe
    }

    private static func seconds(_ date: Date) -> Date { Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)) }
}

/// What a share holds, as Messenger gets it for one command.
struct ShareHandover: Codable {
    struct Content: Codable {
        let item: PrivateShare.Item
        let data: Data
    }
    let contents: [Content]
    let until: Date?
}

/// A handover only the Messenger that asked can read, whoever else reads the workspace or a backup of it.
struct SealedShare: Codable {
    let publicKey: Data
    let sealed: Data

    init(_ handover: ShareHandover, for recipient: Curve25519.KeyAgreement.PublicKey, id: UUID) throws {
        let sender = Curve25519.KeyAgreement.PrivateKey()
        publicKey = sender.publicKey.rawRepresentation
        let key = try Self.key(sender.sharedSecretFromKeyAgreement(with: recipient), id: id)
        // Binary property lists hold data as it is; JSON would make it a third larger again.
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        sealed = try AES.GCM.seal(encoder.encode(handover), using: key).combined!
    }

    func open(with recipient: Curve25519.KeyAgreement.PrivateKey, id: UUID) throws -> ShareHandover {
        let sender = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        let key = try Self.key(recipient.sharedSecretFromKeyAgreement(with: sender), id: id)
        return try PropertyListDecoder().decode(ShareHandover.self, from: AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key))
    }

    private static func key(_ secret: SharedSecret, id: UUID) throws -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("noodle-share-handover:v1:\(id.uuidString)".utf8), outputByteCount: 32)
    }
}

/// Shared files while they are in a bot's workspace: a folder for each command that uses them, or one until the share
/// ends for files the bot opened. Both start with the share's ID, so the app can delete whatever is left of it.
enum ShareFiles {
    static let path = ".noodle/shares"

    static func write(_ contents: [ShareHandover.Content], share: UUID, command: UUID?, workspace: URL) throws -> [UUID: URL] {
        let name = share.uuidString + (command.map { "-" + $0.uuidString } ?? "")
        var files: [UUID: URL] = [:]
        for content in contents where content.item.kind == .file {
            // A folder each, so two files of one name both keep it.
            let folder = try WorkspaceMailbox(workspace: workspace, path: "\(path)/\(name)/\(content.item.variable)", create: true)
            let filename = PrivateShares.safeFilename(content.item.filename ?? content.item.name)
            try folder.writeData(content.data, named: filename)
            files[content.item.id] = folder.url.appendingPathComponent(filename)
        }
        return files
    }

    static func remove(_ share: UUID, command: UUID? = nil, workspace: URL) {
        guard let folder = try? WorkspaceMailbox(workspace: workspace, path: path) else { return }
        if let command { return folder.removeTree(share.uuidString + "-" + command.uuidString) }
        for name in (try? folder.names()) ?? [] where name.hasPrefix(share.uuidString) { folder.removeTree(name) }
    }

    /// How long a command's files stay when nothing deleted them; none is expected to run longer.
    static let commandKept: TimeInterval = 86_400

    static func sweep(keeping live: Set<UUID>, workspace: URL, now: Date) {
        guard let folder = try? WorkspaceMailbox(workspace: workspace, path: path) else { return }
        for name in (try? folder.names()) ?? [] {
            let isCommand = name.count > 36, share = UUID(uuidString: String(name.prefix(36)))
            let made = (try? FileManager.default.attributesOfItem(atPath: folder.url.appendingPathComponent(name).path))?[.modificationDate] as? Date
            if share.map(live.contains) != true || (isCommand && now.timeIntervalSince(made ?? now) > commandKept) { folder.removeTree(name) }
        }
    }

    static func removeAll(workspace: URL) {
        guard let folder = try? WorkspaceMailbox(workspace: workspace, path: path) else { return }
        for name in (try? folder.names()) ?? [] { folder.removeTree(name) }
    }
}

/// One thing a bot asks for, as Messenger sends it.
public struct ShareItemRequest: Codable, Hashable, Sendable {
    public let name: String
    public let kind: PrivateShare.Kind
    public init(name: String, kind: PrivateShare.Kind) { self.name = name; self.kind = kind }
}

/// Messenger's own part, in the bot's sandbox: it asks for the share, runs the command with it and deletes its files.
enum ShareCommand {
    private struct Opened: Encodable {
        struct File: Encodable { let name: String; let path: String }
        let files: [File]
        let until: Date?
    }

    static func run(_ command: [String]?, share: UUID, workspace: URL, environment: [String: String]) throws -> MessengerCommandResult {
        let key = Curve25519.KeyAgreement.PrivateKey()
        // Found first: a single-use share must not go on a mistyped command.
        let program = try command.map { try executable($0[0], environment: environment) }
        let answer = try MessengerBridgeClient.request(.useShare(share, opening: command == nil, key: key.publicKey.rawRepresentation), workspace: workspace)
        guard answer.exitCode == 0 else { return answer }
        let handover = try JSONDecoder().decode(SealedShare.self, from: Data(answer.standardOutput.utf8)).open(with: key, id: share)
        guard let command, let program else {
            let files = try ShareFiles.write(handover.contents, share: share, command: nil, workspace: workspace)
            return .json(Opened(files: handover.contents.compactMap { content in
                files[content.item.id].map { Opened.File(name: content.item.name, path: $0.path) }
            }, until: handover.until))
        }
        let id = UUID()
        defer { ShareFiles.remove(share, command: id, workspace: workspace) }
        let files = try ShareFiles.write(handover.contents, share: share, command: id, workspace: workspace)
        let process = Process()
        process.executableURL = program
        process.arguments = Array(command.dropFirst())
        process.environment = handover.contents.reduce(into: environment) { environment, content in
            environment[content.item.variable] = files[content.item.id]?.path ?? String(decoding: content.data, as: UTF8.self)
        }
        try process.run()
        process.waitUntilExit()
        return MessengerCommandResult(exitCode: process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus)
    }

    private static func executable(_ name: String, environment: [String: String]) throws -> URL {
        #if os(Windows)
        let separator: Character = ";", suffixes = ["", ".exe", ".cmd", ".bat"], isPath = name.contains("/") || name.contains("\\")
        #else
        let separator: Character = ":", suffixes = [""], isPath = name.contains("/")
        #endif
        let path = environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
        let folders = isPath ? [FileManager.default.currentDirectoryPath] : path.split(separator: separator).map(String.init)
        for folder in folders {
            for suffix in suffixes {
                let url = URL(fileURLWithPath: name + suffix, relativeTo: URL(fileURLWithPath: folder, isDirectory: true)).absoluteURL
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue,
                   FileManager.default.isExecutableFile(atPath: url.path) { return url }
            }
        }
        throw PrivateShareError("\(name) was not found, so nothing was used.")
    }
}
