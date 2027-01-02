// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleCore
import NoodleRuntime
import UWP
import WinAppSDK
import WindowsFoundation
import WinSDK
import WinUI

/// One NavigationView for this PC and every joined Hub.
@MainActor final class MainWindow {
    private let window = Window()
    var onClosed: (() -> Void)?
    private let source: ChatSource
    private let titleBar: TitleBar
    private let navigation: NavigationView
    private let conversation: ConversationPane
    private let local: StoreSource
    private let hubs: HubSource?
    private var sections: [ChatSection] = []
    private var archived: [ChatRow] = []
    private var suspended: [ChatRow] = []
    private var suspendedItem: NavigationViewItem?
    private var selection: String?
    private var sidebarItems: [String: NavigationViewItem] = [:]
    private var archivedItem: NavigationViewItem?
    private let notifier = Notifier()
    private let launcher = QuickLauncher()
    private var badgeCount = 0
    private let search: AutoSuggestBox
    private let createMenu = MenuFlyout()
    /// What the search box says, and the messages the Hubs found for it.
    private var searchText = ""
    private var foundMessages: [MessageResult] = []
    private var searching: Task<Void, Never>?
    private var card: ProfileCard?
    private var localCard: ProfileCard?
    private var pinSpaceID: Foundation.UUID?
    private var draggedPin: (row: String, space: Spaces.Choice)?
    private var contextMenus: [String: MenuFlyout] = [:]
    private var work: WorkViews?
    private let sidebarMenu = MenuFlyout()
    private var spaceMenu: SpaceMenu?
    private var desktop: DesktopSource? { source as? DesktopSource }
    private var tasks: TasksPage?
    private var computers: ComputersPage?
    private var libraryWindow: LibraryWindow?
    private var openingCopies: [String: Task<Void, Never>] = [:]
    private var library: LibraryPage?
    private var showsLibrary: Bool { desktop?.defaults.bool(forKey: "sidebarShowsLibrary") == true }
    private var previousChat: String?
    /// Conversations open in windows of their own, by their sidebar ID.
    private var windows: [String: ConversationWindow] = [:]
    private var settings: SettingsPage?
    private var usage: UsagePage?
    /// The page beside the sidebar instead of the conversation, such as Settings, while one is.
    private var page: UIElement? {
        // Usage follows the bots' turns only while it shows.
        didSet {
            if let usage, oldValue === usage.root, page !== usage.root { usage.hide() }
            if let library, oldValue === library.root, page !== library.root {
                library.hide()
                self.library = nil
            }
        }
    }
    private let root: Grid
    /// A conversation to open once the Hub lists it, such as a bot just made.
    private var pending: (id: String, focusComposer: Bool)?
    private var welcome: WelcomePage?
    private var firstBotPrompt: Grid?
    /// Set as Quit closes the window, which otherwise only hides in the notification area while the bots keep working.
    private var quitting = false
    /// Kept, as a handler of one of its events lives only as long as its Swift wrapper.
    private var appWindow: AppWindow?

