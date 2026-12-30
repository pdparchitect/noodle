// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import BrowserBridge
import Foundation
import Glibc
import HubCompanions
import HubCore
import NoodleCore

/// The browsers a server on Linux lends its people and bots, from Noodle Browser on the same machine, nbrowserd. The
/// server asks only the socket nbrowserd's account answers, and keeps whose each browser is and which bots may use it,
/// as Noodle Hub does with Noodle Browser on a Mac. Files a bot moves wait in the server's own folder, and each is handed
/// to nbrowserd on its request's connection, as the two are separate accounts on a server.
enum ServerBrowsers {
    @MainActor static func make(_ browsers: ServerConfiguration.Browsers, root: URL, access: HubAccess,
                                tools: ToolProviderRegistry, assignments: ToolAssignmentStore) -> HubBrowsers {
        let socket = browsers.socket, account = browsers.account
        let staging = root.appendingPathComponent("Browser transfers", isDirectory: true)
        // Looked up for each call, so nbrowserd can be installed after the server started.
        let authenticate: @Sendable (Int32) throws -> String = { fd in
            guard let entry = getpwnam(account) else {
                throw BrowserError("Noodle Browser is not installed here: there is no account named \(account).", unavailable: true)
            }
            return try BrowserConnection.authenticatePeer(fd, users: [entry.pointee.pw_uid])
        }
        return HubBrowsers(root: root, access: access, tools: tools, assignments: assignments,
                           stagingRoot: {
                               try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                               return staging
                           },
                           call: { try await BrowserConnection.call($0, socket: socket, staging: staging, authenticate: authenticate) },
                           openSurface: { try await BrowserConnection.openSurface($0, socket: socket, authenticate: authenticate) })
    }
}
#endif
