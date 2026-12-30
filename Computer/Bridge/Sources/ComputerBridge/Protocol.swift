// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
// Apple platforms get live views as well; elsewhere only what crosses the wire.
#if canImport(Surface)
@_exported import Surface
#else
@_exported import SurfaceWire
#endif

public struct ComputerBridgeError: LocalizedError, Sendable {
    public let message: String
    public let unavailable: Bool
    public init(_ message: String, unavailable: Bool = false) { self.message = message; self.unavailable = unavailable }
    public var errorDescription: String? { message }
}

/// The person on Noodle Hub a computer is kept for.
public struct ComputerOwner: Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public init(id: UUID, name: String) { self.id = id; self.name = name }
}

public struct RemoteComputer: Codable, Hashable, Identifiable, Sendable {
    public static let maximumDescriptionLength = 500
    public var id: UUID
    public var name: String
    /// What the user keeps this computer for; tells an agent which assigned computer fits a task.
    public var description: String?
    public var kind: String
    public var state: String
    public var symbol: String
    public var colour: Int
    public var icon: Data?
    public var hasWebDisplay: Bool?
    /// Whom Noodle Hub keeps it for, as the Hub last said.
    public var owner: ComputerOwner?
    /// The release of its kind's system, as "Ubuntu 24.04", where its provider says.
    public var release: String?
    /// Whether it is Noodle Hub's, for one of its people or for nobody any more, rather than this Mac's own.
    public var hub: Bool?
    public init(id: UUID, name: String, description: String? = nil, kind: String, state: String, symbol: String, colour: Int = 0, icon: Data? = nil, hasWebDisplay: Bool? = nil,
                owner: ComputerOwner? = nil, release: String? = nil) {
        self.id = id; self.name = name; self.description = description; self.kind = kind; self.state = state
        self.symbol = symbol; self.colour = colour; self.icon = icon
        self.hasWebDisplay = hasWebDisplay; self.owner = owner; self.release = release
    }
}

public enum ComputerOperation: String, Codable, Sendable {
    case list, start, stop, terminalOpen, terminalRead, terminalWrite, terminalResize, terminalClose, terminalResolve, revoke, preview
    case fileUpload, fileDownload
    /// Managing computers: what can be made, making one, changing one and deleting one.
    case templates, create, update, delete
    /// A person watching and using a computer from Noodle or Noodle Hub: the connection stays
    /// open, video coming down it and what they do going up.
    case surfaceStream
    /// A person's own shell in a computer, from Noodle Hub: the connection stays open, what the shell prints coming
    /// down it and what they type, as `TerminalInput`, going up. `columns` and `rows` size it from the start.
    case terminalStream
    /// Noodle Hub saying whom a computer is kept for, or nobody.
    case setOwner
    /// An app outside Noodle asking the person to lend it one of their computers.
    case borrow
    /// Noodle or Noodle Hub asking which computers its bots started and then left running unused.
    case idle
    /// The caller's own open terminals on a computer, so a bot can find and close ones it lost.
    case terminalList
    /// The provider's administrator moving a container to its image's current version, keeping people's files.
    case updateImage
    /// A person browsing a computer's files, as Noodle Computer's Files does on the Mac: a folder's entries, and a
    /// change to one: making a folder, renaming or moving, removing, or copying a file.
    case fileList, fileChange
    /// What `fileChange` does, by the names the computers' file helpers and agents take.
    public static let fileChanges: Set<String> = ["mkdir", "rename", "remove", "copy"]
    public var isFileTransfer: Bool { self == .fileUpload || self == .fileDownload }
    /// What bots call, in the order they are listed.
    public static let agentCases: [Self] = [.list, .start, .stop, .terminalOpen, .terminalRead, .terminalWrite, .terminalResize, .terminalClose,
                                            .terminalList, .preview, .fileUpload, .fileDownload]
    /// What apps outside Noodle may call: what bots may, apart from posting into a conversation,
    /// and making, borrowing, changing and deleting computers.
    public static let externalCases: [Self] = agentCases.filter { $0 != .preview } + [.templates, .create, .borrow, .update, .delete]
    /// The name bots and the command-line tool call it by.
    public var command: String {
        switch self {
        case .terminalOpen: "open"
        case .terminalRead: "read"
        case .terminalWrite: "write"
        case .terminalResize: "resize"
        case .terminalClose: "close"
        case .terminalList: "terminal"
        case .templates: "template"
        case .preview: "present"
        case .fileUpload: "upload"
        case .fileDownload: "download"
        default: rawValue
        }
    }
    /// The options it takes besides the computer, by their command-line names.
    public var options: [String] {
        switch self {
        case .terminalRead: ["terminal", "offset"]
        case .terminalWrite: ["terminal", "text", "base64"]
        case .terminalResize: ["terminal", "columns", "rows"]
        case .terminalClose: ["terminal"]
        case .preview: ["terminal", "conversation", "message", "view"]
        case .fileUpload, .fileDownload: ["source", "destination"]
        case .create: ["template", "name", "description"]
        case .update: ["name", "description"]
        default: []
        }
    }
    /// A new computer may first download its image, and so may an updated one.
    public var timeout: Int { [.create, .updateImage].contains(self) ? 1800 : isFileTransfer ? Self.transferTimeout : (self == .start || self == .stop ? 180 : 120) }
    /// A transfer moves a file of up to 8 GB, and Noodle Computer gives a file 1 s per MB to move into or out of a
    /// computer, 8192 s for the largest; a client waits that long, and the ten minutes it had before for staging.
    public static let transferTimeout = 8 * 1024 + 600
}

