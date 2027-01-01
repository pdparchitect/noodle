// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CoreTransferable
import HubLink
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The files of one of the person's computers on the Hub: folders open in place, and each item's menu changes it.
struct ComputerFilesScreen: View {
    /// Holds the folder, its transfer and the file to share, which last while another part of the computer shows.
    @Bindable var open: OpenComputer
    let partSwitch: ComputerPartSwitch?
    /// The item being renamed, or nil while a new folder is named.
    @State private var renaming: LinkComputerFile?
    @State private var naming = false
    @State private var newName = ""
    @State private var deleting: LinkComputerFile?
    @State private var importing = false
    @State private var pickingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    /// While chosen photos are copied out of the library, which may first fetch them from iCloud.
    @State private var preparing = false

    private var files: HubComputerFiles { open.files }

    var body: some View {
        List {
            if let problem = files.problem {
                Text(problem).foregroundStyle(.red)
            }
            if files.isLoaded {
                Section {
                    if !files.isAtTop {
                        Button { Task { await files.openParent() } } label: { Label("Enclosing Folder", systemImage: "arrow.up") }
                    }
                    if files.files.isEmpty {
                        Text("This folder is empty").foregroundStyle(.secondary)
                    }
                    ForEach(files.files) { row($0) }
                } header: {
                    // The title's place may hold the switch between the computer's parts.
                    Text(files.path).textCase(nil).lineLimit(1).truncationMode(.head)
                }
            }
        }
        .overlay {
            if !files.isLoaded, files.isLoading { ProgressView() }
        }
        .navigationTitle(files.isLoaded ? Self.title(of: files.path, on: open.name) : open.name)
        .toolbar {
            if partSwitch == nil { ToolbarItem(placement: .primaryAction) { addMenu } }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let partSwitch { ComputerBar(selection: partSwitch) { addMenu }.background(.bar) }
        }
        .safeAreaInset(edge: .bottom) {
            if let transfer = files.transfer { progress(transfer) } else if preparing {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Preparing photos…").font(.callout)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
        .task { if !files.isLoaded { await files.open() } }
        .wordmarkRefreshable { await files.refresh() }
        .alert(renaming == nil ? "New Folder" : "Rename", isPresented: $naming) {
            TextField("Name", text: $newName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button(renaming == nil ? "Create" : "Rename", action: saveName)
                .disabled(!files.canName(newName, renaming: renaming))
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { file in
            Button("Delete", role: .destructive) { Task { await files.delete([file]) } }
        } message: { file in
            Text(Self.deletionWarning(file))
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let chosen): Task { await upload(chosen) }
            case .failure(let error): files.problem = error.localizedDescription
            }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 50, matching: .any(of: [.images, .videos]),
                      preferredItemEncoding: .current)
        .onChange(of: photos) { _, chosen in
            guard !chosen.isEmpty else { return }
            photos = []
            Task { await upload(chosen) }
        }
        .sheet(item: $open.sharing) { shared in
            ShareSheet(file: shared.url) { open.sharing = nil }
                .ignoresSafeArea()
                .onDisappear { shared.delete() }
        }
    }

    private var addMenu: some View {
        Menu("Add", systemImage: "plus") {
            Button("New Folder…", systemImage: "folder.badge.plus") { ask(nil) }
            Group {
                Button("Upload Files…", systemImage: "square.and.arrow.up") { importing = true }
                Button("Upload Photos…", systemImage: "photo.on.rectangle") { pickingPhotos = true }
            }
            .disabled(files.transfer != nil || preparing)
        }
        .disabled(!files.isLoaded)
    }

    /// What an item's menu offers. A link is only renamed or deleted, as the computer copies and sends files alone.
    enum Action: CaseIterable { case share, duplicate, rename, delete }

    static func actions(for file: LinkComputerFile) -> [Action] {
        file.kind == "file" ? Action.allCases : [.rename, .delete]
    }

    static func deletionWarning(_ file: LinkComputerFile) -> String {
        file.isFolder ? "Only an empty folder can be deleted." : "It is deleted from the computer and can’t be brought back."
    }

    /// The folder's own name, or the computer's at the top of its files.
    static func title(of path: String, on computer: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? computer
    }

    static func symbol(for file: LinkComputerFile) -> String {
        if file.isFolder { return "folder" }
        return file.kind == "file" ? "doc" : "arrow.up.forward.square"
    }

    private func row(_ file: LinkComputerFile) -> some View {
        HStack {
            Button { show(file) } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name).foregroundStyle(.primary)
                        if file.kind == "file" {
                            Text("\(file.size.formatted(.byteCount(style: .file))) · \(file.modified.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: Self.symbol(for: file))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Menu {
                let actions = Self.actions(for: file)
                if actions.contains(.share) {
                    Button("Share…", systemImage: "square.and.arrow.up") { share(file) }.disabled(files.transfer != nil)
                }
                if actions.contains(.duplicate) {
                    Button("Duplicate", systemImage: "plus.square.on.square") { Task { await files.duplicate(file) } }
                }
                Button("Rename…", systemImage: "pencil") { ask(file) }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = file }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("\(file.name) Actions")
        }
        .disabled(files.isLoading)
    }

    private func progress(_ transfer: HubComputerFiles.Transfer) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(transfer.isUpload ? "Uploading \(transfer.name)" : "Downloading \(transfer.name)").font(.callout).lineLimit(1)
                if transfer.copying {
                    ProgressView(transfer.copyMessage)
                } else {
                    ProgressView(value: transfer.fraction)
                }
            }
            Button("Cancel") { files.cancelTransfer() }
        }
        .padding()
        .background(.bar)
    }

    private func show(_ file: LinkComputerFile) {
        if file.isFolder { Task { await files.open(file) } } else if file.kind == "file" { share(file) }
    }

    private func ask(_ file: LinkComputerFile?) {
        renaming = file
        newName = file?.name ?? ""
        naming = true
    }

    private func saveName() {
        let name = newName, file = renaming
        Task {
            if let file { await files.rename(file, to: name) } else { await files.makeFolder(named: name) }
        }
    }

    private func share(_ file: LinkComputerFile) {
        Task {
            if let copy = await files.download(file) { open.sharing = SharedFile(url: copy) }
        }
    }

    /// Sends the chosen files in turn, stopping at the first that fails.
    private func upload(_ chosen: [URL]) async {
        for file in chosen {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            guard await files.upload(file) else { return }
        }
    }

    /// Sends chosen photos and videos as they are, one after another, stopping at the first that fails.
    private func upload(_ chosen: [PhotosPickerItem]) async {
        for item in chosen {
            preparing = true
            let original = try? await item.loadTransferable(type: LibraryOriginal.self)
            preparing = false
            guard let original else {
                files.problem = "A photo could not be read from the library."
                return
            }
            defer { try? FileManager.default.removeItem(at: original.url.deletingLastPathComponent()) }
            guard await files.upload(original.url) else { return }
        }
    }
}

/// A photo or video from the library with its own name and contents, copied to a file rather than read into memory, as a
/// video can be large. Whoever uploads it deletes the folder it is in.
private struct LibraryOriginal: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0) }
        FileRepresentation(importedContentType: .image) { try copy($0) }
    }

    @Sendable private static func copy(_ received: ReceivedTransferredFile) throws -> LibraryOriginal {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(received.file.lastPathComponent)
        try FileManager.default.copyItem(at: received.file, to: copy)
        return LibraryOriginal(url: copy)
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }

    /// With the folder it was fetched into.
    func delete() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

/// The system's share sheet, which also saves to Files, and says when it is done with the file.
private struct ShareSheet: UIViewControllerRepresentable {
    let file: URL
    let done: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in done() }
        return sheet
    }

    func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}