    init(source local: StoreSource, hubs: HubSource? = nil) {
        self.local = local
        self.hubs = hubs
        let source: ChatSource
        if let hubs {
            let list = local.runtime.map { SpaceList(file: $0.repository.rootURL.appendingPathComponent("spaces.json"), save: AtomicFile.write) }
            source = DesktopSource(local: local, remote: hubs, spaceList: list)
        } else { source = local }
        self.source = source
        let root = Xaml.load(Self.shell) as! Grid
        self.root = root
        navigation = Xaml.find(root, "Navigation")
        titleBar = Xaml.find(root, "TitleBar")
        let drafts = WindowDrafts { [weak local, weak hubs] id in
            // Hub sidebar IDs contain a per-process hash. Store against the pairing and stable thread instead.
            if let uuid = Foundation.UUID(uuidString: id) {
                return local?.runtime?.repository.rootURL.appendingPathComponent("Drafts/\(uuid).json")
            }
            guard let row = hubs?.row(id) else { return nil }
            return row.chats.pairing.directory.appendingPathComponent("Drafts/\(row.thread.conversationID).json")
        }
        conversation = ConversationPane(source: source, drafts: drafts)
        navigation.content = conversation.root
        search = Xaml.find(root, "Search")
        conversation.drafts.changed = { [weak self] id, filesChanged in
            self?.conversation.syncDraft(id, filesChanged: filesChanged)
            self?.windows[id]?.pane.syncDraft(id, filesChanged: filesChanged)
        }

        window.title = "Noodle"
        window.systemBackdrop = MicaBackdrop()
        window.extendsContentIntoTitleBar = true
        window.content = root
        try? window.setTitleBar(titleBar)
        titleBar.paneToggleRequested.addHandler { [navigation] _, _ in navigation.isPaneOpen.toggle() }
        navigation.selectionChanged.addHandler { [weak self] _, args in
            guard let item = args?.selectedItem as? ConversationItem, !item.conversationID.hasPrefix("shelf/") else { return }
            MainActor.assumeIsolated { self?.select(item.conversationID) }
        }
        source.changed = { [weak self] in self?.refresh() }
        window.activated.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self else { return }
                if args?.windowActivationState == .deactivated { self.conversation.savePosition() }
                self.source.isOnScreen = args?.windowActivationState != .deactivated
            }
        }
        conversation.pickFiles = { [window] in await Self.pickFiles(for: window) }
        conversation.saveTable = { [window] table in Task { @MainActor in await Self.save(table, for: window) } }
        conversation.openLiveCard = { [weak self] attachment, id in
            guard let self else { return }
            do { try self.hubs?.openLiveCard(attachment, in: id) } catch {
                Task { @MainActor in await Dialog.tell("Can’t open live view", error.localizedDescription, over: self.root) }
            }
        }
        conversation.noodletPreview = { [weak self] attachment, id in
            await self?.hubs?.noodletPreview(of: attachment, in: id)
        }
        conversation.attachmentAction = { [weak self] action, attachment, id in self?.act(action, attachment, in: id) }
        source.onReply = { [weak self] reply in
            guard let self else { return }
            if self.isInFront && reply.chat == self.selection { return }
            if self.windows[reply.chat]?.isInFront == true { return }
            self.notifier.post(reply)
            // One sound at a time: a voice message playing is not cut off.
            if !VoicePlayback.isPlaying { Sound.reply() }
        }
        if let memberships = hubs?.hubs.memberships {
            notifier.watchNetwork(foreground: memberships.setForeground) { kind, refresh in
                memberships.setNetwork(kind)
                if refresh { memberships.networkChanged() }
            }
        }
        notifier.opened = { [weak self] chat in self?.open(chat) }
        if let approvals = local.runtime?.approvals {
            // A call this PC's bot holds notifies even with the window in front, as the bot waits on it, as on a Mac.
            approvals.onPending = { [notifier] approval, agent in
                notifier.post(Reply(chat: HubSource.approvalID(approval.id), title: agent.displayName, author: agent.displayName,
                                    body: [ApprovalText.asks(approval), MarkdownPlainText.convert(approval.reason)].joined(separator: "\n")))
            }
            approvals.withdrawNotification = { [notifier] id in notifier.withdraw(HubSource.approvalID(id)) }
            approvals.onError = { [weak self] message in
                guard let self else { return }
                Task { @MainActor in await Dialog.tell("That didn’t work", message, over: self.root) }
            }
        }
        if let hubs, let runtime = local.runtime {
            let work = WorkViews(hubs: hubs, local: runtime, root: root)
            self.work = work
            let card = ProfileCard(hubs: hubs, root: root, work: work) { [window] in await Self.pickPicture(for: window) }
            self.card = card
            let settings = SettingsPage(hubs: hubs, source: source, runtime: runtime, work: work, over: root) { [window] in
                await Self.pickPicture(for: window)
            }
            settings.forgetDrafts = { [weak drafts] in try drafts?.forget(in: $0) }
            settings.opened = { [weak self] in self?.open($0) }
            navigation.isSettingsVisible = true
            self.settings = settings
            usage = UsagePage(runtime: runtime, hubs: hubs)
            let tasks = TasksPage(runtime: runtime, hubs: hubs)
            tasks.opened = { [weak self] id, messageID in
                guard let self, self.page === self.tasks?.root, self.source.chat(id) != nil else { return }
                self.open(id)
                if let messageID, self.selection == id {
                    self.conversation.revealMessage(messageID, in: id)
                }
            }
            tasks.back = { [weak self] in self?.returnToChat() }
            self.tasks = tasks
            // Shortcuts, seen before the focused control takes the key.
            root.previewKeyDown.addHandler { [weak self] _, args in
                MainActor.assumeIsolated {
                    guard let self, let args else { return }
                    if self.handle(Shortcuts.pressed(args.key.rawValue), in: nil) { args.handled = true }
                }
            }
            (Xaml.find(root, "SidebarHeader") as Grid).visibility = .visible
            if let desktop = source as? DesktopSource, let edits = desktop.spaceEdits {
                spaceMenu = SpaceMenu(desktop: desktop, edits: edits, root: root)
                desktop.importFailed = { [weak root] error in
                    guard let root else { return }
                    Task { @MainActor in await Dialog.tell("Couldn’t Save Spaces", error.localizedDescription, over: root) }
                }
            }
            // One Create button for New Bot and New Group, as the Mac's toolbar has; New Group waits for a bot.
            createMenu.placement = .bottomEdgeAlignedLeft
            (Xaml.find(root, "Create") as Button).flyout = createMenu
            for shortcut in [NoodleShortcut.newBot, .newGroup] {
                let item = MenuFlyoutItem()
                item.text = shortcut.title
                item.icon = Xaml.load("""
                <FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="\(shortcut == .newBot ? "&#xE8FA;" : "&#xE716;")"/>
                """) as? IconElement
                item.keyboardAcceleratorTextOverride = Shortcuts.text(shortcut) ?? ""
                item.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.perform(shortcut) } }
                createMenu.items.append(item)
            }
            createMenu.opening.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let newGroup = self.createMenu.items.getAt(1) as? MenuFlyoutItem else { return }
                    (self.createMenu.items.getAt(0) as? MenuFlyoutItem)?.keyboardAcceleratorTextOverride = Shortcuts.text(.newBot) ?? ""
                    newGroup.keyboardAcceleratorTextOverride = Shortcuts.text(.newGroup) ?? ""
                    newGroup.isEnabled = GroupEditor.canStart(in: self.places)
                }
            }
            let more: Button = Xaml.find(root, "More")
            more.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let more: Button = Xaml.find(self.root, "More")
                    self.fillSidebarMenu()
                    try? self.sidebarMenu.showAt(more)
                }
            }
            search.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.searchChanged() } }
            navigation.itemInvoked.addHandler { [weak self] _, args in
                MainActor.assumeIsolated {
                    if args?.isSettingsInvoked == true {
                        self?.showSettings()
                        return
                    }
                    if let item = args?.invokedItemContainer as? ConversationItem {
                        // ItemInvoked precedes SelectionChanged. Only an explicit invocation takes focus
                        // from the sidebar, never a refresh or a right-click on another row.
                        let id = item.conversationID
                        if id.hasPrefix("shelf/") {
                            self?.showLibrary(id)
                            return
                        }
                        if id.hasPrefix("library/") {
                            self?.openListing(id)
                            return
                        }
                        // Invoke handles a repeated click on the same search result, too.
                        if id.hasPrefix("match/") {
                            if (self?.navigation.selectedItem as? ConversationItem)?.conversationID == id {
                                self?.select(id)
                            }
                            return
                        }
                        Task { @MainActor [weak self] in
                            guard let self, self.page == nil, let selected = self.selection,
                                  self.source.selectedChat(id, matches: self.foundMessages)?.id == selected else { return }
                            _ = try? (Xaml.find(self.conversation.root, "Composer") as TextBox).focus(.programmatic)
                        }
                    } else if let item = args?.invokedItemContainer as? FrameworkElement, ["MoreTasks", "MoreApprovals", "OtherSpaces"].contains(item.name),
                              let desktop = self?.source as? DesktopSource {
                        // After the click is handled: redrawing the sidebar removes the item clicked, which WinUI is
                        // still using until then.
                        if item.name == "OtherSpaces" {
                            Task { @MainActor in desktop.choose(.all) }
                            return
                        }
                        let approvals = item.name == "MoreApprovals"
                        Task { @MainActor [weak self] in
                            if approvals { desktop.showsAllApprovals.toggle() } else { desktop.showsAllTasks.toggle() }
                            self?.refresh()
                        }
                    }
                }
            }
            let localCard = ProfileCard(runtime: runtime, root: root, work: work) { [window] in await Self.pickPicture(for: window) }
            self.localCard = localCard
            let pickFolder = { [window] in await Self.pickFolder(for: window) }
            localCard.export = { id in Task { @MainActor in await work.showExport(on: runtime, choosing: [id], pickFolder: pickFolder) } }
            conversation.showProfile = { [card, localCard] id, target, from in
                (DesktopSource.isLocal(id) ? localCard : card).show(id, at: target, from: from)
            }
            localCard.usage = { [weak self] bot in
                self?.open(nil)
                self?.showUsage(bot: bot)
            }
            for profile in [card, localCard] {
                profile.openChat = { [weak self] in self?.open($0) }
                profile.localDate = { [weak local] in local?.profileDate($0) }
                profile.openGroup = { [weak self] id in
                    guard let self, self.source.chat(id) != nil else { return }
                    self.openWindow(id)
                }
                profile.reply = { [weak self] in self?.conversation.reply(to: $0) }
            }
            // A bot waiting for a sign-in says so over the composer, with Sign in… and Retry.
            conversation.signIn = { over in Task { @MainActor in await LocalHarnessSettings.show(for: runtime, over: over) } }
            conversation.retryAfterSignIn = { over in
                do { try runtime.retryAfterSignIn() } catch {
                    Task { @MainActor in await Dialog.tell("That didn't work", error.localizedDescription, over: over) }
                }
            }
            // A bot here that needs a sign-in, or paused, says so in a notification as on the Mac: a sign-in even while the
            // window is in front, a pause only while it isn't, as the sidebar and the conversation show it then.
            runtime.onAlert = { [weak self] title, body, conversation, whileInFront in
                guard let self, whileInFront || !self.isInFront else { return }
                self.notifier.notify(title, body, about: conversation?.uuidString)
            }
            // Kick in the pause bar, as the bot's profile offers it, asking first.
            conversation.kick = { [card, localCard] bot, id in
                Task { @MainActor in await (DesktopSource.isLocal(id) ? localCard : card).kick(bot, in: id) }
            }
            // A suspended bot says so over the composer, with Unsuspend, as its profile card offers.
            conversation.unsuspend = { id, over in
                Task { @MainActor in
                    guard let bot = runtime.bots.first(where: { $0.id == id }) else { return }
                    do { try await runtime.setSuspended(until: nil, bot) } catch {
                        await Dialog.tell("That didn't work", error.localizedDescription, over: over)
                    }
                }
            }
            // Quitting stops this PC's bots and leaves the Hubs; closing the window only hides it, as below.
            window.closed.addHandler { _, _ in
                MainActor.assumeIsolated {
                    ComputerWindow.closeExcept([])
                    ActivityWindow.update { _ in nil }
                    hubs.stop()
                    runtime.stop()
                }
            }
            // The notification area icon's menu, which is how Noodle quits once closing the window keeps it running.
            notifier.menu = { [weak self] in
                guard let self else { return [] }
                var items: [Notifier.MenuItem] = [("Open Noodle", true, { [weak self] in self?.open(nil) })]
                items.append(nil)
                items += self.awayItems.map { $0 }
                items += [nil, ("Quit Noodle", true, { [weak self] in self?.quit() })]
                return items
            }
            // From here on the quick launcher opens over any app, also while only the icon shows.
            notifier.shortcutPressed = { [weak self] in self?.perform(.chooseConversation) }
            Shortcuts.global = GlobalShortcut(window: notifier.window)
            Shortcuts.global?.update()
            Task { @MainActor in await runtime.checkHarnesses() }
            // Once the window is up: on an Arm PC, an x64 build offers the Arm one.
            root.loaded.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Task { @MainActor in await ArmBuild.offer(over: self.root) }
                }
            }
        }
        window.closed.addHandler { [weak self, notifier] _, _ in
            MainActor.assumeIsolated {
                self?.openingCopies.values.forEach { $0.cancel() }
                NoodletPlayer.reconcile { _, _ in false }
                self?.conversation.savePosition()
                self?.conversation.cancelReveal()
                notifier.remove()
                self?.onClosed?()
            }
        }
        // Closing this PC's window keeps Noodle and its bots running in the notification area, as a Mac app keeps
        // running without its window; Quit Noodle in the icon's menu quits. Either way its place is kept.
        appWindow = window.appWindow
        appWindow?.closing.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.conversation.drafts.flush()
                self.savePlacement()
                guard self.local.runtime != nil, !self.quitting else { return }
                // Without the icon nothing could bring the window back or quit, so closing quits.
                guard self.notifier.isShown else {
                    self.quitting = true
                    self.launcher.discard()
                    self.libraryWindow?.close()
                    for opened in self.windows.values { opened.close() }
                    FileViewer.closeAll()
                    return
                }
                args?.cancel = true
                self.hideToNotificationArea()
            }
        }
        Self.setIcon(of: window)
        restorePlacement()
        refresh()
    }

    /// Hides the window while the bots keep working. The first time, a notification says where Noodle went.
    private func hideToNotificationArea() {
        conversation.drafts.flush()
        conversation.savePosition()
        try? window.appWindow?.hide()
        let told = "Noodle.toldKeepsRunning"
        guard !UserDefaults.standard.bool(forKey: told) else { return }
        UserDefaults.standard.set(true, forKey: told)
        UserDefaults.standard.synchronize()
        notifier.notify("Noodle is still running", "Your bots keep working. To quit, right-click the Noodle icon in the notification area.",
                        about: nil)
    }

    /// Closes every window, which stops this PC's bots and leaves the Hubs, and so quits: Quit Noodle in the icon's menu,
    /// and an update about to install.
    func quit() {
        conversation.drafts.flush()
        quitting = true
        launcher.discard()
        libraryWindow?.close()
        for opened in windows.values { opened.close() }
        FileViewer.closeAll()
        try? window.close()
    }

    /// Set Away…, or while away, until when and I'm Back, as the Mac's app menu offers them.
    private var awayItems: [(title: String, isEnabled: Bool, action: @MainActor () -> Void)] {
        guard let work else { return [] }
        if let away = work.ownerAway {
            return [("Away until \(away.until.formatted(date: .omitted, time: .shortened))", false, {}),
                    ("I’m Back", true, { Task { @MainActor in await work.back() } })]
        }
        return [("Set Away…", true, { [weak self] in
            self?.open(nil)
            Task { @MainActor in await work.setAway() }
        })]
    }

    /// Keeps where the window is and its size, and whether it is maximized, for the next launch.
    private func savePlacement() {
        guard let handle, IsWindowVisible(handle) else { return }
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        guard GetWindowPlacement(handle, &placement) else { return }
        UserDefaults.standard.set(WindowPlacement.saved(placement), forKey: WindowPlacement.key)
        UserDefaults.standard.synchronize()
    }

    /// Puts the window where it was when last closed. Windows moves it onto a screen if that one is gone.
    private func restorePlacement() {
        guard let handle, let saved = UserDefaults.standard.array(forKey: WindowPlacement.key) as? [Int],
              var placement = WindowPlacement.placement(saved) else { return }
        _ = SetWindowPlacement(handle, &placement)
    }

    /// The welcome, or after Not Now a button that brings it back, while there are no bots and no Hub; gone once there are,
    /// unless it still has something to show.
    private func refreshWelcome(isEmpty: Bool) {
        guard local.runtime != nil else { return }
        if isEmpty {
            guard page == nil else { return }
            guard UserDefaults.standard.bool(forKey: FirstBotSetup.dismissedKey) else { return showWelcome(stays: false) }
            let prompt = firstBotPrompt ?? WelcomePage.firstBotPrompt { [weak self] in self?.showWelcome(stays: false) }
            firstBotPrompt = prompt
            showPage(prompt)
        } else if let page, page === firstBotPrompt || (page === welcome?.root && welcome?.stays == false) {
            leaveWelcome()
        }
    }

    private func showWelcome(stays: Bool) {
        guard let runtime = local.runtime else { return }
        let shown = WelcomePage(runtime: runtime, stays: stays, hubs: { [weak self] in self?.hubs?.hubs.chats.count ?? 0 },
                                joinHub: { [weak self] in await self?.settings?.join() }, finish: { [weak self] group in
            guard let self else { return }
            UserDefaults.standard.set(true, forKey: FirstBotSetup.dismissedKey)
            UserDefaults.standard.synchronize()
            self.leaveWelcome()
            if let group { return self.open(group.uuidString) }
            if let previous = self.previousChat, self.source.chat(previous) != nil { return self.open(previous) }
            self.refresh()
        })
        welcome = shown
        showPage(shown.root)
    }

    /// Back to the conversations, unless another page took its place.
    private func leaveWelcome() {
        let wasShown = page.map { $0 === welcome?.root || $0 === firstBotPrompt } ?? false
        welcome = nil
        firstBotPrompt = nil
        guard wasShown else { return }
        page = nil
        navigation.content = conversation.root
    }

    // MARK: Menu, shortcuts and pages

    /// A key pressed in this window or in a conversation's own, as the Mac's menus take their shortcuts in any window:
    /// F11 shows the window full screen, Stop stops the conversation in front, and the rest act here. Says whether it
    /// was a shortcut.
    private func handle(_ key: Shortcuts.Key, in opened: ConversationWindow?) -> Bool {
        guard !Shortcuts.isRecording else { return false }
        if key.control, !key.shift, !key.alt, (0x31...0x39).contains(key.code), let desktop {
            let index = Int(key.code - 0x31)
            let choices = desktop.shownSpace.spaces.choices
            guard choices.count > 1, choices.indices.contains(index) else { return false }
            if opened != nil { open(nil) }
            navigation.isPaneOpen = true
            desktop.choose(choices[index].choice)
            return true
        }
        if key == Shortcuts.fullScreen {
            Self.toggleFullScreen(opened?.window ?? window)
            return true
        }
        let shortcut = Shortcuts.shortcut(for: key)
        guard key == Shortcuts.settings || shortcut != nil else { return false }
        if shortcut == .showLibrary { perform(.showLibrary); return true }
        if let opened, let shortcut {
            let target = Self.target(of: shortcut, from: opened.id)
            if target.inWindow { opened.pane.stopBot(); return true }
            // The main window comes forward on the window's own conversation, which the palette's commands then act on.
            open(target.conversation)
        } else if opened != nil {
            open(nil)
        }
        if let shortcut { perform(shortcut, from: opened?.id) } else { showSettings() }
        return true
    }

    /// Where a shortcut pressed in the window of the conversation `window` acts: Stop in that window, the palette in the
    /// main window on that conversation, and the rest, the app's own, in the main window as it is.
    static func target(of shortcut: NoodleShortcut, from window: String) -> (inWindow: Bool, conversation: String?) {
        switch shortcut {
        case .stopBot: (true, window)
        case .commandPalette: (false, window)
        default: (false, nil)
        }
    }

    /// Full screen, or back to the window as it was.
    static func toggleFullScreen(_ window: Window) {
        guard let appWindow = window.appWindow else { return }
        let full = appWindow.presenter?.kind == .fullScreen
        try? appWindow.setPresenter(full ? .overlapped : .fullScreen)
    }

    /// `ownWindow` is the conversation whose own window the shortcut was pressed in, if any.
    private func perform(_ shortcut: NoodleShortcut, from ownWindow: String? = nil) {
        switch shortcut {
        case .newBot:
            Task { @MainActor in
                _ = await BotEditor.run(nil, in: places.filter { $0.runsBots }, over: root,
                    pickPicture: { [window] in await Self.pickPicture(for: window) },
                    created: { [weak self] bot, place in await self?.open(.bot(bot), in: place) })
            }
        case .newGroup:
            guard GroupEditor.canStart(in: places) else { return }
            Task { @MainActor in
                _ = await GroupEditor.run(nil, in: places, over: root,
                    pickPicture: { [window] in await Self.pickPicture(for: window) },
                    created: { [weak self] group, place in await self?.open(.group(group), in: place) })
            }
        case .searchConversations:
            if let library, page === library.root { return library.focusSearch() }
            if let tasks, page === tasks.root { return tasks.focusSearch() }
            navigation.isPaneOpen = true
            _ = try? search.focus(.keyboard)
        case .commandPalette:
            let items = paletteItems(for: Self.paletteConversation(asked: ownWindow, selected: selection))
            Task { @MainActor in await CommandPaletteDialog.show(items, over: root) }
        case .chooseConversation: launcher.toggle { launcherItems() }
        case .showTasks: showTasks()
        case .showLibrary: showLibraryWindow()
        case .showUsage: showUsage()
        case .stopBot: if page == nil { conversation.stopBot() }
        default: break
        }
    }

    /// Every bot and group, the most recent first, then the commands of the Create button, the sidebar's menus and the
    /// conversation's, acting on the one on screen, as the Mac's palette lists them.
    /// The conversation the palette's commands act on: the one on screen, or from a conversation's own window that one,
    /// once the main window shows it. One it could not show, such as one deleted meanwhile, gets none, rather than the
    /// commands of the one the main window still shows.
    static func paletteConversation(asked: String?, selected: String?) -> String? {
        guard let asked else { return selected }
        return asked == selected ? asked : nil
    }

    /// The quick launcher's: bots and groups alone, each opening in a floating window. One suspended until someone
    /// unsuspends it is left out, as are archived ones, as on the Mac.
    private func launcherItems() -> [PaletteItem] {
        let sections = source.sections, drafts = conversation.drafts
        let suspended = Set(sections.flatMap(\.rows).filter(\.suspendedIndefinitely).map(\.id))
        var items = PaletteItem.conversations(in: sections, open: { [weak self] in self?.openWindow($0, floating: true) },
                                              send: { [weak self, source] text, id in
            Task { @MainActor in
                do { try await source.send(text, files: [], to: id, interrupt: false) } catch {
                    // It waits in the message box, where the person can see why and try again.
                    var unsent = WindowDrafts.Entry()
                    unsent.draft.text = text
                    drafts.restore(unsent, in: id)
                    self?.openWindow(id, floating: true)
                    guard let root = self?.windows[id]?.pane.root else { return }
                    await Dialog.tell("That didn’t work", error.localizedDescription, over: root)
                }
            }
        })
        for index in items.indices where suspended.contains(items[index].id) { items[index].isLeftOut = true }
        return items + PaletteItem.conversations(in: [ChatSection(title: "Archived", rows: source.archived)], open: { _ in }).map { item in
            var left = item
            left.isLeftOut = true
            return left
        }
    }

    private func paletteItems(for conversation: String?) -> [PaletteItem] {
        var items = PaletteItem.conversations(in: source.sections, open: { [weak self] id in
            guard let self else { return }
            self.open(id)
            _ = try? (Xaml.find(self.conversation.root, "Composer") as TextBox).focus(.programmatic)
        }, send: { [source, root] text, id in
            Task { @MainActor in
                do { try await source.send(text, files: [], to: id, interrupt: false) }
                catch { await Dialog.tell("That didn’t work", error.localizedDescription, over: root) }
            }
        })
        let listings = hubs?.spaceHubs.flatMap(\.library) ?? []
        for item in listings.sorted(by: { ($0.openedAt ?? .distantPast) > ($1.openedAt ?? .distantPast) }) {
            let bots = hubs?.hubs.chats.first { $0.spaceKey == item.hub }?.bots ?? []
            let names = bots.filter { item.bots.contains($0.id) }.map { $0.draft.name }
            items.append(.listing(item, bots: names) { [weak self] in self?.openListing($0) })
        }
        if places.contains(where: { $0.runsBots }) {
            items.append(.command("New Bot", glyph: "\u{E8FA}", shortcut: .newBot) { [weak self] in self?.perform(.newBot) })
        }
        if GroupEditor.canStart(in: places) {
            items.append(.command("New Group", glyph: "\u{E716}", shortcut: .newGroup) { [weak self] in self?.perform(.newGroup) })
        }
        items.append(.command("Search Conversations", glyph: "\u{E721}", shortcut: .searchConversations) { [weak self] in
            self?.perform(.searchConversations)
        })
        if let id = conversation, let row = source.sections.flatMap(\.rows).first(where: { $0.id == id }), let chat = source.chat(id) {
            let source = source
            let commands = (DesktopSource.isLocal(id) ? localCard : card)?.commands(for: id)
            let space = desktop?.shownSpace
            let canPin = space?.spaces.shownCustom == nil || space?.ids?.contains(id) == true
            items += PaletteItem.commands(on: space?.row(row) ?? row, canPin: canPin, canStop: chat.canStop,
                                          edit: commands?.edit ?? [], delete: commands?.delete) {
                [weak self, root] action, id in
                guard let self else { return }
                Task { @MainActor in
                    do {
                        switch action {
                        case .openInNewWindow: self.openWindow(id)
                        case .floatOnTop: self.openWindow(id, floating: true)
                        case .pin(let pinned): try await source.setPinned(pinned, id)
                        case .stop: try await source.stop(id)
                        case .archive: try await source.setArchived(true, id)
                        }
                    } catch {
                        await Dialog.tell("That didn’t work", error.localizedDescription, over: root)
                    }
                }
            }
        }
        if desktop != nil, hubs != nil {
            items.append(.command("Library", glyph: "\u{E80A}", shortcut: .showLibrary) { [weak self] in self?.perform(.showLibrary) })
        }
        if tasks != nil {
            items.append(.command("Tasks", glyph: "\u{E9D5}", shortcut: .showTasks) { [weak self] in self?.showTasks() })
        }
        if usage != nil {
            items.append(.command("Usage", glyph: "\u{E9D2}", shortcut: .showUsage) { [weak self] in self?.showUsage() })
        }
        for away in awayItems where away.isEnabled {
            items.append(.command(away.title, glyph: work?.ownerAway == nil ? "\u{E708}" : "\u{E77B}", run: away.action))
        }
        if settings != nil {
            items.append(.command("Settings…", glyph: "\u{E713}") { [weak self] in self?.showSettings() })
        }
        return items
    }

    /// Start on the selected Hub when it can host the new bot or group.
    private var places: [CreationPlace] {
        guard let runtime = local.runtime else { return [] }
        let space = desktop?.shownSpace
        var places = [CreationPlace(name: "This PC", chats: runtime)]
        for hub in hubs?.hubs.chats ?? [] {
            let place = CreationPlace(name: hub.hubName, chats: hub)
            if case .hub(let key) = space?.spaces.shown, hub.spaceKey == key {
                places.insert(place, at: 0)
            } else { places.append(place) }
        }
        if let custom = space?.spaces.shownCustom {
            for index in places.indices {
                let key = (places[index].chats as? HubChats)?.spaceKey
                places[index].preferred = Set(custom.members.filter { $0.hub == key }.map(\.id))
            }
        }
        return places
    }

    /// A new bot or group joins the custom space on screen. A Hub need not have refreshed yet.
    private func open(_ thread: HubThread, in place: CreationPlace) async {
        let hub = place.chats as? HubChats
        if let desktop, let space = desktop.shownSpace.spaces.shownCustom, hub == nil || hub?.spaceKey != nil {
            let member = CustomSpace.Member(hub: hub?.spaceKey, id: thread.conversationID)
            do {
                try await desktop.spaceEdits?.edit { try $0.setMember(true, member, of: space.id) }
                refresh()
            } catch {
                Task { @MainActor in await Dialog.tell("Couldn’t Save Spaces", error.localizedDescription, over: root) }
            }
        }
        let id = hub.map { HubSource.id(HubList.Row(chats: $0, thread: thread).id) } ?? thread.conversationID.uuidString
        open(id, focusComposer: true)
    }

    /// Let the dialog close and the sidebar finish selecting the new chat before moving keyboard focus.
    private func focusCreatedChat(_ id: String) {
        Task { @MainActor [weak self] in
            guard let self, self.selection == id, self.page == nil else { return }
            _ = try? (Xaml.find(self.conversation.root, "Composer") as TextBox).focus(.programmatic)
        }
    }

    private func fillSidebarMenu() {
        let menu = sidebarMenu
        menu.items.clear()
        func add(_ title: String, enabled: Bool = true, in submenu: MenuFlyoutSubItem? = nil,
                 _ action: @escaping @MainActor () -> Void) {
            let item = MenuFlyoutItem()
            item.text = title
            item.isEnabled = enabled
            item.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
            if let submenu { submenu.items.append(item) } else { menu.items.append(item) }
        }
        if let spaceMenu { menu.items.append(spaceMenu.submenu()) }
        // The line under each name, as the Mac's View › Sidebar offers it.
        let line = MenuFlyoutSubItem()
        line.text = "Line under names"
        for choice in ConversationRowDetail.allCases {
            let item = RadioMenuFlyoutItem()
            item.text = choice.menuName
            item.groupName = "Line"
            item.isChecked = choice == ConversationRowDetail.shown
            item.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    ConversationRowDetail.shown = choice
                    self?.refresh()
                }
            }
            line.items.append(item)
        }
        menu.items.append(line)
        let order = MenuFlyoutSubItem()
        order.text = "Conversation order"
        for choice in ConversationOrder.allCases {
            let item = RadioMenuFlyoutItem()
            item.text = choice.name
            item.groupName = "Order"
            item.isChecked = choice == DesktopSource.order
            item.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    UserDefaults.standard.set(choice.rawValue, forKey: ConversationOrder.key)
                    UserDefaults.standard.synchronize()
                    self?.refresh()
                }
            }
            order.items.append(item)
        }
        menu.items.append(order)
        if let desktop = source as? DesktopSource {
            let hide = ToggleMenuFlyoutItem()
            hide.text = "Hide Suspended Bots"
            hide.isChecked = desktop.hidesSuspended
            hide.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let desktop = self.desktop else { return }
                    desktop.hidesSuspended.toggle()
                    self.refresh()
                }
            }
            menu.items.append(hide)
            let toggle = ToggleMenuFlyoutItem()
            toggle.text = "Show Library"
            toggle.isChecked = showsLibrary
            toggle.click.addHandler { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, let desktop = self.desktop else { return }
                    desktop.defaults.set(!self.showsLibrary, forKey: "sidebarShowsLibrary")
                    desktop.defaults.synchronize()
                    self.refresh()
                }
            }
            menu.items.append(toggle)
            add("Open Library Window") { [weak self] in self?.showLibraryWindow() }
            (menu.items.getAt(menu.items.size - 1) as? MenuFlyoutItem)?.keyboardAcceleratorTextOverride = Shortcuts.text(.showLibrary) ?? ""
            // Tasks, then which of them the sidebar lists, as the Mac's View › Sidebar offers them.
            menu.items.append(MenuFlyoutSeparator())
            add("Tasks") { [weak self] in self?.showTasks() }
            (menu.items.getAt(menu.items.size - 1) as? MenuFlyoutItem)?.keyboardAcceleratorTextOverride = Shortcuts.text(.showTasks) ?? ""
            for filter in TaskListFilter.allCases {
                let item = RadioMenuFlyoutItem()
                item.text = filter.menuName
                item.groupName = "Tasks"
                item.isChecked = filter == desktop.taskFilter
                item.click.addHandler { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        UserDefaults.standard.set(filter.rawValue, forKey: TaskListFilter.key)
                        UserDefaults.standard.synchronize()
                        desktop.taskFilter = filter
                        desktop.showsAllTasks = false
                        self?.refresh()
                    }
                }
                menu.items.append(item)
            }
        }
        if work != nil {
            menu.items.append(MenuFlyoutSeparator())
            if let hubs, !hubs.computerHubs.isEmpty {
                add("Computers") { [weak self] in
                    guard let self else { return }
                    let computers = ComputersPage(hubs: hubs, desktop: self.desktop)
                    self.computers = computers
                    computers.back = { [weak self] in self?.returnToChat() }
                    self.showPage(computers.root)
                    computers.reload()
                }
            }
            if usage != nil { add("Usage") { [weak self] in self?.showUsage() } }
            for item in awayItems { add(item.title, enabled: item.isEnabled, item.action) }
        }
        if let runtime = local.runtime, let work {
            menu.items.append(MenuFlyoutSeparator())
            let pickFolder = { [window] in await Self.pickFolder(for: window) }
            add("Import…") { Task { @MainActor in await work.importExport(on: runtime, pickFolder: pickFolder) } }
            add("Export…") { Task { @MainActor in await work.showExport(on: runtime, pickFolder: pickFolder) } }
        }
        // Help last, as a Windows app's menus end with it.
        menu.items.append(MenuFlyoutSeparator())
        let help = MenuFlyoutSubItem()
        help.text = "Help"
        if local.runtime != nil {
            add("Welcome", in: help) { [weak self] in self?.showWelcome(stays: true) }
            help.items.append(MenuFlyoutSeparator())
        }
        for item in Help.items(over: root) {
            if let item { add(item.title, in: help, item.action) } else { help.items.append(MenuFlyoutSeparator()) }
        }
        menu.items.append(help)
    }

    private func showTasks(focusing task: Foundation.UUID? = nil) {
        guard let tasks else { return }
        tasks.refresh(focusing: task)
        showPage(tasks.root)
    }

    private func returnToChat() {
        if let previousChat, source.chat(previousChat) != nil { return open(previousChat) }
        page = nil
        if isSearching { search.text = "" }
        conversation.showProblem(source.emptyState.title, detail: source.emptyState.detail)
        navigation.content = conversation.root
        refresh()
        fillPane()
        if selection == nil, let first = archived.first { select(first.id) }
    }

    /// A page instead of the conversation; choosing a conversation goes back to it.
    private func showPage(_ element: UIElement, selecting settingsItem: Bool = false) {
        conversation.cancelReveal()
        if let selection { previousChat = selection }
        source.show(nil)
        selection = nil
        page = element
        navigation.content = element
        navigation.selectedItem = settingsItem ? navigation.settingsItem : nil
    }

    private func showSettings() {
        guard let settings else { return }
        settings.overview()
        showPage(settings.root, selecting: true)
    }

    /// Usage, of one bot of this PC when its profile or menu asked.
    private func showUsage(bot: Foundation.UUID? = nil) {
        guard let usage else { return }
        usage.show(bot: bot)
        showPage(usage.root)
    }

    func activate() {
        try? window.appWindow?.show()
        try? window.activate()
    }

    /// The window's own handle, for what only Win32 offers, such as the taskbar badge. Windows App SDK's window
    /// IDs are their handles.
    private var handle: HWND? { Self.handle(of: window) }

    private var isInFront: Bool {
        guard let handle, !IsIconic(handle) else { return false }
        return GetForegroundWindow() == handle
    }

    static func handle(of window: Window) -> HWND? { window.appWindow.flatMap { HWND(bitPattern: UInt($0.id.value)) } }

    /// The app's icon on a window's title bar, taskbar button and Alt+Tab.
    static func setIcon(of window: Window) {
        guard let handle = handle(of: window) else { return }
        for (kind, small) in [(ICON_BIG, false), (ICON_SMALL, true)] {
            if let icon = Notifier.appIcon(small: small) {
                SendMessageW(handle, UINT(WM_SETICON), WPARAM(kind), LPARAM(Int(bitPattern: UnsafeRawPointer(icon))))
            }
        }
    }

    /// Brings the window forward, back from the taskbar if need be, on the conversation a notification was about.
    private func open(_ chat: String?, focusComposer: Bool = false) {
        try? window.appWindow?.show()
        if let handle {
            if IsIconic(handle) { ShowWindow(handle, SW_RESTORE) }
            SetForegroundWindow(handle)
        }
        try? window.activate()
        guard let chat else { return }
        if focusComposer { pending = nil }
        guard chat != selection else {
            if focusComposer { focusCreatedChat(chat) }
            return
        }
        // A held call opens on its own, while it still waits.
        if Self.opensOnItsOwn(chat) { return select(chat) }
        if isSearching { search.text = "" }
        guard source.chat(chat) != nil else {
            pending = (chat, focusComposer)
            return
        }
        selection = nil
        select(chat)
        if focusComposer { focusCreatedChat(chat) }
        // The command palette and notifications open an existing row. Keep its loaded picture.
        if let item = sidebarItems[chat], selection == chat {
            if archived.contains(where: { $0.id == chat }) { archivedItem?.isExpanded = true }
            if suspended.contains(where: { $0.id == chat }) { suspendedItem?.isExpanded = true }
            navigation.selectedItem = item
        } else {
            fillPane()
        }
    }

    /// What the person chose for a file in a message, through the Hub, or on this PC for saving and showing it.
    private func act(_ action: AttachmentAction, _ attachment: ShownAttachment, in id: String) {
        Task { @MainActor in
            do {
                switch action {
                case .copy:
                    let file = try await source.file(of: attachment, in: id)
                    let name = attachment.filename
                    let exported = try await Task.detached { try Clipboard.exportFile(file, named: name) }.value
                    do {
                        try Clipboard.copy(file: exported, owner: handle)
                    } catch {
                        try? FileManager.default.removeItem(at: exported.deletingLastPathComponent())
                        throw error
                    }
                case .forward:
                    await work?.showForward(attachment, in: id, local: local, source: source)
                case .saveAs:
                    let file = try await source.file(of: attachment, in: id)
                    await Self.save(file, as: attachment.filename, for: window)
                case .showInFolder:
                    let file = try await source.file(of: attachment, in: id)
                    let path = file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path
                    _ = ShellExecuteW(nil, "open".wide, "explorer.exe".wide, "/select,\"\(path)\"".wide, nil, SW_SHOWNORMAL)
                case .useAsBackground:
                    try await useAsBackground(attachment, in: id)
                case .useAsIcon:
                    try await hubs?.useAsIcon(attachment, in: id)
                }
            } catch {
                await Dialog.tell("That didn't work", error.localizedDescription, over: root)
            }
        }
    }

    /// Use as Background: the picture becomes its own conversation's background, on this PC or its Hub, once the person
    /// agrees, as the Mac asks first.
    private func useAsBackground(_ attachment: ShownAttachment, in id: String) async throws {
        let place: (chats: any ConversationEditing, thread: HubThread)?
        if DesktopSource.isLocal(id) {
            let runtime = local.runtime, conversation = Foundation.UUID(uuidString: id)
            if let bot = runtime?.bots.first(where: { $0.conversationID == conversation }) {
                place = runtime.map { ($0, .bot(bot)) }
            } else {
                place = runtime.flatMap { runtime in runtime.groups.first { $0.id == conversation }.map { (runtime, .group($0)) } }
            }
        } else {
            place = hubs?.row(id).map { ($0.chats, $0.thread) }
        }
        guard let (chats, thread) = place else { return }
        guard await Dialog.ask("Use as Background?", "Replace the background for \(thread.name) with this image?",
                               confirm: "Use as Background", over: root) == .primary else { return }
        let picture = try await BackgroundPicture.prepare(try await source.file(of: attachment, in: id))
        defer { BackgroundPicture.discard(picture) }
        try await chats.setBackground(file: picture, for: thread)
    }

    /// A file saved where the person chooses, under its own name unless they change it.
    private static func save(_ file: URL, as name: String, for window: Window) async {
        guard let id = window.appWindow?.id else { return }
        let picker = FileSavePicker(id)
        picker.suggestedFileName = (name as NSString).deletingPathExtension
        let suffix = (name as NSString).pathExtension
        if !suffix.isEmpty { picker.defaultFileExtension = "." + suffix }
        guard let chosen = try? await picker.pickSaveFileAsync().get(), !chosen.path.isEmpty else { return }
        let destination = URL(fileURLWithPath: chosen.path)
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.copyItem(at: file, to: destination)
    }

    /// A table as a CSV file, where the person chooses with Windows App SDK's picker.
    private static func save(_ table: MessageTable, for window: Window) async {
        guard let id = window.appWindow?.id else { return }
        let picker = FileSavePicker(id)
        picker.suggestedFileName = "Table"
        picker.defaultFileExtension = ".csv"
        guard let chosen = try? await picker.pickSaveFileAsync().get(), !chosen.path.isEmpty else { return }
        try? Data(table.csv.utf8).write(to: URL(fileURLWithPath: chosen.path))
    }

    /// A picture for a bot's icon, from Windows App SDK's picker.
    private static func pickPicture(for window: Window) async -> URL? {
        guard let id = window.appWindow?.id else { return nil }
        let picker = FileOpenPicker(id)
        for type in [".png", ".jpg", ".jpeg", ".gif", ".heic", ".webp"] { picker.fileTypeFilter.append(type) }
        guard let picked = try? await picker.pickSingleFileAsync().get() else { return nil }
        return picked.path.isEmpty ? nil : URL(fileURLWithPath: picked.path)
    }

    /// A folder, from Windows App SDK's picker: where an export goes, or the export to import.
    private static func pickFolder(for window: Window) async -> URL? {
        guard let id = window.appWindow?.id else { return nil }
        let picker = FolderPicker(id)
        guard let picked = try? await picker.pickSingleFolderAsync().get() else { return nil }
        return picked.path.isEmpty ? nil : URL(fileURLWithPath: picked.path, isDirectory: true)
    }

    /// Windows App SDK's own picker, which an app without a package can use given its window.
    static func pickFiles(for window: Window) async -> [URL] {
        guard let id = window.appWindow?.id else { return [] }
        let picker = FileOpenPicker(id)
        picker.fileTypeFilter.append("*")
        guard let picked = try? await picker.pickMultipleFilesAsync().get() else { return [] }
        return (0..<picked.size).compactMap { picked.getAt($0)?.path }.map { URL(fileURLWithPath: $0) }
    }

    /// Draws what changed: the sidebar when its rows did, and the conversation on screen.
    private var checkedDrafts: [URL: (ids: Set<Foundation.UUID>, date: Date)] = [:]
    private var nextLocalCheck = Date.distantPast

    private func checkDrafts() {
        let now = Date()
        func check(_ root: URL, _ ids: Set<Foundation.UUID>) {
            if let last = checkedDrafts[root], last.ids == ids, now.timeIntervalSince(last.date) < 86400 { return }
            checkedDrafts[root] = (ids, now)
            conversation.drafts.prune(in: root.appendingPathComponent("Drafts", isDirectory: true), present: ids)
        }
        if let repository = local.runtime?.repository, now >= nextLocalCheck {
            nextLocalCheck = now.addingTimeInterval(86400)
            if let all = try? repository.loadConversations() { check(repository.rootURL, Set(all.map(\.id))) }
        }
        for chats in hubs?.hubs.chats ?? [] where chats.isConnected {
            if let ids = chats.completeConversationIDs { check(chats.pairing.directory, ids) }
        }
    }

    private func refresh() {
        checkDrafts()
        // Windows does not always say when the window goes to the background, such as when it is minimized.
        source.isOnScreen = isInFront
        source.pruneMatches(&foundMessages)
        let space = desktop?.shownSpace
        if let space {
            spaceMenu?.refresh(space.spaces)
            libraryWindow?.refresh(in: space)
        }
        let (sections, suspended) = ChatSection.sidebar(shownSections(in: space), hideSuspended: desktop?.hidesSuspended == true,
                                                       searching: isSearching)
        let archived = isSearching ? [] : source.archived.filter { space?.ids?.contains($0.id) != false }
        if let pending, source.chat(pending.id) != nil {
            self.pending = nil
            select(pending.id)
            if pending.focusComposer { focusCreatedChat(pending.id) }
        }
        // A conversation deleted, here or elsewhere, gives way to the first.
        let selectedChat = selection.flatMap(source.chat)
        if selection != nil, selectedChat == nil, pending == nil {
            self.selection = nil
            self.sections = []
        }
        let pinSpace = isSearching ? nil : space?.pinSpace?.id
        let sameSuspended = suspended == self.suspended
        if sections != self.sections || archived != self.archived || pinSpace != pinSpaceID || !sameSuspended {
            let badgesOnly = sameSuspended && pinSpace == pinSpaceID && archived == self.archived && sections.count == self.sections.count
                && zip(sections, self.sections).allSatisfy { $0.canUpdateBadges(from: $1) }
            let edit = sameSuspended && !badgesOnly && pinSpace == pinSpaceID && archived == self.archived && draggedPin == nil
                ? ChatSection.singleEdit(from: self.sections, to: sections) : nil
            pinSpaceID = pinSpace
            self.sections = sections
            self.archived = archived
            self.suspended = suspended
            if badgesOnly {
                for section in sections {
                    for row in section.rows {
                        guard let item = sidebarItems[row.id], (item.infoBadge != nil) != row.isUnread else { continue }
                        item.infoBadge = row.isUnread ? InfoBadge() : nil
                    }
                }
            } else if let edit, let items = navigation.menuItems, Int(items.size) > edit.from,
                      let previous = items.getAt(UInt32(edit.from)) as? ConversationItem,
                      previous.conversationID == edit.row.id {
                contextMenus[edit.row.id] = nil
                let replacement = item(for: edit.row)
                if edit.from == edit.to {
                    items.setAt(UInt32(edit.to), replacement)
                } else {
                    items.removeAt(UInt32(edit.from))
                    items.insertAt(UInt32(edit.to), replacement)
                }
                if page == nil, let selection, let selected = sidebarItems[selection] {
                    navigation.selectedItem = selected
                }
            } else {
                fillPane()
            }
        }
        if let tasks, page === tasks.root { tasks.refresh() }
        ComputerWindow.closeExcept(hubs?.hubs.chats ?? [])
        ActivityWindow.update { (DesktopSource.isLocal($0) ? localCard : card)?.activityName(of: $0) }
        NoodletPlayer.reconcile { pairing, id in hubs?.permitsSharedCopy(id, on: pairing) == true }
        if let library, page === library.root {
            if let space, showsLibrary { library.refresh(in: space) } else { returnToChat() }
        }
        if let computers, page === computers.root { computers.refresh() }
        let unread = source.unreadCount
        if unread != badgeCount {
            badgeCount = unread
            if let handle { notifier.setBadge(unread, on: handle) }
        }
        for (id, opened) in windows { opened.refresh(source.chat(id)) }
        if let selection, let chat = selectedChat?.id == selection ? selectedChat : source.chat(selection) {
            conversation.show(chat)
        } else if space?.ids != nil && selection == nil {
            source.show(nil)
            conversation.showProblem("No conversation selected", detail: "Choose a conversation or switch to All.")
        } else if sections.isEmpty && !suspended.isEmpty {
            source.show(nil)
            conversation.showProblem("No conversation selected", detail: "Open Suspended to choose a conversation.")
        } else if sections.isEmpty && archived.isEmpty {
            selection = nil
            source.show(nil)
            let empty = source.emptyState
            conversation.showProblem(empty.title, detail: empty.detail)
        }
        let hadPage = page != nil
        refreshWelcome(isEmpty: space?.ids == nil && sections.isEmpty && suspended.isEmpty && archived.isEmpty && !isSearching && hubs?.hasHubs != true)
        if hadPage && page == nil { fillPane() }
    }

    // MARK: Search

    private var isSearching: Bool { ConversationSearch(searchText) != nil }

    /// The sidebar: every bot and group, or while searching those found, then the messages found.
    private func shownSections(in space: DesktopSpace?) -> [ChatSection] {
        guard isSearching, let hubs else {
            var result = desktop?.sections(in: space) ?? source.sections
            if showsLibrary, let space, let library = LibrarySection.sidebar(space.library) { result.append(library) }
            return result
        }
        let found = local.sections(matching: searchText) + hubs.sections(matching: searchText)
        return DesktopSource.searchSections(found, messages: foundMessages, in: space, search: ConversationSearch(searchText))
    }

    /// Bots and groups filter as the words are typed; the Hubs are asked for messages once typing pauses.
    private func searchChanged() {
        searchText = search.text
        foundMessages = []
        searching?.cancel()
        refresh()
        guard isSearching, let hubs else { return }
        let text = searchText
        searching = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let localResults = await local.messages(matching: text)
            guard !Task.isCancelled, text == searchText else { return }
            foundMessages = localResults
            refresh()
            let found = await hubs.messages(matching: text)
            guard !Task.isCancelled, text == searchText else { return }
            foundMessages = (localResults + found).sorted { $0.row.lastActivity > $1.row.lastActivity }
            refresh()
        }
    }

    private func showLibraryWindow() {
        guard let desktop, let hubs else { return }
        if let libraryWindow { libraryWindow.activate(); return }
        let opened = LibraryWindow(desktop: desktop, hubs: hubs)
        libraryWindow = opened
        opened.open = { [weak self] in self?.openListing($0) }
        opened.closed = { [weak self] in self?.libraryWindow = nil }
        opened.activate()
    }

    private func showLibrary(_ id: String) {
        guard let desktop, let hubs, let section = sections.flatMap(\.rows).first(where: { $0.id == id })?.shelf?.section else { return }
        library?.hide()
        let shelf = LibraryPage(section: section, desktop: desktop, hubs: hubs)
        shelf.back = { [weak self] in self?.returnToChat() }
        shelf.open = { [weak self] in self?.openListing($0) }
        library = shelf
        showPage(shelf.root)
        shelf.refresh(in: desktop.shownSpace)
    }

    private func openListing(_ id: String) {
        guard let hubs, let item = hubs.spaceHubs.flatMap(\.library).first(where: { $0.sidebarID == id }),
              let chats = hubs.hubs.chats.first(where: { $0.spaceKey == item.hub }) else { return }
        if item.kind == .noodlet {
            guard let (_, kept, actions) = hubs.noodlet(for: item) else { return }
            switch actions.opening {
            case nil:
                NoodletSharing.show(kept, on: chats, hubs: hubs, root: root)
                return
            case .sharedCopy:
                openShared(kept, on: chats, sidebarID: id)
                return
            case .stream: break
            }
        }
        ComputerWindow.show(on: chats, item: item.linkItem, title: item.title)
    }

    private func openShared(_ item: LinkKeptNoodlet, on chats: HubChats, sidebarID: String) {
        let pairing = chats.pairing
        guard openingCopies[sidebarID] == nil, let hubs, let key = pairing.hub?.key,
              let user = pairing.status?.userID else { return }
        openingCopies[sidebarID] = Task { [weak self] in
            defer { self?.openingCopies[sidebarID] = nil }
            do {
                guard chats.isConnected else { throw LinkError("Reconnect to \(chats.hubName) to open this noodlet.") }
                let opened = try await NoodletExport.openShared(item, on: pairing)
                try Task.checkCancellation()
                guard let self, pairing.hub?.key == key, pairing.status?.userID == user,
                      hubs.permitsSharedCopy(item.id, on: pairing) else {
                    throw LinkError("Access to this noodlet ended.")
                }
                try await NoodletPlayer.open(item: item, pairing: pairing, package: opened, root: self.root)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                hubs.refreshLibrary(on: chats)
                await Dialog.tell("Couldn’t open noodlet", error.localizedDescription, over: self.root)
            }
        }
    }

    private static func opensOnItsOwn(_ id: String) -> Bool {
        id.hasPrefix("approval/") || id.hasPrefix("task/") || id.hasPrefix("library/") || id.hasPrefix("shelf/")
    }

    /// A held call or a task opens on its own, and the conversation on screen stays, selected in the sidebar again.
    private func openOnItsOwn(_ id: String) async {
        guard let hubs, let work else { return }
        sections = []
        refresh()
        if let held = hubs.held(id) {
            await work.showApproval(held)
        } else if let mine = local.held(id), let desk = local.runtime?.approvals {
            let conversation = local.conversation(of: mine.approval, agentID: mine.group.agent.id)
            await work.showApproval(mine.approval, of: mine.group, all: local.allHeld, desk: desk,
                                    openConversation: conversation.map { chat -> () -> Void in { [weak self] in self?.open(chat) } })
        } else if id.hasPrefix("task/"), let task = Foundation.UUID(uuidString: String(id.dropFirst(5))) {
            showTasks(focusing: task)
        }
    }

    private func select(_ id: String) {
        if Self.opensOnItsOwn(id), hubs != nil, work != nil {
            // After the click is handled: redrawing the sidebar removes the item clicked, which WinUI is still using until then.
            Task { @MainActor [weak self] in await self?.openOnItsOwn(id) }
            return
        }
        // Resolve the target before replacing Settings or Usage with a writable conversation.
        guard let chat = source.selectedChat(id, matches: foundMessages) else { return }
        let hit = foundMessages.first { $0.row.id == id }
        guard chat.id != selection || hit != nil else { return }
        if chat.id != selection {
            conversation.cancelReveal()
        }
        selection = chat.id
        source.show(chat.id)
        conversation.show(chat)
        if page != nil {
            page = nil
            navigation.content = conversation.root
        }
        if let hit { conversation.revealMessage(hit.messageID, in: chat.id) }
    }

    /// The sidebar again, keeping the conversation on screen selected, or the first when it is gone.
    private func fillPane() {
        let items = navigation.menuItems!
        let archivedWasOpen = archivedItem?.isExpanded == true
        let suspendedWasOpen = suspendedItem?.isExpanded == true
        draggedPin = nil
        items.clear()
        sidebarItems.removeAll()
        contextMenus.removeAll()
        var first: (String, NavigationViewItem)?, selected: NavigationViewItem?
        for section in sections {
            let heading = NavigationViewItemHeader()
            heading.content = section.title
            items.append(heading)
            for row in section.rows {
                let item = item(for: row)
                // The first conversation, not a held call or a task, which open on their own.
                if !Self.opensOnItsOwn(row.id) { first = first ?? (row.id, item) }
                if row.id == selection { selected = item }
                items.append(item)
            }
            if let more = section.more { items.append(moreItem(more, name: section.title == "Approvals" ? "MoreApprovals" : "MoreTasks")) }
            if let elsewhere = section.elsewhere { items.append(moreItem(elsewhere, name: "OtherSpaces")) }
        }
        // Suspended ones, then archived ones last, each folded away until opened.
        if !suspended.isEmpty {
            let parent = NavigationViewItem()
            parent.content = "Suspended (\(suspended.count))"
            parent.selectsOnInvoked = false
            parent.icon = Xaml.load(#"<FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="&#xE769;"/>"#) as? IconElement
            for row in suspended {
                let child = item(for: row, inSuspended: true)
                if row.id == selection { selected = child }
                parent.menuItems.append(child)
            }
            suspendedItem = parent
            items.append(parent)
            parent.isExpanded = suspendedWasOpen || suspended.contains { $0.id == selection }
        } else {
            suspendedItem = nil
        }
        if !archived.isEmpty {
            let parent = NavigationViewItem()
            parent.content = "Archived"
            parent.selectsOnInvoked = false
            parent.icon = Xaml.load(#"<FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="&#xE7B8;"/>"#) as? IconElement
            for row in archived {
                let item = item(for: row)
                if row.id == selection { selected = item }
                parent.menuItems.append(item)
            }
            archivedItem = parent
            items.append(parent)
            // Open while it was, or while it holds the conversation on screen; set once it is in the list.
            parent.isExpanded = archivedWasOpen || archived.contains { $0.id == selection }
        } else {
            archivedItem = nil
        }
        // Settings or Usage stays on screen while the sidebar changes.
        if page != nil { return }
        if let selected {
            navigation.selectedItem = selected
        } else if let first, selection == nil {
            navigation.selectedItem = first.1
            select(first.0)
        }
    }

    /// Show All or Show Fewer under a section's rows, a link in the accent colour, as the Mac's.
    private func moreItem(_ title: String, name: String) -> NavigationViewItem {
        let item = Xaml.load("""
        <NavigationViewItem xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                            xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" x:Name="\(name)" SelectsOnInvoked="False">
          <TextBlock Foreground="{ThemeResource AccentTextFillColorPrimaryBrush}"/>
        </NavigationViewItem>
        """) as! NavigationViewItem
        (item.content as? TextBlock)?.text = title
        try? AutomationProperties.setName(item, title)
        return item
    }

    private func item(for chat: ChatRow, inSuspended: Bool = false) -> NavigationViewItem {
        let item = ConversationItem(conversationID: chat.id)
        sidebarItems[chat.id] = item
        // The picture, the name, and on its right when anything was last said there.
        let row = Xaml.load(Self.row) as! Grid
        let match = chat.id.hasPrefix("match/") && !chat.tip.isEmpty
        let title = match ? chat.tip : chat.title
        (Xaml.find(row, "Title") as TextBlock).text = title
        // Under the name: a found message's words, or the line the "…" menu's Line chooses.
        let line = match ? chat.title : chat.detail
        let snippet: TextBlock = Xaml.find(row, "Snippet")
        // Under Suspended, the heading says it already.
        if let pause = chat.pause, !match, !inSuspended {
            // Why it doesn't answer, in place of that line, in grey for a suspension, orange for a limit that passes and
            // red for a problem, as on the Mac.
            snippet.text = pause.summary
            snippet.visibility = .visible
            let brush = switch pause.tone {
            case .suspended: "TextFillColorSecondaryBrush"
            case .passing: "SystemFillColorCautionBrush"
            case .attention: "SystemFillColorCriticalBrush"
            }
            snippet.foreground = (Xaml.load(#"<TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Foreground="{ThemeResource \#(brush)}"/>"#) as! TextBlock).foreground
        } else if !line.isEmpty {
            snippet.text = line
            snippet.visibility = .visible
        }
        let trailing: TextBlock = Xaml.find(row, "Time")
        if let shelf = chat.shelf { trailing.text = String(shelf.count) }
        else if chat.listing == nil { trailing.text = SidebarTimestamp.text(for: chat.lastActivity) }
        item.content = row
        try? AutomationProperties.setName(item, match ? title + ", " + chat.title : [title, chat.pause?.summary].compactMap { $0 }.joined(separator: ", "))
        // The bot's picture, or for a group the People glyph on a gradient, before the name.
        let picture: Grid = Xaml.find(row, "Picture")
        if let glyph = chat.listing?.glyph ?? chat.shelf?.section.glyph {
            item.selectsOnInvoked = false
            let icon = FontIcon()
            icon.glyph = glyph
            picture.children.append(icon)
            try? AutomationProperties.setName(item, chat.listing?.sidebarLabel ?? "\(title), \(chat.tip)")
        } else {
            picture.children.append(BotAvatar.element(chat.picture, name: title, size: 24))
        }
        if !inSuspended, chat.isPinned, pinSpaceID != nil { allowMoving(item, row: row) }
        if chat.isUnread { item.infoBadge = InfoBadge() }
        (Xaml.find(row, "Working") as Grid).visibility = chat.isWorking ? .visible : .collapsed
        if source.canOrganize && (chat.listing != nil || !Self.opensOnItsOwn(chat.id)) && !chat.id.hasPrefix("match/") {
            let menu = MenuFlyout()
            // Resolve this row when the menu opens. A notification override need not redraw the sidebar.
            menu.opening.addHandler { [weak self, weak menu] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let menu else { return }
                    self.fill(menu, for: chat)
                }
            }
            contextMenus[chat.id] = menu
            item.contextFlyout = menu
        } else if chat.id.hasPrefix("approval/") {
            // Decline right in the row, as on a Mac.
            let menu = MenuFlyout()
            menu.opening.addHandler { [weak self, weak menu] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let menu else { return }
                    self.fillApproval(menu, for: chat.id)
                }
            }
            contextMenus[chat.id] = menu
            item.contextFlyout = menu
        }
        if !chat.tip.isEmpty { try? ToolTipService.setToolTip(item, chat.tip) }
        return item
    }

    /// The conversation in a window of its own, or that window brought forward when it has one.
    private func openWindow(_ id: String, floating: Bool = false) {
        if let opened = windows[id] { return opened.activate(floating: floating) }
        let opened = ConversationWindow(id: id, source: source, drafts: conversation.drafts)
        opened.pane.pickFiles = { [window = opened.window] in await Self.pickFiles(for: window) }
        opened.pane.saveTable = conversation.saveTable
        opened.pane.openLiveCard = conversation.openLiveCard
        opened.pane.noodletPreview = conversation.noodletPreview
        opened.pane.attachmentAction = conversation.attachmentAction
        opened.pane.signIn = conversation.signIn
        opened.pane.retryAfterSignIn = conversation.retryAfterSignIn
        opened.pane.unsuspend = conversation.unsuspend
        // The name shows the profile, its dialogs over this window, as the Mac's separate window shows it.
        if let hubs, let runtime = local.runtime {
            let pickPicture = { [window = opened.window] in await Self.pickPicture(for: window) }
            let work = WorkViews(hubs: hubs, local: runtime, root: opened.pane.root)
            let card = ProfileCard(hubs: hubs, root: opened.pane.root, work: work, pickPicture: pickPicture)
            let localCard = ProfileCard(runtime: runtime, root: opened.pane.root, work: work, pickPicture: pickPicture)
            localCard.export = self.localCard?.export
            localCard.usage = self.localCard?.usage
            opened.pane.showProfile = { id, target, from in (DesktopSource.isLocal(id) ? localCard : card).show(id, at: target, from: from) }
            for profile in [card, localCard] {
                profile.openChat = { [weak self] in self?.open($0) }
                profile.localDate = { [weak local] in local?.profileDate($0) }
                profile.openGroup = { [weak self] id in
                    guard let self, self.source.chat(id) != nil else { return }
                    self.openWindow(id)
                }
                profile.reply = { [weak pane = opened.pane] in pane?.reply(to: $0) }
            }
            opened.pane.kick = { bot, id in Task { @MainActor in await (DesktopSource.isLocal(id) ? localCard : card).kick(bot, in: id) } }
        }
        opened.pane.showInMainWindow = { [weak self] in
            guard let self else { return }
            self.windows[id]?.close()
            self.open(id)
        }
        opened.closed = { [weak self] in self?.windows[id] = nil }
        opened.onKey = { [weak self, weak opened] key in self?.handle(key, in: opened) ?? false }
        windows[id] = opened
        // Shown first, so the list it draws is measured and opens at its newest message.
        opened.activate(floating: floating)
        opened.refresh(source.chat(id))
    }

    /// A held call's menu: Review…, as its row shows only part of the call, Decline, and for this PC's bots Open Conversation.
    private func fillApproval(_ menu: MenuFlyout, for id: String) {
        menu.items.clear()
        func add(_ title: String, _ action: @escaping @MainActor () async throws -> Void) {
            let item = MenuFlyoutItem()
            item.text = title
            item.click.addHandler { [weak self] _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    do { try await action() } catch { await Dialog.tell("That didn’t work", error.localizedDescription, over: self.root) }
                }
            }
            menu.items.append(item)
        }
        if let mine = local.held(id), let desk = local.runtime?.approvals {
            add("Review…") { [weak self] in self?.select(id) }
            add("Decline") { try await desk.settle(mine.approval.id, of: mine.group.agent.id, approve: false) }
            if let chat = local.conversation(of: mine.approval, agentID: mine.group.agent.id) {
                menu.items.append(MenuFlyoutSeparator())
                add("Open Conversation") { [weak self] in self?.open(chat) }
            }
        } else if let held = hubs?.held(id) {
            add("Review…") { [weak self] in self?.select(id) }
            add("Decline") { try await held.chats.decide(held.approval, of: held.bot, approve: false) }
        }
    }

    private func allowMoving(_ item: ConversationItem, row: Grid) {
        let id = item.conversationID
        item.dragSource = row
        row.canDrag = true
        // CanDrag gives the content the tap that normally invokes the navigation item.
        // Keep drags and right-clicks separate from taps, and use the same selection as the keyboard.
        row.tapped.addHandler { [weak self, weak item] _, args in
            MainActor.assumeIsolated {
                guard let self, let item, self.sidebarItems[id] === item else { return }
                args?.handled = true
                if id.hasPrefix("library/") {
                    self.openListing(id)
                } else {
                    self.navigation.selectedItem = item
                    if self.selection == id, self.page == nil {
                        _ = try? (Xaml.find(self.conversation.root, "Composer") as TextBox).focus(.programmatic)
                    }
                }
            }
        }
        item.allowDrop = true
        row.dragStarting.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let space = self.desktop?.shownSpace, let args, let data = args.data else { return }
                // Only a marker leaves the window. The actual pin stays here.
                do { try data.setData("Noodle.SidebarPin", "pin") } catch { args.cancel = true; return }
                args.allowedOperations = .move
                data.requestedOperation = .move
                self.draggedPin = (id, space.spaces.shown)
            }
        }
        row.dropCompleted.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated { self?.draggedPin = nil }
        }
        item.dragOver.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let dragged = self?.draggedPin, dragged.row != id else { return }
                args?.acceptedOperation = .move
                args?.handled = true
            }
        }
        item.drop.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let dragged = self.draggedPin else { return }
                self.draggedPin = nil
                args?.acceptedOperation = .move
                args?.handled = true
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do { try await self.desktop?.movePin(dragged.row, onto: id, in: dragged.space) }
                    catch { await Dialog.tell("Couldn’t move pin", error.localizedDescription, over: self.root) }
                }
            }
        }
    }

    private func fill(_ menu: MenuFlyout, for chat: ChatRow) {
        menu.items.clear()
        let id = chat.id
        func add(_ title: String, enabled: Bool = true, _ action: @escaping @MainActor () async throws -> Void) {
            let item = MenuFlyoutItem()
            item.text = title
            item.isEnabled = enabled
            item.click.addHandler { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, chat.listing != nil || self.source.chat(id) != nil else { return }
                    do { try await action() } catch { await Dialog.tell("That didn’t work", error.localizedDescription, over: self.root) }
                }
            }
            menu.items.append(item)
        }
        func pins() {
            add(chat.isPinned ? "Unpin" : "Pin") { [source] in try await source.setPinned(!chat.isPinned, id) }
            guard let desktop, pinSpaceID != nil, let rows = sections.first(where: { $0.title == "Pinned" })?.rows,
                  let index = rows.firstIndex(where: { $0.id == id }) else { return }
            let choice = desktop.shownSpace.spaces.shown
            for (label, position) in [("Move Up", index - 1), ("Move Down", index + 1)] where rows.indices.contains(position) {
                let target = rows[position].id
                add(label) { try await desktop.movePin(id, onto: target, in: choice) }
            }
        }
        if let listing = chat.listing {
            let actions = hubs?.noodlet(for: listing)?.actions
            if listing.kind != .noodlet || actions?.canOpen == true {
                add("Open") { [weak self] in self?.openListing(id) }
            }
            if let sharing = actions?.sharing {
                add(sharing.rawValue) { [weak self] in
                    guard let self else { return }
                    self.hubs?.showSharing(for: listing, root: self.root)
                }
            }
            if desktop?.shownSpace.pinSpace != nil { pins() }
            return
        }
        guard let target = source.chat(id) else { return }
        add("Open in New Window") { [weak self] in self?.openWindow(id) }
        add("Float on Top") { [weak self] in self?.openWindow(id, floating: true) }
        if let spaceMenu { menu.items.append(spaceMenu.submenu(for: id)) }
        if !chat.isArchived {
            menu.items.append(MenuFlyoutSeparator())
            add(Poke.title, enabled: target.canPoke) { [source] in try await source.poke(id) }
            pins()
            let profile = DesktopSource.isLocal(id) ? localCard : card
            profile?.addActions(for: id, to: menu)
            if target.canStop { add("Stop") { [source] in try await source.stop(id) } }
        }
        if chat.isOwned {
            menu.items.append(MenuFlyoutSeparator())
            let noun = if case .group = chat.picture { "Group" } else { "Bot" }
            add((chat.isArchived ? "Unarchive " : "Archive ") + noun) { [source] in try await source.setArchived(!chat.isArchived, id) }
        }
    }

    private static let row = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="8" Background="Transparent">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <Grid x:Name="Picture" Width="24" Height="24" VerticalAlignment="Center"/>
      <StackPanel Grid.Column="1" VerticalAlignment="Center">
        <TextBlock x:Name="Title" TextWrapping="NoWrap" MaxLines="1" TextTrimming="CharacterEllipsis"/>
        <TextBlock x:Name="Snippet" Visibility="Collapsed" TextTrimming="CharacterEllipsis" MaxLines="1"
                   Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
      </StackPanel>
      <Grid x:Name="Working" Grid.Column="2" VerticalAlignment="Center" Visibility="Collapsed">
        <ProgressRing IsActive="True" Width="14" Height="14" AutomationProperties.Name="Working"/>
      </Grid>
      <TextBlock x:Name="Time" Grid.Column="3" Style="{StaticResource CaptionTextBlockStyle}" VerticalAlignment="Center"
                 Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
    </Grid>
    """

    private static let shell = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
      </Grid.RowDefinitions>
      <TitleBar x:Name="TitleBar" Title="Noodle" IsBackButtonVisible="False" IsPaneToggleButtonVisible="True"/>
      <NavigationView x:Name="Navigation" Grid.Row="1" PaneDisplayMode="Left" OpenPaneLength="280"
                      IsSettingsVisible="False" IsBackButtonVisible="Collapsed" IsPaneToggleButtonVisible="False">
        <NavigationView.PaneCustomContent>
          <StackPanel Margin="12,4,12,8" Spacing="6">
          <Button x:Name="SpacePicker" HorizontalAlignment="Stretch" HorizontalContentAlignment="Stretch" Visibility="Collapsed">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock x:Name="SpaceTitle" TextTrimming="CharacterEllipsis" FontWeight="SemiBold"/>
              <FontIcon Grid.Column="1" Glyph="&#xE70D;" FontSize="12"/>
            </Grid>
          </Button>
          <Grid x:Name="SidebarHeader" ColumnSpacing="4" Visibility="Collapsed">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <AutoSuggestBox x:Name="Search" PlaceholderText="Search" QueryIcon="Find" VerticalAlignment="Center"
                            AutomationProperties.Name="Search"/>
            <Button x:Name="Create" Grid.Column="1" Width="32" Height="32" Padding="0" VerticalAlignment="Center"
                    AutomationProperties.Name="Create" ToolTipService.ToolTip="Create Bot or Group">
              <FontIcon Glyph="&#xE710;" FontSize="14"/>
            </Button>
            <Button x:Name="More" Grid.Column="2" Width="32" Height="32" Padding="0" VerticalAlignment="Center"
                    AutomationProperties.Name="More" ToolTipService.ToolTip="Conversation order, tasks, import, export and more">
              <FontIcon Glyph="&#xE712;" FontSize="14"/>
            </Button>
          </Grid>
          </StackPanel>
        </NavigationView.PaneCustomContent>
      </NavigationView>
    </Grid>
    """
}

