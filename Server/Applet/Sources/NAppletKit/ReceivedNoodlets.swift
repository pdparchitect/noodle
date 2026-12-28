// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletService
import Foundation

/// The bots' noodlets noodled sends: nappletd runs as an account of its own and cannot read noodled's files, so
/// noodled packs a noodlet and sends it with each request that names it. Each lands in its bot's own folder, where
/// the ownership rule every host shares finds its bot, at `<bot>/workspace/<digest of noodled's path>/<name>`, and
/// is replaced where it is when sent again, so a running session serves its newest files, as one running from a
/// bot's workspace on the Mac does. Requests name noodlets by noodled's paths and answers give them back.
public struct ReceivedNoodlets: Sendable {
    /// Where the copies are kept: the bots' folder of nappletd's library.
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// Puts the noodlet `file` holds in its bot's folder, when there is one, and points `request` at nappletd's copy
    /// of what it names.
    public func take(_ request: inout AppletRequest, file: FileHandle?) throws {
        if let file {
            guard let source = request.path, source.hasPrefix("/") else {
                throw AppletError("Send a \(AppletFormat.noun) with the full path it has where it is kept.")
            }
            guard let owner = request.owner, owner != "local", UUID(uuidString: owner) != nil else {
                throw AppletError("Only a bot's \(AppletFormat.noun) is sent, with the bot it is for.")
            }
            let copy = place(of: source, owner: owner)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try NoodletArchive.extract(URL(fileURLWithPath: "/proc/self/fd/\(file.fileDescriptor)"), to: copy)
            try Data(source.utf8).write(to: copy.deletingLastPathComponent().appendingPathComponent(Self.sourceName), options: .atomic)
            request.path = copy.path
        } else if let source = request.path, let copy = existing(source) {
            request.path = copy.path
        }
    }

    /// Gives `response` the paths noodled knows its noodlets by.
    public func answer(_ response: inout AppletResponse) {
        response.path = response.path.map(source(of:))
        response.sourcePath = response.sourcePath.map(source(of:))
        if let items = response.items {
            response.items = items.map { item in
                var item = item
                item.path = source(of: item.path)
                return item
            }
        }
    }

    /// The file beside each copy that names the noodlet in noodled's folders.
    private static let sourceName = "source"

    private func place(of source: String, owner: String) -> URL {
        let name = URL(fileURLWithPath: source).lastPathComponent
        return folder.appendingPathComponent("\(owner)/workspace/\(NoodletPackage.digest(Data(source.utf8)))/\(name)", isDirectory: true)
    }

    /// The copy of `source` already here, whichever bot it was sent for.
    private func existing(_ source: String) -> URL? {
        let digest = NoodletPackage.digest(Data(source.utf8)), name = URL(fileURLWithPath: source).lastPathComponent
        let owners = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return owners.lazy.map { folder.appendingPathComponent("\($0)/workspace/\(digest)/\(name)", isDirectory: true) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// noodled's path for `path` when it is one of the copies here; any other path as it is.
    private func source(of path: String) -> String {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let base = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let parts = url.resolvingSymlinksInPath().pathComponents
        // <folder>/<bot>/workspace/<digest>/<name>
        guard parts.count == base.count + 4, Array(parts.prefix(base.count)) == base, parts[base.count + 1] == "workspace",
              let source = try? String(contentsOf: url.deletingLastPathComponent().appendingPathComponent(Self.sourceName), encoding: .utf8)
        else { return path }
        return source
    }
}
