// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import ProductIdentity
import NoodleCore
import NoodleWallpaperCore
import UWP
import WinAppSDK
import WindowsFoundation
import WinUI

/// Full sidebar IDs keep drafts separate even when a local conversation and a Hub share a UUID.
/// Windows keeps picked files as URLs until it sends them.
@MainActor final class WindowDrafts {
    struct Entry {
        var draft = ConversationDrafts.Draft()
        var files: [URL] = []
        var canSend: Bool { draft.canSend || !files.isEmpty }
    }

    private var entries: [String: Entry] = [:]
    // A send removes the visible draft immediately, but the saved copy waits for acknowledgement.
    private var sending: [String: [(Foundation.UUID, Entry)]] = [:]
    private var missing: Set<String> = []
    func takeMissingNotice(_ id: String) -> Bool { missing.remove(id) != nil }
    private let location: (String) -> URL?
    private var loaded: Set<URL> = []
    private let writer = ConversationDrafts.Writer()
    private var locations: [URL: String] = [:]
    var changed: ((String, Bool) -> Void)?

    init(location: @escaping (String) -> URL? = { _ in nil }) {
        self.location = location
        writer.failed = { ProductLog(.app, .link).warning("Could not save a conversation draft.") }
    }

    private func read(_ id: String) -> Entry {
        guard let file = location(id), loaded.insert(file).inserted,
              let result = try? ConversationDrafts.Saved.load(from: file) else { return entries[id] ?? Entry() }
        let entry = Entry(draft: result.saved.draft, files: result.saved.files)
        entries[id] = entry
        locations[file] = id
        if result.missing { missing.insert(id); save(id, immediately: true) }
        return entry
    }

    /// Coalesce typing, but commit file changes and clears immediately. Quit and updates flush pending edits.
    private func save(_ id: String, immediately: Bool) {
        guard let file = location(id) else { return }
        locations[file] = id
        var entry = entries[id] ?? Entry()
        for (_, earlier) in sending[id, default: []].reversed() {
            entry = combined(earlier, with: entry)
        }
        writer.save(.init(draft: entry.draft, files: entry.files), to: file, immediately: immediately)
    }

    func flush() { writer.flush() }

    func prune(in directory: URL, present: Set<Foundation.UUID>) {
        do {
            let removed = try ConversationDrafts.prune(in: directory, present: present)
            for uuid in removed {
                let file = directory.appendingPathComponent("\(uuid).json")
                if let id = locations.removeValue(forKey: file) {
                    entries[id] = nil
                    missing.remove(id)
                    loaded.remove(file)
                }
            }
        } catch { ProductLog(.app, .link).warning("Could not clean up conversation drafts.") }
    }

    func forget(in directory: URL) throws {
        writer.discard(in: directory)
        for (file, id) in locations where file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path {
            entries[id] = nil
            sending[id] = nil
            missing.remove(id)
            locations[file] = nil
            loaded.remove(file)
        }
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    subscript(id: String) -> Entry {
        get { read(id) }
        set {
            let old = self[id]
            let filesChanged = old.files != newValue.files
            guard filesChanged || old.draft.text != newValue.draft.text else { return }
            entries[id] = newValue.draft.isEmpty && newValue.files.isEmpty ? nil : newValue
            save(id, immediately: filesChanged || entries[id] == nil)
            changed?(id, filesChanged)
        }
    }

    /// Like the Mac, send staged files with the audio and leave the text draft alone.
    func sendVoice(_ recording: VoiceRecording, files: [URL], to id: String, through source: ChatSource) async throws {
        guard self[id].files == files else {
            throw LinkError("Your attachments changed in another window. Check the files before recording again.")
        }
        let upload = try recording.upload()
        let queued = Entry(files: files)
        let token = beginSend(queued, in: id)
        defer { finishSend(token, in: id) }
        self[id].files = []
        do {
            try await source.send(VoiceMessage.messageBody, files: files, recording: upload, to: id, interrupt: false)
        } catch {
            restore(queued, in: id, ifSending: token)
            throw error
        }
    }

    func beginSend(_ entry: Entry, in id: String) -> Foundation.UUID {
        flush()
        let token = Foundation.UUID()
        sending[id, default: []].append((token, entry))
        return token
    }

    func finishSend(_ token: Foundation.UUID, in id: String) {
        guard sending[id]?.contains(where: { $0.0 == token }) == true else { return }
        sending[id]?.removeAll { $0.0 == token }
        if sending[id]?.isEmpty == true { sending[id] = nil }
        save(id, immediately: true)
    }

    func take(_ id: String) -> Entry? {
        let entry = self[id]
        guard entry.canSend else { return nil }
        self[id] = Entry()
        return entry
    }

    func restore(_ entry: Entry, in id: String, ifSending token: Foundation.UUID? = nil) {
        // Leaving a Hub discards its outstanding sends, including a late failure.
        if let token, sending[id]?.contains(where: { $0.0 == token }) != true { return }
        self[id] = combined(entry, with: self[id])
    }

    private func combined(_ entry: Entry, with current: Entry) -> Entry {
        var restored = entry
        if !current.draft.text.isEmpty {
            if !restored.draft.text.isEmpty { restored.draft.text += "\n" }
            restored.draft.text += current.draft.text
        }
        restored.files += current.files.filter { !entry.files.contains($0) }
        return restored
    }
}

/// A conversation: its name and what its bot is doing, its messages in a ListView that loads earlier ones on reaching them,
/// and a composer that keeps each conversation's unsent words and files. Changes update only the rows they touch,
/// and the list follows new messages only while it is scrolled to the end.
@MainActor final class ConversationPane {
    let root: Grid
    /// Asks the person for files to attach, with the window's own picker.
    var pickFiles: (() async -> [URL])?
    /// What is drawn behind the conversation, as last shown.
    private var backgroundShown: ShownBackground?

    /// The background behind the conversation, under a wash of the window's colour, with each message on a card over it.
    /// Showing one or none redraws the rows, which only wear cards over one: says whether they need drawing again.
    @discardableResult private func showBackground(_ background: ShownBackground?) -> Bool {
        guard background != backgroundShown else { return false }
        let carded = (background != nil) != (backgroundShown != nil)
        backgroundShown = background
        let backdrop: Grid = Xaml.find(root, "Backdrop")
        backdrop.children.clear()
        if let background { backdrop.children.append(BackgroundArt.element(background)) }
        // The name and its lines on a card too, as small text over a light gradient in dark mode, or a dark one in light
        // mode, is too faint to read.
        (Xaml.find(root, "HeaderCard") as Grid).visibility = background == nil ? .collapsed : .visible
        // And the message box, which without the focus is nearly clear, so its placeholder would fade into a pale picture.
        (Xaml.find(root, "ComposerCard") as Grid).visibility = background == nil ? .collapsed : .visible
        guard carded, !rows.isEmpty else { return false }
        rows = []
        messages.items.clear()
        return true
    }

    /// Opens a Hub computer or noodlet card in the same viewer from the main or a detached chat.
    var openLiveCard: ((ShownAttachment, String) -> Void)?
    var noodletPreview: ((ShownAttachment, String) async -> NoodletCardPreview?)?
    /// What the person chose for a file in a message: forwarding it, saving it, showing it, or using a picture.
    var attachmentAction: ((AttachmentAction, ShownAttachment, String) -> Void)?
    /// Saves a message's table as a CSV file where the person chooses.
    var saveTable: ((MessageTable) -> Void)?
    /// Shows the profile of a bot or group, by its conversation, from its name, a message's picture or a mention, with
    /// the conversation on screen, from which a group's member can be replied to.
    var showProfile: ((String, FrameworkElement, String) -> Void)?
    /// Signing in to this PC's harnesses, over the pane's window, from Sign in… where a bot waits for it.
    var signIn: ((UIElement) -> Void)?
    /// Starts the bots that waited for a sign-in again, saying over the pane's window if that failed.
    var retryAfterSignIn: ((UIElement) -> Void)?
    /// Lets a suspended bot take new turns again, saying over the pane's window if that failed.
    var unsuspend: ((UUID, UIElement) -> Void)?
    /// Kick from the pause bar: the bot that waits, in the conversation, asking first as its profile does.
    var kick: ((UUID, String) -> Void)?
    /// In a window of its own: closes it and shows the conversation in the main window.
    var showInMainWindow: (() -> Void)?
    private let showInMainButton: Button
    /// The composer's own menu, kept, as a handler of one of its events lives only as long as its Swift wrapper.
    private var composerMenu: TextCommandBarFlyout?
    private let titleButton: Button
    private let source: ChatSource
    private let title: TextBlock
    private let detail: TextBlock
    /// What the bot says it is doing.
    private let status: TextBlock
    private let working: Grid
    private let stopButton: Button
    private let messages: ListView
    /// Back to the newest message, once the reader is well above it.
    private let scrollToLatestButton: Button
    /// While a page of earlier messages loads.
    private var loadingEarlier = false
    /// Where a page failed to load: the conversation, its first message and whether its Hub could be reached. Scrolling
    /// does not ask again until one of them changes, as when a page arrived or the Hub came back.
    private var earlierFailed: String?
    /// Why the Hub cannot be reached, over the messages, while it cannot.
    private let banner: Grid
    /// Why the bot, or a bot of the group, doesn't answer for now, over the composer, while one does not.
    private let pause: InfoBar
    private let pauseActions: StackPanel
    private let signInButton = Button()
    private let retryButton = Button()
    private let unsuspendButton = Button()
    private let kickButton = Button()
    /// The composer and its buttons, hidden while no conversation is shown.
    private let composerBar: Grid
    private let composer: TextBox
    private let pendingFiles: StackPanel
    /// The bots an @ being typed could name, to choose one.
    private let mentions: StackPanel
    private let emojiChoices: StackPanel
    private var emoji: EmojiCompletion?
    private var emojiIndex = 0
    private var typing = false
    private var composing = false
    private var mention: AgentNameCompletion?
    private let attach: Button
    private let microphone: Button
    private var voice: VoiceComposer?
    /// What the attach button offers in a conversation with the person's own bot.
    private let attachMenu = MenuFlyout()
    private let sendNow: Button
    private let send: Button
    private var shown: ShownChat?
    private var followOnLoad = false
    private var followingLatest = true
    private var observedScroller: ScrollViewer?
    private var readingOnLoad: TranscriptViewport?
    private var restoringHistory: Task<Void, Never>?
    private var revealing: Task<Void, Never>?
    private var highlighted: UUID?
    /// What the list shows, row for row.
    private var rows: [Row] = []
    let drafts: WindowDrafts
    /// Why the last action failed, until the next conversation is shown.
    private var problem: String?
    /// Set when the person sent something, so the list goes to it whatever was on screen.
    private var followsNext = false

