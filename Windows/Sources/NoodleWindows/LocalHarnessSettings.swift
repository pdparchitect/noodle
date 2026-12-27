import Foundation
import NoodleCore
import NoodleHarnessExecution
import NoodleRuntime
import Observation
import WinSDK
import WinUI

/// Harnesses on This PC, as cards: whether each is installed and signed in, and its version, with Install, Update,
/// Sign In, Sign Out and Cancel, and what an install, update or sign-in is doing while it runs. The shared
/// HarnessSetupController does the work; the cards draw it again whenever it changes. Shown in Settings and from Sign in… over a conversation.
@MainActor final class HarnessCards {
    let root: StackPanel
    private let runtime: LocalRuntime
    private let cards: StackPanel
    /// Whether each harness offers its Profiles, which open a dialog, as in Settings.
    private let offersProfiles: Bool
    /// Check Again, with a ring while a check runs, as the Mac's Harness settings end.
    private let footer: StackPanel

    /// `bar` holds Check Again where a page pins it under its scrolling cards, as Settings does, with Choose Harnesses…
    /// beside it, as the Mac's Harness settings have; without one Check Again follows the cards.
    init(runtime: LocalRuntime, footerIn bar: Grid? = nil) {
        self.runtime = runtime
        offersProfiles = bar != nil
        root = Xaml.load("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Spacing="8">
          <StackPanel x:Name="Cards" Spacing="4"/>
        </StackPanel>
        """) as! StackPanel
        cards = Xaml.find(root, "Cards")
        footer = Xaml.load("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                    Orientation="Horizontal" Spacing="12" HorizontalAlignment="Right">
          <Grid x:Name="Checking" Visibility="Collapsed" VerticalAlignment="Center">
            <ProgressRing IsActive="True" Width="20" Height="20" AutomationProperties.Name="Checking for harnesses"/>
          </Grid>
          <Button x:Name="Check" Content="Check Again"/>
        </StackPanel>
        """) as! StackPanel
        if let bar {
            let choose = Self.button("Choose Harnesses…")
            choose.horizontalAlignment = .left
            choose.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated { Task { @MainActor in await self?.chooseHarnesses() } }
            }
            bar.children.append(choose)
            bar.children.append(footer)
        } else {
            root.children.append(footer)
        }
        Xaml.onClick(footer, "Check") { [runtime] _, _ in
            MainActor.assumeIsolated { Task { @MainActor in await runtime.checkHarnesses(forceLatest: true) } }
        }
        draw()
    }

    /// Turns harnesses on and off, as the Mac's Choose Harnesses… does: one that is off leaves these cards and New Bot,
    /// and its bots do not start. The choices apply on Done.
    private func chooseHarnesses() async {
        let rows = LocalRuntime.harnesses.enumerated().map { index, harness in
            let allowed = OrganisationStatus.shared.allows(.harness(harness.provider))
            let note = allowed ? "" : """
                <TextBlock Text="\(MessageText.escaped(Organisation.managedText))" Style="{StaticResource CaptionTextBlockStyle}"
                           Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            """
            return """
            <Grid MinHeight="40">
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <StackPanel VerticalAlignment="Center">
                <TextBlock Text="\(MessageText.escaped(harness.provider.displayName))"/>\(note)
              </StackPanel>
              <ToggleSwitch x:Name="Harness\(index)" Grid.Column="1" OnContent="" OffContent="" MinWidth="0"
                            IsOn="\(runtime.coordinator.harnesses.isOn(harness.provider) ? "True" : "False")" IsEnabled="\(allowed ? "True" : "False")"
                            AutomationProperties.Name="\(MessageText.escaped(harness.provider.displayName))"/>
            </Grid>
            """
        }
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Harnesses" CloseButtonText="Done">
          <StackPanel Spacing="4" MinWidth="320">\(rows.joined())</StackPanel>
        </ContentDialog>
        """, over: root)
        _ = await Dialog.show(dialog)
        for (index, harness) in LocalRuntime.harnesses.enumerated() {
            let toggle: ToggleSwitch = Xaml.find(dialog, "Harness\(index)")
            runtime.coordinator.setHarness(harness.provider, on: toggle.isOn)
        }
        // One turned on is looked for and its sign-in checked, as the Mac does once the sheet closes.
        await runtime.checkHarnesses()
    }

    private func draw() {
        let setup = runtime.harnessSetup
        withObservationTracking {
            cards.children.clear()
            let offered = runtime.offeredHarnesses
            if offered.isEmpty {
                let none = TextBlock()
                none.text = "No harnesses turned on"
                cards.children.append(none)
            }
            for provider in offered { cards.children.append(card(provider, setup)) }
            // Below the harnesses, once Noodle keeps a copy of one, as the Mac's Harness settings have it.
            if offered.contains(where: { setup.isManaged(runtime.installation($0)) }) {
                let toggle = ToggleSwitch()
                let label = "Update harnesses installed by Noodle automatically"
                try? AutomationProperties.setName(toggle, label)
                toggle.isOn = setup.automaticUpdates
                toggle.toggled.addHandler { sender, _ in
                    MainActor.assumeIsolated {
                        if let toggle = sender as? ToggleSwitch, toggle.isOn != setup.automaticUpdates { setup.automaticUpdates = toggle.isOn }
                    }
                }
                cards.children.append(SettingsPage.card(label, control: toggle))
            }
            let checking = !setup.checking.isEmpty || setup.checkingVersions
            (Xaml.find(footer, "Checking") as Grid).visibility = checking ? .visible : .collapsed
            (Xaml.find(footer, "Check") as Button).isEnabled = !checking
        } onChange: { [weak self] in
            Task { @MainActor in self?.draw() }
        }
    }

    /// What a card says under its status about the harness's version, as the Mac's row does: where it is and its version,
    /// then Update available or Update required, and why an update is required or the check failed. Nil until installed.
    struct VersionLine: Equatable {
        let text: String
        let badge: String?
        let notes: [String]
    }

    /// The copy Noodle keeps is named, not its folder, as on the Mac.
    static func versionLine(_ installation: HarnessInstallation, _ report: HarnessVersionReport?, refreshing: Bool,
                            managed: Bool = false) -> VersionLine? {
        guard let path = installation.executablePath else { return nil }
        var notes: [String] = []
        if let issue = report?.compatibilityIssue { notes.append(issue) }
        // A check under way may still answer; its ring says so.
        if let error = report?.checkError, !refreshing { notes.append(error) }
        // Foundation keeps the path with forward slashes; Windows shows its own.
        let shown = managed ? "Managed by Noodle" : path.replacingOccurrences(of: "/", with: "\\")
        return VersionLine(text: "\(shown) · \(report?.installedVersion ?? "Version not checked yet")", badge: report?.updateBadge, notes: notes)
    }

    private func card(_ provider: HarnessProvider, _ setup: HarnessSetupController) -> Grid {
        let installation = setup.snapshots[provider]?.installation ?? runtime.installation(provider)
        let managed = installation.isAvailable && setup.isManaged(installation)
        let version = Self.versionLine(installation, setup.snapshots[provider]?.version,
                                       refreshing: setup.checkingVersions || setup.checking.contains(provider), managed: managed)
        let versionMarkup = version.map { line in
            let caution = "{ThemeResource SystemFillColorCautionBrush}"
            let badge = line.badge.map { #"<Run Text="   \#(MessageText.escaped($0))" Foreground="\#(caution)"/>"# } ?? ""
            let notes = line.notes.map { #"""
                <TextBlock TextWrapping="Wrap" IsTextSelectionEnabled="True" Style="{StaticResource CaptionTextBlockStyle}"
                           Foreground="\#(caution)" Text="\#(MessageText.escaped($0))"/>
                """# }.joined()
            return """
            <TextBlock TextWrapping="Wrap" IsTextSelectionEnabled="True" Style="{StaticResource CaptionTextBlockStyle}"
                       Foreground="{ThemeResource TextFillColorSecondaryBrush}"><Run Text="\(MessageText.escaped(line.text))"/>\(badge)</TextBlock>\(notes)
            """
        } ?? ""
        let card = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Padding="16,12" MinHeight="60" CornerRadius="8"
              Background="{ThemeResource CardBackgroundFillColorDefaultBrush}"
              BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}" BorderThickness="1">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <FontIcon Glyph="&#xE756;" FontSize="20" Width="24" Margin="0,0,16,0" VerticalAlignment="Center"/>
          <StackPanel Grid.Column="1" Spacing="2" VerticalAlignment="Center">
            <TextBlock x:Name="Name" Style="{StaticResource BodyStrongTextBlockStyle}"/>
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <Grid x:Name="Busy" Visibility="Collapsed" Margin="0,0,8,0"><ProgressRing IsActive="True" Width="14" Height="14"/></Grid>
              <TextBlock x:Name="Status" Grid.Column="1" TextWrapping="Wrap" Style="{StaticResource CaptionTextBlockStyle}"
                         Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </Grid>
            \(versionMarkup)
            <TextBlock x:Name="Code" Visibility="Collapsed" IsTextSelectionEnabled="True" FontFamily="Consolas" FontSize="16"/>
            <TextBlock x:Name="Problem" Visibility="Collapsed" TextWrapping="Wrap" IsTextSelectionEnabled="True"
                       Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
            <StackPanel x:Name="Links" Orientation="Horizontal" Spacing="16"/>
          </StackPanel>
          <StackPanel x:Name="Actions" Grid.Column="2" Margin="12,0,0,0" Orientation="Horizontal" Spacing="8" VerticalAlignment="Center"/>
        </Grid>
        """) as! Grid
        (Xaml.find(card, "Name") as TextBlock).text = provider.displayName
        let activity = setup.activity[provider]
        let busy = activity != nil || setup.checking.contains(provider)
        (Xaml.find(card, "Busy") as Grid).visibility = busy ? .visible : .collapsed
        (Xaml.find(card, "Status") as TextBlock).text = status(provider, installation, setup)
        if let problem = setup.errors[provider] {
            let text: TextBlock = Xaml.find(card, "Problem")
            text.text = problem
            text.visibility = .visible
        }
        let actions: StackPanel = Xaml.find(card, "Actions"), links: StackPanel = Xaml.find(card, "Links")
        func add(_ title: String, accent: Bool = false, _ action: @escaping @MainActor () -> Void) {
            let button = Self.button(title, accent: accent)
            button.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
            actions.children.append(button)
        }
        // Pages on the web, under the card's words, so its one button keeps room beside them.
        func link(_ title: String, _ url: URL) {
            let button = Xaml.load("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="0" Background="Transparent"
                    BorderThickness="0" Foreground="{ThemeResource AccentTextFillColorPrimaryBrush}"/>
            """) as! Button
            button.content = title
            button.click.addHandler { _, _ in MainActor.assumeIsolated { Browser.open(url) } }
            links.children.append(button)
        }
        if let challenge = setup.challenges[provider] {
            // A code to enter on the vendor's page, as Codex signs in.
            let code: TextBlock = Xaml.find(card, "Code")
            code.text = challenge.code
            code.visibility = .visible
            link("Open Sign-In Page", challenge.url)
        }
        if activity != nil {
            add("Cancel") { setup.cancel(provider) }
        } else if busy {
            // Checking: nothing to do until it answers.
        } else if !installation.isAvailable {
            if let guide = setup.installationGuide(for: provider) {
                link("Installation Guide", guide.documentationURL)
            }
            if setup.canInstall(provider) {
                // Noodle's copy, downloaded and checked, then kept updated, as the Mac's Install is.
                add("Install", accent: true) { [runtime] in runtime.installHarness(provider) }
            }
            if let command = LocalHarnessInstaller.command(provider, installedAt: nil),
               let vendor = LocalRuntime.harnesses.first(where: { $0.provider == provider })?.vendor {
                add("Install Manually…") { [runtime, root] in
                    Task { @MainActor in
                        // The exact command, before anything runs.
                        let confirm = Dialog.load("""
                        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                                       Style="{StaticResource DefaultContentDialogStyle}" Title="Install \(provider.displayName)?"
                                       PrimaryButtonText="Install" CloseButtonText="Cancel" DefaultButton="Close">
                          <StackPanel Spacing="12">
                            <TextBlock TextWrapping="Wrap" Text="Noodle runs \(vendor)’s own installer for Windows in PowerShell, for you only:"/>
                            <TextBlock TextWrapping="Wrap" IsTextSelectionEnabled="True" FontFamily="Consolas" Text="\(MessageText.escaped(command))"/>
                          </StackPanel>
                        </ContentDialog>
                        """, over: root)
                        guard await Dialog.show(confirm) == .primary else { return }
                        runtime.installHarness(provider, byVendor: true)
                    }
                }
            }
        } else {
            if version?.badge != nil, managed {
                // Noodle's copy, updated as the Mac updates it.
                add("Update") { [runtime] in runtime.installHarness(provider) }
            } else if version?.badge != nil,
               let command = LocalHarnessInstaller.command(provider, installedAt: installation.executablePath) {
                // The person's own installation, updated their vendor's way, as the Mac's Update Instructions say, once a
                // newer release is out or Noodle needs one.
                add("Update") { [runtime, root] in
                    Task { @MainActor in
                        let guide = HarnessVersionPolicy.updateGuide(for: installation)
                        let confirm = Dialog.load("""
                        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                                       Style="{StaticResource DefaultContentDialogStyle}" Title="Update \(provider.displayName)?"
                                       PrimaryButtonText="Update" CloseButtonText="Cancel" DefaultButton="Close">
                          <StackPanel Spacing="12">
                            <TextBlock TextWrapping="Wrap" Text="\(MessageText.escaped(guide.instructions))"/>
                            <TextBlock TextWrapping="Wrap" IsTextSelectionEnabled="True" FontFamily="Consolas" Text="\(MessageText.escaped(command))"/>
                          </StackPanel>
                        </ContentDialog>
                        """, over: root)
                        guard await Dialog.show(confirm) == .primary else { return }
                        runtime.installHarness(provider, byVendor: true)
                    }
                }
            }
            if setup.authentication[provider] == .authenticated {
                add("Sign Out") { setup.signOut(installation) }
            } else {
                add("Sign In", accent: true) { setup.signIn(installation) }
            }
            if offersProfiles, provider.supportsProfiles {
                let count = runtime.harnessProfiles.profiles(for: provider).count
                let button = Xaml.load("""
                <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="0" Background="Transparent"
                        BorderThickness="0" Foreground="{ThemeResource AccentTextFillColorPrimaryBrush}"/>
                """) as! Button
                button.content = count == 0 ? "Profiles…" : "Profiles (\(count))…"
                try? AutomationProperties.setName(button, "\(provider.displayName) profiles")
                button.click.addHandler { [runtime, root] _, _ in
                    MainActor.assumeIsolated { Task { @MainActor in await HarnessProfilesDialog.show(provider, runtime: runtime, over: root) } }
                }
                links.children.append(button)
            }
            if let more = moreMenu(provider, installation, managed: managed, setup) { actions.children.append(more) }
        }
        return card
    }

    /// Whether the person can choose which copy of the harness runs, as on the Mac: once it is installed, or Noodle's copy
    /// is chosen.
    static func choosesInstallation(_ provider: HarnessProvider, _ installation: HarnessInstallation,
                                    _ setup: HarnessSetupController) -> Bool {
        setup.canInstall(provider) && (installation.isAvailable || setup.prefersManaged(provider))
    }

    /// The card's "…" menu: which copy of the harness runs, the person's own or the one Noodle installs and keeps updated,
    /// as the Mac's Installation menu offers it, then Remove for Noodle's copy, last. Bots on the harness restart on the
    /// copy chosen. Nil when it would be empty.
    private func moreMenu(_ provider: HarnessProvider, _ installation: HarnessInstallation, managed: Bool,
                          _ setup: HarnessSetupController) -> Button? {
        let chooses = Self.choosesInstallation(provider, installation, setup)
        guard chooses || managed else { return nil }
        let menu = MenuFlyout()
        let runtime = runtime, root = root
        if chooses {
            let chosen = setup.prefersManaged(provider)
            // Noodle's copy runs without being chosen only when the person has no installation of their own.
            let ownFound = !managed || chosen
            func choose(_ managed: Bool) {
                setup.setPrefersManaged(managed, provider, runtime: runtime.coordinator) { runtime.restartBots(on: provider) }
            }
            func choice(_ title: String, checked: Bool, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) {
                let item = RadioMenuFlyoutItem()
                item.text = title
                item.groupName = "Installation"
                item.isChecked = checked
                item.isEnabled = enabled
                item.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
                menu.items.append(item)
            }
            choice(ownFound ? "Your Own" : "Your Own (None Found)", checked: !managed, enabled: ownFound) { if managed { choose(false) } }
            // Chosen while it already runs, it stays once the person installs their own.
            choice("Managed by Noodle", checked: managed) { if !managed || !chosen { choose(true) } }
        }
        if managed {
            if chooses { menu.items.append(MenuFlyoutSeparator()) }
            let remove = MenuFlyoutItem()
            remove.text = "Remove"
            remove.click.addHandler { _, _ in
                MainActor.assumeIsolated {
                    Task { @MainActor in
                        let confirm = Dialog.load("""
                        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                                       Style="{StaticResource DefaultContentDialogStyle}" Title="Remove \(provider.displayName)?"
                                       PrimaryButtonText="Remove" CloseButtonText="Cancel" DefaultButton="Close">
                          <TextBlock TextWrapping="Wrap"
                                     Text="Bots that use \(provider.displayName) stop working until it is installed again. Your sign-in is kept."/>
                        </ContentDialog>
                        """, over: root)
                        guard await Dialog.show(confirm) == .primary else { return }
                        runtime.removeHarness(provider)
                    }
                }
            }
            menu.items.append(remove)
        }
        let button = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" AutomationProperties.Name="More options for \(provider.displayName)"
                ToolTipService.ToolTip="More">
          <FontIcon Glyph="&#xE712;" FontSize="16"/>
        </Button>
        """) as! Button
        button.flyout = menu
        button.isEnabled = setup.activity[provider] == nil
        return button
    }

    /// A button, in the accent colour for the one a card or page is for.
    static func button(_ title: String, accent: Bool = false) -> Button {
        let button = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"\(accent ? #" Style="{StaticResource AccentButtonStyle}""# : "")/>
        """) as! Button
        button.content = title
        return button
    }

    private func status(_ provider: HarnessProvider, _ installation: HarnessInstallation, _ setup: HarnessSetupController) -> String {
        if let activity = setup.activity[provider] {
            // Claude Code signs in in the browser it opens, with no code to show here.
            return runtime.harnessLogins[provider]?.browserSignIn != nil ? "Finish signing in with your browser" : activity
        }
        if setup.checking.contains(provider) { return "Checking…" }
        guard installation.isAvailable else { return "Not installed" }
        switch setup.authentication[provider] {
        case .authenticated: return setup.accounts[provider].map { "Signed in as \($0)" } ?? "Signed in"
        case .unauthenticated: return "Not signed in"
        default: return "Installed"
        }
    }
}

/// Harnesses on This PC in a dialog, from Sign in… where a conversation says its bots wait for a sign-in. A sign-in
/// that works retries them.
@MainActor enum LocalHarnessSettings {
    /// Set while it is open, so asking again, as from two windows, opens it once.
    private static var isOpen = false

    static func show(for runtime: LocalRuntime, over root: UIElement) async {
        guard !isOpen else { return }
        isOpen = true
        defer { isOpen = false }
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="Harnesses on This PC" CloseButtonText="Done"/>
        """, over: root)
        let cards = HarnessCards(runtime: runtime)
        // The profiles bots wait to be signed in to follow the harnesses' own logins.
        let content = StackPanel(), waiting = runtime.installedHarnesses.map { HarnessProfileRows(runtime: runtime, provider: $0, onlyWaiting: true) }
        content.spacing = 8
        content.children.append(cards.root)
        for rows in waiting { content.children.append(rows.root) }
        dialog.content = content
        Task { @MainActor in await runtime.checkHarnesses() }
        _ = await Dialog.show(dialog)
        withExtendedLifetime((cards, waiting)) {}
    }
}

