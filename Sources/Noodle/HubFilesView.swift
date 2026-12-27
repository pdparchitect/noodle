import AppKit
import HubLink
import NoodleHubClient
import NoodleRuntimeSettings
import SwiftUI
import UniformTypeIdentifiers

/// One of the person's computers on a Hub, for the windows that show its files and its terminal.
struct HubComputerPlace: Codable, Hashable {
    /// The joined Hub's folder, which names it on this Mac.
    let hub: String
    let computer: UUID

    @MainActor init(_ computer: UUID, on mirror: HubMirror) {
        hub = mirror.pairing.directory.path
        self.computer = computer
    }
}

/// The Files and Terminal windows of the computers a Hub keeps for the person, one of each per computer.
struct HubComputerWindows: Scene {
    static let filesID = "hub-computer-files", terminalID = "hub-computer-terminal"
    let store: NoodleStore

    var body: some Scene {
        WindowGroup("Files", id: Self.filesID, for: HubComputerPlace.self) { $place in
            HubComputerWindow(place: place) { mirror, computer in HubFilesView(files: mirror.files(of: computer)) }
                .environment(store)
                .frame(minWidth: 460, minHeight: 320)
        }
        .defaultSize(width: 720, height: 520)
        .restorationBehavior(.disabled)
        .windowResizability(.contentMinSize)
        // Opened from a computer's menu in Settings.
        .commandsRemoved()

        WindowGroup("Terminal", id: Self.terminalID, for: HubComputerPlace.self) { $place in
            HubComputerWindow(place: place) { mirror, computer in HubTerminalWindow { mirror.terminal(on: computer) } }
                .environment(store)
                .frame(minWidth: 420, minHeight: 260)
        }
        .defaultSize(width: 820, height: 520)
        .restorationBehavior(.disabled)
        .windowResizability(.contentMinSize)
        .commandsRemoved()
    }
}

/// A computer's window, named after it, while its Hub is joined.
private struct HubComputerWindow<Content: View>: View {
    @Environment(NoodleStore.self) private var store
    let place: HubComputerPlace?
    @ViewBuilder let content: (HubMirror, UUID) -> Content

