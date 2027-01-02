// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import NoodletRuntime
import SwiftUI

/// An immutable package snapshot, and a separate reader restricted to the shared store.
/// Never copy from a running page, a device's offline saves or an entire data directory.
struct NoodletTransfer: Sendable {
    let id: UUID
    let revision: String
    let byteCount: Int
    let archive: @Sendable (Int) async throws -> (data: Data, total: Int)
    let read: @Sendable (NoodletStoreCall) async throws -> NoodletValue

    static let tooLarge = LinkError("Send up to 48 MiB in at most 4,096 files. Try leaving out the shared data.")
    static let isPrivate = LinkError("Remove the Private mark before sharing this noodlet.")

    static func from(_ hub: HubPairing, id: UUID) async throws -> Self {
        let session = try await hub.openNoodlet(.own(.noodlet(id)))
        let opened = await session.noodlet
        guard opened.noodletID == id else { throw LinkError("This noodlet changed. Try again.") }
        let store = RemoteNoodletStore(send: { try await session.call(id: $0, offset: $1, total: $2, data: $3) })
        return Self(id: id, revision: opened.revision, byteCount: opened.byteCount,
                    archive: { try await session.archive(from: $0) }, read: { try await store.perform($0) })
    }

    func encoded(people: [UUID]?, includeData: Bool, updating: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        guard (0...LinkNoodletShare.maximumBytes).contains(byteCount) else { throw Self.tooLarge }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try await NoodletCache(root: root).package(id, revision: revision, fetch: archive)
        try Task.checkCancellation()
        let index = try NoodletUpdate.verify(folder, revision: revision)
        guard index.files.count <= 4096 else { throw Self.tooLarge }
        var remaining = LinkNoodletShare.maximumBytes
        var files: [String: Data] = [:]
        for file in index.files {
            try Task.checkCancellation()
            guard file.byteCount <= remaining else { throw Self.tooLarge }
            let handle = try NoodletPath.open(file.path, in: folder)
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: file.byteCount + 1) ?? Data()
            guard bytes.count == file.byteCount, NoodletIndex.sha256(bytes) == file.sha256 else {
                throw LinkError("The files changed while preparing this noodlet.")
            }
            files[file.path] = bytes
            remaining -= bytes.count
        }
        guard let manifest = files["noodlet.json"],
              try JSONDecoder().decode(NoodletManifest.self, from: manifest).isPrivate != true else { throw Self.isPrivate }
        let data = includeData && !updating ? try await sharedData(remaining: remaining, count: 4096 - files.count) : nil
        try Task.checkCancellation()
        // The Hub ignores the audience for existing copies. An empty list cannot create a new one
        // if somebody removed the old copy during preparation or transmission.
        let share = LinkNoodletShare(sourceID: id, people: updating ? [] : people, files: files, sharedData: data)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let bytes = try encoder.encode(share)
        guard bytes.count <= LinkNoodletUpload.maximumBytes else { throw Self.tooLarge }
        return bytes
    }

    func sharedData(remaining: Int, count: Int) async throws -> [String: Data] {
        var remaining = remaining
        var result: [String: Data] = [:]
        let entries: [NoodletEntry]
        switch try await read(.init(operation: "list")) {
        case .entries(let list): entries = list
        case .names([]): return [:]
        default: throw LinkError("The shared file list is unavailable.")
        }
        guard entries.count <= count else { throw Self.tooLarge }
        for entry in entries {
            try Task.checkCancellation()
            try NoodletPath.validate(entry.path)
            guard (0...min(remaining, NoodletStoreCall.fileLimit)).contains(entry.size) else { throw Self.tooLarge }
            guard result[entry.path] == nil,
                  case .text(let encoded) = try await read(.init(operation: "read", path: entry.path)),
                  let bytes = Data(base64Encoded: encoded), bytes.count == entry.size else {
                throw LinkError("The shared files changed while copying. Try again.")
            }
            result[entry.path] = bytes
            remaining -= bytes.count
        }
        return result
    }
}

