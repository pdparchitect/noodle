// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import HubMac
import NoodleCore
import NoodleSettingsUI
import SwiftUI
import UniformTypeIdentifiers

/// Shares files and secrets with a conversation's bot privately. Opened from the + button it starts empty; opened from
/// a bot's request it has a row for each thing asked for.
struct PrivateShareSheet: View {
    let desk: PrivateShareDesk
    let agent: AgentRecord
    var request: LinkShare? = nil

    private struct Row: Identifiable {
        let id = UUID()
        var kind: LinkShare.Kind
        var name = ""
        var secret = ""
        var file: URL?
    }

    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Row] = []
    @State private var note = ""
    @State private var expiry = PrivateShare.Expiry.hour
    @State private var choosingFor: UUID?
    @State private var choosingFiles = false
    @State private var isSharing = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Share Privately with \(agent.displayName)").font(.headline)
            if let reason = request?.note { Text(reason).foregroundStyle(.secondary).textSelection(.enabled) }
            VStack(alignment: .leading, spacing: 10) {
                ForEach($rows) { $row in rowView($row) }
                if request == nil {
                    HStack(spacing: 14) {
                        Button("Add File…") { choosingFor = nil; choosingFiles = true }
                        Button("Add Secret") { rows.append(Row(kind: .secret)) }
                    }
                    .buttonStyle(.accentLink)
                    .disabled(rows.count >= PrivateShareLimits.items)
                }
            }
            if request == nil { TextField("What it’s for (optional)", text: $note) }
            Picker("Expires", selection: $expiry) {
                ForEach(PrivateShare.Expiry.allCases, id: \.self) { Text(LinkShare.Expiry(rawValue: $0.rawValue)?.title ?? "").tag($0) }
            }
            .fixedSize()
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Share") { share() }.keyboardShortcut(.defaultAction).disabled(!isComplete || isSharing)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { if let request, rows.isEmpty { rows = request.items.map { Row(kind: $0.kind, name: $0.name) } } }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.data], allowsMultipleSelection: choosingFor == nil) { result in
            switch result {
            case .success(let urls): add(urls)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard request == nil, !files.isEmpty else { return false }
            choosingFor = nil
            add(files)
            return true
        }
    }

    @ViewBuilder private func rowView(_ row: Binding<Row>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: row.wrappedValue.kind == .file ? "doc" : "key").foregroundStyle(.secondary).frame(width: 18)
            if request != nil {
                Text(row.wrappedValue.name).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            } else if row.wrappedValue.kind == .secret {
                TextField("Name", text: row.name)
            }
            switch row.wrappedValue.kind {
            case .secret: SecureField("Secret", text: row.secret).frame(minWidth: 170)
            case .file:
                if let file = row.wrappedValue.file { Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle) }
                if request != nil {
                    Button("Choose…") { choosingFor = row.wrappedValue.id; choosingFiles = true }.buttonStyle(.accentLink)
                } else { Spacer(minLength: 0) }
            }
            if request == nil {
                Button { rows.removeAll { $0.id == row.wrappedValue.id } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove").accessibilityLabel("Remove")
            }
        }
    }

    private var isComplete: Bool {
        !rows.isEmpty && rows.allSatisfy { row in
            row.kind == .file ? row.file != nil : !row.secret.isEmpty && !row.name.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func add(_ urls: [URL]) {
        error = nil
        if let id = choosingFor {
            if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].file = urls.first }
            return
        }
        for url in urls.prefix(PrivateShareLimits.items - rows.count) {
            rows.append(Row(kind: .file, name: String(url.lastPathComponent.prefix(PrivateShareLimits.nameLength)), file: url))
        }
    }

    private func share() {
        isSharing = true
        error = nil
        let rows = rows, note = note, expiry = expiry
        Task {
            defer { isSharing = false }
            do {
                let contents = try await Task.detached { try Self.contents(of: rows) }.value
                try await desk.share(contents, with: agent.id, answering: request?.id, note: note, for: expiry)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private nonisolated static func contents(of rows: [Row]) throws -> [PrivateShareContent] {
        try rows.map { row in
            guard let file = row.file else { return PrivateShareContent(name: row.name, secret: row.secret) }
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            // Checked before reading, so a huge file is refused without loading it.
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= PrivateShareLimits.bytes else {
                throw PrivateShareError("\(file.lastPathComponent) is larger than \(PrivateShareLimits.bytes / 1_048_576) MB.")
            }
            return PrivateShareContent(name: row.name, filename: file.lastPathComponent, data: try Data(contentsOf: file))
        }
    }
}

/// What a message with a private share shows: what it holds or the bot asks for, and when it goes.
struct PrivateShareCard: View {
    let desk: PrivateShareDesk
    /// The bot it is shared with; nil where there is none to share with, such as one deleted since.
    let agent: AgentRecord?
    let message: ChatMessage
    @State private var answering = false

    var body: some View {
        let share = agent.flatMap { desk.share(for: message, of: $0.id) }
        VStack(alignment: .leading, spacing: 8) {
            Label(share?.title ?? LinkShare.endedTitle, systemImage: share?.state == .shared || share?.state == .waiting ? "lock.fill" : "lock.slash")
                .font(.callout.weight(.medium))
            if let share {
                ForEach(share.items.indices, id: \.self) { index in
                    Label(share.items[index].name, systemImage: share.items[index].kind == .file ? "doc" : "key")
                        .font(.callout).lineLimit(2).foregroundStyle(.secondary)
                }
                if let expiry = share.expiryText { Text(expiry).font(.caption).foregroundStyle(.secondary) }
                if let agent { actions(share, with: agent) }
            }
        }
        .padding(12)
        .frame(minWidth: 200, maxWidth: 320, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func actions(_ share: LinkShare, with agent: AgentRecord) -> some View {
        switch share.state {
        case .waiting:
            HStack(spacing: 14) {
                Button("Share…") { answering = true }
                Button("Decline") { desk.end(share.id, of: agent.id) }
            }
            .buttonStyle(.accentLink)
            .sheet(isPresented: $answering) { PrivateShareSheet(desk: desk, agent: agent, request: share).noodleSheetSizing() }
        case .shared, .used where share.isOpen:
            Button("Remove") { desk.end(share.id, of: agent.id) }.buttonStyle(.accentLink)
        default: EmptyView()
        }
    }
}
