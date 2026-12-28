// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import NoodleRuntime
import Observation
import WinUI

/// The named logins of one harness, each with its status, sign-in and actions, drawn again as they change, through the
/// shared HarnessProfilesController, as the Mac's Profiles sheet lists them.
@MainActor final class HarnessProfileRows {
    let root: StackPanel
    private let runtime: LocalRuntime
    private let provider: HarnessProvider
    /// Only those a bot waits to be signed in to, as over a conversation that says so.
    private let onlyWaiting: Bool
    /// What needs a dialog of its own, which the one these are in closes for.
    var rename: ((HarnessProfile) -> Void)?, delete: ((HarnessProfile) -> Void)?, signOut: ((HarnessProfile) -> Void)?

    init(runtime: LocalRuntime, provider: HarnessProvider, onlyWaiting: Bool = false) {
        self.runtime = runtime
        self.provider = provider
        self.onlyWaiting = onlyWaiting
        root = StackPanel()
        root.spacing = 4
        Task { @MainActor in await runtime.harnessProfiles.refresh(runtime.installation(provider)) }
        draw()
    }

    private func draw() {
        withObservationTracking {
            root.children.clear()
            let waiting = runtime.coordinator.profilesWaitingForSignIn(provider, among: (try? runtime.repository.loadAgents()) ?? [],
                                                                       repository: runtime.repository)
            let shown = runtime.harnessProfiles.profiles(for: provider).filter { !onlyWaiting || waiting.contains($0.id) }
            if shown.isEmpty, !onlyWaiting { root.children.append(SettingsPage.card("No profiles")) }
            for profile in shown { root.children.append(row(profile, waiting: waiting.contains(profile.id))) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.draw() }
        }
    }

    static func status(_ status: HarnessAuthenticationStatus?, waiting: Bool, account: String?, failed: Bool) -> String {
        if waiting { return "Sign-in required" }
        return switch status {
        case .authenticated: account.map { "Signed in as \($0)" } ?? "Signed in"
        case .unauthenticated: "Sign-in required"
        case .notRequired: "Ready"
        case .managedExternally, nil: failed ? "Sign-in status unknown" : "Checking sign-in…"
        }
    }