/// What a client sets on a computer it makes or edits. Nil fields stay as they are.
public struct ComputerDraft: Codable, Equatable, Sendable {
    /// The template a new computer is made from; ignored when editing.
    public var template: String?
    public var name: String
    public var description: String?
    public var symbol: String?
    public var colour: Int?
    /// What it runs with, changed only while it is stopped and taking effect at its next start: processors, memory
    /// and disk in gigabytes (a disk only grows), and whether it reaches the network.
    public var cpus: Int?
    public var memoryGiB: Int?
    public var diskGiB: Int?
    public var networkEnabled: Bool?
    public init(template: String? = nil, name: String, description: String? = nil, symbol: String? = nil, colour: Int? = nil,
                cpus: Int? = nil, memoryGiB: Int? = nil, diskGiB: Int? = nil, networkEnabled: Bool? = nil) {
        self.template = template; self.name = name; self.description = description; self.symbol = symbol; self.colour = colour
        self.cpus = cpus; self.memoryGiB = memoryGiB; self.diskGiB = diskGiB; self.networkEnabled = networkEnabled
    }
    /// Whether it changes what the computer runs with.
    public var changesResources: Bool { cpus != nil || memoryGiB != nil || diskGiB != nil || networkEnabled != nil }
}

/// A kind of computer a client may make.
/// What a provider can make. A virtual machine's template names its kind, as Linux, and the release of that kind's
/// system it installs, as Ubuntu 24.04: each release is a template of its own, and a client offers one entry for a kind,
/// with a choice of release once there is more than one.
public struct ComputerTemplateSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var symbol: String
    public var kind: String?
    public var release: String?
    public init(id: String, name: String, description: String, symbol: String, kind: String? = nil, release: String? = nil) {
        self.id = id; self.name = name; self.description = description; self.symbol = symbol; self.kind = kind; self.release = release
    }
}

