// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubCore
import HubMac
import NoodleCore
import NoodleRuntimeSettings
import SwiftUI

/// Packs the Hub's own bots and groups to move to another Hub or Server, as Noodle does on a Mac.
struct HubExportWindow: View {
    static let windowID = "export"
    let host: HubSettingsHost

    var body: some View {
        ExportView(agents: ((try? host.hub.bots.botsRunHere()) ?? []).filter { $0.archivedAt == nil },
                   groups: (try? host.hub.bots.exportableGroups()) ?? [],
                   afterward: "These are archived here. Import the export where it moves, for its person.",
                   picture: { [host] in AnyView(HubBotProfileButton(host: host, agent: $0, size: 24)) },
                   export: { [hub = host.hub] in try hub.bots.moveOut(bots: $0, groups: $1, into: $2) })
            .frame(minWidth: 420, minHeight: 420)
    }
}

/// Takes the bots and groups exported on another machine for one of the Hub's people.
struct HubImportWindow: View {
    static let windowID = "import"
    let hub: Hub
    @State private var bundle: URL?
    @State private var person: UUID?
    @State private var said: String?
    @State private var problem: String?

    var body: some View {
        Form {
            LabeledContent("Export") {
                HStack {
                    Text(bundle?.deletingPathExtension().lastPathComponent ?? "None").foregroundStyle(.secondary)
                    Button("Choose…", action: choose)
                }
            }
            Picker("For", selection: $person) {
                Text("Choose someone").tag(UUID?.none)
                ForEach(hub.access.users) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            if let said { Text(said) }
            if let problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Import", action: importExport)
                    .keyboardShortcut(.defaultAction)
                    .disabled(bundle == nil || person == nil)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 420, minHeight: 240)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose a .\(NoodleExport.fileExtension) export."
        if panel.runModal() == .OK { bundle = panel.url }
    }

    private func importExport() {
        guard let bundle, let person else { return }
        Task {
            let access = bundle.startAccessingSecurityScopedResource()
            defer { if access { bundle.stopAccessingSecurityScopedResource() } }
            do {
                let answer = try await HubAdministration(hub.link, as: .hub)
                    .perform(.importExport(path: bundle.path, person: person.uuidString, HubBotSettings()))
                said = answer.message
                problem = nil
                self.bundle = nil
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