/// A sidebar row that knows its conversation, so a selection finds it without boxing an ID into Tag.
private final class ConversationItem: NavigationViewItem {
    let conversationID: String
    /// Keep the Swift wrapper alive for the row's drag handlers.
    var dragSource: Grid?

    init(conversationID: String) {
        self.conversationID = conversationID
        super.init()
    }
}

/// Loads markup with XAML's own parser, so styles and theme resources resolve as in a XAML file.
enum Xaml {
    static func load(_ markup: String) -> Any { try! XamlReader.load(markup)! }

    /// Markup around words a bot or a person wrote: nil when WinUI refuses it, for the caller to show the words plainly.
    /// One message must never end the app, least of all the newest, which opens as Noodle starts.
    static func words<Element>(_ markup: String) -> Element? { (try? XamlReader.load(markup)) as? Element }

    /// Stretch the viewport, then cap just its first column. A MaxWidth on the content itself
    /// centers narrow pages in a wide ScrollViewer and moves their left edge as the page changes.
    static func page(_ contents: String = "", spacing: Int = 8, maxWidth: Int = 880) -> ScrollViewer {
        load("""
        <ScrollViewer xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                      xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                      HorizontalScrollMode="Disabled" HorizontalScrollBarVisibility="Disabled"
                      HorizontalContentAlignment="Stretch" VerticalContentAlignment="Top">
          <Grid Padding="24,16,24,24">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*" MaxWidth="\(maxWidth)"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel x:Name="Content" Spacing="\(spacing)">\(contents)</StackPanel>
          </Grid>
        </ScrollViewer>
        """) as! ScrollViewer
    }