    var body: some View {
        if let place, let mirror = store.hubMirrors.first(where: { $0.pairing.directory.path == place.hub }) {
            content(mirror, place.computer)
                .navigationTitle(mirror.computers.first { $0.id == place.computer }?.name ?? "Computer")
        } else {
            Text("Join that Noodle Hub again to open this.").foregroundStyle(.secondary).padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Where a Files window has been, what is chosen in it and what it leaves out.
@MainActor @Observable final class HubFilesModel {
    let files: HubComputerFiles
    var selection: Set<String> = []
    var showsHidden = false
    private(set) var history: [String] = []
    private(set) var forwardHistory: [String] = []

    init(files: HubComputerFiles) { self.files = files }

    var visible: [LinkComputerFile] { files.files.filter { showsHidden || !$0.name.hasPrefix(".") } }

    func files(named names: Set<String>) -> [LinkComputerFile] { visible.filter { names.contains($0.name) } }

    func go(to folder: String) async {
        let left = files.isLoaded ? files.path : nil
        guard await files.open(folder) else { return }
        selection = []
        guard let left, left != files.path else { return }
        history.append(left)
        forwardHistory = []
    }

    func goBack() async {
        let left = files.path
        guard let last = history.last, await files.open(last) else { return }
        history.removeLast()
        forwardHistory.append(left)
        selection = []
    }

    func goForward() async {
        let left = files.path
        guard let next = forwardHistory.last, await files.open(next) else { return }
        forwardHistory.removeLast()
        history.append(left)
        selection = []
    }

    /// Uploads files in turn, stopping at the first that is refused.
    func upload(_ urls: [URL]) async {
        for url in urls { guard await files.upload(url) else { return } }
    }

    func download(_ file: LinkComputerFile, to destination: URL) async {
        guard let copy = await files.download(file) else { return }
        do { try Self.place(copy, at: destination) } catch { files.problem = error.localizedDescription }
    }

    /// Moves a downloaded copy where the person chose, over what the save panel asked about, and removes its own folder.
    static func place(_ copy: URL, at destination: URL) throws {
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: copy, to: destination)
    }
}

/// A Hub computer's files, as Noodle Computer's Files shows its own.
struct HubFilesView: View {
    private enum Naming: Equatable { case folder, rename(LinkComputerFile) }

    @State private var model: HubFilesModel
    @State private var naming: Naming?
    @State private var name = ""
    @State private var deleting: [LinkComputerFile] = []

    init(files: HubComputerFiles) { _model = State(initialValue: HubFilesModel(files: files)) }

    private var files: HubComputerFiles { model.files }
    private var isBusy: Bool { files.transfer != nil }

    var body: some View {
        VStack(spacing: 0) {
            table
                .overlay { notice }
                .dropDestination(for: URL.self) { urls, _ in
                    let dropped = urls.filter(\.isFileURL)
                    guard !dropped.isEmpty, files.isLoaded, !isBusy else { return false }
                    Task { await model.upload(dropped) }
                    return true
                }
            if let transfer = files.transfer { progress(transfer) }
        }
        .navigationSubtitle(files.isLoaded ? files.path : "")
        .toolbar { toolbar }
        .task { if !files.isLoaded { await model.go(to: "~") } }
        .onDisappear { files.cancelTransfer() }
        .alert("File operation failed", isPresented: Binding(get: { files.isLoaded && files.problem != nil }, set: { if !$0 { files.problem = nil } })) {
            Button("OK") { files.problem = nil }
        } message: { Text(files.problem ?? "") }
        .alert(naming == .folder ? "New Folder" : "Rename", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }),
               presenting: naming) { naming in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { save(naming) }.disabled(!canSave(naming))
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            let chosen = deleting
            Button("Delete", role: .destructive) { Task { await files.delete(chosen) } }
        } message: {
            Text(deleting.count > 1 ? "This permanently removes these guest files and empty folders. Nonempty folders cannot be deleted here."
                 : "This permanently removes the guest file or empty folder. Nonempty folders cannot be deleted here.")
        }
    }

