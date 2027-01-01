// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import AppletBridge
import AppletService
import Foundation
import Glibc
import HubCompanions
import HubCore
import NoodleCore

/// What runs a Linux server's bots' noodlets: Noodle Applet on the same machine, nappletd, as Noodle Applet does for
/// a Mac's Hub. The server asks only the socket its account answers. nappletd cannot read the server's files, so a
/// bot's noodlet goes with each request that names it, packed, on the request's own connection.
@MainActor final class ServerApplets: HubNoodletRunning {
    /// The bots granted the applet tool: every bot that runs here, as nappletd may be asked at any time.
    var onGrantsChange: (([UUID: Set<String>]) -> Void)?
    /// Hands on sessions bots opened and then left running unused, so each bot is asked to close its own.
    var onIdle: (([AppletIdleNotice]) -> Void)?

    private let socket: URL
    private let account: String
    private var monitor: Task<Void, Never>?
    /// Where each session's noodlet is in a bot's workspace, so a restart sends its newest files first.
    private var sources: [UUID: String] = [:]

    init(_ applets: ServerConfiguration.Applets) {
        socket = applets.socket
        account = applets.account
    }

    func start(agents: [AgentRecord]) {
        onGrantsChange?(Dictionary(uniqueKeysWithValues: agents.map { ($0.id, [AppletToolGrant.id]) }))
        guard !agents.isEmpty else {
            monitor?.cancel()
            monitor = nil
            return
        }
        // As often as Noodle Applet's own users are checked on a Mac.
        monitor = monitor ?? Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, let idle = try? await self.call(AppletRequest(.idle)).checked().idle, !idle.isEmpty else { continue }
                self.onIdle?(idle)
            }
        }
    }

    /// Says yes when nappletd cannot answer, so bots are not sent after a preview that may exist.
    func hasPreview(_ url: URL) async -> Bool {
        guard let request = try? AppletRequest.preview(of: url), let response = try? await call(request).checked() else { return true }
        return response.preview != nil
    }

    func listedNoodlets() async throws -> [AppletItem] {
        guard let listed = try await companion(AppletRequest(.list)).items else { throw AppletError("Library unavailable.") }
        return listed
    }

    func companion(_ request: AppletRequest) async throws -> AppletResponse {
        try await call(request).checked()
    }

    func liveView(_ request: AppletRequest) async throws -> any HubLiveView {
        let provider = try provider()
        return SurfaceLiveView(socket: try await AppletConnection.openSurface(request, socket: socket) {
            try AppletConnection.authenticatePeer($0, users: [provider])
        })
    }

    /// A bot's request from the applet tool, which names the bot as its owner. Errors come back in the response, with
    /// whatever session they concern.
    func tool(_ request: AppletRequest) async throws -> AppletResponse {
        try request.checkedForBot()
        if request.operation == .restart, request.path == nil, let id = request.sessionID, let source = sources[id] {
            // A restart reloads the files nappletd has; it is sent the bot's newest first.
            var refresh = AppletRequest(.validate)
            refresh.owner = request.owner
            refresh.path = source
            _ = try await call(refresh)
        }
        let response = try await call(request)
        if let id = response.sessionID, let path = response.path { sources[id] = path }
        return response
    }

    private func call(_ request: AppletRequest) async throws -> AppletResponse {
        let provider = try provider()
        var package: FileHandle?
        if let path = request.path { package = try await Task.detached { try Self.pack(path) }.value }
        defer { try? package?.close() }
        return try await AppletConnection.call(request, socket: socket, attaching: package) {
            try AppletConnection.authenticatePeer($0, users: [provider])
        }
    }

    /// nappletd's account, looked up for each call, so nappletd can be installed after the server started.
    private func provider() throws -> uid_t {
        guard let entry = getpwnam(account) else {
            throw AppletError("Noodle Applet is not installed here: there is no account named \(account).", unavailable: true)
        }
        return entry.pointee.pw_uid
    }

    /// The noodlet at `path` in one archive, open to send and already gone from the folder it was written in.
    nonisolated private static func pack(_ path: String) throws -> FileHandle {
        let package = try NoodletPackage(url: URL(fileURLWithPath: path))
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent("noodlet-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: archive) }
        try NoodletArchive.write(try package.names(), from: package.url, to: archive)
        return try FileHandle(forReadingFrom: archive)
    }
}
#endif