/// Keep the account the person saw while choosing an audience, including between pieces.
@MainActor struct NoodletDestination: Identifiable {
    nonisolated let id: URL
    let name: String
    let pairing: HubPairing
    let refresh: @MainActor () async -> Void
    private let key: LinkPublicKey?
    private let user: UUID?

    init(_ pairing: HubPairing, refresh: @escaping @MainActor () async -> Void) {
        id = pairing.directory
        name = pairing.hub?.name ?? "Noodle Hub"
        key = pairing.hub?.key
        user = pairing.status?.userID
        self.pairing = pairing
        self.refresh = refresh
    }

    static func away(_ name: String) -> String { "Can’t reach \(name). Check that it’s running and try again." }

    static func refusal(_ allowed: Bool?) -> String? {
        switch allowed {
        case nil: "Update this Hub to share noodlets with people."
        case false: "New copies and updates are off. Existing copies stay until removed. Ask the admin to enable Allow Noodlet Sharing in Hub Settings › Noodlets, or applets.allow-sharing in noodled.yaml."
        case true: nil
        }
    }

    func request(_ request: LinkRequest) async throws -> LinkResponse {
        try Task.checkCancellation()
        guard let key, pairing.hub?.key == key, let user, pairing.status?.userID == user else {
            throw LinkError("The Hub account changed. Open sharing again.")
        }
        return try await pairing.request(request)
    }

    func change(_ request: LinkRequest) async throws {
        guard case .done = try await self.request(request) else { throw LinkError("The Hub didn’t confirm the change.") }
        await refresh()
    }
}

/// Only originals can supply code. An owner managing a copy can change its audience or withdraw it.
struct NoodletSharing: View {
    let item: LibraryListing
    let hubs: [NoodletDestination]
    let managing: Bool
    let prepare: @MainActor () async throws -> NoodletTransfer
    let close: @MainActor () -> Void
    @State private var selected = 0
    @State private var transfer: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if hubs.isEmpty {
                        Text("Join a Noodle Hub to share with people.")
                    } else if hubs.count == 1 {
                        LabeledContent("Hub", value: hubs[0].name)
                    } else {
                        Picker("Hub", selection: $selected) {
                            ForEach(hubs.indices, id: \.self) { i in Text(hubs[i].name).tag(i) }
                        }.disabled(transfer != nil)
                    }
                }
                if hubs.indices.contains(selected) {
                    NoodletAudience(item: item, hub: hubs[selected], managing: managing, prepare: prepare,
                                    close: close, transfer: $transfer)
                        .id(hubs[selected].id)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(managing ? "Manage Sharing" : "Share with People")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { transfer?.cancel(); close() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 520)
        #endif
        .onDisappear { transfer?.cancel() }
    }
}

private struct NoodletAudience: View {
    let item: LibraryListing
    let hub: NoodletDestination
    let managing: Bool
    let prepare: @MainActor () async throws -> NoodletTransfer
    let close: @MainActor () -> Void
    @Binding var transfer: Task<Void, Never>?
    @State private var people: [LinkPerson] = []
    @State private var copy: LinkKeptNoodlet?
    @State private var removingOnly = false
    @State private var everyone = false
    @State private var selected = Set<UUID>()
    @State private var includeData = false
    @State private var asked = false
    @State private var ready = false
    @State private var progress: Double?
    @State private var problem: String?
    @State private var confirming = false
    @State private var attempt = 0

    /// Nothing until the Hub was asked: what it last said may be from before it knew sharing, or from before it was away.
    private var refusal: String? { asked && !hub.pairing.isUnreachable ? NoodletDestination.refusal(hub.pairing.status?.acceptsNoodlets) : nil }
    private var canSave: Bool {
        if removingOnly { return LinkNoodletSharing.narrows(Array(selected), from: copy?.share?.people) }
        return updating || everyone || !selected.isEmpty
    }
    private var updating: Bool { !managing && copy != nil }
    private var action: String { managing ? "Save Changes" : updating ? "Update" : "Share" }

