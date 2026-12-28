// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore

/// How a login reaches its models, for harnesses that can use Amazon Bedrock: shared by a named profile's
/// actions and the harness's Default-login actions. Choosing Amazon Bedrock, even again, opens its sheet.
struct HarnessAuthenticationMenu: View {
    let provider: HarnessProvider
    let usesBedrock: Bool
    let useVendor: () -> Void
    let setUpBedrock: () -> Void

    var body: some View {
        if provider.supportsBedrock {
            Menu("Sign In With") {
                Toggle(provider == .claudeCode ? "Claude Subscription" : provider == .codex ? "ChatGPT" : provider.displayName,
                       isOn: Binding(get: { !usesBedrock }, set: { if $0 { useVendor() } }))
                Toggle("Amazon Bedrock", isOn: Binding(get: { usesBedrock }, set: { _ in setUpBedrock() }))
            }
            Divider()
        }
    }
}

/// Signs a profile in to Amazon Bedrock through IAM Identity Center, then picks the account and role it uses.
struct BedrockLoginSheet: View {
    let profile: HarnessProfile
    let current: BedrockLogin?
    let save: (BedrockLogin) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var startURL = ""
    @State private var ssoRegion = ""
    @State private var region = ""
    /// What the sign-in under way, or done, was for.
    @State private var login: BedrockLogin?
    @State private var challenge: HarnessSignInChallenge?
    @State private var signingIn: Task<Void, Never>?
    @State private var accounts: [BedrockAccount] = []
    @State private var roles: [String] = []
    @State private var accountID: String?
    @State private var roleName: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Amazon Bedrock").font(.headline)
            Form {
                TextField("Access Portal", text: $startURL, prompt: Text("https://example.awsapps.com/start"))
                    .textContentType(.URL)
                // Links on app.aws name IAM Identity Center's region; older ones on awsapps.com do not.
                if portalRegion == nil { TextField("SSO Region", text: $ssoRegion, prompt: Text("us-east-1")) }
                TextField("Bedrock Region", text: $region, prompt: Text(portalRegion ?? (ssoRegion.isEmpty ? "us-east-1" : ssoRegion)))
                if login != nil, !accounts.isEmpty {
                    Picker("Account", selection: $accountID) {
                        ForEach(accounts) { Text("\($0.name) (\($0.id))").tag(Optional($0.id)) }
                    }
                    Picker("Role", selection: $roleName) {
                        ForEach(roles, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .disabled(roles.isEmpty)
                }
            }
            .formStyle(.columns)
            .autocorrectionDisabled()
            .disabled(signingIn != nil)
            if let challenge {
                VStack(alignment: .leading, spacing: 6) { HarnessSignInChallengeView(challenge: challenge) }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if signingIn != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { cancel() }.keyboardShortcut(.cancelAction)
                if ready {
                    Button("Save") { finish() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Sign In") { signIn() }.keyboardShortcut(.defaultAction)
                        .disabled(signingIn != nil || startURL.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .noodleSheetSizing()
        .onAppear {
            startURL = current?.startURL.absoluteString ?? ""
            ssoRegion = current?.ssoRegion ?? ""
            region = current.map { $0.region == $0.ssoRegion ? "" : $0.region } ?? ""
            reuseSignIn()
        }
        .onChange(of: accountID) { _, id in loadRoles(id) }
        .onDisappear { signingIn?.cancel() }
    }

    /// Signed in, with an account and role, and nothing typed since that would sign in elsewhere.
    private var ready: Bool {
        guard let login, accountID != nil, roleName != nil else { return false }
        return (try? typed())?.signsInLike(login) == true
    }

    private var portalRegion: String? { BedrockLogin.portalRegion(in: startURL) }

    private func typed() throws -> BedrockLogin {
        try BedrockLogin.validated(startURL: startURL, ssoRegion: portalRegion == nil ? ssoRegion : "", region: region)
    }

    private func signIn() {
        error = nil
        let wanted: BedrockLogin
        do { wanted = try typed() } catch { self.error = error.localizedDescription; return }
        accounts = []; roles = []; accountID = nil; roleName = nil
        signingIn = Task {
            defer { signingIn = nil; challenge = nil }
            do {
                try await BedrockLogins.shared.signIn(profile: profile.id, login: wanted) { challenge = $0 }
                challenge = nil
                let found = try await BedrockLogins.shared.accounts(profile: profile.id, login: wanted)
                guard !found.isEmpty else { throw HarnessSetupError("This sign-in has no AWS accounts.") }
                login = wanted
                accounts = found
                accountID = found.first { $0.id == current?.accountID }?.id ?? found.first?.id
            } catch {
                if !(error is CancellationError), !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    /// A profile still signed in opens on its account and role, so changing only the region needs no new sign-in.
    private func reuseSignIn() {
        guard let current, current.isComplete, BedrockLogins.shared.hasSignIn(profile: profile.id) else { return }
        signingIn = Task {
            defer { signingIn = nil }
            guard let found = try? await BedrockLogins.shared.accounts(profile: profile.id, login: current), !Task.isCancelled,
                  login == nil, found.contains(where: { $0.id == current.accountID }) else { return }
            login = current
            accounts = found
            accountID = current.accountID
        }
    }

    private func loadRoles(_ id: String?) {
        roles = []; roleName = nil
        guard let login, let id else { return }
        Task {
            do {
                let found = try await BedrockLogins.shared.roles(profile: profile.id, login: login, accountID: id)
                guard accountID == id else { return }
                roles = found
                roleName = found.first { $0 == current?.roleName } ?? found.first
                if found.isEmpty { error = "You have no roles in this account." }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func finish() {
        guard var chosen = try? typed(), let accountID, let roleName else { return }
        chosen.accountID = accountID
        chosen.accountName = accounts.first { $0.id == accountID }?.name
        chosen.roleName = roleName
        save(chosen)
        dismiss()
    }

    /// A sign-in made here goes with the sheet unless it is the one the profile already used.
    private func cancel() {
        signingIn?.cancel()
        if let login, current.map(login.signsInLike) != true { try? BedrockLogins.shared.signOut(profile: profile.id) }
        dismiss()
    }
}

