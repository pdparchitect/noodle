// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProgressText
import NoodletFormat
import SwiftUI

/// The data and secrets of a noodlet kept on another Mac, such as a Hub: each call goes there,
/// in pieces small enough for one request each.
public struct RemoteNoodletStore: NoodletStore {
    /// Sends one piece of the encoded call `id`, starting at `offset` of `total` bytes; the last
    /// piece answers with the encoded `NoodletValue`.
    public typealias Send = @Sendable (_ id: UUID, _ offset: Int, _ total: Int, _ piece: Data) async throws -> Data?
    /// Given why a call failed, regains access to the other Mac if it lost track of this device:
    /// whether it did, so the call goes again from its first piece.
    public typealias Renew = @Sendable (Error) async throws -> Bool
    public static let pieceSize = 512 * 1024
    private let send: Send
    private let renew: Renew

    public let supportsPersonalStore: Bool

    public init(supportsPersonalStore: Bool = false, send: @escaping Send, renew: @escaping Renew = { _ in false }) {
        self.supportsPersonalStore = supportsPersonalStore
        self.send = send
        self.renew = renew
    }

    public func perform(_ call: NoodletStoreCall) async throws -> NoodletValue {
        let data = try JSONEncoder().encode(call)
        do {
            return try await perform(data)
        } catch {
            guard try await renew(error) else { throw error }
            return try await perform(data)
        }
    }

    private func perform(_ data: Data) async throws -> NoodletValue {
        let id = UUID()
        var offset = 0
        var answer: Data?
        while offset < data.count {
            let piece = data.subdata(in: offset..<min(data.count, offset + Self.pieceSize))
            answer = try await send(id, offset, data.count, piece)
            offset += piece.count
        }
        guard let answer else { throw AppletError("The noodlet's data did not answer.") }
        return try JSONDecoder().decode(NoodletValue.self, from: answer)
    }
}

/// How far a noodlet from another Mac has come: the Mac packing it, its archive arriving, then
/// unpacking.
public enum NoodletArrival: Equatable, Sendable {
    case preparing
    case downloading(received: Int, total: Int)
    case unpacking
}

/// What a noodlet waits on before its page shows: the Hub preparing it, its files arriving on this
/// device and unpacking, then its page starting.
public struct NoodletLoadingView: View {
    public enum Stage: Equatable, Sendable {
        case preparing
        case arriving(NoodletArrival)
        case starting
    }

    var stage: Stage
    /// How long the last piece took to arrive: the bar moves to each next one over as long, so it
    /// glides rather than jumping a piece at a time.
    @State private var pace = 0.25
    @State private var lastPiece = Date.now
    /// The size of the last download, still shown while it unpacks.
    @State private var size = 0

    public init(_ stage: Stage) { self.stage = stage }

    public var body: some View {
        // The same three lines at every step, so nothing moves as the steps change.
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            NoodletProgressBar(fraction: downloading.map { Double($0.received) / Double(max($0.total, 1)) }, pace: pace)
            Text(detail).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(width: 240, alignment: .leading)
        .padding(20)
        // Readable over whatever colour the noodlet asked for.
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .padding()
        .onChange(of: downloading?.received) {
            pace = min(max(Date.now.timeIntervalSince(lastPiece), 0.05), 1)
            lastPiece = .now
            if let total = downloading?.total { size = total }
        }
    }

    private var title: String {
        switch stage {
        case .preparing, .arriving(.preparing): "Preparing on Hub"
        case .arriving(.downloading): "Downloading"
        case .arriving(.unpacking): "Unpacking"
        case .starting: "Starting"
        }
    }

    private var detail: String {
        switch stage {
        case .preparing, .arriving(.preparing): "Packing files"
        case .arriving(.downloading(let received, let total)): ProgressText.transfer(Int64(received), of: Int64(total))
        case .arriving(.unpacking): size > 0 ? ProgressText.amount(Int64(size)).trimmingCharacters(in: .whitespaces) : "Unpacking its files"
        case .starting: "Almost ready"
        }
    }

    private var downloading: (received: Int, total: Int)? {
        if case .arriving(.downloading(let received, let total)) = stage { (received, total) } else { nil }
    }
}