public struct ComputerRequest: Codable, Sendable {
    public var version = 1
    public var id = UUID()
    public var operation: ComputerOperation
    public var computerID: UUID?
    public var agentID: UUID?
    public var terminalID: UUID?
    public var data: Data?
    public var offset: Int64?
    public var columns: Int?
    public var rows: Int?
    public var view: String?
    public var capabilitiesOnly: Bool?
    public var path: String?
    /// Broker-generated reference in the shared App Group, never a host path.
    public var transferID: UUID?
    public var computer: ComputerDraft?
    /// For setOwner; nil clears it.
    public var owner: ComputerOwner?
    /// For fileChange: which change, and where a renamed or copied file goes. A copy names the version of the file it
    /// was asked for, from its listing, so a file changed since is not copied.
    public var change: String?
    public var destination: String?
    public var fileVersion: String?
    public init(_ operation: ComputerOperation, computerID: UUID? = nil, agentID: UUID? = nil,
                terminalID: UUID? = nil, data: Data? = nil, offset: Int64? = nil, columns: Int? = nil, rows: Int? = nil) {
        self.operation = operation; self.computerID = computerID; self.agentID = agentID
        self.terminalID = terminalID; self.data = data; self.offset = offset; self.columns = columns; self.rows = rows
    }
    /// A request as the companion reads it. One from a newer app it cannot read says which app
    /// to update, rather than that the data could not be read.
    public static func read(_ data: Data) throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: data) }
        catch { throw ComputerBridgeError("This needs a newer \(ComputerBuildIdentity.current.appName). Update it.") }
    }
    /// An absolute path on a computer: `/home/me/a.txt`, or on Windows `C:\Users\me\a.txt` or `C:/Users/me/a.txt` as
    /// well as `/C/Users/me/a.txt`. A path relative to a drive's current folder, `C:a.txt`, is not one.
    static func isAbsoluteGuestPath(_ path: String) -> Bool {
        if path.hasPrefix("/") { return true }
        let start = Array(path.prefix(3))
        return start.count == 3 && start[0].isASCII && start[0].isLetter && start[1] == ":" && (start[2] == "\\" || start[2] == "/")
    }
    public func validate() throws {
        guard version == 1, (data?.count ?? 0) <= 65_536, (offset ?? 0) >= 0 else {
            throw ComputerBridgeError("Unsupported or oversized computer request.")
        }
        if operation == .preview {
            guard computerID != nil || terminalID != nil else { throw ComputerBridgeError("Specify --computer or --terminal.") }
            guard view == nil || ["terminal", "web"].contains(view!) else { throw ComputerBridgeError("Invalid preview view.") }
        } else if ![.list, .terminalResolve, .templates, .create, .borrow, .idle].contains(operation), computerID == nil {
            throw ComputerBridgeError("Specify a computer.")
        }
        if [.terminalRead, .terminalWrite, .terminalResize, .terminalClose, .terminalResolve].contains(operation), terminalID == nil {
            throw ComputerBridgeError("Specify a terminal session.")
        }
        if operation == .terminalResize && (!(1...500).contains(columns ?? 0) || !(1...200).contains(rows ?? 0)) {
            throw ComputerBridgeError("Invalid terminal dimensions.")
        }
        if operation == .terminalStream, columns != nil || rows != nil, !(1...500).contains(columns ?? 0) || !(1...200).contains(rows ?? 0) {
            throw ComputerBridgeError("Invalid terminal dimensions.")
        }
        if [.create, .update].contains(operation) {
            guard let computer else { throw ComputerBridgeError("Specify the computer's name.") }
            let name = computer.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 100, !name.contains(where: \.isNewline) else {
                throw ComputerBridgeError("Use a single-line name between 1 and 100 characters.")
            }
            guard (computer.description?.count ?? 0) <= RemoteComputer.maximumDescriptionLength else {
                throw ComputerBridgeError("Enter a computer description of at most \(RemoteComputer.maximumDescriptionLength) characters.")
            }
            if operation == .create, (computer.template ?? "").isEmpty { throw ComputerBridgeError("Choose what kind of computer to make.") }
        } else if computer != nil {
            throw ComputerBridgeError("Computer details require a create or update operation.")
        }
        // A full path, Windows' `C:\…` too, or one in the computer's home, `~` or `~/…`, which the provider finds.
        func isGuestPath(_ path: String?) -> Bool {
            guard let path else { return false }
            return (path == "~" || path.hasPrefix("~/") || Self.isAbsoluteGuestPath(path)) && !path.utf8.contains(0) && path.utf8.count <= 4096
        }
        if operation.isFileTransfer || operation == .fileList || operation == .fileChange {
            guard isGuestPath(path), terminalID == nil, data == nil else {
                throw ComputerBridgeError("Specify an absolute guest file path; file transfers do not use a terminal or inline data.")
            }
        } else if path != nil || transferID != nil {
            throw ComputerBridgeError("File fields require a file-transfer operation.")
        }
        if operation == .fileChange {
            guard let change, ComputerOperation.fileChanges.contains(change) else { throw ComputerBridgeError("Choose a file change: mkdir, rename, remove or copy.") }
            if change == "rename" || change == "copy" {
                guard isGuestPath(destination) else { throw ComputerBridgeError("Specify where the file goes, as an absolute guest path.") }
            }
            if change == "copy", (fileVersion ?? "").isEmpty { throw ComputerBridgeError("Specify the version of the file to copy.") }
        } else if change != nil || destination != nil || fileVersion != nil {
            throw ComputerBridgeError("File changes require a fileChange operation.")
        }
    }
}