    var body: some View {
        Text(item.title).font(.headline).task(id: attempt) { await load() }
        if item.isPrivate {
            Text(NoodletTransfer.isPrivate.message)
        } else {
            if removingOnly { Text(LinkNoodletSharing.removalAdvice) }
            else if let refusal { Text(refusal) }
            if let problem {
                Text(problem).foregroundStyle(.red)
                if !ready { Button("Try Again") { attempt += 1 } }
            }
            if ready {
                if refusal == nil || removingOnly {
                    if updating {
                        Text("Update the code on this Hub. Its data and who can use it stay the same. To change access, open Manage Sharing on the copy.")
                    } else {
                        Section("Who can use it") {
                            if !removingOnly {
                                Toggle("Everyone on this Hub, including new people", isOn: $everyone)
                            }
                            if !everyone || removingOnly {
                                if managing && selected.isEmpty && (removingOnly || copy?.share?.people == []) {
                                    Text("Owner only").foregroundStyle(.secondary)
                                } else if people.isEmpty { Text("There’s nobody else here yet.").foregroundStyle(.secondary) }
                                ForEach(people) { person in
                                    Toggle(person.name, isOn: Binding(get: { selected.contains(person.id) }, set: { on in
                                        if on { selected.insert(person.id) } else { selected.remove(person.id) }
                                    }))
                                }
                            }
                        }
                        .disabled(transfer != nil)
                        if !managing {
                            Section {
                                Toggle("Include current shared data", isOn: $includeData).disabled(transfer != nil)
                            } footer: {
                                Text("Otherwise the copy starts empty. Personal saves, permissions and secrets stay behind. Enter any needed secrets on the new copy.")
                            }
                        }
                    }
                    if transfer == nil {
                        Button(action) { start() }.disabled(!canSave)
                    } else if let progress {
                        ProgressView("Sending to \(hub.name)", value: progress)
                    } else { ProgressView(managing ? "Saving…" : "Preparing…") }
                }
            } else if problem == nil && (refusal == nil || managing) {
                ProgressView("Checking access…")
            }
            if managing, let copy {
                Button("Stop Sharing…", role: .destructive) { confirming = true }
                    .disabled(transfer != nil)
                    .confirmationDialog("Remove this copy and its saved data from \(hub.name)?", isPresented: $confirming, titleVisibility: .visible) {
                        Button("Stop Sharing", role: .destructive) { start(withdraw: copy.id) }
                    }
            }
        }
    }