// MARK: Windows's side of the shared harness setup

/// A harness's default login on this PC, or a named profile's: the harness's own sign-in, run as the Agent Host runs it on a Mac, and the
/// login read as every host reads it.
@MainActor @Observable final class LocalHarnessLogin: HarnessSetupProviding, HarnessProfileAccount {
    private let provider: HarnessProvider
    let installationGuide: HarnessInstallationGuide
    private let profiles: HarnessProfileStore
    /// The named profile it is; nil for the default login.
    private let named: Foundation.UUID?
    private(set) var browserSignIn: Foundation.UUID?
    @ObservationIgnored var onAccount: (@MainActor (String) -> Void)?

    init(_ harness: WindowsHarness, profiles: HarnessProfileStore, named: Foundation.UUID? = nil) {
        self.named = named
        provider = harness.provider
        installationGuide = harness.guide
        self.profiles = profiles
    }

    private func login() throws -> (profile: HarnessProfile, environment: [String: String]) {
        let profile = try named.map { try profiles.validated($0, for: provider) } ?? profiles.defaultProfile(provider)
        // The person's own environment, pointed at the login: the browser a sign-in opens is theirs.
        return (profile, profiles.environment(profile, over: ProcessInfo.processInfo.environment))
    }

    /// What the card says when a harness signed in but its login is not where bots' copies come from.
    static func loginNotFound(_ provider: HarnessProvider) -> String {
        "\(provider.displayName) signed in, but Noodle can't find its login on this PC."
    }

