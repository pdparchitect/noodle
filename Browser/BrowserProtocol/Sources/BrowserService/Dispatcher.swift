// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

/// A live view of a browser a host shows to people watching it from their devices.
@MainActor public protocol BrowserLiveViewing: AnyObject {
    var isWatched: Bool { get }
    /// Told when the first person arrives and when the last one leaves.
    var watchingChanged: (@MainActor (Bool) -> Void)? { get set }
    func attach(_ socket: SurfaceSocket)
    func stop()
}

/// What the person lets apps outside Noodle use, on a host where such apps may ask.
@MainActor public protocol BrowserLending: AnyObject {
    func allows(_ caller: UUID, _ browser: UUID) -> Bool
    func created(_ caller: UUID, _ browser: UUID) -> Bool
    func createdCount(_ caller: UUID) -> Int
    /// Throws unless the caller may use the browser.
    func require(_ caller: UUID, _ browser: UUID) throws
    func recordCreated(_ browser: UUID, by caller: UUID)
    func forget(_ browser: UUID)
    /// Asks the person to allow `message`, throwing when they do not.
    func confirm(for caller: UUID, message: String, action: String) async throws
    /// Asks the person which browser to lend.
    func lend(to caller: UUID, from browsers: [BrowserProfile]) async throws -> UUID
}

/// Answers every Browser request on a host's own engine: who may use which browser, its tabs, input, downloads,
/// history and bookmarks, sign-in, idle tabs and live views. Noodle Browser on a Mac answers with it, and so does
/// any other host.
@MainActor public final class BrowserDispatcher {
    public let library: BrowserLibrary
    /// The pages that run. A browser's other tabs have stopped, and load again when used.
    public private(set) var tabs: [UUID: any BrowserEngineTab] = [:] { willSet { tabsWillChange?() } }
    /// The host's, which owns this dispatcher.
    public weak var engine: (any BrowserEngine)?
    /// Shows browsers live, on a host that can.
    public var liveView: ((_ browserID: UUID) -> any BrowserLiveViewing)?
    /// Apps outside Noodle, on a host that lets them in.
    public weak var lending: (any BrowserLending)?
    public var tabsWillChange: (() -> Void)?
    /// Told what went wrong when no request waits for the answer.
    public var failed: ((String) -> Void)?
    public var willRemoveBrowser: ((UUID) -> Void)?
    /// What goes back and forward in pages that stopped, until they load again.
    private var stopped: [UUID: Any] = [:]
    /// The caller that is Noodle Hub, or the server's own hub.
    private let hub: String?
    private let transferRoot: () throws -> URL
    /// How long a tab a bot used keeps drawing out of sight after the bot's last call, long enough
    /// for a bot to think between steps.
    public var agentAttention = Duration.seconds(300)
    /// From this many tabs, opening another asks the bot to close the ones it no longer needs,
    /// well before `BrowserLimits.tabs`.
    public static let manyTabs = 30
    static let tabLimitReached = "This browser has reached its \(BrowserLimits.tabs)-tab limit."
    /// What a bot is told at the tab limit, so it can make room itself.
    static let botTabLimit = "\(tabLimitReached) Close tabs you no longer need (tabs, close) and try again."
    /// How many browsers an outside app makes before the person is asked about each one.
    public static let externalCreationLimit = 10
    private var activeDownloads: [ObjectIdentifier: (cancel: (() async -> Void)?, browserID: UUID, record: BrowserDownloadInfo)] = [:]
    private var busy: Set<UUID> = []
    private var deleting: Set<UUID> = []
    /// Live views, by browser. While one is watched, bots are kept off that browser.
    private var surfaces: [UUID: any BrowserLiveViewing] = [:]

    /// `transferRoot` is where file transfers wait, which whoever asks reads too.
    public init(library: BrowserLibrary, hub: String?, transferRoot: @escaping () throws -> URL) {
        self.library = library; self.hub = hub; self.transferRoot = transferRoot
    }