    /// To add handlers to a control from markup. A generated event captures its control's Swift wrapper weakly, so a handler
    /// added to one that is found and let go in the same breath is never called. This keeps the wrapper alive until WinUI has
    /// registered the handler on the native control.
    static func with<Element>(_ root: FrameworkElement, _ name: String, _ connect: (Element) -> Void) {
        let element: Element = find(root, name)
        withExtendedLifetime(element) { connect(element) }
    }

    static func onClick(_ root: FrameworkElement, _ name: String, _ handler: @escaping WinUI.RoutedEventHandler) {
        with(root, name) { (button: Button) in button.click.addHandler(handler) }
    }

    static func find<Element>(_ root: FrameworkElement, _ name: String) -> Element {
        try! root.findName(name) as! Element
    }
}

/// The main window's place between launches, as [left, top, right, bottom, maximized]: where it is while not maximized,
/// in Windows' workspace coordinates, and whether it is. One closed while minimized comes back as it was before that.
enum WindowPlacement {
    static let key = "Noodle.mainWindowPlacement"

    static func saved(_ placement: WINDOWPLACEMENT) -> [Int] {
        let rect = placement.rcNormalPosition
        let maximized = placement.showCmd == UINT(SW_SHOWMAXIMIZED)
            || (placement.showCmd == UINT(SW_SHOWMINIMIZED) && placement.flags & UINT(WPF_RESTORETOMAXIMIZED) != 0)
        return [Int(rect.left), Int(rect.top), Int(rect.right), Int(rect.bottom), maximized ? 1 : 0]
    }

    /// The placement to restore, shown normally or maximized; nil for anything that isn't a saved one.
    static func placement(_ saved: [Int]) -> WINDOWPLACEMENT? {
        guard saved.count == 5, saved[2] > saved[0], saved[3] > saved[1], saved.allSatisfy({ abs($0) < 1_000_000 }) else { return nil }
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        placement.showCmd = UINT(saved[4] == 1 ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL)
        placement.ptMinPosition = POINT(x: -1, y: -1)
        placement.ptMaxPosition = POINT(x: -1, y: -1)
        placement.rcNormalPosition = RECT(left: Int32(saved[0]), top: Int32(saved[1]), right: Int32(saved[2]), bottom: Int32(saved[3]))
        return placement
    }
}
