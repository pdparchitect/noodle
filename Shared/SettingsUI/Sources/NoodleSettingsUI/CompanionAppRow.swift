// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI

/// One app of the suite in Settings › Companions: what it is, whether it is installed, and a link to get or open it.
public struct CompanionAppRow: View {
    let name: String, systemImage: String, summary: String
    let isInstalled: Bool
    /// Its version, or what it requires when it is not installed.
    let detail: String
    /// The version it can be updated to.
    let update: String?
    let action: String, help: String
    let isOpening: Bool, isDisabled: Bool
    let perform: () -> Void

    public init(name: String, systemImage: String, summary: String, isInstalled: Bool, detail: String, update: String? = nil,
                action: String, help: String, isOpening: Bool, isDisabled: Bool, perform: @escaping () -> Void) {
        self.name = name
        self.systemImage = systemImage
        self.summary = summary
        self.isInstalled = isInstalled
        self.detail = detail
        self.update = update
        self.action = action
        self.help = help
        self.isOpening = isOpening
        self.isDisabled = isDisabled
        self.perform = perform
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(name).fontWeight(.semibold)
                    Spacer()
                    SettingsStatusLabel(
                        title: isInstalled ? "Installed" : "Not installed",
                        systemImage: isInstalled ? "checkmark.circle.fill" : "arrow.down.circle",
                        color: isInstalled ? .green : .secondary
                    )
                }
                Text(summary)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Group {
                        if isInstalled {
                            Text(detail).textSelection(.enabled)
                            if let update {
                                Text("Update available — \(update)").foregroundStyle(.orange)
                            }
                        } else {
                            Text(detail).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(isOpening ? "Opening…" : action, action: perform)
                        .buttonStyle(.accentLink)
                        .disabled(isDisabled)
                        .accessibilityLabel("\(action) \(name)")
                        .help(help)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