    private func reading(for installation: HarnessInstallation) async throws -> HarnessLoginReading {
        let login = try login()
        return await HarnessLoginReading.read(provider, loginHome: profiles.loginHome(login.profile),
                                              storageRoot: profiles.directory.deletingLastPathComponent(),
                                              program: installation.executablePath, environment: login.environment)
    }

    func status(for installation: HarnessInstallation) async throws -> HarnessAuthenticationStatus {
        try status(from: try await reading(for: installation))
    }

    private func status(from reading: HarnessLoginReading) throws -> HarnessAuthenticationStatus {
        if let account = reading.account { onAccount?(account) }
        // Antigravity's models answer, but its login is not in the login's folder, where bots' copies come from.
        if reading.signedIn == true, reading.loginFile == false { throw HarnessSetupError(Self.loginNotFound(provider)) }
        guard let signedIn = reading.signedIn else {
            throw HarnessSetupError("\(provider.displayName) did not say whether you are signed in.")
        }
        return signedIn ? .authenticated : .unauthenticated
    }

    func signIn(for installation: HarnessInstallation,
                onChallenge: @escaping @MainActor (HarnessSignInChallenge) -> Void) async throws -> HarnessAuthenticationStatus {
        guard let program = installation.executablePath else { throw HarnessSetupError("Install the harness first.") }
        let login = try login()
        if provider == .devin {
            // Devin opens its page in the browser itself and answers over ACP once the person signed in there, as the
            // Mac's Agent Host signs it in.
            let signIn = DevinSignIn(executable: URL(fileURLWithPath: program), environment: login.environment)
            let ran: Result<Void, any Error> = await withTaskCancellationHandler {
                await withCheckedContinuation { answer in Thread { answer.resume(returning: Result { try signIn.run() }) }.start() }
            } onCancel: { signIn.cancel() }
            try Task.checkCancellation()
            try ran.get()
            // Signed in, but not into the login's own folder, where bots' copies come from.
            let reading = try await reading(for: installation)
            if reading.loginFile == false { throw HarnessSetupError(Self.loginNotFound(provider)) }
            return try status(from: reading)
        }
        if provider == .antigravity {
            // Antigravity signs in only from its own prompt, so it opens in a window of its own, on the login, as the Mac
            // opens it in Terminal; the card checks again once that window closes.
            let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
            _ = try await HarnessCommand.run(URL(fileURLWithPath: system + #"\System32\cmd.exe"#), ["/c", "start", "", "/wait", program],
                                             environment: login.environment)
            return try await status(for: installation)
        }
        // Also keeps Codex's login in its file, where bots' copies come from.
        let arguments = try HarnessProfileSignIn.arguments(for: provider, account: profiles.accountHome(login.profile))
        if provider == .codex {
            return try await CodexSetupProvider(codexHome: profiles.accountHome(login.profile), environment: login.environment)
                .signIn(for: installation, onChallenge: onChallenge)
        }
        if HarnessProfileLogin.arguments(provider) != nil {
            // A code to enter on the vendor's page, shown on the card as soon as the harness prints it, as the Mac's
            // Agent Host shows it. The harness ends once the person has entered it there.
            var shown = false
            let ran = try await HarnessCommand.run(URL(fileURLWithPath: program), arguments, environment: login.environment) { [provider] text in
                guard !shown, let challenge = HarnessProfileLogin.challenge(provider: provider, text: text) else { return }
                shown = true
                onChallenge(challenge)
            }
            guard ran.status == 0 else { throw HarnessSetupError("\(provider.displayName) sign-in did not complete.") }
            return try await status(for: installation)
        }
        // Claude Code opens the browser and ends once the person has signed in there.
        try Task.checkCancellation()
        let attempt = Foundation.UUID()
        browserSignIn = attempt
        // A cancelled command can finish after the next attempt starts.
        defer { if browserSignIn == attempt { browserSignIn = nil } }
        let ran = try await HarnessCommand.run(URL(fileURLWithPath: program), arguments, environment: login.environment)
        guard ran.status == 0 else { throw HarnessSetupError("\(provider.displayName) sign-in did not complete.") }
        return try await status(for: installation)
    }
}

/// A harness this PC runs: where its vendor's installer for Windows puts it, and that installer. A harness Noodle runs on
/// Windows, as `HarnessProvider.systems` says, has one of these.
struct WindowsHarness {
    let provider: HarnessProvider
    let program: String
    /// The folder its installer puts it in: an environment variable's folder, and the path under it.
    let folder: (variable: String, path: String)
    /// Its vendor's own installer for Windows, where it has one: Noodle runs no other.
    let installer: URL?
    let vendor: String
    let guide: HarnessInstallationGuide