    private func row(_ profile: HarnessProfile, waiting: Bool) -> UIElement {
        let controller = runtime.harnessProfiles, id = profile.id, activity = controller.activity[id]
        let status = activity ?? Self.status(controller.authentication[id], waiting: waiting, account: controller.accounts[id], failed: controller.errors[id] != nil)
        let controls = StackPanel()
        controls.orientation = .horizontal
        controls.spacing = 8
        func add(_ title: String, accent: Bool = false, _ action: @escaping @MainActor () -> Void) {
            let button = HarnessCards.button(title, accent: accent)
            button.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
            controls.children.append(button)
        }
        let signIn: @MainActor () -> Void = { [runtime, provider] in controller.signIn(profile, installation: runtime.installation(provider)) }
        if activity != nil { add("Cancel") { controller.cancel(profile) } }
        else if waiting || controller.authentication[id] != .authenticated && controller.authentication[id] != .notRequired {
            add("Sign In", accent: true, signIn)
        }
        if !onlyWaiting {
            let menu = MenuFlyout(), harnesses = runtime.coordinator.harnesses
            let target = HarnessFallbackTarget(provider: provider, profile: id)
            func item(_ title: String, checked: Bool = false, _ action: @escaping @MainActor () -> Void) {
                let item = MenuFlyoutItem()
                item.text = title
                if checked {
                    item.icon = Xaml.load(#"<FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="&#xE73E;"/>"#) as? IconElement
                }
                item.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
                menu.items.append(item)
            }
            let retries = harnesses.allowsUsageRetries(target)
            item("Use for Usage Retries", checked: retries) { harnesses.setUsageRetries(target, on: !retries) }
            menu.items.append(MenuFlyoutSeparator())
            if activity == nil, controller.authentication[id] == .authenticated, !waiting {
                // A login can be revoked on the server while still reading as signed in here.
                item("Sign In Again", signIn)
                item("Sign Out") { [weak self] in self?.signOut?(profile) }
            }
            item("Rename…") { [weak self] in self?.rename?(profile) }
            item("Delete") { [weak self] in self?.delete?(profile) }
            let more = Xaml.load("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" AutomationProperties.Name="\(MessageText.escaped("More options for \(profile.displayName)"))"
                    ToolTipService.ToolTip="More"><FontIcon Glyph="&#xE712;" FontSize="16"/></Button>
            """) as! Button
            more.flyout = menu
            controls.children.append(more)
        }
        let title = onlyWaiting ? "\(provider.displayName) (\(profile.displayName))" : profile.displayName
        let stack = StackPanel()
        stack.spacing = 4
        stack.children.append(SettingsPage.card(title, [status, controller.errors[id]].compactMap { $0 }.joined(separator: "\n"), icon: "E77B", control: controls))
        if let challenge = controller.challenges[id] {
            // A code to enter on the vendor's page, as on the harness's own card.
            let code = TextBlock()
            code.text = challenge.code
            code.isTextSelectionEnabled = true
            code.fontSize = 18
            code.verticalAlignment = .center
            let open = HarnessCards.button("Open Sign-In Page")
            open.click.addHandler { _, _ in MainActor.assumeIsolated { Browser.open(challenge.url) } }
            let line = StackPanel()
            line.orientation = .horizontal
            line.spacing = 12
            line.children.append(code)
            line.children.append(open)
            stack.children.append(line)
        }
        return stack
    }
}

/// A harness's Profiles, from its card in Settings, as the Mac's sheet: add, rename, sign in to, sign out of and delete
/// separate logins. WinUI shows one dialog at a time, so a question closes this one and it opens again after.
@MainActor enum HarnessProfilesDialog {
    static func show(_ provider: HarnessProvider, runtime: LocalRuntime, over root: UIElement) async {
        let controller = runtime.harnessProfiles
        var problem: String?
        while true {
            let dialog = Dialog.load("""
            <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                           xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}"
                           Title="\(MessageText.escaped(provider.displayName)) Profiles" PrimaryButtonText="Add Profile…" CloseButtonText="Done" DefaultButton="Close">
              <ContentDialog.Resources><x:Double x:Key="ContentDialogMaxWidth">620</x:Double></ContentDialog.Resources>
              <ScrollViewer MaxHeight="420"><StackPanel x:Name="Body" Spacing="8" Width="540">
                <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed" Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
              </StackPanel></ScrollViewer>
            </ContentDialog>
            """, over: root)
            let rows = HarnessProfileRows(runtime: runtime, provider: provider)
            (Xaml.find(dialog, "Body") as StackPanel).children.append(rows.root)
            if let problem {
                let text: TextBlock = Xaml.find(dialog, "Problem")
                text.text = problem
                text.visibility = .visible
            }
            var next: (@MainActor () async throws -> Void)?
            func then(_ work: @escaping @MainActor () async throws -> Void) {
                next = work
                try? dialog.hide()
            }
            rows.rename = { profile in
                then { if let name = await ask("Rename Profile", profile.displayName, over: root) { try controller.rename(profile, to: name) } }
            }
            rows.signOut = { profile in
                then {
                    guard await Dialog.ask("Sign Out of “\(profile.displayName)”?", "Bots that use this profile pause until you sign in again.",
                                           confirm: "Sign Out", over: root) == .primary else { return }
                    controller.signOut(profile) {
                        runtime.coordinator.restart((try? runtime.repository.loadAgents()) ?? [], signedInWith: profile, repository: runtime.repository)
                    }
                }
            }
            rows.delete = { profile in
                then {
                    guard await Dialog.ask("Delete Profile?", "“\(profile.displayName)” is signed out of Noodle. Bots using it return to the Default sign-in and restart.",
                                           confirm: "Delete", over: root) == .primary else { return }
                    try runtime.deleteProfile(profile)
                }
            }
            let answer = await Dialog.show(dialog)
            if answer == .primary {
                next = {
                    guard let name = await ask("New Profile", "", over: root) else { return }
                    _ = try controller.create(provider: provider, named: name)
                }
            }
            problem = nil
            guard let next else { break }
            do { try await next() } catch { problem = error.localizedDescription }
        }
        controller.cancelAll()
    }

    /// A name for a profile, held to the rules of any name.
    private static func ask(_ title: String, _ name: String, over root: UIElement) async -> String? {
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}" Title="\(title)"
                       PrimaryButtonText="Save" CloseButtonText="Cancel" DefaultButton="Primary">
          <TextBox x:Name="Name" Header="Profile name" MinWidth="320"/>
        </ContentDialog>
        """, over: root)
        let box: TextBox = Xaml.find(dialog, "Name")
        box.text = name
        dialog.isPrimaryButtonEnabled = ConversationName.error(for: name) == nil
        box.textChanged.addHandler { [weak dialog] sender, _ in
            MainActor.assumeIsolated { dialog?.isPrimaryButtonEnabled = ConversationName.error(for: (sender as? TextBox)?.text ?? "") == nil }
        }
        return await Dialog.show(dialog) == .primary ? box.text : nil
    }
}
