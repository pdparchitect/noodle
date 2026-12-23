import Foundation
import NoodleCore
import NoodleHarnessExecution
import NoodleRuntime
import Observation
import WinSDK
import WinUI

/// Harnesses on This PC, as cards: whether each is installed and signed in, with Install, Sign In, Sign Out and Cancel,
/// and what an install or a sign-in is doing while it runs. The shared HarnessSetupController does the work; the cards
/// draw it again whenever it changes. Shown in Settings, on the welcome page and from Sign in… over a conversation.
@MainActor final class HarnessCards {
    let root: StackPanel
    private let runtime: LocalRuntime
    private let cards: StackPanel
    /// Check Again, with a ring while a check runs, as the Mac's Harness settings end.
    private let footer: StackPanel

    /// `bar` holds Check Again where a page pins it under its scrolling cards; without one it follows the cards.
    init(runtime: LocalRuntime, footerIn bar: Grid? = nil) {
        self.runtime = runtime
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
        if let bar { bar.children.append(footer) } else { root.children.append(footer) }
        Xaml.onClick(footer, "Check") { [runtime] _, _ in
            MainActor.assumeIsolated { Task { @MainActor in await runtime.checkHarnesses() } }
        }
        draw()
    }

    private func draw() {
        let setup = runtime.harnessSetup
        withObservationTracking {
            cards.children.clear()
            for provider in LocalRuntime.offeredHarnesses { cards.children.append(card(provider, setup)) }
            let checking = !setup.checking.isEmpty
            (Xaml.find(footer, "Checking") as Grid).visibility = checking ? .visible : .collapsed
            (Xaml.find(footer, "Check") as Button).isEnabled = !checking
        } onChange: { [weak self] in
            Task { @MainActor in self?.draw() }
        }
    }