    /// A row of the list: the one that loads earlier messages, a time caption, or a message.
    private enum Row: Equatable {
        case earlier(UUID?)
        case caption(UUID, String)
        case message(ShownMessage)

        var key: String {
            switch self {
            case .earlier: "earlier"
            case .caption(let id, _): "caption-\(id)"
            case .message(let message): "message-\(message.id)"
            }
        }
    }

    init(source: ChatSource, drafts: WindowDrafts) {
        self.drafts = drafts
        self.source = source
        root = Xaml.load(Self.layout) as! Grid
        title = Xaml.find(root, "Title")
        titleButton = Xaml.find(root, "TitleButton")
        detail = Xaml.find(root, "Detail")
        status = Xaml.find(root, "Status")
        working = Xaml.find(root, "Working")
        stopButton = Xaml.find(root, "Stop")
        showInMainButton = Xaml.find(root, "ShowInMain")
        messages = Xaml.find(root, "Messages")
        scrollToLatestButton = Xaml.find(root, "ScrollToLatest")
        banner = Xaml.find(root, "Banner")
        pause = Xaml.find(root, "Pause")
        pauseActions = Xaml.find(root, "PauseActions")
        composerBar = Xaml.find(root, "ComposerBar")
        composer = Xaml.find(root, "Composer")
        pendingFiles = Xaml.find(root, "PendingFiles")
        mentions = Xaml.find(root, "Mentions")
        emojiChoices = Xaml.find(root, "EmojiChoices")
        attach = Xaml.find(root, "Attach")
        microphone = Xaml.find(root, "Microphone")
        sendNow = Xaml.find(root, "SendNow")
        send = Xaml.find(root, "Send")
        // The first transcript can arrive before WinUI attaches the list and measures its rows.
        messages.loaded.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.observedScroller == nil, let scroll = self.scroller {
                    self.observedScroller = scroll
                    scroll.viewChanging.addHandler { [weak self, weak scroll] _, args in
                        MainActor.assumeIsolated {
                            guard let self, self.restoringHistory != nil, let scroll, let next = args?.nextView,
                                  abs(next.verticalOffset - scroll.verticalOffset) > 0.5 else { return }
                            self.cancelHistoryRestore()
                            self.followingLatest = false
                        }
                    }
                    scroll.viewChanged.addHandler { [weak self] _, args in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            self.updateScrollToLatest()
                            if let id = self.shown?.id { self.loadEarlier(id) }
                            guard args?.isIntermediate == false, self.readingOnLoad == nil, !self.followOnLoad else { return }
                            self.followingLatest = self.isAtEnd
                            self.savePosition()
                        }
                    }
                }
                guard self.followOnLoad else { return }
                self.followOnLoad = false
                self.restorePosition()
            }
        }
        // A narrower window can make the final message taller. Only follow it if the reader
        // was at the bottom before the resize. An explicit search or scroll takes precedence.
        messages.sizeChanged.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let args, args.previousSize.width > 0, self.followingLatest,
                      self.messages.isLoaded, self.readingOnLoad == nil, self.highlighted == nil else { return }
                self.scrollToEnd()
            }
        }
        let tryAgain = Button()
        tryAgain.content = "Try Again"
        tryAgain.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let chat = self.shown else { return }
                self.source.retry(chat.id)
            }
        }
        (Xaml.find(root, "BannerActions") as StackPanel).children.append(tryAgain)
        // Made here, as the banner's: a click on a button found in markup does not always arrive.
        let signIn = signInButton
        signIn.content = "Sign in…"
        signIn.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.signIn?(self.root)
            }
        }
        let retry = retryButton
        retry.content = "Retry"
        try? ToolTipService.setToolTip(retry, "Start the bots waiting for a sign-in again")
        retry.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.retryAfterSignIn?(self.root)
            }
        }
        unsuspendButton.content = "Unsuspend"
        unsuspendButton.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let bot = self.shown?.pause?.unsuspend else { return }
                self.unsuspend?(bot, self.root)
            }
        }
        kickButton.content = "Kick"
        kickButton.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let chat = self.shown, let bot = chat.pause?.kick else { return }
                self.kick?(bot, chat.id)
            }
        }
        pauseActions.children.append(signIn)
        pauseActions.children.append(retry)
        pauseActions.children.append(unsuspendButton)
        pauseActions.children.append(kickButton)
        composer.selectionChanged.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let emoji = self.emoji, emoji != self.emojiRequest() { self.dismissEmoji() }
                self.offerMentions()
            }
        }
        composer.textChanged.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let id = self.shown?.id else { return }
                let typed = self.typing
                self.typing = false
                let previous = self.drafts[id].draft.text
                let text = self.composer.text
                // Fast keystrokes can queue several TextChanged events for the same final text.
                // Only the first carries the key that opened the list.
                guard text != previous else { return }
                self.drafts[id].draft.text = text
                self.dismissEmoji()
                if typed, !self.composing, self.composer.focusState != .unfocused, let request = self.emojiRequest() {
                    // Deleting text after an existing shortcode must not expand it.
                    if request.isComplete, text.utf16.count <= previous.utf16.count { return }
                    self.dismissMentions()
                    self.emoji = request
                    if request.isComplete { self.insertEmoji(at: 0) } else { self.showEmoji() }
                } else {
                    self.offerMentions()
                }
            }
        }
        // Respect the IME's composition step before interpreting Enter as a send.
        composer.textCompositionStarted.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.composing = true
                self?.typing = false
                self?.dismissEmoji()
                self?.dismissMentions()
            }
        }
        composer.textCompositionEnded.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated { self?.composing = false }
        }
        composer.lostFocus.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.typing = false
                self?.dismissEmoji()
            }
        }
        composer.previewKeyDown.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let args else { return }
                let key = Shortcuts.pressed(args.key.rawValue)
                // Only a typed edit may open or expand a shortcode. Undo, paste, IME and restored drafts stay literal.
                self.typing = ComposerAction.editsShortcode(key.code, control: key.control, alt: key.alt, composing: self.composing)
                // Ctrl+Alt+V: Paste as Attachment, as the Mac's Option-Command-V.
                if key.code == 0x56, key.control, key.alt, !key.shift {
                    args.handled = true
                    self.pasteAttachments(textAsAttachment: true)
                    return
                }
                guard let action = ComposerAction.key(key.code, control: key.control, shift: key.shift, alt: key.alt,
                                                      composing: self.composing,
                                                      suggestion: self.emoji?.matches[self.emojiIndex].emoji ?? self.offered.first,
                                                      choosingEmoji: self.emoji != nil) else { return }
                args.handled = true
                switch action {
                case .complete(let name):
                    if self.emoji != nil { self.insertEmoji(at: self.emojiIndex) } else { self.complete(with: name) }
                case .moveEmoji(let step):
                    if let emoji = self.emoji {
                        self.emojiIndex = min(max(self.emojiIndex + step, 0), emoji.matches.count - 1)
                        self.showEmoji()
                    }
                case .dismiss:
                    self.dismissEmoji()
                    self.dismissMentions()
                case .send(let interrupt):
                    if self.send.isEnabled { self.sendDraft(interrupt: interrupt) }
                }
            }
        }
        send.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.sendDraft(interrupt: false) } }
        sendNow.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.sendDraft(interrupt: true) } }
        // With a menu to choose from, the button only opens it.
        microphone.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.recordVoice() } }
        root.unloaded.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.voice?.cancel() } }
        attach.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated { if self?.shown?.canSharePrivately != true { self?.chooseFiles() } }
        }
        for (title, action) in [("Attach Files…", { [weak self] in self?.chooseFiles() }),
                                (LinkShare.messageAction, { [weak self] in self?.sharePrivately() })] as [(String, @MainActor () -> Void)] {
            let item = MenuFlyoutItem()
            item.text = title
            item.click.addHandler { _, _ in MainActor.assumeIsolated { action() } }
            attachMenu.items.append(item)
        }
        stopButton.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.stopBot() } }
        scrollToLatestButton.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cancelHistoryRestore()
                self.scrollToEnd()
                self.updateScrollToLatest()
                self.savePosition()
            }
        }
        showInMainButton.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.showInMainWindow?() } }
        titleButton.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let chat = self.shown else { return }
                self.showProfile?(chat.id, self.titleButton, chat.id)
            }
        }
        // Pasting files or a picture attaches them, as does text long enough to take over the conversation; other text
        // pastes as text.
        composer.paste.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                self?.typing = false
                self?.dismissEmoji()
                guard let self, self.pasteAttachments(textAsAttachment: false) else { return }
                args?.handled = true
            }
        }
        // Paste as Attachment in the box's own menu, after its Paste, as the Mac's composer offers it. The menu comes with
        // the box's style, so it is there once the box is.
        composer.loaded.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.addPasteAsAttachment() } }
        // Files dropped anywhere on the conversation are attached.
        root.allowDrop = true
        root.dragOver.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let args, self?.composer.isEnabled == true else { return }
                args.acceptedOperation = .copy
            }
        }
        root.drop.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let id = self?.shown?.id, let args, let view = args.dataView else { return }
                let deferral = try? args.getDeferral()
                Task { @MainActor in
                    defer { try? deferral?.complete() }
                    guard let items = try? await view.getStorageItemsAsync().get() else { return }
                    var dropped: [URL] = []
                    for index in 0..<items.size {
                        if let path = items.getAt(index)?.path, !path.isEmpty { dropped.append(URL(fileURLWithPath: path)) }
                    }
                    self?.attachFiles(dropped, to: id)
                }
            }
        }
    }

    /// Shows the conversation, or draws it again after a change: only what changed.
    func show(_ chat: ShownChat) {
        let before = shown
        let isNew = before?.id != chat.id
        if isNew || chat.unavailable != nil { voice?.cancel() }
        if isNew {
            savePosition()
            cancelReveal()
            readingOnLoad = source.readingPosition(chat.id).map { $0.0.viewport(for: $0.1) }
            followOnLoad = false
            problem = nil
            typing = false
            dismissEmoji()
            dismissMentions()
        }
        shown = chat
        title.text = chat.title
        // A disabled button would grey the name; one without a profile to show only does not take clicks.
        titleButton.isHitTestVisible = showProfile != nil
        detail.text = problem ?? chat.detail
        composerBar.visibility = .visible
        if let line = chat.status {
            status.text = line.line
            status.opacity = line.isStale ? 0.6 : 1
            status.visibility = .visible
        } else {
            status.visibility = .collapsed
        }
        working.visibility = chat.isWorking ? .visible : .collapsed
        // A background shown or taken away draws the rows again: keep the reader's place, or the newest message for one
        // at the bottom, as switching conversations does. One being restored already is kept.
        if !isNew, !followsNext, readingOnLoad == nil, !followOnLoad, (chat.background == nil) != (backgroundShown == nil) {
            readingOnLoad = currentPosition()
        }
        let restyled = showBackground(chat.background)
        if let unreachable = chat.unreachable {
            (Xaml.find(root, "BannerTitle") as TextBlock).text = unreachable.title
            (Xaml.find(root, "BannerAdvice") as TextBlock).text = unreachable.advice.map { "• " + $0 }.joined(separator: "\n")
            banner.visibility = .visible
        } else {
            banner.visibility = .collapsed
        }
        showPause(chat.pause)
        stopButton.visibility = chat.canStop ? .visible : .collapsed
        showInMainButton.visibility = showInMainWindow != nil ? .visible : .collapsed
        composer.isEnabled = chat.unavailable == nil
        attach.isEnabled = composer.isEnabled
        microphone.isEnabled = composer.isEnabled
        attach.flyout = shown?.canSharePrivately == true ? attachMenu : nil
        composer.placeholderText = chat.unavailable ?? "Message \(chat.title)"
        let draft = drafts[chat.id].draft.text
        if drafts.takeMissingNotice(chat.id) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await Dialog.tell("Missing attachment", ConversationDrafts.missingFileNote, over: self.root)
            }
        }
        if isNew, composer.text != draft { composer.text = draft }
        if isNew {
            showFiles()
            offerMentions()
        }
        updateSendState()
        guard isNew || restyled || before?.messages != chat.messages || before?.hasEarlier != chat.hasEarlier else { return }
        let follows = isNew || followsNext || (followingLatest && (isAtEnd || restyled))
        followsNext = false
        if isNew {
            rows = []
            messages.items.clear()
        }
        update(to: Self.rows(of: chat))
        if isNew || (readingOnLoad != nil && !chat.messages.isEmpty) { restorePosition() }
        else if follows { scrollToEnd() }
        updateScrollToLatest()
    }

    /// The InfoBar over the composer: why the bot waits, Sign in… and Retry while it waits for a sign-in, Unsuspend while
    /// it is suspended, and Kick while only that starts it again, as the Mac's pause bar. A suspension is informational, as
    /// the Mac shows it in grey.
    private func showPause(_ paused: ShownChat.Pause?) {
        guard let paused else {
            pause.isOpen = false
            return
        }
        pause.title = paused.summary
        pause.message = paused.detail ?? ""
        pause.severity = paused.isProblem || paused.needsSignIn ? .warning : .informational
        let signsIn = paused.needsSignIn && signIn != nil
        let unsuspends = paused.unsuspend != nil && unsuspend != nil
        let kicks = !signsIn && !unsuspends && paused.kick != nil && kick != nil
        signInButton.visibility = signsIn ? .visible : .collapsed
        retryButton.visibility = signsIn ? .visible : .collapsed
        unsuspendButton.visibility = unsuspends ? .visible : .collapsed
        kickButton.visibility = kicks ? .visible : .collapsed
        pauseActions.visibility = signsIn || unsuspends || kicks ? .visible : .collapsed
        pause.isOpen = true
    }

    func showProblem(_ problem: String, detail: String) {
        voice?.cancel()
        savePosition()
        cancelReveal()
        shown = nil
        typing = false
        dismissEmoji()
        dismissMentions()
        rows = []
        titleButton.isHitTestVisible = false
        title.text = problem
        self.detail.text = detail
        showBackground(nil)
        status.visibility = .collapsed
        working.visibility = .collapsed
        stopButton.visibility = .collapsed
        showInMainButton.visibility = .collapsed
        banner.visibility = .collapsed
        showPause(nil)
        messages.items.clear()
        scrollToLatestButton.visibility = .collapsed
        composer.isEnabled = false
        send.isEnabled = false
        composerBar.visibility = .collapsed
    }

    // MARK: The list

    private static func rows(of chat: ShownChat) -> [Row] {
        var rows: [Row] = chat.hasEarlier ? [.earlier(chat.messages.first?.id)] : []
        for (index, message) in chat.messages.enumerated() {
            if let caption = TranscriptTimestamp.caption(for: message.createdAt, after: index > 0 ? chat.messages[index - 1].createdAt : nil) {
                rows.append(.caption(message.id, caption))
            }
            rows.append(.message(message))
        }
        return rows
    }

    /// Brings the list to `new` by inserting, replacing and removing rows, so the rest keep their place on screen.
    private func update(to new: [Row]) {
        guard let chat = shown, let list = messages.items else { return }
        var index = 0
        for row in new {
            if index < rows.count, rows[index].key == row.key {
                if rows[index] != row { list.setAt(UInt32(index), element(for: row, in: chat.id)) }
            } else if let found = rows[index...].firstIndex(where: { $0.key == row.key }) {
                // Rows before it went away.
                for _ in index..<found { list.removeAt(UInt32(index)) }
                rows.removeSubrange(index..<found)
                if rows[index] != row { list.setAt(UInt32(index), element(for: row, in: chat.id)) }
            } else {
                list.insertAt(UInt32(index), element(for: row, in: chat.id))
                rows.insert(row, at: index)
            }
            rows[index] = row
            index += 1
        }
        while rows.count > new.count {
            list.removeAt(UInt32(new.count))
            rows.removeLast()
        }
    }

    private func element(for row: Row, in id: String) -> UIElement {
        switch row {
        case .earlier: return earlierMessages(in: id)
        case .caption(_, let text): return carded(notice(text), notice: true)
        case .message(let message):
            let item = message.isNotice ? carded(notice(message, in: id), notice: true) : carded(self.row(for: message, in: id), notice: false)
            guard message.id == highlighted else { return item }
            let wrapper = Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
              <Grid Background="{ThemeResource AccentFillColorDefaultBrush}" Opacity="0.16" CornerRadius="6"/>
              <Grid Background="{ThemeResource AccentFillColorDefaultBrush}" Width="3" HorizontalAlignment="Left" CornerRadius="2"/>
            </Grid>
            """) as! Grid
            wrapper.children.append(item)
            return wrapper
        }
    }

    private func carded(_ item: UIElement, notice: Bool) -> UIElement {
        backgroundShown == nil ? item : BackgroundArt.card(item, notice: notice)
    }

    /// Scroll even if this conversation was already selected. Cancel a pending jump when the
    /// person picks another result or leaves the conversation.
    func revealMessage(_ messageID: UUID, in chatID: String) {
        cancelReveal()
        guard shown?.id == chatID else { return }
        followOnLoad = false
        readingOnLoad = nil
        followingLatest = false
        revealing = Task { @MainActor [weak self, source] in
            do {
                let chat = try await source.transcript(revealing: messageID, in: chatID)
                guard !Task.isCancelled, self?.shown?.id == chatID else { return }
                guard source.listedChatIDs.contains(chatID) else { return }
                guard let chat else {
                    self?.showFailure("Couldn’t load this message.")
                    return
                }
                self?.problem = nil
                self?.show(chat)
                self?.highlighted = messageID
                self?.redrawMessage(messageID, scroll: true)
                try await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.clearHighlight()
            } catch {
                guard !Task.isCancelled, self?.shown?.id == chatID else { return }
                self?.showFailure(error.localizedDescription)
            }
        }
    }

    private func cancelHistoryRestore() {
        guard let task = restoringHistory else { return }
        task.cancel()
        restoringHistory = nil
        readingOnLoad = nil
    }

    func cancelReveal() {
        cancelHistoryRestore()
        revealing?.cancel()
        revealing = nil
        clearHighlight()
    }

    private func clearHighlight() {
        guard let highlighted else { return }
        self.highlighted = nil
        redrawMessage(highlighted, scroll: false)
    }

    private func redrawMessage(_ messageID: UUID, scroll: Bool) {
        guard let chat = shown, let list = messages.items,
              let index = rows.firstIndex(where: { $0.key == "message-\(messageID)" }) else { return }
        let item = element(for: rows[index], in: chat.id)
        list.setAt(UInt32(index), item)
        guard scroll else { return }
        try? messages.updateLayout()
        try? messages.scrollIntoView(item)
        try? messages.updateLayout()
        if chat.messages.last?.id == messageID { scrollToEnd() }
    }

    /// The ListView's own scroller, from its template.
    private var scroller: ScrollViewer? { Self.scroller(in: messages) }

    private static func scroller(in element: DependencyObject) -> ScrollViewer? {
        if let scroller = element as? ScrollViewer { return scroller }
        let count = (try? VisualTreeHelper.getChildrenCount(element)) ?? 0
        for index in 0..<max(0, count) {
            if let child = try? VisualTreeHelper.getChild(element, index), let found = scroller(in: child) { return found }
        }
        return nil
    }

    /// Store the first visible message, independent of the list's estimated total height.
    func savePosition() {
        guard !followOnLoad, let chat = shown, readingOnLoad == nil, let (store, id) = source.readingPosition(chat.id),
              let position = currentPosition() else { return }
        do { try store.save(position, for: id) }
        catch { showFailure(error.localizedDescription) }
    }

    /// Where the reader is in the rows shown: the first visible message, or the bottom.
    private func currentPosition() -> TranscriptViewport? {
        guard messages.isLoaded, let scroll = scroller, scroll.viewportHeight > 0, !rows.isEmpty else { return nil }
        var position = TranscriptViewport()
        if !isAtEnd {
            guard let children = messages.itemsPanelRoot?.children else { return nil }
            var first: (index: Int, id: UUID, clipped: Double)?
            for index in 0..<children.size {
                guard let child = children.getAt(index),
                      let item = try? messages.indexFromContainer(child), rows.indices.contains(Int(item)),
                      case .message(let message) = rows[Int(item)],
                      let transform = try? child.transformToVisual(messages),
                      let point = try? transform.transformPoint(.init(x: 0, y: 0)),
                      point.y + child.renderSize.height > 0, Double(point.y) < scroll.viewportHeight else { continue }
                if Int(item) < (first?.index ?? Int.max) {
                    first = (Int(item), message.id, max(0, -Double(point.y)))
                }
            }
            // The header may be clipped even though its message is still readable.
            // With an anchor, keep only the distance into that row. Without one, use the list offset.
            position = TranscriptViewport(offset: first?.clipped ?? scroll.verticalOffset,
                                          isAtBottom: false, messageID: first?.id)
        }
        return position
    }

    /// A virtualized container can still report its old coordinates after scrollIntoView.
    /// Only adjust the inset once the requested row is actually at the leading edge.
    static func restoredOffset(current: Double, rowTop: Double, rowHeight: Double, clipped: Double,
                               maximum: Double) -> Double? {
        guard abs(rowTop) <= 1, clipped > 0, clipped < rowHeight else { return nil }
        return min(max(0, current + rowTop + clipped), maximum)
    }

    private func restorePosition() {
        // A paired bot can appear before its history. Keep the saved row until the first page arrives.
        guard !rows.isEmpty else { return }
        guard messages.isLoaded else { followOnLoad = true; return }
        // Refreshes during paging can redraw the list. Only the task that requested the saved
        // message should position it, and only while the reader has left the viewport alone.
        guard restoringHistory == nil else { return }
        if let chat = shown, let target = readingOnLoad?.messageID, readingOnLoad?.isAtBottom == false,
           (chat.hasEarlier || chat.loadingHistory), !chat.messages.contains(where: { $0.id == target }) {
            followingLatest = false
            let id = chat.id
            restoringHistory = source.restoreTranscript(at: target, in: id) { [weak self] loaded in
                guard let self, self.shown?.id == id else { return }
                if let loaded { self.show(loaded) }
                guard !Task.isCancelled else { return }
                self.restoringHistory = nil
                guard loaded != nil else {
                    self.readingOnLoad = nil
                    self.scrollToEnd()
                    return
                }
                self.restorePosition()
            }
            return
        }
        defer { readingOnLoad = nil }
        followingLatest = readingOnLoad?.isAtBottom ?? true
        if let position = readingOnLoad, !position.isAtBottom, position.messageID == nil {
            try? messages.updateLayout()
            if let scroll = scroller {
                _ = try? scroll.changeView(nil, min(position.offset, scroll.scrollableHeight), nil, true)
                return
            }
        }
        guard let target = readingOnLoad?.messageID, let list = messages.items,
              let index = rows.firstIndex(where: { $0.key == "message-\(target)" }) else {
            scrollToEnd()
            return
        }
        try? messages.updateLayout()
        try? messages.scrollIntoView(list.getAt(UInt32(index)), .leading)
        try? messages.updateLayout()
        guard let clipped = readingOnLoad?.offset, clipped > 0, let scroll = scroller,
              let children = messages.itemsPanelRoot?.children else { return }
        for i in 0..<children.size {
            guard let child = children.getAt(i), (try? messages.indexFromContainer(child)) == Int32(index),
                  let transform = try? child.transformToVisual(messages),
                  let origin = try? transform.transformPoint(.init(x: 0, y: 0)),
                  let offset = Self.restoredOffset(current: scroll.verticalOffset, rowTop: Double(origin.y),
                                                   rowHeight: Double(child.renderSize.height), clipped: clipped,
                                                   maximum: scroll.scrollableHeight) else { continue }
            _ = try? scroll.changeView(nil, offset, nil, true)
            break
        }
    }

    /// Scrolled to the newest message, or near enough.
    private var isAtEnd: Bool {
        guard let scroller else { return true }
        return scroller.verticalOffset >= scroller.scrollableHeight - 48
    }

    /// To the very end, once the rows just changed are measured, so a row that grew is shown whole.
    private func scrollToEnd() {
        guard let list = messages.items, list.size > 0 else { return }
        guard messages.isLoaded else {
            followOnLoad = true
            return
        }
        try? messages.updateLayout()
        followingLatest = true
        try? messages.scrollIntoView(list.getAt(list.size - 1))
        try? messages.updateLayout()
        guard let scroll = scroller else { return }
        for _ in 0..<3 {
            let end = scroll.scrollableHeight
            _ = try? scroll.changeView(nil, end, nil, true)
            try? messages.updateLayout()
            if abs(scroll.scrollableHeight - scroll.verticalOffset) < 1 { break }
        }
    }

    /// The row over the first message while there are earlier ones: reaching it loads the page before, as on the Mac. It
    /// is drawn again for each page, keyed by its first message, so a page too short to move it off screen loads the next.
    private func earlierMessages(in id: String) -> UIElement {
        let row = Xaml.load(Self.earlierRow) as! Grid
        row.loaded.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.loadEarlier(id) } }
        return row
    }

    /// Loads the page before the first message shown while the reader is near the top, unless a page is on its way or a
    /// saved place or a search result is being brought into view, which loads pages itself.
    private func loadEarlier(_ id: String) {
        guard let chat = shown, chat.id == id, chat.hasEarlier, !chat.loadingHistory, !loadingEarlier,
              restoringHistory == nil, revealing == nil, let scroll = scroller,
              scroll.verticalOffset < max(scroll.viewportHeight, 200) else { return }
        let attempt = "\(id)|\(chat.messages.first?.id.uuidString ?? "")|\(chat.unreachable == nil)"
        guard attempt != earlierFailed else { return }
        loadingEarlier = true
        Task { @MainActor in
            defer { loadingEarlier = false }
            do {
                try await source.loadEarlier(id)
                earlierFailed = nil
            } catch {
                earlierFailed = attempt
                if shown?.id == id { showFailure(error.localizedDescription) }
            }
        }
    }

    /// Scroll to Latest shows once the reader is more than a screen above the newest message, as on the Mac.
    private func updateScrollToLatest() {
        guard shown != nil, let scroll = scroller, scroll.viewportHeight > 0 else {
            scrollToLatestButton.visibility = .collapsed
            return
        }
        let far = scroll.scrollableHeight - scroll.verticalOffset > scroll.viewportHeight
        scrollToLatestButton.visibility = far ? .visible : .collapsed
    }

    // MARK: Composing

    private func recordVoice() {
        guard voice == nil, let chat = shown, chat.unavailable == nil else { return }
        let id = chat.id
        let files = drafts[id].files
        let dialog = VoiceComposer(over: root, title: chat.title, fileCount: files.count) { [weak self] recording in
            guard let self, self.shown?.id == id, self.shown?.unavailable == nil else {
                throw LinkError("This conversation is no longer available.")
            }
            self.followsNext = true
            try await self.drafts.sendVoice(recording, files: files, to: id, through: self.source)
        }
        voice = dialog
        Task { [weak self] in
            await dialog.show()
            self?.voice = nil
        }
    }

    func syncDraft(_ id: String, filesChanged: Bool) {
        guard shown?.id == id else { return }
        let text = drafts[id].draft.text
        if composer.text != text {
            typing = false
            dismissEmoji()
            composer.text = text
        }
        if filesChanged { showFiles() }
        updateSendState()
    }

    private func updateSendState() {
        guard let chat = shown else { return }
        let canSend = composer.isEnabled && drafts[chat.id].canSend
        send.isEnabled = canSend
        sendNow.visibility = chat.isWorking ? .visible : .collapsed
        sendNow.isEnabled = canSend
    }

    // MARK: Emoji

    private static let recentEmojiKey = "Noodle.composer.recentEmoji"

    private func emojiRequest() -> EmojiCompletion? {
        let selection = NSRange(location: Int(composer.selectionStart), length: Int(composer.selectionLength))
        return EmojiCompletion.request(in: composer.text, selection: selection,
                                       recent: UserDefaults.standard.stringArray(forKey: Self.recentEmojiKey) ?? [])
    }

    private func dismissEmoji() {
        guard emoji != nil else { return }
        emoji = nil
        emojiIndex = 0
        emojiChoices.children.clear()
        emojiChoices.visibility = .collapsed
    }

    private func insertEmoji(at index: Int) {
        guard let emoji, !composing, emoji.matches.indices.contains(index), emojiRequest() == emoji else { return dismissEmoji() }
        let value = emoji.matches[index].emoji
        dismissEmoji()
        typing = false
        // Replace only the selection so the TextBox owns the undo transaction.
        composer.selectionStart = Int32(emoji.range.location)
        composer.selectionLength = Int32(emoji.range.length)
        composer.selectedText = value
        composer.selectionStart = Int32(emoji.range.location + value.utf16.count)
        composer.selectionLength = 0
        var recent = UserDefaults.standard.stringArray(forKey: Self.recentEmojiKey) ?? []
        recent.removeAll { $0 == value }
        UserDefaults.standard.set([value] + Array(recent.prefix(19)), forKey: Self.recentEmojiKey)
        UserDefaults.standard.synchronize()
    }

    private func showEmoji() {
        guard let emoji else { return }
        let matches = emoji.matches
        let start = max(0, emojiIndex - 4)
        emojiChoices.children.clear()
        for index in start..<min(start + 5, matches.count) {
            let match = matches[index]
            let style = index == emojiIndex ? "AccentButtonStyle" : "SubtleButtonStyle"
            let row = Xaml.load("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Stretch"
                    HorizontalContentAlignment="Left" IsTabStop="False" AllowFocusOnInteraction="False"
                    AutomationProperties.Name="\(match.name)" Style="{StaticResource \(style)}" BorderThickness="0" Padding="8,4">
              <TextBlock Text="\(match.emoji)  :\(match.name):" TextTrimming="CharacterEllipsis"/>
            </Button>
            """) as! Button
            row.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.insertEmoji(at: index) } }
            emojiChoices.children.append(row)
        }
        if let transform = try? composer.transformToVisual(root),
           let rect = try? composer.getRectFromCharacterIndex(composer.selectionStart - 1, true),
           let caret = try? transform.transformPoint(.init(x: rect.x, y: rect.y)) {
            let x = max(0, min(Double(caret.x), root.actualWidth - emojiChoices.width - 4))
            let y = max(0, min(root.actualHeight - Double(caret.y) + 4, root.actualHeight - 200))
            emojiChoices.margin = Thickness(left: x, top: 0, right: 0, bottom: y)
        }
        emojiChoices.visibility = .visible
        if let peer = try? FrameworkElementAutomationPeer.createPeerForElement(composer) {
            let label = "\(matches[emojiIndex].name), \(emojiIndex + 1) of \(matches.count)"
            try? peer.raiseNotificationEvent(.other, .mostRecent, label, "Composer.Emoji")
        }
    }

    // MARK: Mentions

    /// The names offered for the @ being typed, as the Mac's composer offers them.
    private var offered: [String] = []

    private func offerMentions() {
        guard let chat = shown, !composing, emoji == nil else { return }
        let text = composer.text
        let selection = NSRange(location: Int(composer.selectionStart), length: Int(composer.selectionLength))
        mention = AgentNameCompletion.request(in: text, selection: selection)
        guard let request = mention else { return dismissMentions() }
        let candidates = source.mentions(in: chat.id)
        let participants = request.matches(people: candidates.filter(\.participant).map(\.name))
        let others = request.matches(people: candidates.filter { !$0.participant }.map(\.name))
        offered = Array((participants + others.filter { !participants.contains($0) }).prefix(6))
        mentions.children.clear()
        mentions.visibility = offered.isEmpty ? .collapsed : .visible
        let descriptions = MentionCandidate.showDescriptions
        for name in offered {
            guard let bot = candidates.first(where: { $0.name == name }) else { continue }
            let button = Button()
            button.horizontalAlignment = .stretch
            button.horizontalContentAlignment = .stretch
            let label = Xaml.load("""
            <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TextTrimming="CharacterEllipsis"/>
            """) as! TextBlock
            label.text = bot.label(descriptions: descriptions)
            button.content = label
            button.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.complete(with: name) } }
            mentions.children.append(button)
        }
    }

    /// Reply, from a group member's profile: the message starts by addressing them, as on the Mac.
    func reply(to name: String) {
        composer.text = ComposerReply.addressing(name, draft: composer.text)
        composer.selectionStart = Int32(composer.text.utf16.count)
        _ = try? composer.focus(.programmatic)
    }

    /// Writes the chosen bot's plain name where the @ and what followed it were.
    private func complete(with name: String) {
        let selection = NSRange(location: Int(composer.selectionStart), length: Int(composer.selectionLength))
        guard let mention, AgentNameCompletion.request(in: composer.text, selection: selection) == mention,
              let range = Range(mention.range, in: composer.text) else { return dismissMentions() }
        var text = composer.text
        let replacement = mention.replacement(name: name, in: text)
        let caret = text[..<range.lowerBound].utf16.count + replacement.utf16.count
        text.replaceSubrange(range, with: replacement)
        composer.text = text
        composer.selectionStart = Int32(caret)
        dismissMentions()
        _ = try? composer.focus(.programmatic)
    }

    private func dismissMentions() {
        mention = nil
        offered = []
        mentions.children.clear()
        mentions.visibility = .collapsed
    }

    private func chooseFiles() {
        guard let id = shown?.id else { return }
        Task { @MainActor in
            guard let picked = await pickFiles?(), !picked.isEmpty else { return }
            attachFiles(picked, to: id)
        }
    }

    /// Shares with the conversation's bot, or answers its `request`.
    private func sharePrivately(answering request: LinkShare? = nil) {
        guard let id = shown?.id, let name = shown?.title else { return }
        Task { @MainActor [source, root, pickFiles] in
            await PrivateShareForm(bot: name, request: request, pickFiles: pickFiles).run(over: root) { items, note, expiry in
                try await source.share(items, in: id, answering: request?.id, note: note, for: expiry)
            }
        }
    }

    private func endShare(_ share: LinkShare, in id: String) {
        Task { @MainActor [source, root] in
            do { try await source.endShare(share.id, in: id) } catch {
                await Dialog.tell("That didn’t work", error.localizedDescription, over: root)
            }
        }
    }

    private static let pasteAsAttachment = "Paste as Attachment"

    private func addPasteAsAttachment() {
        guard composerMenu == nil, let flyout = composer.contextFlyout as? TextCommandBarFlyout else { return }
        composerMenu = flyout
        flyout.opening.addHandler { [weak self, weak flyout] _, _ in
            MainActor.assumeIsolated {
                guard let flyout, let commands = flyout.secondaryCommands else { return }
                for index in 0..<commands.size where (commands.getAt(index) as? AppBarButton)?.label == Self.pasteAsAttachment { return }
                let item = AppBarButton()
                item.label = Self.pasteAsAttachment
                item.keyboardAcceleratorTextOverride = "Ctrl+Alt+V"
                item.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.pasteAttachments(textAsAttachment: true) } }
                var place = commands.size
                for index in 0..<commands.size where (commands.getAt(index) as? AppBarButton)?.label == "Paste" { place = index + 1 }
                commands.insertAt(place, item)
            }
        }
    }

    /// Attaches what the clipboard holds, as the Mac's composer does, to the conversation on screen: whether the paste was
    /// handled, as it is for text that should stay out of the box even when it could not be attached.
    @discardableResult private func pasteAttachments(textAsAttachment: Bool) -> Bool {
        guard let id = shown?.id, composer.isEnabled else { return false }
        var files: [URL] = []
        let handled = AttachmentTransfer.paste(Clipboard.pastedPayloads(textAsAttachment: textAsAttachment)) { payload in
            guard let file = try? Clipboard.file(for: payload) else { return false }
            files.append(file)
            return true
        }
        if !files.isEmpty { attachFiles(files, to: id) }
        return handled
    }

    private func attachFiles(_ urls: [URL], to id: String) {
        guard let chat = source.chat(id), chat.unavailable == nil else { return }
        // Folders cannot be sent; only files.
        let picked = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
        var existing = Set(drafts[id].files)
        drafts[id].files.append(contentsOf: picked.filter { existing.insert($0).inserted })
    }

    /// The files waiting to go with the next message, each with a button that takes it out.
    private func showFiles() {
        pendingFiles.children.clear()
        let waiting = shown.map { drafts[$0.id].files } ?? []
        pendingFiles.visibility = waiting.isEmpty ? .collapsed : .visible
        for file in waiting {
            let name = MessageText.escaped(file.lastPathComponent)
            let chip = Xaml.load("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="8,4"
                    ToolTipService.ToolTip="Remove \(name)" AutomationProperties.Name="Remove \(name)">
              <StackPanel Orientation="Horizontal" Spacing="6">
                <FontIcon Glyph="&#xE8A5;" FontSize="14"/>
                <TextBlock Text="\(name)" MaxWidth="220" TextTrimming="CharacterEllipsis"/>
                <FontIcon Glyph="&#xE711;" FontSize="10" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
            """) as! Button
            chip.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let chat = self.shown else { return }
                    self.drafts[chat.id].files.removeAll { $0 == file }
                }
            }
            pendingFiles.children.append(chip)
        }
    }

    /// The message shows at once; the Hub's answer, or a failure to deliver it, shows under it. Send Immediately
    /// ends the bot's turn so it reads the message now.
    private func sendDraft(interrupt: Bool) {
        guard let chat = shown else { return }
        let entry = drafts[chat.id]
        guard entry.canSend else { return }
        let token = drafts.beginSend(entry, in: chat.id)
        _ = drafts.take(chat.id)
        cancelHistoryRestore()
        readingOnLoad = nil
        followsNext = true
        perform { [drafts, source] in
            defer { drafts.finishSend(token, in: chat.id) }
            do {
                try await source.send(entry.draft.text, files: entry.files, to: chat.id, interrupt: interrupt)
            } catch {
                // Not taken, as when a file was moved away: the words and files come back to be sent again.
                drafts.restore(entry, in: chat.id, ifSending: token)
                throw error
            }
        }
    }

    /// Stops the bot on screen, from Stop or its shortcut; nothing while it is not working.
    func stopBot() {
        guard let chat = shown, chat.canStop else { return }
        perform { [source] in try await source.stop(chat.id) }
    }

    /// Says under the conversation's name why something the person asked for failed.
    func showFailure(_ text: String) {
        problem = text
        detail.text = text
    }

    /// Runs what the person asked for, saying under the conversation's name why it failed, if it did.
    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        let id = shown?.id
        Task { @MainActor in
            do {
                try await work()
            } catch {
                if shown?.id == id { showFailure(error.localizedDescription) }
                else { await Dialog.tell("That didn't work", error.localizedDescription, over: root) }
            }
        }
    }

    // MARK: Messages

    /// A message's picture, author, time, task and words, here and in the choosers' previews.
    static func messageElement(_ message: ShownMessage, mentions: [ShownMention] = [],
                               open: (@MainActor (ShownMention, FrameworkElement) -> Void)? = nil,
                               decorate: ((Int, FrameworkElement, StackPanel) -> Void)? = nil,
                               saveTable: ((MessageTable) -> Void)? = nil) -> Grid {
        let row = Xaml.load(Self.messageRow) as! Grid
        let picture: Grid = Xaml.find(row, "Picture")
        picture.children.append(BotAvatar.element(message.picture, name: message.author, size: 32))
        (Xaml.find(row, "Author") as TextBlock).text = message.author
        (Xaml.find(row, "Time") as TextBlock).text = message.createdAt.formatted(date: .omitted, time: .shortened)
        if let task = message.task {
            let label: TextBlock = Xaml.find(row, "Task")
            label.text = "About the task " + task
            label.visibility = .visible
        }
        // A voice message's player says it all: its "Voice message" words are left out, as on the Mac.
        // What the person shared shows as its card; a bot's request says why in its own words above one.
        if message.showsBody {
            let body: Grid = Xaml.find(row, "Body")
            body.children.append(MessageBody.element(message.body, mentions: mentions, open: open, decorate: decorate) { table in saveTable?(table) })
        }
        return row
    }

    private func row(for message: ShownMessage, in id: String) -> UIElement {
        let mentions = shown?.mentionable ?? []
        var open: (@MainActor (ShownMention, FrameworkElement) -> Void)?
        if showProfile != nil {
            open = { [weak self] (mention: ShownMention, target: FrameworkElement) in self?.showProfile?(mention.chat, target, id) }
        }
        let parts = message.showsBody ? MessageSegment.reactionParts(in: message.body, layout: MessageBody.layout) : []
        let multiple = parts.count + message.attachments.count > 1
        var remaining: [ShownReaction] = []
        var textReactions: [Int: [ShownReaction]] = [:]
        var fileReactions: [UUID: [ShownReaction]] = [:]
        for reaction in message.reactions {
            if let file = reaction.part?.attachmentID, message.attachments.contains(where: { $0.id == file }) {
                fileReactions[file, default: []].append(reaction)
            } else if let index = reaction.part?.segmentIndex(in: message.body, layout: MessageBody.layout) {
                textReactions[index, default: []].append(reaction)
            } else {
                remaining.append(reaction)
            }
        }
        func badges(_ selected: [ShownReaction]?, under panel: StackPanel) {
            guard let selected else { return }
            let strip = StackPanel()
            strip.orientation = .horizontal
            strip.spacing = 4
            showReactions(selected, in: strip, on: message, in: id)
            panel.children.append(strip)
        }
        let row = Self.messageElement(message, mentions: mentions, open: open, decorate: { [self] index, element, panel in
            // Keep the table's CSV actions. A single bubble uses the row's existing menu.
            let existing = element.contextFlyout as? MenuFlyout
            if multiple || existing != nil {
                let menu = existing ?? copyMenu(message.body)
                let part = multiple && parts.indices.contains(index) ? parts[index] : nil
                addReactions(to: menu, on: message, in: id, part: part)
                element.contextFlyout = menu
            }
            badges(textReactions.removeValue(forKey: index), under: panel)
        }, saveTable: { [weak self] table in self?.saveTable?(table) })
        // A bot's picture opens its profile, as on the Mac.
        if let chat = message.authorChat, showProfile != nil {
            let holder: Grid = Xaml.find(row, "Picture")
            let button = Xaml.load("""
            <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Padding="0" BorderThickness="0" CornerRadius="16"
                    Background="Transparent" ToolTipService.ToolTip="Show Profile"
                    AutomationProperties.Name="\(MessageText.escaped("Show \(message.author)’s profile"))"/>
            """) as! Button
            button.content = BotAvatar.element(message.picture, name: message.author, size: 32)
            holder.children.clear()
            holder.children.append(button)
            button.click.addHandler { [weak self] sender, _ in
                MainActor.assumeIsolated {
                    guard let target = sender as? FrameworkElement else { return }
                    self?.showProfile?(chat, target, id)
                }
            }
        }
        let page = message.isNotice ? nil : LinkCard.url(in: message.body, attached: message.attachments.compactMap(\.url))
        if !message.attachments.isEmpty || page != nil {
            let list: StackPanel = Xaml.find(row, "Attachments")
            if let page { list.children.append(LinkCard.element(page)) }
            for attachment in message.attachments {
                var live: (() -> Void)?
                if !DesktopSource.isLocal(id), LiveCard.item(in: attachment.url) != nil, let openLiveCard {
                    live = { openLiveCard(attachment, id) }
                }
                let element: FrameworkElement
                if let live, let noodletPreview, case .noodlet? = LiveCard.item(in: attachment.url),
                   let button = NoodletHover.button(title: attachment.title ?? "Noodlet", image: attachment.image,
                                                    load: { await noodletPreview(attachment, id) }, open: live) {
                    element = button
                } else {
                    element = AttachmentView.element(attachment, in: id, file: { [source] in try await source.file(of: attachment, in: id) },
                                                     thumbnail: { [source] in await source.thumbnail(of: attachment, in: id) }, live: live)
                }
                let menu = attachmentMenu(attachment, in: id, element: element) ?? copyMenu(message.body)
                addReactions(to: menu, on: message, in: id, part: multiple ? ReactionPart(attachmentID: attachment.id) : nil)
                element.contextFlyout = menu
                list.children.append(element)
                badges(fileReactions[attachment.id], under: list)
            }
            list.visibility = .visible
        }
        if let request = message.toolRequest {
            let list: StackPanel = Xaml.find(row, "Attachments")
            list.children.append(ToolRequestCard.element(request, host: source.toolHost(in: id), root: root))
            list.visibility = .visible
        }
        if let shown = message.share {
            let list: StackPanel = Xaml.find(row, "Attachments")
            list.children.append(PrivateShareCard.element(shown.share, answer: { [weak self] in self?.sharePrivately(answering: $0) },
                                                          end: { [weak self] in self?.endShare($0, in: id) }))
            list.visibility = .visible
        }
        // Legacy reactions and targets this layout can't show stay in the original row.
        remaining.append(contentsOf: textReactions.values.joined())
        if !remaining.isEmpty {
            showReactions(remaining, in: Xaml.find(row, "Reactions"), on: message, in: id)
        }
        let menu = copyMenu(message.body)
        addReactions(to: menu, on: message, in: id, part: nil)
        row.contextFlyout = menu
        if let delivery = message.delivery {
            let label: TextBlock = Xaml.find(row, "Delivery")
            label.text = delivery
            label.visibility = .visible
        }
        if message.canTryAgain || message.canDiscard {
            (Xaml.find(row, "Unsent") as StackPanel).visibility = .visible
            let tryAgain: Button = Xaml.find(row, "TryAgain"), discard: Button = Xaml.find(row, "Discard")
            tryAgain.visibility = message.canTryAgain ? .visible : .collapsed
            discard.visibility = message.canDiscard ? .visible : .collapsed
            tryAgain.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated { self?.perform { [source = self?.source] in await source?.tryAgain(message.id, in: id) } }
            }
            discard.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.source.discard(message.id, in: id) } }
        }
        return row
    }

    private func copyMenu(_ body: String) -> MenuFlyout {
        let menu = MenuFlyout()
        let copy = MenuFlyoutItem()
        copy.text = "Copy"
        copy.click.addHandler { _, _ in Clipboard.copy(body) }
        menu.items.append(copy)
        return menu
    }

    private func showReactions(_ reactions: [ShownReaction], in list: StackPanel, on message: ShownMessage, in id: String) {
        let canReact = message.canReact && !source.reactions.isEmpty
        for reaction in reactions {
            let change: ((String) -> Void)? = canReact ? { [weak self] replacement in
                self?.changeReaction(reaction.emoji, to: replacement, on: message.id, in: id, part: reaction.part)
            } : nil
            let remove: (() -> Void)? = canReact ? { [weak self] in
                self?.react(reaction.emoji, present: false, on: message.id, in: id, part: reaction.part)
            } : nil
            list.children.append(ReactionView.element(reaction, choices: source.reactions, change: change, remove: remove))
        }
        list.visibility = .visible
    }

    /// React: the Mac's twelve, each checked once the person chose it, which choosing again takes back, then Other Emoji…
    /// for any other, as the Mac's More Emoji…; then a separator before the rest of the menu, at its top.
    private func addReactions(to menu: MenuFlyout, on message: ShownMessage, in id: String, part: ReactionPart?) {
        guard message.canReact && !source.reactions.isEmpty else { return }
        let react = MenuFlyoutSubItem()
        react.text = "React"
        react.icon = Xaml.load(#"<FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="&#xE76E;"/>"#) as? IconElement
        for emoji in source.reactions {
            let item = MenuFlyoutItem()
            let mine = message.reactions.contains { $0.emoji == emoji && $0.part == part && $0.isMine }
            item.text = emoji
            if mine {
                item.icon = Xaml.load(#"<FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="&#xE73E;"/>"#) as? IconElement
            }
            item.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated { self?.react(emoji, present: !mine, on: message.id, in: id, part: part) }
            }
            react.items.append(item)
        }
        react.items.append(MenuFlyoutSeparator())
        let other = MenuFlyoutItem()
        other.text = "Other Emoji…"
        other.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.reactWithOtherEmoji(on: message.id, in: id, part: part) } }
        react.items.append(other)
        menu.items.insertAt(0, MenuFlyoutSeparator())
        menu.items.insertAt(0, react)
    }

    /// Any emoji, from Windows' emoji panel, which opens over a box for it, as the Mac's More Emoji… opens its picker.
    private func reactWithOtherEmoji(on message: UUID, in id: String, part: ReactionPart?) {
        Task { @MainActor in
            let dialog = Dialog.load("""
            <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                           xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                           Style="{StaticResource DefaultContentDialogStyle}" Title="Other Emoji"
                           PrimaryButtonText="React" CloseButtonText="Cancel" DefaultButton="Primary">
              <TextBox x:Name="Emoji" FontSize="24" MinWidth="200" AutomationProperties.Name="Emoji"/>
            </ContentDialog>
            """, over: root)
            let box: TextBox = Xaml.find(dialog, "Emoji")
            dialog.opened.addHandler { _, _ in
                MainActor.assumeIsolated {
                    _ = try? box.focus(.programmatic)
                    EmojiPanel.open()
                }
            }
            guard await Dialog.show(dialog) == .primary,
                  let emoji = box.text.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init) else { return }
            react(emoji, present: true, on: message, in: id, part: part)
        }
    }

    private func attachmentMenu(_ attachment: ShownAttachment, in id: String,
                                element: FrameworkElement) -> MenuFlyout? {
        guard attachment.isFile, let act = attachmentAction else { return nil }
        let menu = MenuFlyout()
        func add(_ title: String, _ action: AttachmentAction) {
            let item = MenuFlyoutItem()
            item.text = title
            item.click.addHandler { _, _ in MainActor.assumeIsolated { act(action, attachment, id) } }
            menu.items.append(item)
        }
        if attachment.voice != nil {
            let transcript = MenuFlyoutItem()
            transcript.text = "Show Transcript"
            transcript.click.addHandler { _, _ in MainActor.assumeIsolated { AttachmentView.showTranscript(in: element) } }
            menu.items.append(transcript)
            menu.items.append(MenuFlyoutSeparator())
        }
        add("Copy", .copy)
        // A recording stays in its conversation, as on the Mac.
        if attachment.voice == nil { add("Forward…", .forward) }
        add("Save As…", .saveAs)
        add("Show in Folder", .showInFolder)
        if attachment.isPicture {
            menu.items.append(MenuFlyoutSeparator())
            add("Use as Background", .useAsBackground)
            if shown?.isOwnBot == true { add("Use as Icon", .useAsIcon) }
        }
        return menu
    }

    private func react(_ emoji: String, present: Bool, on message: UUID, in id: String, part: ReactionPart?) {
        perform { [source] in try await source.setReaction(emoji, present: present, on: message, in: id, part: part) }
    }

    /// Swaps the person's reaction for another, as the Mac's Change Reaction does: the new one first, then the old taken back.
    private func changeReaction(_ emoji: String, to replacement: String, on message: UUID, in id: String, part: ReactionPart?) {
        guard emoji != replacement else { return }
        perform { [source] in
            try await source.setReaction(replacement, present: true, on: message, in: id, part: part)
            try await source.setReaction(emoji, present: false, on: message, in: id, part: part)
        }
    }

    private func notice(_ message: ShownMessage, in id: String) -> UIElement {
        let text = notice(message.body)
        guard message.canKeepLonger else { return text }
        let stack = StackPanel()
        stack.spacing = 4
        stack.children.append(text)
        let button = Button()
        button.content = "Keep Longer"
        button.horizontalAlignment = .center
        let menu = MenuFlyout()
        let choices: [(String, LinkGroupArchiveSchedule)] = [
            ("After 1 Day", .oneDay), ("After 1 Week", .oneWeek), ("Never Archive Automatically", .never)
        ]
        for (label, schedule) in choices {
            let item = MenuFlyoutItem()
            item.text = label
            item.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, self.shown?.id == id else { return }
                    self.perform { [source = self.source] in
                        try await source.keepLonger(schedule, warning: message.id, in: id)
                    }
                }
            }
            menu.items.append(item)
        }
        button.flyout = menu
        stack.children.append(button)
        return stack
    }

    private func notice(_ text: String) -> UIElement {
        let notice = Xaml.load(Self.noticeRow) as! TextBlock
        notice.text = text
        return notice
    }

    /// The card behind the conversation's name and its lines over a background, here and in the choosers' previews.
    static func headerCard(shown: Bool) -> String {
        """
        <Grid x:Name="HeaderCard" Margin="12,6,12,0" CornerRadius="8" BorderThickness="1" Visibility="\(shown ? "Visible" : "Collapsed")"
              Background="{ThemeResource AcrylicInAppFillColorDefaultBrush}" BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}"/>
        """
    }

    static let layout = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <Grid x:Name="Backdrop" Grid.RowSpan="3"/>
      \(headerCard(shown: false))
      <Grid Padding="24,16,24,8" ColumnSpacing="12">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <StackPanel Spacing="2">
          <Button x:Name="TitleButton" Padding="4,0" Margin="-4,0,0,0" Background="Transparent" BorderThickness="0"
                  ToolTipService.ToolTip="Show Profile" IsHitTestVisible="False">
            <TextBlock x:Name="Title" Style="{StaticResource SubtitleTextBlockStyle}" TextTrimming="CharacterEllipsis"/>
          </Button>
          <TextBlock x:Name="Detail" Style="{StaticResource CaptionTextBlockStyle}"
                     Foreground="{ThemeResource TextFillColorSecondaryBrush}" TextTrimming="CharacterEllipsis"/>
          <TextBlock x:Name="Status" Style="{StaticResource CaptionTextBlockStyle}" Visibility="Collapsed"
                     Foreground="{ThemeResource TextFillColorSecondaryBrush}" TextTrimming="CharacterEllipsis"/>
        </StackPanel>
        <Grid x:Name="Working" Grid.Column="1" VerticalAlignment="Center" Visibility="Collapsed">
          <ProgressRing IsActive="True" Width="20" Height="20" AutomationProperties.Name="Working"/>
        </Grid>
        <Button x:Name="Stop" Grid.Column="2" VerticalAlignment="Center" Visibility="Collapsed"
                ToolTipService.ToolTip="Stop (Ctrl+.)" AutomationProperties.Name="Stop">
          <StackPanel Orientation="Horizontal" Spacing="6">
            <FontIcon Glyph="&#xE71A;" FontSize="14"/>
            <TextBlock Text="Stop"/>
          </StackPanel>
        </Button>
        <Button x:Name="ShowInMain" Grid.Column="3" VerticalAlignment="Center" Visibility="Collapsed"
                Style="{StaticResource SubtleButtonStyle}" Width="36" Height="36" Padding="0"
                ToolTipService.ToolTip="Show in Main Window" AutomationProperties.Name="Show in Main Window">
          <FontIcon Glyph="&#xE73F;" FontSize="16"/>
        </Button>
      </Grid>
      <Grid Grid.Row="1">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <Grid x:Name="Banner" Margin="24,0,24,8" Padding="12" CornerRadius="6" Visibility="Collapsed"
              Background="{ThemeResource SystemFillColorCautionBackgroundBrush}">
          <StackPanel Spacing="4">
            <TextBlock x:Name="BannerTitle" Style="{StaticResource BodyStrongTextBlockStyle}"/>
            <TextBlock x:Name="BannerAdvice" TextWrapping="Wrap"/>
            <StackPanel x:Name="BannerActions" Orientation="Horizontal"/>
          </StackPanel>
        </Grid>
        <ListView x:Name="Messages" Grid.Row="1" SelectionMode="None" Padding="8,0,8,8"/>
        <Button x:Name="ScrollToLatest" Grid.Row="1" HorizontalAlignment="Right" VerticalAlignment="Bottom" Margin="0,0,24,10"
                Width="36" Height="36" Padding="0" CornerRadius="18" Visibility="Collapsed"
                Background="{ThemeResource AcrylicInAppFillColorDefaultBrush}"
                ToolTipService.ToolTip="Scroll to Latest" AutomationProperties.Name="Scroll to Latest">
          <FontIcon Glyph="&#xE70D;" FontSize="14"/>
        </Button>
      </Grid>
      <Grid x:Name="ComposerBar" Grid.Row="2" Padding="24,8,24,20" RowSpacing="8" Visibility="Collapsed">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <StackPanel Grid.ColumnSpan="5" Spacing="6">
          <InfoBar x:Name="Pause" IsOpen="False" IsClosable="False" Severity="Warning">
            <StackPanel x:Name="PauseActions" Orientation="Horizontal" Spacing="8" Margin="0,0,0,12" Visibility="Collapsed"/>
          </InfoBar>
          <StackPanel x:Name="Mentions" Spacing="2" Visibility="Collapsed"/>
          <StackPanel x:Name="PendingFiles" Orientation="Horizontal" Spacing="6" Visibility="Collapsed"/>
        </StackPanel>
        <Button x:Name="Attach" Grid.Row="1" Width="40" Height="32" Margin="0,0,8,0" VerticalAlignment="Bottom" ToolTipService.ToolTip="Attach Files…"
                AutomationProperties.Name="Attach Files">
          <FontIcon Glyph="&#xE723;" FontSize="16"/>
        </Button>
        <Grid x:Name="ComposerCard" Grid.Row="1" Grid.Column="1" CornerRadius="4" Visibility="Collapsed"
              Background="{ThemeResource AcrylicInAppFillColorDefaultBrush}"/>
        <TextBox x:Name="Composer" Grid.Row="1" Grid.Column="1" AcceptsReturn="True" TextWrapping="Wrap" MaxHeight="160"/>
        <Button x:Name="Microphone" Grid.Row="1" Grid.Column="2" Width="40" Height="32" Margin="8,0,0,0" VerticalAlignment="Bottom"
                ToolTipService.ToolTip="Record voice message" AutomationProperties.Name="Record voice message">
          <FontIcon Glyph="&#xE720;" FontSize="16"/>
        </Button>
        <Button x:Name="SendNow" Grid.Row="1" Width="40" Height="32" Margin="8,0,0,0" Grid.Column="3" VerticalAlignment="Bottom" Visibility="Collapsed" IsEnabled="False"
                ToolTipService.ToolTip="Send Immediately: the bot stops what it is doing and reads this now"
                AutomationProperties.Name="Send Immediately">
          <FontIcon Glyph="&#xE945;" FontSize="16"/>
        </Button>
        <Button x:Name="Send" Grid.Row="1" Width="40" Height="32" Margin="8,0,0,0" Grid.Column="4" Style="{StaticResource AccentButtonStyle}" VerticalAlignment="Bottom"
                IsEnabled="False" ToolTipService.ToolTip="Send (Enter)" AutomationProperties.Name="Send">
          <FontIcon Glyph="&#xE724;" FontSize="16"/>
        </Button>
      </Grid>
      <StackPanel x:Name="EmojiChoices" Grid.RowSpan="3" Visibility="Collapsed" HorizontalAlignment="Left"
                  VerticalAlignment="Bottom" Width="272" Margin="72,0,0,64"
                  Background="{ThemeResource SolidBackgroundFillColorBaseBrush}"
                  AutomationProperties.Name="Emoji suggestions" Padding="4" Spacing="2" CornerRadius="6"
                  BorderThickness="1" BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}"/>
    </Grid>
    """

    private static let messageRow = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="12" Padding="0,8" Background="Transparent">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>
      <Grid x:Name="Picture" Width="32" Height="32" VerticalAlignment="Top"/>
      <StackPanel Grid.Column="1" Spacing="2">
        <StackPanel Orientation="Horizontal" Spacing="8">
          <TextBlock x:Name="Author" Style="{StaticResource BodyStrongTextBlockStyle}"/>
          <TextBlock x:Name="Time" Style="{StaticResource CaptionTextBlockStyle}" VerticalAlignment="Center"
                     Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        </StackPanel>
        <TextBlock x:Name="Task" Style="{StaticResource CaptionTextBlockStyle}" Visibility="Collapsed"
                   Foreground="{ThemeResource AccentTextFillColorPrimaryBrush}" TextTrimming="CharacterEllipsis"/>
        <Grid x:Name="Body"/>
        <StackPanel x:Name="Attachments" Spacing="6" Margin="0,6,0,0" Visibility="Collapsed"/>
        <StackPanel x:Name="Reactions" Orientation="Horizontal" Spacing="4" Margin="0,6,0,0" Visibility="Collapsed"/>
        <TextBlock x:Name="Delivery" Style="{StaticResource CaptionTextBlockStyle}" Visibility="Collapsed"
                   Foreground="{ThemeResource TextFillColorTertiaryBrush}"/>
        <StackPanel x:Name="Unsent" Orientation="Horizontal" Spacing="8" Margin="0,4,0,0" Visibility="Collapsed">
          <Button x:Name="TryAgain" Content="Try Again" Padding="10,2"/>
          <Button x:Name="Discard" Content="Discard" Padding="10,2"/>
        </StackPanel>
      </StackPanel>
    </Grid>
    """

    private static let earlierRow = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" HorizontalAlignment="Center" Margin="0,8">
      <ProgressRing IsActive="True" Width="16" Height="16" AutomationProperties.Name="Loading earlier messages"/>
    </Grid>
    """

    private static let noticeRow = """
    <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
               Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"
               HorizontalAlignment="Center" TextAlignment="Center" TextWrapping="Wrap" Margin="0,8"/>
    """
}

/// What can be done with a file in a message.
enum AttachmentAction {
    case copy, forward, saveAs, showInFolder, useAsBackground, useAsIcon
}
