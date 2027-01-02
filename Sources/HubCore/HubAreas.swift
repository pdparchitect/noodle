// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import Foundation
import HubWire
import NoodleCore

// What the Hub's bots and its link need from the areas a Hub may or may not have. A Hub without one
// leaves it nil: its requests are refused and its bots go without, as on a Hub that never kept it.

/// What a device watches live: a computer's screen, a browser's tab or a noodlet, relayed down its stream.
public protocol HubLiveView: Sendable {
    func relay(to stream: any LinkServerStream)
}

/// Something a bot started and then left unused, which the bot is asked to close.
public struct HubIdleNotice: Equatable, Sendable {
    /// Nil when no bot started it.
    public var agentID: UUID?
    public var note: String

    public init(agentID: UUID?, note: String) {
        self.agentID = agentID
        self.note = note
    }
}

/// The computers a Hub keeps for its users, which reach a bot only when assigned to it.
@MainActor public protocol HubComputing: AnyObject {
    var onAssignmentsChange: (() -> Void)? { get set }
    /// Called with what to tell a bot whose computers changed, so it knows to use them, or to stop.
    var onNote: ((_ bot: UUID, _ note: String) -> Void)? { get set }
    /// Called with the person whose computers changed other than from their own devices, so they list them again.
    var onChanged: ((_ user: UUID) -> Void)? { get set }
    func refresh() async
    func link(for user: HubUser) -> [LinkComputer]
    func linkTemplates(for user: HubUser) async throws -> [LinkComputerTemplate]
    func create(_ draft: LinkComputerDraft, for user: HubUser) async throws -> LinkComputer
    func update(_ id: UUID, with draft: LinkComputerDraft, for user: HubUser) async throws -> LinkComputer
    func delete(_ id: UUID, for user: HubUser) async throws
    func assign(_ ids: Set<UUID>, to bot: UUID, for user: HubUser) throws
    /// Whether the computer is one of the user's.
    func keeps(_ computer: UUID, for user: HubUser) -> Bool
    /// What was last on the screen of one of the user's computers, as a picture. Never starts one.
    func screen(of computer: UUID, for user: HubUser) async -> Data?
    /// One of the user's computers live: the terminal a bot shared, or for the user themselves without a bot.
    func liveView(computer: UUID, terminal: UUID?, bot: UUID?, for user: HubUser) async throws -> any HubLiveView
    func files(_ folder: LinkComputerFiles, for user: HubUser) async throws -> LinkComputerFolder
    func change(_ change: LinkComputerFileChange, for user: HubUser) async throws
    func download(_ fetch: LinkComputerFileFetch, for user: HubUser) async throws -> LinkResponse
    func upload(_ piece: LinkComputerFilePiece, for user: HubUser) async throws -> LinkResponse
    func computerFileCopy(id: UUID, cancel: Bool, for user: HubUser) throws -> LinkResponse
    /// The user's own shell in one of their computers, relayed as `openComputerTerminal` describes.
    func terminal(_ open: LinkComputerTerminal, for user: HubUser) async throws -> any HubLiveView
    func idleNotices() async -> [HubIdleNotice]
    func revoke(computer: UUID, agent: UUID)
    func forget(bot: UUID)
    func synchronizeOwners() async
    func removeComputers(of user: HubUser)
    func reloadAssignments() throws
}

extension HubComputing {
    public func screen(of computer: UUID, for user: HubUser) async -> Data? { nil }
}

/// The browsers a Hub keeps for its users, which reach a bot only when assigned to it.
@MainActor public protocol HubBrowsing: AnyObject {
    var onAssignmentsChange: (() -> Void)? { get set }
    /// Called with what to tell a bot whose browsers changed, so it knows to use them, or to stop.
    var onNote: ((_ bot: UUID, _ note: String) -> Void)? { get set }
    func refresh() async
    func link(for user: HubUser) -> [LinkBrowser]
    func create(_ draft: LinkBrowserDraft, for user: HubUser) async throws -> LinkBrowser
    func update(_ id: UUID, with draft: LinkBrowserDraft, for user: HubUser) async throws -> LinkBrowser
    func delete(_ id: UUID, for user: HubUser) async throws
    func assign(_ ids: Set<UUID>, to bot: UUID, for user: HubUser) throws
    /// Whether the browser is one of the user's.
    func keeps(_ browser: UUID, for user: HubUser) -> Bool
    /// One of the user's browsers live, on `tab` or else the tab it was left on.
    func liveView(browser: UUID, tab: UUID?, for user: HubUser) async throws -> any HubLiveView
    func signInForm(browser: UUID, for user: HubUser) async throws -> LinkSignInForm
    func fillSignIn(_ fill: LinkSignInFill, browser: UUID, for user: HubUser) async throws
    func idleNotices() async -> [HubIdleNotice]
    func forget(bot: UUID)
    func synchronizeOwners() async
    func removeBrowsers(of user: HubUser)
    func reloadAssignments() throws
}

/// Noodle Applet, which runs the noodlets bots share: for the applet tool, for cards and live views,
/// and for the noodlets people's devices run.
@MainActor public protocol HubNoodletRunning: AnyObject {
    /// Embedded hosts keep their files, data and previews on the Mac.
    var streamOnly: Bool { get }
    /// The bots that may use the applet tool; none stops handing it out.
    func start(agents: [AgentRecord])
    func hasPreview(_ url: URL) async -> Bool
    /// The noodlets it lists for the host's own person, each with the bot that made it.
    func listedNoodlets() async throws -> [AppletItem]
    func currentNoodlets() async throws -> [AppletItem]
    func observePermissionQuestions(_ changed: @escaping ([AppletPermissionQuestion]) -> Void)
    func companion(_ request: AppletRequest) async throws -> AppletResponse
    func liveView(_ request: AppletRequest) async throws -> any HubLiveView
}

extension HubNoodletRunning {
    public var streamOnly: Bool { false }
    public func currentNoodlets() async throws -> [AppletItem] { try await listedNoodlets() }

    /// The owner's answer to a question one of their bots has open, which the runner checks is still open and unchanged.
    public func answerPermission(bot: UUID, question: UUID, allow: Bool) async throws {
        var request = AppletRequest(.permissionQuestions)
        request.agentID = bot
        request.permissionAnswer = .init(id: question, allow: allow)
        _ = try await companion(request)
    }

    /// A headless host does not present permission dialogs.
    public func observePermissionQuestions(_ changed: @escaping ([AppletPermissionQuestion]) -> Void) {}
}

extension LinkNoodletPermission {
    public init(_ question: AppletPermissionQuestion) {
        self.init(id: question.id, title: question.title, text: question.text, macOnly: question.macOnly)
    }
}

/// Tells the Hub when the network it is on changes, so it can redraw its addresses and reopen the router's port.
@MainActor public protocol HubNetworkWatching: AnyObject {
    /// `changed` gets a name for the interface and routers in use, the same for the same network.
    func start(_ changed: @escaping @MainActor (String) -> Void)
    func stop()
}