public struct ComputerResponse: Codable, Sendable {
    public var version = 1
    public var capabilities: ComputerCapabilities?
    public var computers: [RemoteComputer]?
    public var terminalID: UUID?
    public var computerID: UUID?
    public var view: String?
    public var data: Data?
    public var offset: Int64?
    public var truncated: Bool?
    public var exited: Bool?
    public var error: String?
    public var previewImage: Data?
    public var path: String?
    public var byteCount: Int64?
    public var templates: [ComputerTemplateSummary]?
    /// Computers the caller's agents started and then left running unused, each told once.
    public var idle: [ComputerIdleNotice]?
    /// For terminalList.
    public var terminals: [RemoteTerminal]?
    /// What the provider did, for a person to read, as after updating a computer's image.
    public var message: String?
    /// For fileList: the folder's entries; `path` is the folder, with `~` found.
    public var files: [RemoteFile]?
    public init(computers: [RemoteComputer]? = nil, terminalID: UUID? = nil, data: Data? = nil,
                offset: Int64? = nil, truncated: Bool? = nil, exited: Bool? = nil, error: String? = nil) {
        self.computers = computers; self.terminalID = terminalID; self.data = data; self.offset = offset
        self.truncated = truncated; self.exited = exited; self.error = error
    }
    public func checked() throws -> Self {
        guard version == 1 else { throw ComputerBridgeError(version > 1 ? "Update Noodle to connect to this version of Noodle Computer." : "Update Noodle Computer to connect to this version of Noodle.") }
        if let error { throw ComputerBridgeError(error) }
        return self
    }
}

/// A computer an agent started and then left running unused, with the note it is given.
public struct ComputerIdleNotice: Codable, Equatable, Sendable {
    public var computerID: UUID
    /// The bot that started it; nil when an app outside Noodle did, or when the notice is for every assigned bot.
    public var agentID: UUID?
    public var note: String
    /// For every bot the computer is assigned to, as when it finished installing. A provider that knows nothing of
    /// assignments says so; nil from one that never does.
    public var assigned: Bool?
    public init(computerID: UUID, agentID: UUID?, note: String, assigned: Bool? = nil) {
        self.computerID = computerID; self.agentID = agentID; self.note = note; self.assigned = assigned
    }
}