    @MainActor init?(_ provider: HarnessProvider) {
        let row: (program: String, variable: String, path: String, installer: String?, vendor: String, guide: HarnessInstallationGuide)
        switch provider {
        case .claudeCode:
            row = ("claude.exe", "USERPROFILE", ".local/bin", "https://claude.ai/install.ps1", "Anthropic", ClaudeCodeSetupProvider.installationGuide)
        case .codex:
            row = ("codex.exe", "LOCALAPPDATA", "Programs/OpenAI/Codex/bin", "https://chatgpt.com/codex/install.ps1", "OpenAI",
                   CodexSetupProvider(codexHome: HarnessStorage.codexHome).installationGuide)
        case .muse:
            // Run as the native muse-bin-<version>.exe its installer keeps beside a launcher that updates itself.
            row = ("muse.exe", "LOCALAPPDATA", "Programs/muse", "https://dev.meta.ai/install.ps1", "Meta", MuseSetupProvider.installationGuide)
        case .grokBuild:
            row = ("grok.exe", "USERPROFILE", ".grok/bin", "https://x.ai/cli/install.ps1", "xAI", GrokSetupProvider.installationGuide)
        case .antigravity:
            row = ("agy.exe", "LOCALAPPDATA", "agy/bin", "https://antigravity.google/cli/install.ps1", "Google",
                   AntigravitySetupProvider.installationGuide)
        // GitHub's MSI, as winget installs it, puts it here; GitHub has no installer script for Windows.
        case .copilot:
            row = ("copilot.exe", "LOCALAPPDATA", "GitHubCopilotCLI", nil, "GitHub", CopilotSetupProvider.installationGuide)
        case .devin:
            row = ("devin.exe", "LOCALAPPDATA", "devin/cli/bin", "https://cli.devin.ai/install.ps1", "Cognition", DevinSetupProvider.installationGuide)
        case .fx, .openCode, .apple: return nil
        }
        self.provider = provider
        program = row.program
        folder = (row.variable, row.path)
        installer = row.installer.flatMap(URL.init(string:))
        vendor = row.vendor
        guide = row.guide
    }
}

/// Installs, updates and removes the copy of a harness Noodle keeps, downloaded from its vendor and checked with
/// Authenticode, as the Mac does. Install Manually… instead runs the harness's vendor's own installer for Windows in
/// PowerShell without a window, for the person only and never as administrator: what it installs is the person's, as one
/// they installed themselves, and it counts as installed only once it answers its version. The person's own installation
/// is updated the vendor's way, as the Mac's update instructions say, the same way and as hidden.
@MainActor final class LocalHarnessInstaller: HarnessInstalling {
    /// What Install Manually…, or Update for a harness installed at `path`, runs, as the person is shown it first.
    static func command(_ provider: HarnessProvider, installedAt path: String?) -> String? {
        if let path { return HarnessVersionPolicy.updateGuide(for: HarnessInstallation(provider: provider, executablePath: path)).command }
        return LocalRuntime.harnesses.first { $0.provider == provider }?.installer.map { "irm \($0.absoluteString) | iex" }
    }

