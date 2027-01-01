// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleCore
import SwiftUI

/// Who the folders are shared by: a bot, or a group with all its bots.
enum FolderOwner {
    case bot, group

    var noun: String { self == .bot ? "bot" : "group" }
}

/// Opens the folder picker in a sheet; the enclosing editor saves the folders.
struct FoldersSettingsRow: View {
    @Binding var folders: [AgentFolder]
    let owner: FolderOwner
    let root: URL
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            HStack {
                Label("Folders", systemImage: "folder")
                Spacer()
                Text(folders.isEmpty ? "None" : "\(folders.count)").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(12).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help(owner == .group ? "Every bot in this group can use these folders in all its conversations." : "")
        .sheet(isPresented: $editing) { FoldersSheet(folders: $folders, owner: owner, root: root).noodleSheetSizing() }
    }
}

private struct FoldersSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var folders: [AgentFolder]
    let owner: FolderOwner
    let root: URL
    @State private var targeted = false
    @State private var report = FolderSelection()
    @State private var showingReport = false
    @State private var draft: [AgentFolder]

    init(folders: Binding<[AgentFolder]>, owner: FolderOwner, root: URL) {
        self.root = root
        _folders = folders
        self.owner = owner
        _draft = State(initialValue: folders.wrappedValue)
    }

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Text("Folders").font(.headline)
                Spacer()
                Button("Apply") {
                    folders = draft
                    dismiss()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .disabled(draft == folders)
                .keyboardShortcut(.defaultAction)
            }
            BotFolderPicker(folders: $draft, owner: owner, addURLs: add)
        }
        .padding(20)
        .frame(width: 480)
        .contentShape(Rectangle())
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(6).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls)
            return !urls.isEmpty
        } isTargeted: { targeted = $0 }
        .alert("Skipped Items", isPresented: $showingReport) {
            if !report.parents.isEmpty {
                Button(report.parents.count == 1 ? "Add Containing Folder" : "Add Containing Folders") {
                    let parents = report.parents
                    Task { @MainActor in add(parents) }
                }
            }
            Button(report.parents.isEmpty ? "OK" : "Cancel", role: .cancel) {}
        } message: {
            Text(report.message)
        }
    }

    private func add(_ urls: [URL]) {
        report = FolderSelection.add(urls, to: &draft, root: root)
        showingReport = !report.skipped.isEmpty
    }
}

struct FolderSelection {
    var skipped = [String]()
    var parents = [URL]()

    var message: String {
        let reasons = skipped.joined(separator: "\n")
        guard !parents.isEmpty else { return reasons }
        return reasons + "\n\nAdding a containing folder shares everything in it.\n" + parents.map(\.path).joined(separator: "\n")
    }

    static func add(_ urls: [URL], to folders: inout [AgentFolder], root: URL) -> Self {
        var report = Self()
        let protected = AgentFolder.protectedLocations(root: root)
        var paths = Set(folders.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path })
        for url in urls {
            let name = url.lastPathComponent
            guard url.isFileURL else {
                report.skipped.append("“\(name)” isn’t a folder.")
                continue
            }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let target = url.resolvingSymlinksInPath().standardizedFileURL
                let values = try target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard values.isDirectory == true, values.isPackage != true else {
                    report.skipped.append("“\(name)” isn’t a folder.")
                    let parent = url.deletingLastPathComponent()
                    if !report.parents.contains(parent) { report.parents.append(parent) }
                    continue
                }
                let folder = AgentFolder(path: target.path)
                _ = try AgentFolder.validated([AgentFolder(path: url.path), folder], protecting: protected)
                guard !paths.contains(folder.path) else {
                    report.skipped.append("“\(name)” is already in the list.")
                    continue
                }
                guard folders.count < AgentFolder.limit else {
                    report.skipped.append("“\(name)” would exceed the limit of \(AgentFolder.limit) folders.")
                    continue
                }
                paths.insert(folder.path)
                folders.append(folder)
            } catch {
                report.skipped.append("“\(name)” — \(error.localizedDescription)")
            }
        }
        return report
    }
}

/// Folders outside the workspace that the bot, or a group's bots, may use.
struct BotFolderPicker: View {
    @Binding var folders: [AgentFolder]
    var owner = FolderOwner.bot
    let addURLs: ([URL]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Folders").font(.caption.weight(.semibold))
                Spacer()
                Button(action: add) { Label("Add Folders", systemImage: "plus") }
            }
            ScrollView {
                if folders.isEmpty {
                    Button(action: add) {
                        VStack(spacing: 10) {
                            Image(systemName: "folder.badge.plus").font(.largeTitle)
                            Text("Add folders to this \(owner.noun)")
                        }.foregroundStyle(.secondary).frame(maxWidth: .infinity)
                            .padding(.vertical, 32).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Add folders to this \(owner.noun)")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach($folders) { $folder in
                            BotFolderRow(folder: $folder, owner: owner) { folders.removeAll { $0.path == folder.path } }
                            if folder.path != folders.last?.path { Divider().padding(.leading, 44) }
                        }
                    }.padding(.vertical, 4)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 140, maxHeight: 280)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        addURLs(panel.urls)
    }
}

private struct BotFolderRow: View {
    @Binding var folder: AgentFolder
    let owner: FolderOwner
    let remove: () -> Void
    @State private var showingOptions = false
    @State private var confirmingRemoval = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill").font(.system(size: 18)).foregroundStyle(Color.accentColor).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(folder.name).lineLimit(1)
                    if !folder.writable {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                            .help("Read Only").accessibilityLabel("Read Only")
                    }
                }
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button { showingOptions = true } label: {
                Image(systemName: "ellipsis.circle.fill").symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color(nsColor: .darkGray))
            }.buttonStyle(.plain).help("Access and Description")
                .accessibilityLabel("Access and description of \(folder.name)")
                .popover(isPresented: $showingOptions, arrowEdge: .bottom) { BotFolderOptions(folder: $folder) }
            Button { confirmingRemoval = true } label: {
                Image(systemName: "minus.circle.fill").symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color(nsColor: .darkGray))
            }.buttonStyle(.plain).help("Remove \(folder.name) from \(owner.noun)")
                .accessibilityLabel("Remove \(folder.name) from \(owner.noun)")
        }
        .confirmationDialog("Remove “\(folder.name)”?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("Remove Folder", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(owner == .bot ? "This bot loses access to the folder when you save. The folder and its contents stay on your Mac."
                : "The group stops sharing the folder when you save. The folder and its contents stay on your Mac.")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .help([folder.path, folder.description].compactMap { $0 }.joined(separator: "\n"))
    }
}

struct BotFolderOptions: View {
    @Binding var folder: AgentFolder

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Access").font(.caption.weight(.semibold))
                Picker("Access", selection: $folder.writable) {
                    Text("Read & Write").tag(true)
                    Text("Read Only").tag(false)
                }.pickerStyle(.segmented).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Description").font(.caption.weight(.semibold))
                TextField("Describe what this folder is for…", text: Binding(
                    get: { folder.description ?? "" },
                    set: { folder.description = $0.isEmpty ? nil : String($0.prefix(AgentFolder.descriptionLimit)) }
                ), axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(3...5)
                    .accessibilityLabel("Description of \(folder.name)")
            }
        }.padding(16).frame(width: 300)
    }
}
