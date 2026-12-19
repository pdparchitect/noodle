import AppKit
import SwiftUI
import NoodleCore
import NoodleSettingsUI
import NoodleRuntime

public struct HarnessesSettingsView: View {
    let store: any BotSettingsHost
    let setup: HarnessSetupController
    @State private var showRefreshProgress = false
    @State private var choosesHarnesses = false

    public init(store: any BotSettingsHost, setup: HarnessSetupController) {
        self.store = store
        self.setup = setup
    }

    private var isRefreshing: Bool {
        setup.refreshingAll || store.runtime.isRefreshingInstallations || !setup.checking.isEmpty || setup.checkingVersions
    }

    private var installations: [HarnessInstallation] {
        setup.displayedInstallations.filter { store.runtime.harnesses.isOn($0.provider) }
    }

    public var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if installations.isEmpty {
                        Text("No harnesses turned on").foregroundStyle(.secondary)
                    }
                    ForEach(installations) { installation in
                        HarnessInstallationRow(store: store, installation: installation,
                            liveInstallation: store.runtime.installations.first { $0.provider == installation.provider },
                            isRefreshing: isRefreshing, setup: setup) {
                            Task {
                                await store.runtime.checkExternalInstallation(installation.provider)
                                guard !store.runtime.isRefreshingInstallations else { return }
                                await setup.refresh(store.runtime.installations, discoveryErrors: store.runtime.installationErrors)
                                await setup.refreshVersions(store.runtime.installations, forceLatest: true)
                            }
                        }
                    }
                }
                HarnessFallbackSection(store: store)
                if installations.contains(where: setup.isManaged) {
                    Section {
                        @Bindable var setup = setup
                        Toggle("Update harnesses installed by Noodle automatically", isOn: $setup.automaticUpdates)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button("Choose Harnesses…") { choosesHarnesses = true }
                Spacer()
                ProgressView()
                    .controlSize(.small)
                    .opacity(showRefreshProgress ? 1 : 0)
                    .accessibilityLabel("Checking for harnesses")
                    .accessibilityHidden(!showRefreshProgress)
                Button("Check Again") {
                    Task { await refresh(forceLatest: true) }
                }
                .disabled(isRefreshing)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .task { await refresh() }
        .sheet(isPresented: $choosesHarnesses, onDismiss: { Task { await refresh() } }) {
            HarnessSelectionView(runtime: store.runtime).noodleSheetSizing()
        }
        .task(id: isRefreshing) {
            showRefreshProgress = false
            guard isRefreshing else { return }
            // Quick background checks should not flash a spinner or replace status.
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            showRefreshProgress = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        .onDisappear { setup.cancelAll() }
    }

    private func refresh(forceLatest: Bool = false) async {
        await setup.refreshAll(store.runtime, forceLatest: forceLatest)
    }

}

public struct HarnessInstallationRow: View {
    let store: any BotSettingsHost
    let installation: HarnessInstallation
    let liveInstallation: HarnessInstallation?
    let isRefreshing: Bool
    let setup: HarnessSetupController
    let install: () -> Void
    @State private var showsInstallationGuide = false
    @State private var hasCheckedInstallation = false
    @State private var terminalError: String?
    @State private var showsUpdateGuide = false
    @State private var showsExperimentalInfo = false
    @State private var showsLocalModels = false
    @State private var showsRemoteModels = false
    @State private var showsProfiles = false
    @State private var confirmsRemoval = false
    @State private var kickRequest: AgentKickRequest?
    @State private var newSessionAgent: AgentRecord?
    @State private var showsAgentIssues = false
    @State private var confirmsSignOut = false
    @State private var setsUpBedrock = false
    @State private var signsInToOpenCode = false
    @State private var bedrockError: String?
    @State private var fxTeams = FxTeams()
    @Environment(\.openURL) private var openURL

    private var id: HarnessProvider { installation.provider }

    /// Bots in trouble on the harness they run on: a bot on a fallback counts where it moved
    /// to, not on its own harness, whose login may be fine.
    private var affectedAgents: [AgentRecord] {
        store.agents.filter {
            (store.runtime.runningHarness(for: $0.id) ?? HarnessProvider(rawValue: $0.harnessIdentifier ?? "")) == id
                && store.runtime.snapshot(for: $0.id).canKick
        }
    }

    private var hasFailedAgents: Bool {
        affectedAgents.contains { store.runtime.snapshot(for: $0.id).phase == .failed }
    }

    /// The account check only reads the saved login, so a login the vendor refused still
    /// checks as signed in. Bots running on a profile sign in there instead.
    private var hasAgentsWaitingForSignIn: Bool {
        affectedAgents.contains {
            store.runtime.snapshot(for: $0.id).failure == .authenticationRequired
                && store.runtime.runningProfile(for: $0, repository: store.repository) == nil
        }
    }

    private var hasReconnectingAgents: Bool {
        affectedAgents.contains { store.runtime.snapshot(for: $0.id).reconnectingSince != nil }
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 12) {
            HarnessProviderIcon(provider: installation.provider)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .padding(2)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(installation.provider.displayName)
                        .fontWeight(.semibold)
                    if id.isExperimental {
                        Button("Experimental") { showsExperimentalInfo.toggle() }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("Why is this harness experimental?")
                            .popover(isPresented: $showsExperimentalInfo) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Experimental")
                                        .font(.headline)
                                    Text("Apple’s on-device model can respond slowly, miss details from earlier messages, or fail to complete tool tasks. This harness is still being tested.")
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(20)
                                .frame(width: 360, alignment: .leading)
                            }
                    }
                    Spacer()
                    statusLabel
                    if id.supportsProfiles {
                        Menu {
                            if choosesInstallation {
                                installationMenu
                                Divider()
                            }
                            HarnessAuthenticationMenu(provider: id, usesBedrock: defaultBedrock != nil,
                                                      useVendor: { useBedrock(nil) }, setUpBedrock: { setsUpBedrock = true })
                            HarnessUsageRetryToggle(harnesses: store.runtime.harnesses,
                                target: HarnessFallbackTarget(provider: id))
                            if let path = liveInstallation?.executablePath {
                                Divider()
                                FxTeamMenu(teams: fxTeams.teams[defaultLogin.id] ?? [], busy: fxTeams.busy.contains(defaultLogin.id)) { team in
                                    fxTeams.select(team, profile: defaultLogin.id, executablePath: path) { [store, defaultLogin] in
                                        store.restartAgents(signedInWith: defaultLogin)
                                        // The model list comes from the Default login, and the team's Token Pass.
                                        store.runtime.refreshCapabilities()
                                        Task { await setup.refresh([liveInstallation ?? installation]) }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("\(id.displayName) Default Profile Actions")
                    }
                }

                if installation.executablePath != nil {
                    if !installation.isAvailable { locationText }
                } else {
                    Text(setup.snapshots[id] == nil ? "Checking the installation…"
                         // Apple's harness ships inside Noodle, so there is nothing to install.
                         : id == .apple ? "Missing from this copy of Noodle. Reinstall Noodle."
                         : "Install the native harness to use it with Noodle.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if let error = setup.errors[id] ?? fxTeams.errors[defaultLogin.id] ?? bedrockError {
                    Text(error).font(.caption).foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if installation.isAvailable {
                    versionDetails
                }
                if installation.isAvailable, setup.authentication[id] == .authenticated,
                   SubscriptionUsage.isShown(store.runtime.subscriptionUsage.usage(id, profile: nil), for: id, at: Date()),
                   defaultBedrock == nil {
                    SubscriptionUsageView(usage: store.runtime.subscriptionUsage.usage(id, profile: nil))
                }
                if needsSignIn, setup.authentication[id] == .managedExternally {
                    Text("Could not determine the saved sign-in status.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                actionButtons
                if let command = setup.terminalSignIns[id] {
                    HarnessTerminalSignInView(command: command) {
                        Task { await setup.refresh([liveInstallation ?? installation]) }
                    }
                }
                if let challenge = setup.challenges[id] {
                    HarnessSignInChallengeView(challenge: challenge)
                } else if setup.activity[id] == nil {
                    if !installation.isAvailable && setup.snapshots[id] != nil && id != .apple {
                        if showsInstallationGuide, let guide = setup.installationGuide(for: id) {
                            Text(guide.instructions).font(.caption).foregroundStyle(.secondary)
                            if let command = guide.command {
                                HarnessCommandView(command: command)
                            }
                            HStack {
                                if guide.command != nil {
                                    Button("Open Terminal") { openTerminal() }
                                        .buttonStyle(.accentLink)
                                }
                                Link("Installation Guide", destination: guide.documentationURL)
                                Button("Check Installation") {
                                    hasCheckedInstallation = true
                                    install()
                                }
                                .buttonStyle(.accentLink)
                                .disabled(setup.checking.contains(id))
                            }
                            if hasCheckedInstallation {
                                Text("Not detected yet. Finish the installer in Terminal, then check again.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if let terminalError { Text(terminalError).font(.caption).foregroundStyle(.red) }
                        } else if setup.canInstall(id) {
                            HStack {
                                Button("Install") { setup.install(id, runtime: store.runtime) }
                                    .buttonStyle(.accentLink)
                                Button("Install Manually…") { showsInstallationGuide = true }
                                    .buttonStyle(.accentLink)
                            }
                        } else {
                            Button("Install…") { showsInstallationGuide = true }
                                .buttonStyle(.accentLink)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .task(id: readsFxTeams) {
            if readsFxTeams, let path = liveInstallation?.executablePath { await fxTeams.load(defaultLogin.id, executablePath: path) }
            else { fxTeams.forget(defaultLogin.id) }
        }
        .sheet(isPresented: $setsUpBedrock) {
            BedrockLoginSheet(profile: defaultLogin, current: defaultBedrock) { useBedrock($0) }
        }
        .sheet(isPresented: $signsInToOpenCode) {
            if let live = liveInstallation, let path = live.executablePath {
                OpenCodeSignInSheet(profile: defaultLogin.id, executablePath: path,
                                    signedIn: { Task { await setup.signedInElsewhere(live) } },
                                    useTerminal: { setup.signIn(live) })
            }
        }
        .modifier(AgentKickConfirmation(store: store, request: $kickRequest))
        .modifier(NewSessionConfirmation(store: store, agent: $newSessionAgent))
        .alert("Sign Out of \(id.displayName)?", isPresented: $confirmsSignOut) {
            Button("Sign Out", role: .destructive) {
                let login = HarnessProfileStore.defaultRecord(id)
                setup.signOut(liveInstallation ?? installation) { [store] in store.restartAgents(signedInWith: login) }
            }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text("Bots that use this sign-in pause until you sign in again. Your Terminal sign-in is kept.")
        }
    }

    private var defaultLogin: HarnessProfile { HarnessProfileStore.defaultRecord(id) }

    private var defaultBedrock: BedrockLogin? { store.harnessProfiles.defaultBedrock[id] }

    /// Bots on the Default login restart on the login it now uses.
    private func useBedrock(_ login: BedrockLogin?) {
        do { try store.harnessProfiles.setBedrock(login, for: defaultLogin); bedrockError = nil }
        catch { bedrockError = error.localizedDescription; return }
        store.restartAgents(signedInWith: defaultLogin)
        Task { await setup.refresh([liveInstallation ?? installation]) }
        // OpenCode's model list offers Bedrock's models while any of its logins uses it.
        if id == .openCode { store.runtime.refreshCapabilities() }
    }

    /// A Bedrock login still without its account and role finishes in its sheet.
    private func signInDefault() {
        if defaultBedrock?.isComplete == false { setsUpBedrock = true; return }
        guard let liveInstallation, liveInstallation.isAvailable else { return }
        // OpenCode signs in through its own server, in a sheet. Its login's folders were made by the check that showed this link.
        if id == .openCode, defaultBedrock == nil {
            signsInToOpenCode = true
        } else {
            setup.signIn(liveInstallation)
        }
    }

    /// Whether the person can choose which copy of the harness runs.
    private var choosesInstallation: Bool {
        setup.canInstall(id) && (installation.isAvailable || setup.prefersManaged(id))
    }

    /// Which copy of the harness runs: the person's own, or the one Noodle installs and keeps
    /// up to date. Bots on the harness restart on the one chosen.
    @ViewBuilder private var installationMenu: some View {
        let live = liveInstallation ?? installation
        let managed = live.isAvailable && setup.isManaged(live)
        let chosen = setup.prefersManaged(id)
        // Noodle's copy runs without being chosen only when the person has no installation of their own.
        let ownFound = !managed || chosen
        Menu("Installation") {
            Toggle(ownFound ? "Your Own" : "Your Own (None Found)",
                   isOn: Binding(get: { !managed }, set: { if $0 { chooseInstallation(managed: false) } }))
                .disabled(!ownFound)
            // Chosen while it already runs, it stays once the person installs their own.
            Toggle("Managed by Noodle", isOn: Binding(get: { managed }, set: { if $0 || !chosen { chooseInstallation(managed: true) } }))
        }
        .disabled(setup.activity[id] != nil)
    }

    private func chooseInstallation(managed: Bool) {
        setup.setPrefersManaged(managed, id, runtime: store.runtime) { [store, id] in
            for agent in store.agents where agent.harnessIdentifier == id.rawValue {
                store.runtime.restart(agent: agent, repository: store.repository)
            }
        }
    }

    /// Only a signed-in FX login has Vercel teams to read.
    private var readsFxTeams: Bool {
        id == .fx && liveInstallation?.isAvailable == true && setup.authentication[id] == .authenticated
    }

    /// The app's own Default login for the harness, offered from its status once nothing else is under way.
    private var signInMenu: HarnessSignInMenu? {
        guard id.supportsProfiles, installation.isAvailable else { return nil }
        return HarnessSignInMenu.make(status: setup.authentication[id], waitingForSignIn: hasAgentsWaitingForSignIn,
                                      account: setup.accounts[id],
                                      busy: setup.activity[id] != nil || setup.challenges[id] != nil)
    }

    @ViewBuilder private var statusLabel: some View {
        let label = SettingsStatusLabel(title: statusText, systemImage: statusIcon, color: statusColor)
        if affectedAgents.isEmpty, signInMenu == nil {
            label
        } else {
            Button { showsAgentIssues.toggle() } label: { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help(affectedAgents.isEmpty ? "Show sign-in" : "Show affected bots")
                .popover(isPresented: $showsAgentIssues, arrowEdge: .bottom) { statusPopover }
        }
    }

    /// The bots in trouble first, then the Default login's sign-in.
    private var statusPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !affectedAgents.isEmpty { agentIssues }
            if let menu = signInMenu {
                if !affectedAgents.isEmpty { Divider() }
                HarnessSignInSection(menu: menu, name: "Default", isDefault: true, perform: perform)
            }
        }
        .frame(width: 340, alignment: .leading)
    }

    private func perform(_ action: HarnessSignInMenu.Action) {
        showsAgentIssues = false
        switch action {
        case .signIn, .signInAgain: signInDefault()
        case .signOut: confirmsSignOut = true
        }
    }

    private var agentIssues: some View {
        SettingsBotListLayout {
            ViewThatFits(in: .vertical) {
                agentIssueRows
                ScrollView { agentIssueRows }
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(width: 340, alignment: .leading)
    }

    private var agentIssueRows: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(affectedAgents.enumerated()), id: \.element.id) { index, agent in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 4) {
                    Text(agent.displayName).fontWeight(.semibold)
                    let snapshot = store.runtime.snapshot(for: agent.id)
                    if let since = snapshot.reconnectingSince {
                        TimelineView(.periodic(from: since, by: 1)) { context in
                            let seconds = max(0, Int(context.date.timeIntervalSince(since)))
                            Text("Reconnecting… · \(seconds / 60)m \(seconds % 60)s")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    } else {
                        Text(snapshot.detail)
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    HStack(spacing: 8) {
                        Button("Kick") {
                            showsAgentIssues = false
                            kickRequest = store.runtime.kick(agent: agent, repository: store.repository)
                        }
                        Button("New Session") {
                            showsAgentIssues = false
                            newSessionAgent = agent
                        }
                    }
                    .controlSize(.small)
                    .disabled(store.runtime.changingAccess.contains(agent.id))
                    .padding(.top, 2)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openTerminal() { HarnessCommandView.openTerminal { terminalError = $0 } }

    /// Where the harness lives, shown on the version line once it is installed.
    @ViewBuilder private var locationText: some View {
        if let path = installation.executablePath {
            Text(id == .apple ? "Local" : (setup.isManaged(installation) ? "Managed by Noodle" : path))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder private var versionDetails: some View {
        let version = setup.snapshots[id]?.version
        HStack(spacing: 8) {
            if installation.executablePath != nil {
                locationText
                Text("·").font(.caption).foregroundStyle(.secondary)
            }
            Text(version?.installedVersion ?? "Version not checked yet")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize()
            if version?.compatibilityIssue != nil {
                Label("Update required", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            } else if version?.updateAvailable == true {
                Text("Update available\(version?.latestVersion.map { " — \($0)" } ?? "")")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        if let issue = version?.compatibilityIssue {
            Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if let error = version?.checkError {
            if isRefreshing {
                Text("Checking for updates…").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Sign In is offered once nothing else is in progress for an installed harness.
    private var needsSignIn: Bool {
        guard setup.challenges[id] == nil, setup.activity[id] == nil,
              installation.isAvailable || setup.snapshots[id] == nil else { return false }
        return setup.authentication[id] == .unauthenticated || setup.authentication[id] == .managedExternally
            || installation.isAvailable && hasAgentsWaitingForSignIn
            // OpenCode runs its free models signed out; signing in adds your own providers.
            || id == .openCode && setup.authentication[id] == .notRequired
    }

    /// Every button of the row shares one line.
    @ViewBuilder private var actionButtons: some View {
        let version = setup.snapshots[id]?.version
        let available = installation.isAvailable
        let managed = available && setup.isManaged(installation)
        let updateAvailable = available && version?.updateAvailable == true
        if (available && id.supportsProfiles) || updateAvailable || managed || id == .apple || needsSignIn || setup.activity[id] != nil {
            HStack(spacing: 12) {
                if available, id.supportsProfiles {
                    let count = store.harnessProfiles.profiles(for: id).count
                    Button(count == 0 ? "Profiles" : "Profiles (\(count))") { showsProfiles = true }
                        .buttonStyle(.accentLink)
                        .sheet(isPresented: $showsProfiles) {
                            HarnessProfilesView(store: store, installation: liveInstallation ?? installation)
                                .noodleSheetSizing()
                        }
                }
                if updateAvailable {
                    if managed {
                        Button("Update") { setup.install(id, runtime: store.runtime) }
                            .buttonStyle(.accentLink)
                            .disabled(setup.activity[id] != nil)
                    } else {
                        Button("Update Instructions") { showsUpdateGuide.toggle() }
                            .buttonStyle(.accentLink)
                            // A popover keeps the row, and so the Settings window, from resizing.
                            .popover(isPresented: $showsUpdateGuide, arrowEdge: .bottom) { updateGuide }
                    }
                }
                if managed {
                    Button("Remove") { confirmsRemoval = true }
                        .buttonStyle(.accentLink)
                        .disabled(setup.activity[id] != nil)
                        .confirmationDialog("Remove \(id.displayName)?", isPresented: $confirmsRemoval) {
                            Button("Remove", role: .destructive) {
                                // A running bot would lose the tools beside its executable mid-turn.
                                for agent in store.agents where agent.harnessIdentifier == id.rawValue {
                                    store.runtime.stop(agentID: agent.id, revokeAccess: false)
                                }
                                setup.removeManaged(id, runtime: store.runtime)
                            }
                        } message: {
                            Text("Bots that use \(id.displayName) stop working until it is installed again. Your sign-in is kept.")
                        }
                }
                if id == .apple {
                    Button("Local Models") { showsLocalModels = true }
                        .buttonStyle(.accentLink)
                        .sheet(isPresented: $showsLocalModels) { AppleLocalModelsView(store: store).noodleSheetSizing() }
                    Button("Remote Models") { showsRemoteModels = true }
                        .buttonStyle(.accentLink)
                        .sheet(isPresented: $showsRemoteModels) { AppleRemoteModelsView(store: store).noodleSheetSizing() }
                }
                if needsSignIn {
                    Button("Sign In") { signInDefault() }
                        .buttonStyle(.accentLink)
                        // Only this harness's own check matters; version lookups and the
                        // other harnesses' checks would otherwise keep the link disabled.
                        .disabled(setup.checking.contains(id) || liveInstallation?.isAvailable != true)
                }
                // On the links' line, so starting and ending it never moves the rows below.
                if let activity = setup.activity[id] {
                    HStack(spacing: 6) {
                        if let fraction = setup.installProgress[id] {
                            ProgressView(value: fraction).frame(width: 120)
                        } else {
                            ProgressView().controlSize(.mini)
                        }
                        Text(activity).font(.caption).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button("Cancel") { setup.cancel(id) }
                        .buttonStyle(.accentLink)
                }
            }
        }
    }

    private var updateGuide: some View {
        let guide = HarnessVersionPolicy.updateGuide(for: installation)
        return VStack(alignment: .leading, spacing: 8) {
            Text(guide.instructions).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let command = guide.command {
                HarnessCommandView(command: command)
            }
            HStack {
                if guide.command != nil {
                    Button("Open Terminal") { openTerminal() }
                        .buttonStyle(.accentLink)
                }
                Button("Official Update Guide") { openURL(guide.documentationURL) }
                    .buttonStyle(.accentLink)
            }
            if let terminalError { Text(terminalError).font(.caption).foregroundStyle(.red) }
        }
        .padding(20)
        .frame(width: 440, alignment: .leading)
    }

    private var statusText: String {
        if setup.activity[id] != nil { return "Setting up" }
        if setup.errors[id] == nil, hasAgentsWaitingForSignIn { return "Sign-in required" }
        if setup.errors[id] != nil || hasFailedAgents { return "Needs attention" }
        if hasReconnectingAgents { return "Reconnecting" }
        if setup.snapshots[id] == nil { return "Checking…" }
        if !installation.isAvailable { return "Not installed" }
        switch setup.authentication[id] {
        case .authenticated: return "Signed in"
        case .unauthenticated: return "Sign-in required"
        case .notRequired: return "Ready"
        case .managedExternally: return "Sign-in status unknown"
        case nil: return setup.checking.contains(id) ? "Checking sign-in…" : "Installed"
        }
    }

    private var statusIcon: String {
        if setup.errors[id] != nil || hasFailedAgents { return "exclamationmark.triangle" }
        if hasReconnectingAgents { return "arrow.trianglehead.2.clockwise" }
        if setup.snapshots[id] == nil { return "ellipsis.circle" }
        if !installation.isAvailable { return "arrow.down.circle" }
        return setup.authentication[id] == .authenticated || setup.authentication[id] == .notRequired
            ? "checkmark.circle.fill" : "person.crop.circle.badge.questionmark"
    }

    private var statusColor: Color {
        if setup.errors[id] != nil || hasFailedAgents || hasReconnectingAgents { return .orange }
        if setup.authentication[id] == .authenticated || setup.authentication[id] == .notRequired { return .green }
        return .secondary
    }
}

/// A harness that signs in from Terminal, set out like its installation and update commands.
public struct HarnessTerminalSignInView: View {
    let command: String
    let checkAgain: () -> Void
    @State private var terminalError: String?

    public init(command: String, checkAgain: @escaping () -> Void) {
        self.command = command
        self.checkAgain = checkAgain
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Run this command in Terminal and complete sign-in, then choose Check Again.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HarnessCommandView(command: command)
            HStack {
                Button("Open Terminal") { HarnessCommandView.openTerminal { terminalError = $0 } }
                    .buttonStyle(.accentLink)
                Button("Check Again", action: checkAgain)
                    .buttonStyle(.accentLink)
            }
            if let terminalError { Text(terminalError).font(.caption).foregroundStyle(.red) }
        }
    }
}

private struct HarnessCommandView: View {
    let command: String

    /// Reports why Terminal could not be opened, or nil once it is.
    static func openTerminal(_ failed: @escaping @MainActor (String?) -> Void) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            failed("Open your preferred terminal and paste the command.")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            Task { @MainActor in
                failed(error == nil ? nil : "Could not open Terminal. Open it manually and paste the command.")
            }
        }
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "terminal")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(command)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("Copy Command", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Copy command")
        }
        .padding(10)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.primary.opacity(0.1), lineWidth: 1)
        }
    }
}
