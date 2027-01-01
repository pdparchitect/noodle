// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import SwiftUI
import UniformTypeIdentifiers

/// Sharing with a bot privately: something new, or an answer to what it asked for.
struct PrivateShareRequest: Identifiable {
    let id = UUID()
    let bot: LinkBot
    let share: LinkShare?
}

extension EnvironmentValues {
    /// Opens the sheet that answers a bot's request. The conversation holds it, as rows can be unloaded while it is open.
    @Entry var sharePrivately: (PrivateShareRequest) -> Void = { _ in }
}

struct PrivateShareSheet: View {
    let chats: HubChats
    let request: PrivateShareRequest

    private struct Row: Identifiable {
        let id = UUID()
        var kind: LinkShare.Kind
        var name = ""
        var secret = ""
        var file: ShareContent?
        var filename: String?
    }

    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Row] = []
    @State private var note = ""
    @State private var expiry = LinkShare.Expiry.hour
    @State private var choosing = false
    @State private var choosingFor: UUID?
    @State private var isSharing = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                if let reason = request.share?.note { Section { Text(reason) } }
                Section {
                    ForEach($rows) { $row in rowView($row) }
                        .onDelete { rows.remove(atOffsets: $0) }
                        .deleteDisabled(request.share != nil)
                    if request.share == nil {
                        Button("Add File…") { choosingFor = nil; choosing = true }
                        Button("Add Secret") { rows.append(Row(kind: .secret)) }
                    }
                }
                Section {
                    if request.share == nil { TextField("What it’s for (optional)", text: $note) }
                    Picker("Expires", selection: $expiry) {
                        ForEach(LinkShare.Expiry.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                if let problem { Section { Text(problem).foregroundStyle(.red) } }
            }
            .editingForm()
            .navigationTitle("Share Privately")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Share") { share() }.disabled(!isComplete || isSharing) }
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.data], allowsMultipleSelection: choosingFor == nil) { add($0) }
        }
        .onAppear { if let share = request.share, rows.isEmpty { rows = share.items.map { Row(kind: $0.kind, name: $0.name) } } }
    }

    @ViewBuilder private func rowView(_ row: Binding<Row>) -> some View {
        let item = row.wrappedValue
        VStack(alignment: .leading, spacing: 6) {
            switch item.kind {
            case .secret:
                if request.share == nil { TextField("Name", text: row.name).autocorrectionDisabled().textInputAutocapitalization(.never) } else {
                    Label(item.name, systemImage: "key")
                }
                SecureField("Secret", text: row.secret)
            case .file:
                Label(request.share == nil ? item.filename ?? item.name : item.name, systemImage: "doc").lineLimit(2)
                if request.share != nil {
                    if let filename = item.filename { Text(filename).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                    Button("Choose…") { choosingFor = item.id; choosing = true }
                }
            }
        }
    }

    private var isComplete: Bool {
        !rows.isEmpty && rows.allSatisfy {
            $0.kind == .file ? $0.file != nil : !$0.secret.isEmpty && !$0.name.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func add(_ result: Result<[URL], any Error>) {
        problem = nil
        do {
            for url in try result.get() {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let file = try ShareContent.file(at: url)
                if let id = choosingFor {
                    guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
                    rows[index].file = file
                    rows[index].filename = url.lastPathComponent
                } else {
                    rows.append(Row(kind: .file, name: String(url.lastPathComponent.prefix(80)), file: file, filename: url.lastPathComponent))
                }
            }
        } catch { problem = error.localizedDescription }
    }

    private func share() {
        isSharing = true
        problem = nil
        let items = rows.map { (name: $0.name, content: $0.file ?? .secret($0.secret)) }
        Task {
            defer { isSharing = false }
            do {
                try await chats.pairing.share(items, with: request.bot.id, answering: request.share?.id, note: note, for: expiry)
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}

/// What a message with a private share shows: what it holds or the bot asks for, and when it goes.
struct PrivateShareCard: View {
    let chats: HubChats
    let bot: LinkBot
    /// Nil once it is no longer listed.
    let share: LinkShare?
    @Environment(\.sharePrivately) private var sharePrivately
    @State private var ending = false
    @State private var problem: String?

    var body: some View {
        PrivateShareMessage(share: share, ending: ending, problem: problem, answer: { share in
            sharePrivately(PrivateShareRequest(bot: bot, share: share))
        }, end: end)
    }

    private func end(_ share: LinkShare) {
        ending = true
        problem = nil
        Task {
            defer { ending = false }
            do { try await chats.pairing.endShare(share.id, of: bot.id) } catch { problem = error.localizedDescription }
        }
    }
}

/// The sheet belongs to Applet. Other devices, Stop and Close all remove the same question.
struct NoodletPermissionCard: View {
    let chats: HubChats
    let botID: UUID
    let question: LinkNoodletPermission
    @State private var deciding = false
    @State private var problem: String?

    var body: some View {
        NoodletPermissionMessage(question: question, deciding: deciding, problem: problem) { allow in
            guard !deciding else { return }
            deciding = true
            Task {
                do {
                    _ = try await chats.pairing.request(.decideNoodletPermission(botID: botID, questionID: question.id, allow: allow))
                } catch {
                    problem = error.localizedDescription
                    deciding = false
                }
                try? await chats.reload()
            }
        }
    }
}
