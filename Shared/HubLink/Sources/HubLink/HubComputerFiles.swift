// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation

/// The files of one of the person's computers on a Hub, as their device browses them: the folder shown, the changes they
/// make in it and the files they move. The Mac, iPhone and Windows apps show it, each in its own views.
/// `LinkStatus.browsesComputerFiles` says whether the Hub has it.
@MainActor @Observable public final class HubComputerFiles {
    public typealias Send = @MainActor (LinkRequest) async throws -> LinkResponse

    /// A file on its way to or from the computer.
    public struct Transfer: Equatable, Sendable {
        public var name: String
        public var isUpload: Bool
        public var done: Int64
        public var total: Int64
        public var copying = false
        public var copyMessage: String { isUpload ? "Copying to the computer…" : "Copying from the computer…" }
        public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    }

    public let computer: UUID
    /// The folder shown, as the computer resolved it; `~` until it first answers.
    public private(set) var path = "~"
    /// What is in it, folders first, as the computer orders them.
    public private(set) var files: [LinkComputerFile] = []
    public private(set) var isLoading = false
    /// Whether a folder was listed, so an empty one can be told from one not read yet.
    public private(set) var isLoaded = false
    public private(set) var transfer: Transfer?
    /// Why the last thing asked for did not happen, until the next is asked.
    public var problem: String?

    @ObservationIgnored private let send: Send
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var cancelTransferring: (() -> Void)?

    public init(computer: UUID, send: @escaping Send) {
        self.computer = computer
        self.send = send
    }

    public convenience init(computer: UUID, on pairing: HubPairing) {
        self.init(computer: computer) { try await pairing.request($0) }
    }

    // MARK: Folders

    public var isAtTop: Bool { path == "/" }

    /// Shows a folder. Of folders asked for in quick succession, the last one asked for shows.
    @discardableResult public func open(_ folder: String = "~") async -> Bool {
        asked += 1
        let number = asked
        isLoading = true
        problem = nil
        defer { if number == asked { isLoading = false } }
        do {
            guard case .computerFiles(let listed) = try await send(.computerFiles(LinkComputerFiles(computerID: computer, path: folder))) else {
                throw LinkError("The Hub sent an unexpected answer.")
            }
            guard number == asked else { return false }
            path = listed.path
            files = listed.files
            isLoaded = true
            return true
        } catch {
            if number == asked { problem = error.localizedDescription }
            return false
        }
    }

    public func open(_ file: LinkComputerFile) async {
        guard file.isFolder else { return }
        await open(path(of: file.name))
    }

    public func openParent() async {
        if let parent = Self.parent(of: path) { await open(parent) }
    }

    /// Lists the folder again.
    public func refresh() async { await open(path) }

    public func path(of name: String) -> String { path.hasSuffix("/") ? path + name : path + "/" + name }

    /// The folder a folder is in; nil for the top.
    public static func parent(of path: String) -> String? {
        guard path.hasPrefix("/"), path != "/", let slash = path.lastIndex(of: "/") else { return nil }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    // MARK: Changes

    /// Whether a new item can take the name here: one part of a path, and no other item's.
    public func canName(_ name: String, renaming file: LinkComputerFile? = nil) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.isOnePart(name) && (name == file?.name || !files.contains { $0.name == name })
    }

    /// Whether a name is one part of a path, and so stays in the folder it is put in.
    static func isOnePart(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\") && !name.utf8.contains(0)
            && name.utf8.count <= 255
    }

    @discardableResult public func makeFolder(named name: String) async -> Bool {
        await change([(path(of: name.trimmingCharacters(in: .whitespacesAndNewlines)), "mkdir", nil, nil)])
    }