    /// Answers `request`. `caller` is who asks, as the host's connection named them.
    /// `stagingRoot` is where this caller's file transfers wait, when not in the usual place.
    public func perform(_ request: BrowserRequest, caller: String? = nil, surface: SurfaceSocket? = nil, stagingRoot: URL? = nil) async throws -> BrowserResponse {
        try request.validate()
        var response = BrowserResponse()
        if request.operation == .list {
            guard library.failure == nil else { throw BrowserError(library.failure!) }
            response.browsers = library.profiles.map(\.remote)
            // Signing in is for someone watching live.
            if liveView != nil { response.features = [SurfaceSocket.feature, BrowserSignInForm.feature] }
            return response
        }
        let hub = caller != nil && caller == self.hub
        if request.operation == .idle {
            response.idle = idleNotices(hub: hub)
            return response
        }
        if request.operation == .create, let draft = request.profile {
            var made = try library.create(name: draft.name, description: draft.description,
                                          symbol: draft.symbol ?? "globe", colour: draft.colour)
            if hub { made.hub = true; try library.update(made) }
            response.browser = made.remote
            return response
        }
        // Borrowing is asked over the external connection alone, where performExternal answers it.
        guard request.operation != .borrow, let id = request.browserID else { throw BrowserError("Specify --browser UUID.") }
        var profile = try library.profile(id)
        // The Hub only reaches browsers it made, so one it uses that says otherwise was
        // made before browsers recorded it.
        if hub, profile.hub != true { profile.hub = true; try library.update(profile) }
        // Noodle Hub saying whom one of its browsers is kept for, or nobody. Only the Hub says.
        if request.operation == .setOwner {
            guard hub else { throw BrowserError("Only Noodle Hub says whom its browsers are for.") }
            if profile.hubOwner != request.owner { profile.hubOwner = request.owner; try library.update(profile) }
            return response
        }
        if request.operation == .update, let draft = request.profile {
            var changed = profile
            changed.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let description = draft.description { changed.description = description }
            if let symbol = draft.symbol { changed.symbol = symbol }
            if let colour = draft.colour { changed.colour = colour }
            try library.update(changed)
            response.browser = try library.profile(id).remote
            return response
        }
        if request.operation == .delete {
            try await removeBrowser(id)
            return response
        }
        if request.operation == .history || request.operation == .bookmarks {
            let limit = request.limit ?? 50, offset = request.offset ?? 0
            response.limit = limit; response.offset = offset
            if request.operation == .history {
                let page = try library.history(id, query: request.query ?? "", limit: limit, offset: offset)
                response.history = page.entries; response.totalCount = page.total
            } else {
                let page = try library.bookmarks(id, query: request.query ?? "", limit: limit, offset: offset)
                response.bookmarks = page.entries; response.totalCount = page.total
            }
            return response
        }
        if [.status, .tabs, .downloads].contains(request.operation) {
            response.browser = profile.remote; response.tabs = profile.tabs; response.downloads = profile.downloads
            response.dialog = request.tabID.flatMap { tabs[$0]?.browserID == id ? tabs[$0]?.dialog : nil }
            response.pointer = request.tabID.flatMap { tabs[$0]?.browserID == id ? tabs[$0]?.pointerState : nil }
            return response
        }
        // A person may watch and use a tab while bots are paused, and alongside a bot's own call.
        if request.operation == .surfaceStream {
            guard let surface else { throw BrowserError("A live view needs a connection of its own.") }
            // The view opens on the tab its link names, as the browser's window would show it.
            if let tabID = request.tabID, profile.tabs.contains(where: { $0.id == tabID }) { try selectTab(browserID: id, tabID: tabID) }
            guard let liveView else { throw BrowserError("This host cannot show browsers live.") }
            let view = surfaces[id] ?? liveView(id)
            if surfaces[id] == nil {
                surfaces[id] = view
                view.watchingChanged = { [weak self] watched in
                    // Bots are kept off until the passwords people filled are emptied, before the browser counts as unwatched.
                    if !watched { self?.clearSignIns(id) }
                    self?.showWatchedTab(id, watched: watched)
                }
            }
            view.attach(surface)
            return response
        }
        // Only the person watching signs in, on the tab they see, whether or not bots are paused.
        if request.operation == .signInForm || request.operation == .signInFill {
            guard isWatched(id) else { throw BrowserError("Open the browser live to sign in.") }
            guard let tabID = profile.selectedTabID ?? profile.tabs.first?.id else { throw BrowserError("This browser has no tabs.") }
            let tab = try tab(browserID: id, tabID: tabID)
            response.tabID = tab.id
            if request.operation == .signInForm { response.signInForm = try await tab.findSignIn() }
            else { response.submitted = try await tab.fillSignIn(request.signIn!) }
            return response
        }
        guard !profile.paused else { throw BrowserError("Agent control is paused for this browser. Wait for the user to resume it.") }
        guard !isWatched(id), clearingSignIn[id] == nil else { throw BrowserError("A person is using this browser right now. Try again when they're done.") }
        // Dialog replies must remain available while a JS command is waiting.
        if request.operation == .dialog {
            let tab = try tab(browserID: id, tabID: request.tabID!)
            guard tab.dialog != nil else { throw BrowserError("No dialog is pending.") }
            tab.answerDialog(accept: request.accept!, text: request.text); return response
        }
        guard !busy.contains(id) else { throw BrowserError("Another operation is using this browser. Retry after it finishes.") }
        busy.insert(id); defer { busy.remove(id) }
        switch request.operation {
        case .bookmarkAdd: response.bookmark = try library.addBookmark(id, url: request.url!, title: request.title); return response
        case .bookmarkUpdate: response.bookmark = try library.updateBookmark(id, bookmark: request.bookmarkID!, url: request.url, title: request.title); return response
        case .bookmarkRemove: try library.removeBookmark(id, bookmark: request.bookmarkID!); return response
        default: break
        }
        if request.operation == .open {
            guard profile.tabs.count < BrowserLimits.tabs else { throw BrowserError(Self.botTabLimit) }
            let tab = try makeTab(browserID: id, openedBy: request.agentID)
            tab.attend(for: agentAttention)
            if let url = request.url { tab.navigate(try BrowserRequest.navigationURL(url)) }
            response.tabID = tab.id; response.tabs = [tab.info]
            let count = try library.profile(id).tabs.count
            if count >= Self.manyTabs { response.text = "This browser has \(count) open tabs. Close the ones you no longer need." }
            return response
        }
        if request.operation == .download {
            guard let record = profile.downloads.first(where: { $0.id == request.fileID }), record.state == "complete" else { throw BrowserError("Download is not complete or does not belong to this browser.") }
            let source = try downloadURL(browserID: id, record: record)
            let destination = try staging(request, root: stagingRoot)
            response.byteCount = try await Self.copyFile(source, to: destination)
            response.filename = record.filename; return response
        }
        let tab = try tab(browserID: id, tabID: request.tabID!)
        response.tabID = tab.id
        touch(browserID: id, tabID: tab.id)
        if request.operation != .close { tab.attend(for: agentAttention) }
        if ![.inspect, .screenshot, .present].contains(request.operation) { tab.beginAgentInteraction() }
        switch request.operation {
        case .navigate: tab.navigate(try BrowserRequest.navigationURL(request.url!))
        case .back: tab.goBack()
        case .forward: tab.goForward()
        case .reload: tab.reload()
        case .close: try closeTab(browserID: id, tabID: tab.id)
        case .inspect: response.text = try await tab.inspect(frame: request.frame)
        case .webMCPList, .webMCPCall: response.text = try await tab.webMCP(request)
        case .eval: response.text = try await tab.evaluateForBot(request.text!, frame: request.frame)
        case .click:
            try await tab.click(target: request.target, x: request.x, y: request.y, frame: request.frame, count: request.clickCount ?? 1)
            response.pointer = tab.pointerState
        case .move:
            try await tab.move(target: request.target, x: request.x, y: request.y, frame: request.frame)
            response.pointer = tab.pointerState
        case .mouseReset:
            tab.resetPointer(); response.pointer = tab.pointerState
        case .fill: try await tab.fill(request.target!, with: request.text!, frame: request.frame)
        case .key: try tab.press(request.text!)
        case .scroll: try await tab.scroll(request.target, x: request.x ?? 0, y: request.y ?? 600, frame: request.frame)
        case .screenshot:
            let data = try await tab.snapshot()
            let url = try staging(request, root: stagingRoot)
            guard !FileManager.default.fileExists(atPath: url.path) else { throw BrowserError("Screenshot destination already exists.") }
            try data.write(to: url, options: .withoutOverwriting)
            response.byteCount = Int64(data.count); response.filename = "screenshot.png"
        case .present:
            _ = try BrowserRequest.navigationURL(tab.info.url)
            let url = tab.info.url
            let screenshot = try await tab.snapshot()
            guard tab.info.url == url, try !library.profile(id).paused else { throw BrowserError("The page changed or browser was paused. Capture the preview again.") }
            guard let preview = try tab.preview(of: screenshot), preview.count <= 550_000 else { throw BrowserError("Could not prepare a browser preview.") }
            response.reference = BrowserReference(browser: profile.remote, tabID: tab.id, url: url,
                title: String(decoding: tab.info.title.utf8.prefix(1800), as: UTF8.self), previewImage: preview)
        case .upload:
            let source = try staging(request, root: stagingRoot)
            let (destination, count) = try await stageUpload(source, browserID: id, filename: request.filename ?? "upload")
            response.byteCount = count
            guard try !library.profile(id).paused else { throw BrowserError("Agent control was paused during the upload.") }
            try await tab.attach([destination], target: request.target!, frame: request.frame)
            response.filename = destination.lastPathComponent
        default: throw BrowserError("Unsupported browser operation.")
        }
        response.dialog = tab.dialog
        return response
    }
    private func staging(_ request: BrowserRequest, root: URL?) throws -> URL {
        guard let id = request.transferID else { throw BrowserError("This operation needs a broker-owned file transfer.") }
        let folder = try root ?? transferRoot()
        return try BrowserTransferFiles.staging(root: folder, id: id, create: false)
    }
    public nonisolated static func copyFile(_ sourceURL: URL, to destinationURL: URL) async throws -> Int64 {
        try await Task.detached {
            let source = try BrowserTransferFiles.openSource(sourceURL); defer { close(source) }
            let destination = open(destinationURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard destination >= 0 else { throw BrowserError("Cannot create the transferred file.") }
            defer { close(destination) }
            do { return try BrowserTransferFiles.copy(source: source, destination: destination) }
            catch { try? FileManager.default.removeItem(at: destinationURL); throw error }
        }.value
    }
    /// Copies a file for a page to upload into the browser's own storage, where the page can go on reading it.
    public func stageUpload(_ source: URL, browserID: UUID, filename: String) async throws -> (url: URL, byteCount: Int64) {
        let folder = try library.directory(browserID, category: "Uploads").appendingPathComponent(UUID().uuidString.lowercased())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let destination = folder.appendingPathComponent(BrowserLibrary.safeFilename(filename))
        return (destination, try await Self.copyFile(source, to: destination))
    }

    /// A call from an app outside Noodle, called `name`. It sees only browsers it made or the person lent it,
    /// never the Hub's, and changes or deletes only those it made. `admit` says who it is, asking the person
    /// about one not met before.
    public func performExternal(_ input: BrowserRequest, from name: String, stagingRoot: () throws -> URL,
                                admit: () async throws -> UUID) async throws -> BrowserResponse {
        guard let external = lending else { throw BrowserError("External tools are unavailable.") }
        guard BrowserOperation.externalCases.contains(input.operation) else { throw BrowserError("Apps outside Noodle cannot do that.") }
        let caller = try await admit()
        var request = input
        // Only Noodle's broker says which bot asks.
        request.agentID = nil
        let lendable = { [library] in library.profiles.filter { $0.hub != true } }
        switch request.operation {
        case .list:
            guard library.failure == nil else { throw BrowserError(library.failure!) }
            var response = BrowserResponse()
            response.browsers = lendable().filter { external.allows(caller, $0.id) }.map(\.remote)
            return response
        case .create:
            let made = external.createdCount(caller)
            if made >= Self.externalCreationLimit {
                try await external.confirm(for: caller, message: "“\(name)” wants to create another browser. It has already created \(made).", action: "Create")
            }
            let response = try await perform(request)
            if let browser = response.browser { external.recordCreated(browser.id, by: caller) }
            return response
        case .borrow:
            let picked = try await external.lend(to: caller, from: lendable())
            var response = BrowserResponse()
            response.browser = try library.profile(picked).remote
            return response
        default:
            guard let id = request.browserID else { throw BrowserError("Specify --browser.") }
            try external.require(caller, id)
            let profile = try library.profile(id)
            guard profile.hub != true else { throw BrowserError("This browser belongs to Noodle Hub.") }
            if [.update, .delete].contains(request.operation), !external.created(caller, id) {
                throw BrowserError("Only browsers \(name) created can be changed or deleted.")
            }
            if request.operation.needsTab, request.tabID == nil {
                guard let tab = profile.selectedTabID ?? profile.tabs.first?.id else { throw BrowserError("This browser has no tabs. Use open first.") }
                request.tabID = tab
            }
            let staging = request.operation.isFileTransfer ? try stagingRoot() : nil
            let response = try await perform(request, stagingRoot: staging)
            if request.operation == .delete { external.forget(id) }
            return response
        }
    }

    public func saveTab(_ tab: any BrowserEngineTab) { library.updateTab(tab.info, browserID: tab.browserID) }

    /// Opens a tab, or loads `restoring` again. `make` is how an engine opens one itself, as for a popup that must
    /// keep its opener; without it the engine makes an ordinary one.
    @discardableResult public func makeTab(browserID: UUID, restoring: BrowserTabInfo? = nil, openedBy: UUID? = nil,
                                           make: ((BrowserTabInfo) throws -> any BrowserEngineTab)? = nil) throws -> any BrowserEngineTab {
        guard !deleting.contains(browserID) else { throw BrowserError("This browser is being deleted.") }
        var profile = try library.profile(browserID)
        guard profile.tabs.count < BrowserLimits.tabs || restoring != nil else { throw BrowserError(Self.tabLimitReached) }
        let info = restoring ?? BrowserTabInfo(lastUsed: Date(), openedBy: openedBy)
        if let tab = tabs[info.id] { return tab }
        guard let engine else { throw BrowserError("Browser stopped.") }
        let tab = try make?(info) ?? engine.makeTab(browserID: browserID, info: info)
        if restoring == nil {
            profile.tabs.append(info); profile.selectedTabID = info.id
            do { try library.update(profile) } catch { tab.stop(); throw error }
        }
        tabs[info.id] = tab
        showWatchedTab(browserID)
        stopIdlePages(browserID, keeping: info.id)
        return tab
    }

    /// A page opens another, in the same browser. `seen` when a person just clicked or typed in it on this host, who
    /// is told if it cannot open; otherwise it is a bot's page, and the bot finds out from its tab.
    public func popup(from opener: any BrowserEngineTab, seen: Bool,
                      make: @escaping (BrowserTabInfo) throws -> any BrowserEngineTab) -> (any BrowserEngineTab)? {
        do {
            // A tab a bot's page opens, such as Apply on a job listing, is the bot's to close.
            let popup = try makeTab(browserID: opener.browserID, openedBy: opener.info.openedBy, make: make)
            // A sign-in window that a bot's page opens is the bot's to finish.
            if opener.attended { popup.attend(for: agentAttention) }
            return popup
        } catch {
            if seen { failed?(error.localizedDescription); return nil }
            let full = (try? library.profile(opener.browserID).tabs.count >= BrowserLimits.tabs) == true
            opener.info.error = full ? Self.botTabLimit : error.localizedDescription; saveTab(opener)
            return nil
        }
    }

    private func stopIdlePages(_ browserID: UUID, keeping kept: UUID) {
        let selected = try? library.profile(browserID).selectedTabID
        let running = tabs.values.filter { $0.browserID == browserID }
        let idle = running.filter { $0.id != kept && $0.id != selected && !$0.mustKeepRunning }.sorted { $0.lastActive < $1.lastActive }
        for tab in idle.prefix(max(0, running.count - BrowserLimits.runningPages)) { stopPage(tab, keeping: tab.history) }
        // A dialog nobody watches keeps its page running only within the limit, or a page could open window after
        // window, each waiting on one.
        let still = tabs.values.filter { $0.browserID == browserID }
        let waiting = still.filter { $0.id != kept && $0.id != selected && $0.dialog != nil && !$0.watched }.sorted { $0.lastActive < $1.lastActive }
        for tab in waiting.prefix(max(0, still.count - BrowserLimits.runningPages)) { stopPage(tab, keeping: tab.history) }
    }
    /// Stops a page and keeps its tab, which loads again when next used.
    private func stopPage(_ tab: any BrowserEngineTab, keeping history: Any?) {
        tab.info.loading = false; saveTab(tab)
        stopped[tab.id] = history
        engine?.pageWillStop(tab)
        tabs.removeValue(forKey: tab.id)?.stop()
    }

    /// One of the browser's tabs, its page loading again if it had stopped.
    public func tab(browserID: UUID, tabID: UUID) throws -> any BrowserEngineTab {
        let profile = try library.profile(browserID)
        guard let info = profile.tabs.first(where: { $0.id == tabID }) else { throw BrowserError("This tab does not belong to the selected browser.") }
        if let existing = tabs[tabID] { return existing }
        let tab = try makeTab(browserID: browserID, restoring: info)
        if let history = stopped.removeValue(forKey: tabID) { tab.history = history }
        else if let url = try? BrowserRequest.navigationURL(info.url) { tab.navigate(url) }
        return tab
    }
    public func openBrowser(_ id: UUID) throws {
        guard !deleting.contains(id) else { throw BrowserError("This browser is being deleted.") }
        let profile = try library.profile(id)
        if profile.tabs.isEmpty { _ = try makeTab(browserID: id) }
        else if let tabID = profile.selectedTabID ?? profile.tabs.first?.id { _ = try tab(browserID: id, tabID: tabID) }
    }
    /// Someone is watching the browser live.
    public func isWatched(_ browser: UUID) -> Bool { surfaces[browser]?.isWatched == true }
    /// Browsers whose filled passwords are being emptied after the last viewer left, with how many emptyings
    /// are under way; bots wait until none is.
    private var clearingSignIn: [UUID: Int] = [:]
    /// How many times emptying a page's passwords is tried before the page itself is stopped.
    static let signInClearAttempts = 3
    /// Empties the password fields people filled in the browser's pages while watching, so that a bot
    /// using the browser next cannot read them. A page that will not let them be emptied is stopped, as an
    /// idle one is, and loads afresh when next used; bots never get a page still holding a password.
    func clearSignIns(_ browserID: UUID) {
        let filled = tabs.values.filter { $0.browserID == browserID && $0.hasSignInToClear }
        guard !filled.isEmpty else { return }
        clearingSignIn[browserID, default: 0] += 1
        Task {
            for tab in filled {
                var cleared = false
                for _ in 0..<Self.signInClearAttempts where !cleared { cleared = await tab.clearSignIn() }
                guard !cleared, tabs[tab.id] === tab else { continue }
                stopPage(tab, keeping: nil)
            }
            clearingSignIn[browserID, default: 1] -= 1
            if clearingSignIn[browserID] == 0 { clearingSignIn[browserID] = nil }
        }
    }
    /// While a person watches, only the tab they see draws as if seen; bots are kept off meanwhile.
    func showWatchedTab(_ browserID: UUID, watched: Bool? = nil) {
        let watched = watched ?? isWatched(browserID)
        let selected = try? library.profile(browserID).selectedTabID
        for tab in tabs.values where tab.browserID == browserID {
            tab.watched = watched && tab.id == selected
            if watched { tab.endAttention(); tab.mediaResting = false }
        }
    }
    public func selectTab(browserID: UUID, tabID: UUID) throws {
        var profile = try library.profile(browserID)
        guard profile.tabs.contains(where: { $0.id == tabID }) else { throw BrowserError("Tab not found in this browser.") }
        profile.selectedTabID = tabID; try library.update(profile)
        _ = try tab(browserID: browserID, tabID: tabID)
        showWatchedTab(browserID)
        touch(browserID: browserID, tabID: tabID)
    }
    /// A person, a bot or someone watching live used the tab. Saved at most once a minute,
    /// since people's input arrives many times a second.
    public func touch(browserID: UUID, tabID: UUID, now: Date = Date()) {
        tabs[tabID]?.lastActive = now; tabs[tabID]?.mediaResting = false
        do {
            var profile = try library.profile(browserID)
            guard let index = profile.tabs.firstIndex(where: { $0.id == tabID }) else { return }
            if let used = profile.tabs[index].lastUsed, now.timeIntervalSince(used) < 60 { return }
            profile.tabs[index].lastUsed = now; tabs[tabID]?.info.lastUsed = now
            try library.update(profile)
        } catch { failed?(error.localizedDescription) }
    }
    /// Closes tabs nobody has used for `age`. A tab on screen or being watched counts as in use; one waiting on a
    /// dialog nobody answers does not. One with no record of use has its time start now.
    public func expireTabs(unusedFor age: TimeInterval, now: Date = Date()) {
        for var profile in library.profiles where !busy.contains(profile.id) && !deleting.contains(profile.id) {
            var expired: [UUID] = [], stamped = false
            for index in profile.tabs.indices {
                let info = profile.tabs[index], tab = tabs[info.id]
                guard let used = info.lastUsed, !inUse(browserID: profile.id, tabID: info.id, dialogs: false) else {
                    profile.tabs[index].lastUsed = now; tab?.info.lastUsed = now; stamped = true; continue
                }
                if now.timeIntervalSince(used) >= age { expired.append(info.id) }
            }
            do {
                if stamped { try library.update(profile) }
                for id in expired { try closeTab(browserID: profile.id, tabID: id) }
            } catch { failed?(error.localizedDescription) }
        }
    }
    /// How long a page goes unused before its media is suspended.
    static let mediaRest: TimeInterval = 600
    /// Suspends media in pages nobody used for `age`, and resumes it in pages in use again. A page
    /// being watched live or shown in a browser window counts as used however long it goes untouched.
    public func restMedia(unusedFor age: TimeInterval, now: Date = Date()) {
        for tab in tabs.values {
            tab.mediaResting = !tab.watched && !inUse(browserID: tab.browserID, tabID: tab.id)
                && now.timeIntervalSince(tab.lastActive) >= age
        }
    }
    /// A tab on screen, being watched or, unless `dialogs` is false, waiting on a dialog.
    private func inUse(browserID: UUID, tabID: UUID, dialogs: Bool = true) -> Bool {
        let tab = tabs[tabID]
        return isWatched(browserID) || (dialogs && tab?.dialog != nil) || tab?.isShown == true
    }
    private var idle = BrowserIdleWatch()
    /// What Noodle, or the Hub when `hub`, is told once: tabs its bots opened and then left unused.
    /// A paused browser is left out, since its bots cannot close tabs in it.
    public func idleNotices(hub: Bool, at now: Date = Date()) -> [BrowserIdleNotice] {
        let profiles = library.profiles
        idle.keep(Set(profiles.flatMap { $0.tabs.map(\.id) }))
        var candidates: [BrowserIdleWatch.Tab] = []
        for profile in profiles where (profile.hub == true) == hub && !profile.paused && !deleting.contains(profile.id) {
            for info in profile.tabs where info.openedBy != nil && !inUse(browserID: profile.id, tabID: info.id) {
                candidates.append(.init(browser: profile.name, browserID: profile.id, info: info))
            }
        }
        return idle.due(candidates, at: now)
    }
    /// The page an address bar entry opens: an address as typed, a bare host over https, anything else a search.
    public static func addressURL(_ value: String, searchEngine: String) throws -> URL {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw BrowserError("Enter an address or search.") }
        if value.contains("://") { return try BrowserRequest.navigationURL(value) }
        if !value.contains(" ") && (value.contains(".") || value.hasPrefix("localhost")) {
            return try BrowserRequest.navigationURL("https://" + value)
        }
        let base: String
        switch searchEngine { case "google": base = "https://www.google.com/search"; case "bing": base = "https://www.bing.com/search"; default: base = "https://duckduckgo.com/" }
        var parts = URLComponents(string: base)!; parts.queryItems = [.init(name: "q", value: value)]
        return parts.url!
    }
    private var upkeep: [Task<Void, Never>] = []
    /// Closes tabs unused for as long as `tabExpiry` says, nil never closing them, and rests unused pages' media.
    public func startUpkeep(tabExpiry: @escaping @MainActor () -> TimeInterval?) {
        upkeep.forEach { $0.cancel() }
        upkeep = [Task { [weak self] in
            while !Task.isCancelled {
                if let age = tabExpiry() { self?.expireTabs(unusedFor: age) }
                try? await Task.sleep(for: .seconds(3600))
            }
        }, Task { [weak self] in
            while !Task.isCancelled {
                self?.restMedia(unusedFor: Self.mediaRest)
                try? await Task.sleep(for: .seconds(60))
            }
        }]
    }
    public func closeTab(browserID: UUID, tabID: UUID) throws {
        var profile = try library.profile(browserID)
        guard profile.tabs.contains(where: { $0.id == tabID }) else { throw BrowserError("Tab not found in this browser.") }
        profile.tabs.removeAll { $0.id == tabID }
        if profile.selectedTabID == tabID { profile.selectedTabID = profile.tabs.first?.id }
        try library.update(profile)
        tabs.removeValue(forKey: tabID)?.stop(); stopped.removeValue(forKey: tabID)
        engine?.tabClosed(tabID)
        showWatchedTab(browserID)
    }
    public func setMuted(_ value: Bool, browserID: UUID) throws {
        var profile = try library.profile(browserID); profile.muted = value; try library.update(profile)
        for tab in tabs.values where tab.browserID == browserID { tab.mute(value) }
    }
    public func setPaused(_ value: Bool, browserID: UUID) throws {
        var profile = try library.profile(browserID); profile.paused = value; try library.update(profile)
        if value { for tab in tabs.values where tab.browserID == browserID { tab.resetPointer() } }
    }
    public func removeBrowser(_ id: UUID) async throws {
        guard !busy.contains(id) else { throw BrowserError("Wait for the current browser operation to finish.") }
        busy.insert(id); deleting.insert(id)
        defer { busy.remove(id); deleting.remove(id) }
        willRemoveBrowser?(id)
        surfaces.removeValue(forKey: id)?.stop()
        for tab in tabs.values.filter({ $0.browserID == id }) { tabs.removeValue(forKey: tab.id)?.stop() }
        for tab in try library.profile(id).tabs { stopped.removeValue(forKey: tab.id); engine?.tabClosed(tab.id) }
        for (key, value) in activeDownloads where value.browserID == id {
            await value.cancel?(); activeDownloads.removeValue(forKey: key)
        }
        try await engine?.removeWebsiteData(of: id)
        try library.remove(id)
        lending?.forget(id)
        let root = library.root.appendingPathComponent(id.uuidString.lowercased())
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }
    /// Ends every page, as the host stops.
    public func shutdown() {
        upkeep.forEach { $0.cancel() }; upkeep = []
        for tab in tabs.values { tab.stop() }
        tabs.removeAll()
        library.flush()
    }