    private func card(_ provider: HarnessProvider, _ setup: HarnessSetupController) -> Grid {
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
            <TextBlock x:Name="Code" Visibility="Collapsed" IsTextSelectionEnabled="True" FontFamily="Consolas" FontSize="16"/>
            <TextBlock x:Name="Problem" Visibility="Collapsed" TextWrapping="Wrap" IsTextSelectionEnabled="True"
                       Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
            <StackPanel x:Name="Links" Orientation="Horizontal" Spacing="16"/>
          </StackPanel>
          <StackPanel x:Name="Actions" Grid.Column="2" Margin="12,0,0,0" Orientation="Horizontal" Spacing="8" VerticalAlignment="Center"/>
        </Grid>
        """) as! Grid
        (Xaml.find(card, "Name") as TextBlock).text = provider.displayName
        let installation = setup.snapshots[provider]?.installation ?? runtime.installation(provider)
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
            if setup.canInstall(provider), let command = LocalHarnessInstaller.command(provider) {
                add("Install", accent: true) { [runtime, root] in
                    Task { @MainActor in
                        // The exact command, before anything runs.
                        let vendor = provider == .codex ? "OpenAI" : "Anthropic"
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
                        runtime.installHarness(provider)
                    }
                }
            }
        } else if setup.authentication[provider] == .authenticated {
            add("Sign Out") { setup.signOut(installation) }
        } else {
            add("Sign In", accent: true) { setup.signIn(installation) }
        }
        return card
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
        dialog.content = cards.root
        Task { @MainActor in await runtime.checkHarnesses() }
        _ = await Dialog.show(dialog)
        withExtendedLifetime(cards) {}
    }
}

/// Account setup and joining a Hub are two ways to start. Creation stays in the sidebar.
@MainActor final class LocalHarnessPage {
    let root: ScrollViewer
    private let cards: HarnessCards

    init(runtime: LocalRuntime, joinHub: @escaping @MainActor () -> Void) {
        root = Xaml.page("""
            <TextBlock Text="Welcome to Noodle" Style="{StaticResource TitleTextBlockStyle}" TextWrapping="Wrap"/>
            <TextBlock Text="Sign in to run bots on this PC, or join a Hub with an invitation." TextWrapping="Wrap"/>
            <Button x:Name="JoinHub" Content="Join Hub…"/>
            <TextBlock Text="On this PC" Style="{StaticResource SubtitleTextBlockStyle}" Margin="0,12,0,0"/>
        """, spacing: 12)
        let join: Button = Xaml.find(root, "JoinHub")
        join.click.addHandler { _, _ in MainActor.assumeIsolated { joinHub() } }
        cards = HarnessCards(runtime: runtime)
        let content: StackPanel = Xaml.find(root, "Content")
        content.children.append(cards.root)
    }
}

// MARK: Windows's side of the shared harness setup

/// A harness's default login on this PC: the harness's own sign-in, run as the Agent Host runs it on a Mac, and the
/// login read as every host reads it.
@MainActor @Observable final class LocalHarnessLogin: HarnessSetupProviding, HarnessAccountNaming {
    private let provider: HarnessProvider
    private let profiles: HarnessProfileStore
    private(set) var browserSignIn: Foundation.UUID?
    @ObservationIgnored var onAccount: (@MainActor (String) -> Void)?

    init(_ provider: HarnessProvider, profiles: HarnessProfileStore) {
        self.provider = provider
        self.profiles = profiles
    }

    var installationGuide: HarnessInstallationGuide {
        provider == .codex ? CodexSetupProvider(codexHome: HarnessStorage.codexHome).installationGuide : ClaudeCodeSetupProvider.installationGuide
    }

    private func login() throws -> (profile: HarnessProfile, environment: [String: String]) {
        let profile = try profiles.defaultProfile(provider)
        // The person's own environment, pointed at the login: the browser a sign-in opens is theirs.
        return (profile, profiles.environment(profile, over: ProcessInfo.processInfo.environment))
    }

    func status(for installation: HarnessInstallation) async throws -> HarnessAuthenticationStatus {
        let login = try login()
        let reading = await HarnessLoginReading.read(provider, loginHome: profiles.loginHome(login.profile),
                                                     storageRoot: profiles.directory.deletingLastPathComponent(),
                                                     program: installation.executablePath, environment: login.environment)
        if let account = reading.account { onAccount?(account) }
        guard let signedIn = reading.signedIn else {
            throw HarnessSetupError("\(provider.displayName) did not say whether you are signed in.")
        }
        return signedIn ? .authenticated : .unauthenticated
    }

    func signIn(for installation: HarnessInstallation,
                onChallenge: @escaping @MainActor (HarnessSignInChallenge) -> Void) async throws -> HarnessAuthenticationStatus {
        guard let program = installation.executablePath else { throw HarnessSetupError("Install the harness first.") }
        let login = try login()
        // Also keeps Codex's login in its file, where bots' copies come from.
        let arguments = try HarnessProfileSignIn.arguments(for: provider, account: profiles.accountHome(login.profile))
        if provider == .codex {
            return try await CodexSetupProvider(codexHome: profiles.accountHome(login.profile), environment: login.environment)
                .signIn(for: installation, onChallenge: onChallenge)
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

/// Installs a harness by running its vendor's own installer for Windows in PowerShell without a window, for the person
/// only and never as administrator. What it installs is the person's, as one they installed themselves, and it counts as
/// installed only once it answers its version.
// While Windows is Alpha. Before it leaves Alpha this becomes a managed download checked with Authenticode, as the Mac's
// is checked: https://github.com/pdparchitect/noodle/issues/606
@MainActor final class LocalHarnessInstaller: HarnessInstalling {
    /// Each vendor's own installer for Windows, fixed here: Noodle runs no other.
    private static let scripts: [HarnessProvider: URL] = [
        .claudeCode: URL(string: "https://claude.ai/install.ps1")!,
        .codex: URL(string: "https://chatgpt.com/codex/install.ps1")!,
    ]

    /// What Install runs, as the person is shown it first.
    static func command(_ provider: HarnessProvider) -> String? {
        scripts[provider].map { "irm \($0.absoluteString) | iex" }
    }

    /// Looks for the harnesses again once one is installed, answering where each now is.
    private let rescan: @MainActor () -> [HarnessProvider: String]

    init(rescan: @escaping @MainActor () -> [HarnessProvider: String]) { self.rescan = rescan }

    func manages(_ installation: HarnessInstallation) -> Bool { false }
    func remove(_ provider: HarnessProvider) throws {}
    func versions(_ provider: HarnessProvider) -> [String] { [] }
    func remove(_ provider: HarnessProvider, version: String) throws {}

    func install(_ provider: HarnessProvider, progress: @escaping @MainActor (HarnessDownloadProgress) -> Void) async throws {
        guard let command = Self.command(provider) else { throw HarnessSetupError("Noodle cannot install \(provider.displayName) on Windows.") }
        guard !Self.isElevated else {
            throw HarnessSetupError("Noodle is running as administrator, and installs \(provider.displayName) only for you. Open Noodle normally and try again.")
        }
        progress(HarnessDownloadProgress(phase: .installing, completedBytes: 0, totalBytes: 0))
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let powerShell = URL(fileURLWithPath: system + #"\System32\WindowsPowerShell\v1.0\powershell.exe"#)
        var environment = ProcessInfo.processInfo.environment
        // Codex's installer asks nothing then.
        environment["CODEX_NON_INTERACTIVE"] = "1"
        let ran = try await HarnessCommand.run(powerShell, ["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                                                            "-Command"],
                                               environment: environment, installerCommand: command)
        // Before returning, so the controller's own check once this ends finds the new harness and reads its sign-in:
        // the cards update by themselves, with no Check Again.
        let found = rescan()
        guard ran.status == 0 else {
            if Self.asksForAdministrator(ran.output) {
                throw HarnessSetupError("\(provider.displayName)’s installer wants administrator rights, so Noodle stopped it. Install it yourself with the Installation Guide.")
            }
            let said = ran.output.split(whereSeparator: \.isNewline).suffix(3).joined(separator: " ")
            throw HarnessSetupError("\(provider.displayName) was not installed. \(said)")
        }
        guard let program = found[provider] else {
            throw HarnessSetupError("\(provider.displayName)’s installer finished, but Noodle cannot find \(provider.displayName).")
        }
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
    private static var isElevated: Bool {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return false }
        defer { CloseHandle(token) }
        var elevation = TOKEN_ELEVATION(), size = DWORD(0)
        guard GetTokenInformation(token, TokenElevation, &elevation, DWORD(MemoryLayout<TOKEN_ELEVATION>.size), &size) else { return false }
        return elevation.TokenIsElevated != 0
    }
}

/// Runs a harness command, such as its sign-in or its installer, to its end; cancelling stops it.
enum HarnessCommand {
    static func run(_ program: URL, _ arguments: [String], environment: [String: String], installerCommand: String? = nil) async throws -> (status: Int32, output: String) {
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
        let job: InstallerJob?
        do {
            job = gate != nil ? try InstallerJob(process) : nil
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
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    running.process.waitUntilExit()
                    continuation.resume(returning: (running.process.terminationStatus, String(decoding: data, as: UTF8.self)))
                }.start()
            }
            try Task.checkCancellation()
            return result
        } onCancel: {
            if let job { job.stop() }
            else if running.process.isRunning { running.process.terminate() }
        }
    }

    private final class InstallerJob: @unchecked Sendable {
        let handle: HANDLE

        init(_ process: Process) throws {
            guard let job = CreateJobObjectW(nil, nil) else { throw HarnessSetupError("Could not create the installer job.") }
            handle = job
            var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
            limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
            guard SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size)),
                  let child = OpenProcess(DWORD(PROCESS_SET_QUOTA | PROCESS_TERMINATE), false, DWORD(bitPattern: process.processIdentifier))
            else { throw HarnessSetupError("Could not prepare the installer job.") }
            defer { CloseHandle(child) }
            guard AssignProcessToJobObject(job, child) else { throw HarnessSetupError("Could not start the installer job.") }
        }

        func stop() { TerminateJobObject(handle, 1) }
        deinit { CloseHandle(handle) }
    }

    private final class UncheckedProcess: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }
    }
}
