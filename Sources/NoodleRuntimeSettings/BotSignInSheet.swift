// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import NoodleCore
import NoodleRuntime

/// Signs in again the login a bot waiting for sign-in runs on, over its window: its own profile or Default login, or
/// its fallback's while it is on one or waits for one to be signed in, the same way Settings does. A sign-in retries the bot, and the sheet closes once
/// the bot no longer waits.
struct BotSignInSheet: View {
    let store: any BotSettingsHost
    let request: AgentKickRequest
    @Environment(\.dismiss) private var dismiss
    @State private var setsUpBedrock = false
    @State private var signsInToOpenCode = false
    @State private var error: String?

    private var setup: HarnessSetupController { store.harnessSetup }
    private var profiles: HarnessProfilesController { store.harnessProfiles }
    private var target: HarnessFallbackTarget? {
        request.fallbackLogin ?? store.runtime.runningLogin(for: request.agent, repository: store.repository)
    }
    /// The bot's named profile; nil for its harness's Default login.
    private var named: HarnessProfile? { target?.profile.flatMap { profiles.profile($0) } }
    private var profile: HarnessProfile? { named ?? target.map { HarnessProfileStore.defaultRecord($0.provider) } }
    private var installation: HarnessInstallation? {
        target.flatMap { target in store.runtime.installations.first { $0.provider == target.provider } }
    }

    /// The login's state, from the profile's controller or, for a Default login, the harness's.
    private func value<T>(_ byProfile: [UUID: T], _ byHarness: [HarnessProvider: T]) -> T? {
        if let named { return byProfile[named.id] }
        return target.flatMap { byHarness[$0.provider] }
    }
    private var activity: String? { value(profiles.activity, setup.activity) }
    private var challenge: HarnessSignInChallenge? { value(profiles.challenges, setup.challenges) }
    private var terminalCommand: String? { value(profiles.terminalSignIns, setup.terminalSignIns) }

    private var loginName: String {
        guard let target else { return request.agent.displayName }
        return "\(target.provider.displayName) · \(named?.displayName ?? setup.defaultLoginName(target.provider))"
    }

    private var waits: Bool {
        if let login = request.fallbackLogin { return store.runtime.signedOutFallback(for: request.agent.id) == login }
        let snapshot = store.runtime.snapshot(for: request.agent.id)
        return snapshot.phase == .failed && snapshot.failure == .authenticationRequired
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.title).font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Text(loginName).fontWeight(.medium)
                if let activity {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(activity).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let challenge { HarnessSignInChallengeView(challenge: challenge) }
            if let terminalCommand { HarnessTerminalSignInView(command: terminalCommand) { signedInElsewhere() } }
            if let message = error ?? value(profiles.errors, setup.errors) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Retry Now") {
                    store.runtime.confirmKick(request, repository: store.repository)
                    dismiss()
                }
                .help("Retry \(request.agent.displayName) without signing in")
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sign In") { signIn() }.keyboardShortcut(.defaultAction)
                    .disabled(activity != nil || terminalCommand != nil)
            }
        }
        .padding(20)
        .frame(width: 420)
        .noodleSheetSizing()
        .onChange(of: waits) { _, waits in if !waits { dismiss() } }
        .onDisappear { cancel() }
        .sheet(isPresented: $setsUpBedrock) {
            if let profile {
                BedrockLoginSheet(profile: profile, current: profiles.bedrock(profile)) { login in
                    do { try store.useBedrock(login, for: profile) } catch { self.error = error.localizedDescription }
                }
            }
        }
        .sheet(isPresented: $signsInToOpenCode) {
            if let profile, let path = installation?.executablePath {
                OpenCodeSignInSheet(profile: profile.id, executablePath: path, signedIn: signedInElsewhere, useTerminal: harnessSignIn)
            }
        }
    }

    private func signIn() {
        guard let profile, installation?.isAvailable == true else {
            error = "Install \(target?.provider.displayName ?? "the harness") first."
            return
        }
        error = nil
        switch profiles.signInRoute(profile) {
        case .setUpBedrock: setsUpBedrock = true
        case .openCode: signsInToOpenCode = true
        case .harness: harnessSignIn()
        }
    }

    private func harnessSignIn() {
        guard let installation else { return }
        if let named { profiles.signIn(named, installation: installation) } else { setup.signIn(installation) }
    }

    /// A sign-in finished in its own sheet or in Terminal: the login is checked again, which retries the bot.
    private func signedInElsewhere() {
        guard let installation else { return }
        Task { [named, setup, profiles] in
            if let named { await profiles.signedInElsewhere(named, installation: installation) }
            else { await setup.signedInElsewhere(installation) }
        }
    }

    /// Closing the sheet ends a sign-in still under way here.
    private func cancel() {
        guard activity != nil || terminalCommand != nil else { return }
        if let named { profiles.cancel(named) } else if let target { setup.cancel(target.provider) }
    }
}