    private func load() async {
        guard !ready, !item.isPrivate else { return }
        problem = nil
        await hub.pairing.refresh(quietly: true)
        guard !Task.isCancelled else { return }
        asked = true
        if hub.pairing.isUnreachable {
            problem = NoodletDestination.away(hub.name)
            return
        }
        guard refusal == nil || managing else { return }
        do {
            copy = try await currentCopy()
            guard !managing || copy != nil else { throw LinkError("You no longer own this copy.") }
            removingOnly = managing && hub.pairing.status?.acceptsNoodlets == false
            if !updating && (refusal == nil || removingOnly) {
                guard case .people(let list) = try await hub.request(.people) else { throw LinkError("The Hub didn’t send its people.") }
                people = list.filter { $0.id != hub.pairing.status?.userID }
                if let share = copy?.share {
                    everyone = !removingOnly && share.people == nil
                    if removingOnly {
                        people = people.filter { share.people?.contains($0.id) != false }
                        selected = Set(people.map(\.id))
                    } else {
                        selected = Set(share.people ?? []).intersection(people.map(\.id))
                    }
                }
            }
            try Task.checkCancellation()
            ready = true
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func currentCopy() async throws -> LinkKeptNoodlet? {
        guard case .noodlets(let items, let unavailable, let disabled) = try await hub.request(.noodlets),
              unavailable != true || disabled == false else {
            throw LinkError("The Hub didn’t send its Library.")
        }
        return items.first { entry in
            entry.share?.isOwner == true && (managing ? entry.id == item.id : entry.share?.sourceID == item.id)
        }
    }

    private func start(withdraw id: UUID? = nil) {
        guard transfer == nil else { return }
        progress = nil
        problem = nil
        transfer = Task {
            defer { transfer = nil }
            do {
                let audience = everyone && !removingOnly ? nil : Array(selected)
                if let id {
                    try await hub.change(.withdrawNoodlet(id: id))
                } else if managing {
                    guard let copy else { throw LinkError("This copy is no longer available.") }
                    try await hub.change(.setNoodletPeople(id: copy.id, people: audience))
                } else {
                    let source = try await prepare()
                    guard source.id == item.id else { throw LinkError("This noodlet changed. Open it again.") }
                    let data = try await source.encoded(people: audience, includeData: includeData, updating: updating)
                    // A withdrawal while we were preparing an update must not silently turn it into a fresh share.
                    guard try await currentCopy()?.id == copy?.id else {
                        throw LinkError("Sharing changed while preparing this copy. Open sharing again.")
                    }
                    progress = 0
                    try await LinkNoodletUpload.send(data, request: { try await hub.request($0) }, progress: { progress = $0 })
                    await hub.refresh()
                }
                if !Task.isCancelled { close() }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}

/// The admin can withdraw a copy even when outside its audience. Never add this list to the Library.
struct SharedNoodletAdministration: View {
    let hub: NoodletDestination
    @State private var copies: [LinkKeptNoodlet]?
    @State private var removing: LinkKeptNoodlet?
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            if let copies {
                if copies.isEmpty { Text("No shared noodlets").foregroundStyle(.secondary) }
                ForEach(copies) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text((try? JSONDecoder().decode(NoodletManifest.self, from: item.manifest))?.title ?? "Noodlet")
                            if let share = item.share { Text("Shared by \(share.ownerName)").foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button("Remove…", role: .destructive) { removing = item }.disabled(busy)
                    }
                }
            } else if problem == nil { ProgressView() }
            Button("Refresh") { Task { await load() } }.disabled(busy)
        }
        .navigationTitle("Shared Noodlets")
        .task { await load() }
        .confirmationDialog("Remove this copy and its saved data for everyone?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { item in
            Button("Remove", role: .destructive) { Task { await load(removing: item.id) } }
        }
    }

    private func load(removing id: UUID? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        do {
            if let id { try await hub.change(.withdrawNoodlet(id: id)) }
            guard case .noodlets(let list, _, _) = try await hub.request(.adminNoodlets) else {
                throw LinkError("The Hub didn’t return its shared noodlets.")
            }
            copies = list
        } catch { problem = error.localizedDescription }
    }
}

extension HubLibrary {
    func share(of id: UUID) -> LinkNoodletSharing? { noodlets.first { $0.id == id }?.share }

    func sharingAction(for id: UUID, owns: (UUID) -> Bool) -> String? {
        guard let original = noodlets.first(where: { $0.id == id }), original.streamOnly != true else { return nil }
        if let copy = original.share { return copy.isOwner ? "Manage Sharing…" : nil }
        if let author = original.botID, !owns(author) { return nil }
        return "Share with People…"
    }
}

extension NoodletGrants.Grant {
    /// A previous pairing may still have a grant after the device changes accounts.
    @MainActor func settingsTitle(on hubs: [HubPairing]) -> String {
        guard let person else { return title }
        let status = hubs.compactMap { $0.status }.first { $0.userID == person }
        let account = status.map { "\($0.userName) · \($0.hubName)" } ?? "Account \(person.uuidString.prefix(8))"
        return "\(title) · \(account)"
    }
}