    typealias Run = @MainActor (_ program: URL, _ arguments: [String], _ environment: [String: String], _ command: String?)
        async throws -> (status: Int32, output: String)

    /// The copy Noodle keeps.
    private let managed: any HarnessInstalling
    /// The harnesses whose next install runs their vendor's own way, as Install Manually… and Update for the person's
    /// own installation ask, instead of the copy Noodle keeps.
    var byVendor: Set<HarnessProvider> = []
    /// Looks for the harnesses again once one is installed, answering where the person's own now are.
    private let rescan: @MainActor () -> [HarnessProvider: String]
    /// Holds the harness's bots for an update of the person's own installation, answering what starts them again, or
    /// throws why the update cannot run now.
    private let pauseBots: @MainActor (HarnessProvider) async throws -> @MainActor () -> Void
    private let elevated: Bool
    private let run: Run

    /// `run` runs the command in PowerShell, as HarnessCommand does unless a test stands in for it.
    init(managed: any HarnessInstalling, rescan: @escaping @MainActor () -> [HarnessProvider: String],
         pauseBots: @escaping @MainActor (HarnessProvider) async throws -> @MainActor () -> Void = { _ in {} },
         elevated: Bool = LocalHarnessInstaller.isElevated, run: Run? = nil) {
        self.managed = managed
        self.rescan = rescan
        self.pauseBots = pauseBots
        self.elevated = elevated
        self.run = run ?? { try await HarnessCommand.run($0, $1, environment: $2, installerCommand: $3) }
    }