/// A thin bar: filled to `fraction` and gliding there over `pace`, or with a band sweeping across
/// while there is no fraction to show. The same size either way.
public struct NoodletProgressBar: View {
    var fraction: Double?
    var pace: Double

    public init(fraction: Double?, pace: Double) {
        self.fraction = fraction
        self.pace = pace
    }

    public var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let fraction {
                    Capsule().fill(.tint)
                        .frame(width: width * min(max(fraction, 0), 1))
                        .animation(.linear(duration: pace), value: fraction)
                } else {
                    TimelineView(.animation) { time in
                        let phase = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                        Capsule().fill(.tint)
                            .frame(width: width * 0.3)
                            .offset(x: -width * 0.3 + phase * width * 1.3)
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 4)
    }
}

/// Noodlets another Mac sent, kept on this device by revision: each is fetched once, and again
/// only when its files change. Older revisions go once a newer one is in.
public struct NoodletCache: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// The link is a hint for reading local metadata, never permission to launch.
    public struct Copy: Sendable {
        public let id: UUID
        public let folder: URL
        public let manifest: NoodletManifest

        public func matches(_ id: UUID, revision: String, manifest: NoodletManifest) -> Bool {
            self.id == id && folder.lastPathComponent == revision && self.manifest == manifest
        }
    }

    public func revisions(_ id: UUID) -> [URL] {
        guard let folder = try? NoodletPath.child(id.uuidString.lowercased(), in: root) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name in
            guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  let url = try? NoodletPath.child(name, in: folder),
                  let file = try? NoodletPath.child("noodlet.json", in: url),
                  FileManager.default.fileExists(atPath: file.path) else { return nil }
            return url
        }
    }

    /// Most recently installed first, including copies downloaded before the phone
    /// started opening them offline. Skip partial or evicted packages.
    public func installed(_ id: UUID, revision: String? = nil) async -> Copy? {
        let candidates = revisions(id).map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        for (folder, _) in candidates {
            guard !Task.isCancelled else { return nil }
            if let revision, revision != folder.lastPathComponent { continue }
            guard let copy = copy(id, in: folder), (try? copy.manifest.validate()) != nil,
                  let entry = try? NoodletPath.open(copy.manifest.entry, in: folder) else { continue }
            try? entry.close()
            return copy
        }
        return nil
    }

    /// Read only small manifests on the cooperative executor while the Hub checks access.
    public func readAhead(_ id: UUID?) async -> [Copy] {
        guard let id else { return [] }
        return revisions(id).prefix(4).compactMap { copy(id, in: $0) }
    }

    private func copy(_ id: UUID, in folder: URL) -> Copy? {
        guard !Task.isCancelled, let file = try? NoodletPath.open("noodlet.json", in: folder) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 65_537), data.count <= 65_536,
              let manifest = try? JSONDecoder().decode(NoodletManifest.self, from: data) else { return nil }
        return Copy(id: id, folder: folder, manifest: manifest)
    }

    /// Whether to wait for the remaining download instead of playing the previous revision at once.
    public static func worthWaiting(for byteCount: Int) -> Bool { byteCount < 25_000_000 }

    /// The noodlet's folder at `revision`, fetching its archive piece by piece from `offset` when
    /// this device does not have it yet, and telling `progress` how far it has come. `fetch` gives
    /// a piece and the archive's size, or nothing and no size while the archive is still being
    /// written, when it is asked again after `packingPause`. A piece that fails, as when a phone
    /// locks and its connection drops, is asked for again after each of `pauses`, keeping what
    /// arrived. Older revisions stay when `keepingOthers`, as while one of them plays, and go the
    /// next time the noodlet opens.
    public func package(_ id: UUID, revision: String, keepingOthers: Bool = false,
                        pauses: [Duration] = [.seconds(1), .seconds(3), .seconds(10)],
                        packingPause: Duration = .seconds(1),
                        partial: URL? = nil,
                        planned: @Sendable (Int) async -> Void = { _ in },
                        progress: @Sendable (NoodletArrival) -> Void = { _ in },
                        fetch: @Sendable (_ offset: Int) async throws -> (data: Data, total: Int)) async throws -> URL {
        guard !revision.isEmpty, revision.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw AppletError("The noodlet arrived damaged.")
        }
        let fm = FileManager.default
        let folder = root.appendingPathComponent(id.uuidString.lowercased())
        let package = folder.appendingPathComponent(revision)
        if !fm.fileExists(atPath: package.appendingPathComponent("noodlet.json").path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            // The partial belongs to this revision alone. Only resume a regular file
            // shorter than the recorded total, then confirm that total with the Hub.
            let download = partial ?? folder.appendingPathComponent(".\(UUID().uuidString)")
            defer { if partial == nil { try? fm.removeItem(at: download) } }
            let stamp = download.appendingPathExtension("size")
            var start = 0, expected: Int?
            if partial != nil, let input = try? NoodletPath.open(stamp.lastPathComponent, in: download.deletingLastPathComponent()) {
                defer { try? input.close() }
                if let bytes = try input.read(upToCount: 24), let total = Int(String(decoding: bytes, as: UTF8.self)),
                   let info = try? download.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                   info.isRegularFile == true, let count = info.fileSize, count > 0, count < total {
                    start = count
                    expected = total
                }
            }
            if start == 0 { try Data().write(to: download, options: .atomic) }
            let output = try FileHandle(forWritingTo: download)
            var received = start
            var size: Int?
            do {
                try output.seek(toOffset: UInt64(start))
                progress(.preparing)
                var tries = pauses[...]
                while size.map({ received < $0 }) ?? true {
                    let piece: (data: Data, total: Int)
                    do {
                        piece = try await fetch(received)
                    } catch {
                        guard !(error is CancellationError), let pause = tries.popFirst() else { throw error }
                        try await Task.sleep(for: pause)
                        continue
                    }
                    tries = pauses[...]
                    if size == nil, piece.total == 0, piece.data.isEmpty {
                        try await Task.sleep(for: packingPause)
                        continue
                    }
                    guard !piece.data.isEmpty, piece.total > received, piece.data.count <= piece.total - received,
                          (size ?? expected ?? piece.total) == piece.total else {
                        throw AppletError("The noodlet arrived incomplete.")
                    }
                    if size == nil {
                        if partial != nil { try Data(String(piece.total).utf8).write(to: stamp, options: .atomic) }
                        await planned(piece.total - start)
                    }
                    size = piece.total
                    try output.write(contentsOf: piece.data)
                    received += piece.data.count
                    progress(.downloading(received: received - start, total: piece.total - start))
                }
                try output.close()
            } catch {
                try? output.close()
                throw error
            }
            progress(.unpacking)
            try NoodletArchive.extract(download, to: package)
        }
        if keepingOthers { return package }
        for old in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where old != revision && !old.hasPrefix(".") {
            Self.removeRevision(folder.appendingPathComponent(old))
        }
        return package
    }

    public static func removeRevision(_ url: URL) {
        guard !url.lastPathComponent.hasPrefix(".") else { return }
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: NoodletUpdate.indexURL(for: url))
    }

    /// A whole revision of the noodlet this device has other than `revision`, to play while that
    /// one downloads; none once it has `revision` too.
    public func downloaded(_ id: UUID, except revision: String) -> URL? {
        let folder = root.appendingPathComponent(id.uuidString.lowercased())
        guard !FileManager.default.fileExists(atPath: folder.appendingPathComponent(revision).appendingPathComponent("noodlet.json").path) else { return nil }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0 != revision && !$0.hasPrefix(".") }
            .map { folder.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("noodlet.json").path) }
    }
}

/// Where the person last chose to run each noodlet, on this device.
public struct NoodletPlaces {
    public var defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func chosen(_ noodlet: UUID) -> NoodletManifest.Placement? {
        defaults.string(forKey: key(noodlet)).flatMap(NoodletManifest.Placement.init(rawValue:))
    }

    public func choose(_ place: NoodletManifest.Placement, for noodlet: UUID) {
        defaults.set(place.rawValue, forKey: key(noodlet))
    }

    private func key(_ noodlet: UUID) -> String { "noodletPlace." + noodlet.uuidString.lowercased() }
}