    private var table: some View {
        Table(model.visible, selection: $model.selection) {
            TableColumn("Name") { file in
                HStack(spacing: 8) {
                    Image(nsImage: Self.icon(file)).resizable().frame(width: 18, height: 18)
                    Text(file.name).lineLimit(1).truncationMode(.middle).help(file.name)
                }
            }
            TableColumn("Date Modified") { file in
                Text(file.modified, format: .dateTime.year().month().day().hour().minute()).foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150, max: 200)
            TableColumn("Size") { file in
                Text(file.isFolder ? "—" : ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 85, max: 120)
        }
        .contextMenu(forSelectionType: String.self) { actions(for: $0) } primaryAction: { names in
            if let folder = model.files(named: names).first, folder.isFolder { go(files.path(of: folder.name)) }
        }
    }

    @ViewBuilder private var notice: some View {
        if !files.isLoaded, let problem = files.problem, !files.isLoading {
            VStack(spacing: 12) {
                Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
                Button("Try Again") { go("~") }
            }
            .padding()
        } else if !files.isLoaded {
            ProgressView()
        } else if model.visible.isEmpty, !files.isLoading {
            if files.files.isEmpty {
                ContentUnavailableView("No Files", systemImage: "folder", description: Text("This folder is empty.")).allowsHitTesting(false)
            } else {
                ContentUnavailableView("No Visible Files", systemImage: "eye.slash", description: Text("This folder only contains hidden files."))
                    .allowsHitTesting(false)
            }
        }
    }

    private func progress(_ transfer: HubComputerFiles.Transfer) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(transfer.isUpload ? "Uploading" : "Downloading") \(transfer.name)").font(.callout).lineLimit(1).truncationMode(.middle)
                    ProgressView(value: transfer.fraction).progressViewStyle(.linear).accessibilityLabel("Transfer progress")
                    Text("\(ByteCountFormatter.string(fromByteCount: transfer.done, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: transfer.total, countStyle: .file))")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel") { files.cancelTransfer() }
            }
            .padding(12)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            ControlGroup {
                Button { Task { await model.goBack() } } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(model.history.isEmpty).keyboardShortcut("[").help("Back (⌘[)")
                Button { Task { await model.goForward() } } label: { Label("Forward", systemImage: "chevron.right") }
                    .disabled(model.forwardHistory.isEmpty).keyboardShortcut("]").help("Forward (⌘])")
            }
            .controlGroupStyle(.navigation)
            .labelStyle(.iconOnly)
        }
        ToolbarItem(placement: .navigation) {
            Button { if let parent = HubComputerFiles.parent(of: files.path) { go(parent) } } label: {
                Label("Enclosing Folder", systemImage: "chevron.up")
            }
            .labelStyle(.iconOnly).disabled(!files.isLoaded || files.isAtTop)
            .keyboardShortcut(.upArrow).help("Enclosing Folder (⌘↑)")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                actions(for: model.selection)
                Divider()
                Button("Home") { go("~") }
                Button("Filesystem") { go("/") }
                Divider()
                Button("Refresh") { Task { await files.refresh() } }.keyboardShortcut("r")
                Toggle("Show Hidden Files", isOn: $model.showsHidden)
            } label: { Label("File Actions", systemImage: "ellipsis") }
                .menuIndicator(.hidden).help("File Actions").disabled(!files.isLoaded)
        }
    }

    @ViewBuilder private func actions(for names: Set<String>) -> some View {
        let chosen = model.files(named: names), only = chosen.count == 1 ? chosen.first : nil
        Button("New Folder…") { name = "Untitled Folder"; naming = .folder }.disabled(isBusy)
        Button("Upload…") { Task { await chooseUploads() } }.disabled(isBusy)
        Button("Download…") { if let only { Task { await chooseDownload(only) } } }.disabled(only?.isPlainFile != true || isBusy)
        Divider()
        Button("Open Folder") { if let only { go(files.path(of: only.name)) } }.disabled(only?.isFolder != true)
        Button("Rename…") { if let only { name = only.name; naming = .rename(only) } }.disabled(only == nil || isBusy)
        Button("Duplicate") { if let only { Task { await files.duplicate(only) } } }.disabled(only?.isPlainFile != true || isBusy)
        Divider()
        Button("Delete", role: .destructive) { deleting = chosen }.disabled(chosen.isEmpty || isBusy)
    }

    private var deleteTitle: String { deleting.count > 1 ? "Delete \(deleting.count) items?" : "Delete \(deleting.first?.name ?? "item")?" }

    private func go(_ folder: String) { Task { await model.go(to: folder) } }

    private func canSave(_ naming: Naming) -> Bool {
        if case .rename(let file) = naming { return files.canName(name, renaming: file) }
        return files.canName(name)
    }

    private func save(_ naming: Naming) {
        let name = name
        Task {
            switch naming {
            case .folder: await files.makeFolder(named: name)
            case .rename(let file): await files.rename(file, to: name)
            }
        }
    }

    private func chooseUploads() async {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = "Upload"
        guard await panel.begin() == .OK else { return }
        await model.upload(panel.urls)
    }

    private func chooseDownload(_ file: LinkComputerFile) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        guard await panel.begin() == .OK, let destination = panel.url else { return }
        await model.download(file, to: destination)
    }

    private static func icon(_ file: LinkComputerFile) -> NSImage {
        let type = file.isFolder ? UTType.folder : UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

private extension LinkComputerFile {
    /// A file with contents of its own, rather than a folder or a link.
    var isPlainFile: Bool { kind == "file" }
}
