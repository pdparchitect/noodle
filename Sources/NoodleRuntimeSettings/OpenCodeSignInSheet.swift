// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore
import NoodleRuntime

/// Signs an OpenCode login in to one of OpenCode's providers, with a key or in the browser, as `opencode auth login` does.
struct OpenCodeSignInSheet: View {
    let signedIn: () -> Void
    /// The server did not start, as with an older OpenCode: the sign-in moves to Terminal.
    let useTerminal: () -> Void
    @State private var flow: OpenCodeSignInFlow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var search = ""
    @State private var selection: String?
    @State private var methodIndex = 0
    @State private var key = ""
    @State private var answers: [String: OpenCodeFormValue] = [:]
    @State private var code = ""

    init(profile: UUID, executablePath: String, signedIn: @escaping () -> Void, useTerminal: @escaping () -> Void) {
        self.signedIn = signedIn
        self.useTerminal = useTerminal
        _flow = State(initialValue: OpenCodeSignInFlow(profile: profile, executablePath: executablePath))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("OpenCode").font(.headline)
            switch flow.phase {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading providers…").foregroundStyle(.secondary)
                }
            case .unavailable(let reason):
                Text(reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .waiting(let attempt):
                waiting(attempt)
            case .choosing, .working, .signedIn:
                choosing
            }
            if let error = flow.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .padding(20)
        .frame(width: 460)
        .noodleSheetSizing()
        .onAppear { flow.load() }
        .onDisappear { flow.close() }
        .onChange(of: flow.phase) { _, phase in
            if phase == .signedIn { signedIn(); dismiss() }
        }
        .onChange(of: selection) { _, _ in methodIndex = 0; key = ""; answers = [:] }
        .onChange(of: methodIndex) { _, _ in answers = [:] }
    }

    @ViewBuilder private var choosing: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search", text: $search, prompt: Text("Search providers"))
                .textFieldStyle(.roundedBorder)
            List(found, selection: $selection) { integration in
                HStack {
                    Text(integration.name)
                    Spacer()
                    if integration.isConnected {
                        Image(systemName: "checkmark").foregroundStyle(.secondary).help("Signed in")
                    }
                }
                .tag(integration.id)
            }
            .frame(height: 200)
        }
        .autocorrectionDisabled()
        .disabled(flow.phase != .choosing)
        if let integration, let method {
            Form {
                if integration.methods.count > 1 {
                    Picker("Sign In With", selection: $methodIndex) {
                        ForEach(integration.methods.indices, id: \.self) { Text(integration.methods[$0].title).tag($0) }
                    }
                }
                ForEach(OpenCodeFormField.shown(method.form, answers: answers), id: \.key) { field($0) }
                if method.type == "key" {
                    SecureField(method.label ?? "API Key", text: $key)
                }
            }
            .formStyle(.columns)
            .autocorrectionDisabled()
            .disabled(flow.phase != .choosing)
        }
    }

    private func waiting(_ attempt: OpenCodeSignInAttempt) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !attempt.instructions.isEmpty {
                Text(attempt.instructions).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Button("Open Sign-In Page") { openURL(attempt.url) }
                .buttonStyle(.accentLink)
            if attempt.needsCode {
                TextField("Code", text: $code, prompt: Text("Paste the code the page shows"))
                    .autocorrectionDisabled()
                    .onSubmit { flow.submit(code: code) }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for sign-in…").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            if flow.phase == .working { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            switch flow.phase {
            case .unavailable:
                Button("Sign In From Terminal") { dismiss(); useTerminal() }.keyboardShortcut(.defaultAction)
            case .waiting(let attempt):
                Button("Back") { flow.back() }
                if attempt.needsCode {
                    Button("Continue") { flow.submit(code: code) }.keyboardShortcut(.defaultAction)
                        .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            default:
                Button("Sign In") { connect() }.keyboardShortcut(.defaultAction)
                    .disabled(!canConnect)
            }
        }
    }

    private var found: [OpenCodeIntegration] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return flow.integrations }
        return flow.integrations.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) }
    }

    private var integration: OpenCodeIntegration? { flow.integrations.first { $0.id == selection } }

    private var method: OpenCodeSignInMethod? {
        guard let integration, integration.methods.indices.contains(methodIndex) else { return nil }
        return integration.methods[methodIndex]
    }

    private var canConnect: Bool {
        guard flow.phase == .choosing, let method, OpenCodeFormField.isComplete(method.form, answers: answers) else { return false }
        return method.type != "key" || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func connect() {
        guard canConnect, let integration, let method else { return }
        code = ""
        flow.connect(integration, method: method, key: key, answers: answers) { openURL($0) }
    }

    /// Each question as its kind asks: a choice, a switch, several choices, or typed text.
    @ViewBuilder private func field(_ field: OpenCodeFormField) -> some View {
        let title = field.title ?? field.key
        switch field.type {
        case "boolean":
            Toggle(title, isOn: Binding(get: {
                if case .bool(let value) = answers[field.key] ?? field.defaultValue { return value }
                return false
            }, set: { answers[field.key] = .bool($0) }))
            .help(field.description ?? "")
        case "multiselect":
            LabeledContent(title) {
                VStack(alignment: .leading) {
                    ForEach(field.options, id: \.value) { option in
                        Toggle(option.label, isOn: Binding(get: { chosen(field).contains(option.value) }, set: { on in
                            var values = chosen(field).filter { $0 != option.value }
                            if on { values.append(option.value) }
                            answers[field.key] = .list(values)
                        }))
                    }
                }
            }
            .help(field.description ?? "")
        case "number", "integer":
            TextField(title, text: Binding(get: {
                if case .number(let value) = answers[field.key] { return field.type == "integer" ? String(Int(value)) : String(value) }
                return ""
            }, set: { answers[field.key] = Double($0).map { .number(field.type == "integer" ? $0.rounded(.towardZero) : $0) } }),
                      prompt: field.placeholder.map { Text($0) })
            .help(field.description ?? "")
        default:
            if !field.options.isEmpty && !field.custom {
                Picker(title, selection: Binding(get: { text(field) }, set: { answers[field.key] = .string($0) })) {
                    if text(field).isEmpty { Text("Choose").tag("") }
                    ForEach(field.options, id: \.value) { Text($0.label).tag($0.value) }
                }
                .help(field.description ?? "")
            } else {
                TextField(title, text: Binding(get: { text(field) }, set: { answers[field.key] = .string($0) }),
                          prompt: Text(field.placeholder ?? field.options.first?.value ?? ""))
                .help(field.description ?? "")
            }
        }
    }

    private func text(_ field: OpenCodeFormField) -> String {
        if case .string(let value) = answers[field.key] ?? field.defaultValue { return value }
        return ""
    }

    private func chosen(_ field: OpenCodeFormField) -> [String] {
        if case .list(let values) = answers[field.key] ?? field.defaultValue { return values }
        return []
    }
}