    func manages(_ installation: HarnessInstallation) -> Bool { managed.manages(installation) }
    func remove(_ provider: HarnessProvider) async throws { try await managed.remove(provider) }
    func versions(_ provider: HarnessProvider) -> [String] { managed.versions(provider) }
    func remove(_ provider: HarnessProvider, version: String) async throws { try await managed.remove(provider, version: version) }
    func isPreferred(_ provider: HarnessProvider) -> Bool { managed.isPreferred(provider) }
    func setPreferred(_ preferred: Bool, for provider: HarnessProvider) throws { try managed.setPreferred(preferred, for: provider) }

    func install(_ provider: HarnessProvider, progress: @escaping @MainActor (HarnessDownloadProgress) -> Void) async throws {
        guard byVendor.remove(provider) != nil else { return try await managed.install(provider, progress: progress) }
        try await installByVendor(provider, progress: progress)
    }

    /// Runs the vendor's installer, or its update of the person's own installation.
    func installByVendor(_ provider: HarnessProvider, progress: @escaping @MainActor (HarnessDownloadProgress) -> Void) async throws {
        let installed = rescan()[provider]
        guard let command = Self.command(provider, installedAt: installed) else {
            throw HarnessSetupError("Noodle cannot install \(provider.displayName) on Windows.")
        }
        guard !elevated else {
            throw HarnessSetupError("Noodle is running as administrator, and \(installed == nil ? "installs" : "updates") \(provider.displayName) only for you. Open Noodle normally and try again.")
        }
        progress(HarnessDownloadProgress(phase: .installing, completedBytes: 0, totalBytes: 0))
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let powerShell = URL(fileURLWithPath: system + #"\System32\WindowsPowerShell\v1.0\powershell.exe"#)
        var environment = ProcessInfo.processInfo.environment
        // Codex's installer asks nothing then.
        environment["CODEX_NON_INTERACTIVE"] = "1"
        if let installed {
            // The harness's own command, as `claude update`, is found where the harness is, even off the PATH.
            let key = environment.keys.first { $0.uppercased() == "PATH" } ?? "PATH"
            let folder = installed[..<(installed.lastIndex { $0 == "\\" || $0 == "/" } ?? installed.startIndex)]
            environment[key] = String(folder) + ";" + (environment[key] ?? "")
        }
        // Windows replaces no program while it runs: the bots running this one are held until the update has ended.
        var resume: @MainActor () -> Void = {}
        if installed != nil { resume = try await pauseBots(provider) }
        defer { resume() }
        let ran = try await run(powerShell, ["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command"],
                                environment, command)
        // Before returning, so the controller's own check once this ends finds the new harness and reads its sign-in:
        // the cards update by themselves, with no Check Again.
        let found = rescan()
        guard ran.status == 0 else {
            if Self.asksForAdministrator(ran.output) {
                throw HarnessSetupError(installed == nil
                    ? "\(provider.displayName)’s installer wants administrator rights, so Noodle stopped it. Install it yourself with the Installation Guide."
                    : "\(provider.displayName)’s update wants administrator rights, so Noodle stopped it.")
            }
            let said = ran.output.split(whereSeparator: \.isNewline).suffix(3).joined(separator: " ")
            throw HarnessSetupError("\(provider.displayName) was not \(installed == nil ? "installed" : "updated"). \(said)")
        }
        guard let program = found[provider] else {
            throw HarnessSetupError("\(provider.displayName)’s installer finished, but Noodle cannot find \(provider.displayName).")
        }
        // An update is checked as every harness is once it changes: the card's version line says how it went.
        guard installed == nil else { return }
        // The same version probe the Mac makes, off the main thread as it waits for the harness.
        let probing = environment
        let report = await Task.detached {
            try? HarnessVersionInspection.inspect(provider: provider, executable: URL(fileURLWithPath: program), environment: probing)
        }.value
        guard report?.installedVersion != nil else {
            throw HarnessSetupError("\(provider.displayName) was installed but does not run. \(report?.checkError ?? "")")
        }
    }

    /// An installer saying it needs to run as administrator, or failing as it was not.
    private static func asksForAdministrator(_ output: String) -> Bool {
        let said = output.lowercased()
        return ["administrator", "elevat", "access is denied", "unauthorizedaccess"].contains { said.contains($0) }
    }

    /// Whether Noodle itself runs as administrator, when an installer it starts would too.
    nonisolated static var isElevated: Bool {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return false }
        defer { CloseHandle(token) }
        var elevation = TOKEN_ELEVATION(), size = DWORD(0)
        guard GetTokenInformation(token, TokenElevation, &elevation, DWORD(MemoryLayout<TOKEN_ELEVATION>.size), &size) else { return false }
        return elevation.TokenIsElevated != 0
    }
}

/// Runs a harness command, such as its sign-in or its installer, to its end; cancelling stops it. `printed` is given all
/// it has printed so far, up to 16 KB, each time it prints more, on the main thread.
enum HarnessCommand {
    @MainActor static func run(_ program: URL, _ arguments: [String], environment: [String: String], installerCommand: String? = nil,
                    printed: (@MainActor (String) -> Void)? = nil) async throws -> (status: Int32, output: String) {
        let process = Process(), output = Pipe()
        process.executableURL = program
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        // PowerShell waits for this line before it can launch any children. A browser opened by
        // a sign-in must stay independent of the installer job.
        let gate = installerCommand.map { command in
            process.arguments = arguments + ["if ([Console]::ReadLine() -ne 'run') { exit 1 }; " + command]
            return Pipe()
        }
        if let gate { process.standardInput = gate } else { process.standardInput = FileHandle.nullDevice }
        process.standardOutput = output
        process.standardError = output
        let running = UncheckedProcess(process)
        try Task.checkCancellation()
        try process.run()
        let job: ProcessTree?
        do {
            job = gate != nil ? try ProcessTree(process) : nil
        } catch {
            try? gate?.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            throw error
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if let gate {
                defer { try? gate.fileHandleForWriting.close() }
                try gate.fileHandleForWriting.write(contentsOf: Data("run\r\n".utf8))
            }
            let result: (Int32, String) = await withCheckedContinuation { continuation in
                // Read before waiting: an answer larger than the pipe holds would otherwise keep it from ending.
                Thread {
                    var data = Data()
                    while true {
                        let more = output.fileHandleForReading.availableData
                        if more.isEmpty { break }
                        data.append(more)
                        if let printed {
                            let text = String(decoding: data.prefix(16_384), as: UTF8.self)
                            DispatchQueue.main.async { MainActor.assumeIsolated { printed(text) } }
                        }
                    }
                    running.process.waitUntilExit()
                    continuation.resume(returning: (running.process.terminationStatus, String(decoding: data, as: UTF8.self)))
                }.start()
            }
            try Task.checkCancellation()
            return result
        } onCancel: {
            if let job { job.end() }
            else if running.process.isRunning { running.process.terminate() }
        }
    }

    private final class UncheckedProcess: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }
    }
}