/// An entry in a computer's folder, as its file helper or agent describes it: a kind of `file`, `directory` or
/// `symlink`, its modification time in seconds since 1970, and a version that changes whenever its contents do.
public struct RemoteFile: Codable, Equatable, Sendable {
    public var name: String
    public var kind: String
    public var size: Int64
    public var modified: Int64
    public var version: String
    public init(name: String, kind: String, size: Int64, modified: Int64, version: String) {
        self.name = name; self.kind = kind; self.size = size; self.modified = modified; self.version = version
    }
    /// Folders first, then by name as Finder sorts them, as every computer lists them.
    public static func ordered(_ files: [Self]) -> [Self] {
        files.sorted { a, b in
            (a.kind == "directory") != (b.kind == "directory") ? a.kind == "directory" : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

/// One of the caller's terminals on a computer.
public struct RemoteTerminal: Codable, Equatable, Sendable {
    public var id: UUID
    public var opened: Date
    /// The last read, write or resize through the tool.
    public var used: Date
    /// Whether a command runs in the foreground, rather than the shell waiting at its prompt;
    /// nil where the computer cannot tell.
    public var running: Bool?
    public var exited: Bool
    public init(id: UUID, opened: Date, used: Date, running: Bool?, exited: Bool) {
        self.id = id; self.opened = opened; self.used = used; self.running = running; self.exited = exited
    }
}

/// Discovery is the stable handshake. App release numbers are deliberately not
/// compared: compatible releases can ship independently.
public struct ComputerCapabilities: Codable, Equatable, Sendable {
    public var minimumProtocol = 1
    public var maximumProtocol = 1
    private static let requiredFeatures: Set<String> = ["agent-terminals-v1", "presentation-v2", "guest-display-v1"]
    public var features: Set<String> = requiredFeatures.union(["file-transfer-v1", "document-preview-v1", "computer-management-v1",
                                                               "terminal-list-v1", fileBrowser, terminalStream, SurfaceSocket.feature])
    public init() {}
    /// A provider that lists and changes a computer's files for a person, with fileList and fileChange.
    public static let fileBrowser = "file-browser-v1"
    /// A provider that opens a person's own shell in a computer with `terminalStream`.
    public static let terminalStream = "terminal-stream-v1"
    /// A provider that takes a transfer's file handed over on its connection, as ncomputerd does for a client that
    /// runs as another account.
    public static let transferHandover = "file-transfer-handover-v1"
    public static func requireCompatible(_ capabilities: Self?) throws {
        guard let capabilities else {
            throw ComputerBridgeError("Update Noodle Computer: this version does not advertise the capabilities Noodle needs.")
        }
        guard capabilities.minimumProtocol <= capabilities.maximumProtocol else {
            throw ComputerBridgeError("Noodle Computer returned invalid compatibility information. Update Noodle Computer.")
        }
        guard capabilities.minimumProtocol <= 1 else {
            throw ComputerBridgeError("Update Noodle: Noodle Computer requires a newer connection protocol.")
        }
        guard capabilities.maximumProtocol >= 1, requiredFeatures.isSubset(of: capabilities.features) else {
            throw ComputerBridgeError("Update Noodle Computer: this version does not support the computer and preview features Noodle needs.")
        }
    }
    public static func requireFileTransfer(_ capabilities: Self?) throws {
        try requireCompatible(capabilities)
        guard capabilities?.features.contains("file-transfer-v1") == true else {
            throw ComputerBridgeError("Update Noodle Computer to upload and download files.")
        }
    }
    public static func requireManagement(_ capabilities: Self?) throws {
        try requireCompatible(capabilities)
        guard capabilities?.features.contains("computer-management-v1") == true else {
            throw ComputerBridgeError("Update Noodle Computer to make and edit computers from here.")
        }
    }
    public static func requireTerminalList(_ capabilities: Self?) throws {
        try requireCompatible(capabilities)
        guard capabilities?.features.contains("terminal-list-v1") == true else {
            throw ComputerBridgeError("Update Noodle Computer to list your terminals.")
        }
    }
    public static func requireDocumentPreview(_ capabilities: Self?) throws {
        try requireCompatible(capabilities)
        guard capabilities?.features.contains("document-preview-v1") == true else {
            throw ComputerBridgeError("Update Noodle Computer to preview and open computer reference files.")
        }
    }
}

public enum ComputerPresentation {
    /// Why a live view of a computer without a screen does not open.
    public static let noScreen = ComputerBridgeError("This computer has no screen to watch.")
    /// Only pass sessions already filtered to the requesting owner and computer.
    public static func terminal(explicit: UUID?, active: [UUID]) throws -> UUID {
        if let explicit { return explicit }
        guard !active.isEmpty else { throw ComputerBridgeError("No active terminal. Use computer open --computer UUID first, then present --terminal SESSION_ID.") }
        guard active.count == 1 else { throw ComputerBridgeError("Multiple terminals are open. Choose one with present --terminal SESSION_ID.") }
        return active[0]
    }
}

/// General-purpose human document. No agent identity, connection credentials or
/// authority is stored here. Legacy ComputerCard JSON decodes by ignoring agentID.
public struct ComputerReference: Codable, Hashable, Sendable {
    public var version = 1
    public var computer: RemoteComputer
    public var terminalID: UUID?
    public var capturedAt: Date
    public var terminalPreview: String
    public var view: String?
    public var previewImage: Data?
    public init(computer: RemoteComputer, terminalID: UUID? = nil, capturedAt: Date = Date(),
                terminalPreview: String, view: String? = nil, previewImage: Data? = nil) {
        self.computer = computer; self.terminalID = terminalID; self.capturedAt = capturedAt
        // Every conversation member can read a card; the description is for assigned agents, and
        // whom the Hub keeps it for is the Hub's.
        self.computer.description = nil
        self.computer.owner = nil
        self.computer.hub = nil
        self.terminalPreview = String(terminalPreview.suffix(2000)); self.view = view; self.previewImage = previewImage
    }
}

/// Conversation metadata tracks the presenting agent separately from the file.
public struct ComputerCard: Codable, Hashable, Sendable {
    public static let mediaType = "application/vnd.noodle.computer+json"
    public var version = 1
    public var computer: RemoteComputer
    public var agentID: UUID
    public var terminalID: UUID?
    public var capturedAt: Date
    public var terminalPreview: String
    public var view: String?
    public var previewImage: Data?
    public var reference: ComputerReference {
        var reference = ComputerReference(computer: computer, terminalID: terminalID, capturedAt: capturedAt,
            terminalPreview: terminalPreview, view: view, previewImage: previewImage)
        reference.version = version
        return reference
    }
    public init(computer: RemoteComputer, agentID: UUID, terminalID: UUID? = nil, terminalPreview: String, view: String? = nil, previewImage: Data? = nil) {
        self.computer = computer; self.agentID = agentID; self.terminalID = terminalID
        self.computer.description = nil
        self.computer.owner = nil
        self.computer.hub = nil
        self.capturedAt = Date(); self.terminalPreview = String(terminalPreview.suffix(2000))
        self.view = view; self.previewImage = previewImage
    }
}

/// A bounded replay buffer. Readers have independent offsets; nobody consumes another viewer's bytes.
public struct TerminalReplay: Sendable {
    public let limit: Int
    private var bytes = Data()
    public private(set) var end: Int64 = 0
    public init(limit: Int = 262_144) { self.limit = max(1, limit) }
    public mutating func append(_ data: Data) {
        end += Int64(data.count)
        bytes.append(data.suffix(limit))
        if bytes.count > limit { bytes.removeFirst(bytes.count - limit) }
    }
    public func read(from offset: Int64) -> ComputerResponse {
        let start = end - Int64(bytes.count)
        let position = max(start, min(offset, end))
        let data = Data(bytes.dropFirst(Int(position - start)).prefix(65_536))
        return .init(data: data, offset: position + Int64(data.count), truncated: offset < start || offset > end)
    }
}
