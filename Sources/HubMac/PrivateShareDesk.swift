// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubLink
import NoodleCore
import Observation

/// What the person shares privately with their bots, as a Mac app's messages show it, and their answers. A bot on a Hub
/// this Mac joined has its shares there; the app says how to reach them.
@MainActor @Observable public final class PrivateShareDesk {
    /// The shares of a bot kept on a Hub.
    public struct Remote {
        public var shares: [PrivateShare]
        public var share: ([PrivateShareContent], _ answering: UUID?, _ note: String?, PrivateShare.Expiry) async throws -> Void
        public var end: (UUID) async throws -> Void

        public init(shares: [PrivateShare], share: @escaping ([PrivateShareContent], UUID?, String?, PrivateShare.Expiry) async throws -> Void,
                    end: @escaping (UUID) async throws -> Void) {
            self.shares = shares
            self.share = share
            self.end = end
        }
    }

    /// Those of the bots on this Mac.
    @ObservationIgnored public let kept: PrivateShares
    /// Counts their changes, so the cards showing them draw again.
    private var changes = 0
    @ObservationIgnored public var remote: (UUID) -> Remote? = { _ in nil }
    /// The message something was just shared with, for its bot to be told of.
    @ObservationIgnored public var onShared: (ChatMessage, _ agent: UUID) -> Void = { _, _ in }
    @ObservationIgnored public var onError: (String) -> Void = { _ in }

    public init(_ kept: PrivateShares) { self.kept = kept }

    /// Serves them to the bots through `messenger` and to the owner's devices through `thisMac`. `wake` starts a bot
    /// whose request was answered, with a note saying how.
    public func connect(messenger: MessengerBroker, thisMac: ThisMacHub, wake: @escaping @MainActor (UUID, String) -> Void) {
        kept.onChanged = { [weak self, weak thisMac] id in
            Task { @MainActor in
                self?.changes += 1
                thisMac?.hub?.bots.sharesChanged(of: id)
            }
        }
        kept.onAnswered = { id, share in
            Task { @MainActor in if let note = share.outcomeNote { wake(id, note) } }
        }
        messenger.shares = kept
        thisMac.shares = kept
    }

    /// The share a message's card shows; nil once it is no longer listed.
    public func share(for message: ChatMessage, of agentID: UUID) -> LinkShare? {
        guard let id = message.share else { return nil }
        _ = changes
        return (remote(agentID)?.shares ?? kept.shares(of: agentID)).first { $0.id == id }.map { LinkShare($0) }
    }

    /// Shares with a bot, or answers its request.
    public func share(_ contents: [PrivateShareContent], with agentID: UUID, answering request: UUID? = nil, note: String? = nil,
                      for expiry: PrivateShare.Expiry) async throws {
        if let remote = remote(agentID) { return try await remote.share(contents, request, note, expiry) }
        let kept = kept
        if let request {
            _ = try await Task.detached { try kept.answer(request, of: agentID, with: contents, for: expiry) }.value
        } else {
            onShared(try await Task.detached { try kept.share(contents, with: agentID, note: note, for: expiry).message }.value, agentID)
        }
    }

    /// Declines a request or removes what was shared.
    public func end(_ id: UUID, of agentID: UUID) {
        guard let remote = remote(agentID) else {
            do { try kept.end(id, of: agentID) } catch { onError(error.localizedDescription) }
            return
        }
        Task { do { try await remote.end(id) } catch { onError(error.localizedDescription) } }
    }
}
