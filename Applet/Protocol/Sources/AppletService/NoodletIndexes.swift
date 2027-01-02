// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import AppletBridge

/// A single background build for each package revision. An opening never awaits a build or disk load.
actor NoodletIndexes {
    struct Reference: Sendable, Equatable {
        let key: String
        let digest: String
    }

    private let directory: URL
    private var ready: [String: NoodletIndexReader] = [:]
    private var building: [String: (revision: String, task: Task<Void, Never>)] = [:]
    private let buildingFile: @Sendable (String) -> Void

    init(root: URL, buildingFile: @escaping @Sendable (String) -> Void = { _ in }) {
        directory = root.appendingPathComponent("Indexes")
        self.buildingFile = buildingFile
    }

    func prepare(_ package: NoodletPackage, _ checked: NoodletChecksums.Snapshot) {
        let key = package.key
        guard ready[key]?.revision != checked.revision, building[key]?.revision != checked.revision else { return }
        ready[key] = nil
        building[key]?.task.cancel()
        let task = Task.detached(priority: .utility) { [weak self, directory, buildingFile] in
            let result = try? Self.build(package, checked, directory: directory, buildingFile: buildingFile)
            guard !Task.isCancelled else { return }
            await self?.finished(result, for: key, revision: checked.revision)
        }
        building[key] = (checked.revision, task)
    }

    private func finished(_ result: NoodletIndexReader?, for key: String, revision: String) {
        guard building[key]?.revision == revision else { return }
        building[key] = nil
        ready[key] = result
    }

    func reference(_ checked: NoodletChecksums.Snapshot) -> Reference? {
        guard let entry = ready[checked.key], entry.revision == checked.revision else { return nil }
        return Reference(key: checked.key, digest: entry.digest)
    }

    func status(_ checked: NoodletChecksums.Snapshot) -> (reference: Reference?, pending: Bool?) {
        (reference(checked), building[checked.key]?.revision == checked.revision ? true : nil)
    }

    private static func load(_ record: URL) -> (index: NoodletIndex, bytes: Data, digest: String)? {
        guard let saved = try? Data(contentsOf: record), saved.count > 64 else { return nil }
        let bytes = Data(saved.dropFirst(64))
        let digest = String(decoding: saved.prefix(64), as: UTF8.self)
        guard let index = try? NoodletIndex.verifiedCache(bytes, digest: digest) else { return nil }
        return (index, bytes, digest)
    }

    private static func build(_ package: NoodletPackage, _ checked: NoodletChecksums.Snapshot, directory: URL,
                              buildingFile: @Sendable (String) -> Void) throws -> NoodletIndexReader {
        let record = directory.appendingPathComponent("\(package.key).v\(NoodletIndex.recipeVersion)")
        let index: NoodletIndex, bytes: Data, digest: String
        let saved = load(record)
        if let saved, saved.index.revision == checked.revision,
           saved.index.files.reduce(0, { $0 + $1.byteCount }) == checked.byteCount {
            (index, bytes, digest) = saved
        } else {
            var previous: [String: NoodletIndex.File] = [:]
            for file in saved?.index.files ?? [] where !file.parts.isEmpty {
                previous[file.sha256] = file
            }
            index = try NoodletIndex(files: checked.files.map { file in
                try Task.checkCancellation()
                if file.stamp.size <= NoodletIndex.maximumPart {
                    return .init(path: file.path, byteCount: file.stamp.size, sha256: file.digest)
                }
                if let same = previous[file.digest], same.byteCount == file.stamp.size {
                    return .init(path: file.path, byteCount: same.byteCount, sha256: file.digest, parts: same.parts)
                }
                buildingFile(file.path)
                let large = try NoodletIndex.file(file.path, in: package.url)
                guard large.sha256 == file.digest, large.byteCount == file.stamp.size else { throw NoodletIndexReader.unavailable }
                return large
            })
            guard index.revision == checked.revision else { throw NoodletIndexReader.unavailable }
            bytes = try index.encoded()
            digest = NoodletIndex.sha256(bytes)
            try Task.checkCancellation()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? (Data(digest.utf8) + bytes).write(to: record, options: .atomic)
        }
        return NoodletIndexReader(root: package.url, index: index, bytes: bytes, digest: digest)
    }

    func answer(_ request: AppletRequest, for reference: Reference) async throws -> AppletResponse {
        guard let entry = ready[reference.key], entry.digest == reference.digest else { throw NoodletIndexReader.unavailable }
        return try await entry.answer(request)
    }
}

/// Reads the index and verified parts of one package, whether held by Applet or shared directly on a Hub.
public struct NoodletIndexReader: Sendable {
    private struct Location: Sendable {
        let path: String
        let start: Int
        let count: Int
    }

    private let root: URL
    fileprivate let revision: String
    fileprivate let digest: String
    private let bytes: Data
    private let locations: [String: Location]

    public init(root: URL, bytes: Data, digest: String, revision: String, byteCount: Int) throws {
        let index = try NoodletIndex.verified(bytes, digest: digest, revision: revision, byteCount: byteCount)
        self.init(root: root, index: index, bytes: bytes, digest: digest)
    }

    fileprivate init(root: URL, index: NoodletIndex, bytes: Data, digest: String) {
        self.root = root
        self.revision = index.revision
        self.digest = digest
        self.bytes = bytes
        var locations: [String: Location] = [:]
        for file in index.files {
            var offset = 0
            for part in file.units {
                locations[part.sha256] = Location(path: file.path, start: offset, count: part.byteCount)
                offset += part.byteCount
            }
        }
        self.locations = locations
    }

    fileprivate static var unavailable: AppletError { AppletError("The noodlet update is unavailable. Open the noodlet again.") }

    public func answer(_ request: AppletRequest) async throws -> AppletResponse {
        let limit = 512 * 1024
        var response = AppletResponse()
        if let parts = request.partRequests {
            guard (1...128).contains(parts.count), request.offset == nil else { throw Self.unavailable }
            // Only names in this granted revision can be read. The caller never supplies a path.
            let ranges = try parts.map { part -> Location in
                guard let range = locations[part.id], (0..<range.count).contains(part.offset) else { throw Self.unavailable }
                return range
            }
            response.partSlices = try await Task.detached {
                var slices = [AppletPartSlice](), left = limit
                for (part, range) in zip(parts, ranges) {
                    let handle = try NoodletPath.open(range.path, in: self.root)
                    defer { try? handle.close() }
                    try handle.seek(toOffset: UInt64(range.start))
                    guard let data = try handle.read(upToCount: range.count), data.count == range.count,
                          NoodletIndex.sha256(data) == part.id else { throw Self.unavailable }
                    let count = min(left, range.count - part.offset)
                    slices.append(.init(id: part.id, offset: part.offset, data: data.subdata(in: part.offset..<(part.offset + count))))
                    left -= count
                    if left == 0 { break }
                }
                return slices
            }.value
        } else {
            guard let offset = request.offset, (0..<bytes.count).contains(offset) else { throw Self.unavailable }
            response.byteCount = bytes.count
            response.data = bytes.subdata(in: offset..<(offset + min(limit, bytes.count - offset)))
        }
        return response
    }
}