    /// A page started a download, known by the engine's own `key` until it finishes.
    public func track(_ key: ObjectIdentifier, browserID: UUID, cancel: (() async -> Void)? = nil,
                      record: BrowserDownloadInfo = .init(filename: "download")) {
        activeDownloads[key] = (cancel, browserID, record)
    }
    /// Where a tracked download lands.
    public func downloadDestination(for key: ObjectIdentifier, suggestedFilename: String) -> URL? {
        guard var value = activeDownloads[key] else { return nil }
        do {
            value.record.filename = BrowserLibrary.safeFilename(suggestedFilename)
            activeDownloads[key] = value
            var profile = try library.profile(value.browserID)
            profile.downloads.append(value.record); try library.update(profile)
            return try downloadURL(browserID: value.browserID, record: value.record)
        } catch { failed?(error.localizedDescription); return nil }
    }
    public func downloadURL(browserID: UUID, record: BrowserDownloadInfo) throws -> URL {
        let folder = try library.directory(browserID, category: "Downloads").appendingPathComponent(record.id.uuidString.lowercased())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder.appendingPathComponent(BrowserLibrary.safeFilename(record.filename))
    }
    /// Forget a download and delete its stored file; one still in flight is cancelled first.
    public func removeDownload(browserID: UUID, downloadID: UUID) throws {
        var profile = try library.profile(browserID)
        guard let index = profile.downloads.firstIndex(where: { $0.id == downloadID }) else { throw BrowserError("Download does not belong to this browser or no longer exists.") }
        let folder = try downloadURL(browserID: browserID, record: profile.downloads[index]).deletingLastPathComponent()
        if let key = activeDownloads.first(where: { $0.value.record.id == downloadID })?.key {
            let cancel = activeDownloads.removeValue(forKey: key)?.cancel
            Task { await cancel?() }
        }
        profile.downloads.remove(at: index); try library.update(profile)
        try? FileManager.default.removeItem(at: folder)
    }
    public func downloadFinished(_ key: ObjectIdentifier, error: Error?) {
        guard var value = activeDownloads.removeValue(forKey: key) else { return }
        do {
            value.record.state = error == nil ? "complete" : "failed"; value.record.error = error?.localizedDescription
            let url = try downloadURL(browserID: value.browserID, record: value.record)
            value.record.byteCount = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
            var profile = try library.profile(value.browserID)
            if let index = profile.downloads.firstIndex(where: { $0.id == value.record.id }) { profile.downloads[index] = value.record; try library.update(profile) }
        } catch { failed?(error.localizedDescription) }
    }
}