    @discardableResult public func rename(_ file: LinkComputerFile, to name: String) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != file.name else { return true }
        return await change([(path(of: file.name), "rename", path(of: name), nil)])
    }

    /// Removes files, and folders that are empty; one with something in it stays, and the computer says so.
    @discardableResult public func delete(_ files: [LinkComputerFile]) async -> Bool {
        await change(files.map { (path(of: $0.name), "remove", nil, nil) })
    }

    /// Copies a file beside itself, as it was listed: one that changed since is not copied.
    @discardableResult public func duplicate(_ file: LinkComputerFile) async -> Bool {
        await change([(path(of: file.name), "copy", path(of: copyName(of: file.name)), file.version)])
    }

    /// `report copy.txt`, then `report copy 2.txt`, as Finder names them.
    func copyName(of name: String) -> String {
        let dot = name.lastIndex(of: ".").flatMap { $0 == name.startIndex ? nil : $0 } ?? name.endIndex
        let base = name[..<dot], ending = name[dot...]
        let taken = Set(files.map(\.name))
        var copy = "\(base) copy\(ending)", number = 2
        while taken.contains(copy) { copy = "\(base) copy \(number)\(ending)"; number += 1 }
        return copy
    }

    /// Makes changes in turn, stopping at the first refused, then lists the folder as it is now.
    private func change(_ changes: [(path: String, change: String, destination: String?, version: String?)]) async -> Bool {
        problem = nil
        var refused: String?
        for change in changes {
            do {
                guard case .done = try await send(.changeComputerFile(LinkComputerFileChange(
                    computerID: computer, path: change.path, change: change.change, destination: change.destination,
                    version: change.version))) else { throw LinkError("The Hub sent an unexpected answer.") }
            } catch {
                refused = error.localizedDescription
                break
            }
        }
        await refresh()
        if let refused { problem = refused }
        return refused == nil
    }

    // MARK: Moving files

    /// Fetches a file into a folder of its own among this device's temporary files, for the app to save or share and then
    /// delete with that folder. Nil when it failed or was cancelled.
    public func download(_ file: LinkComputerFile) async -> URL? {
        // The computer says what its files are called, and this one names a file on the device.
        guard Self.isOnePart(file.name) else {
            problem = "This file’s name can’t be used here."
            return nil
        }
        let source = path(of: file.name)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("computer-file-\(UUID().uuidString)", isDirectory: true)
        let copy = folder.appendingPathComponent(file.name)
        let copyID = UUID()
        let fetched: Bool = await transferring(file.name, isUpload: false, total: file.size) { [self] in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await HubPairing.download(to: copy, byteCount: nil) { offset in
                try Task.checkCancellation()
                transfer?.done = Int64(offset)
                let fetch = LinkComputerFileFetch(computerID: computer, path: source, offset: offset, copyID: copyID)
                return try await moving(.downloadComputerFile(fetch), id: copyID)
            }
        }
        guard fetched else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        return copy
    }

    /// Puts a file from this device in the folder shown. It replaces nothing: a name already there is refused.
    @discardableResult public func upload(_ file: URL) async -> Bool {
        let destination = path(of: file.lastPathComponent)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), size.isRegularFile == true,
              let byteCount = size.fileSize else {
            problem = "Choose a file, not a folder."
            return false
        }
        let copyID = UUID()
        let sent: Bool = await transferring(file.lastPathComponent, isUpload: true, total: Int64(byteCount)) { [self] in
            try await HubPairing.upload(file, byteCount: byteCount) { offset, data in
                try Task.checkCancellation()
                transfer?.done = Int64(offset)
                let piece = LinkComputerFilePiece(computerID: computer, path: destination, size: Int64(byteCount),
                                                  offset: Int64(offset), data: data, copyID: copyID)
                return try await moving(.uploadComputerFile(piece), id: copyID)
            }
        }
        if sent { await refresh() }
        return sent
    }

    /// Older Hubs ignore copyID and answer as before. Retry only the status check, never a write.
    private func moving(_ request: LinkRequest, id: UUID) async throws -> LinkResponse {
        var response = try await send(request)
        guard case .copyingComputerFile = response else { return response }
        transfer?.copying = true
        defer { transfer?.copying = false }
        var lastAnswer = ContinuousClock.now
        var interval: Duration = .milliseconds(100)
        return try await withTaskCancellationHandler {
            while case .copyingComputerFile = response {
                try await Task.sleep(for: interval)
                interval = .seconds(1)
                do {
                    response = try await send(.computerFileCopy(id: id, cancel: false))
                    lastAnswer = .now
                } catch let error as LinkError where error.isUnreachable && lastAnswer.duration(to: .now) < LinkClient.answerWait {
                    continue
                } catch {
                    if !Task.isCancelled {
                        Task { [send] in _ = try? await send(.computerFileCopy(id: id, cancel: true)) }
                    }
                    throw error
                }
            }
            try Task.checkCancellation()
            return response
        } onCancel: {
            Task { @MainActor [self] in _ = try? await send(.computerFileCopy(id: id, cancel: true)) }
        }
    }

    public func cancelTransfer() { cancelTransferring?() }

    private func transferring(_ name: String, isUpload: Bool, total: Int64, _ work: @escaping @MainActor () async throws -> Void) async -> Bool {
        guard transfer == nil else {
            problem = "Wait for \(transfer?.name ?? "the other file") to finish first."
            return false
        }
        problem = nil
        transfer = Transfer(name: name, isUpload: isUpload, done: 0, total: total)
        let task = Task { try await work() }
        cancelTransferring = { task.cancel() }
        defer { transfer = nil; cancelTransferring = nil }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            return true
        } catch {
            if !task.isCancelled { problem = error.localizedDescription }
            return false
        }
    }
}

extension LinkComputerFile: Identifiable {
    public var id: String { name }
    public var isFolder: Bool { kind == "directory" }
}
