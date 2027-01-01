// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation

/// One of the person's own bots' activity as a phone or a terminal shows it, from its Hub: the lines oldest first, a line
/// that grew as it streamed in place of its copy, and only the latest `limit`.
@MainActor @Observable public final class HubBotActivity {
    public private(set) var lines: [HubActivityLine] = []
    /// The revision of the last frame taken, which following goes on from when the screen shows again.
    public private(set) var revision: Int?
    public private(set) var activityTitle: String?
    public private(set) var modelID: String?
    public private(set) var fallbackLogin: String?
    public let limit: Int

    public init(limit: Int = 500) {
        self.limit = max(1, limit)
    }

    /// Takes a frame from the Hub: each line replaces the one with its ID, or else comes last.
    public func take(_ activity: LinkActivity) {
        for line in activity.lines {
            if let index = lines.firstIndex(where: { $0.id == line.id }) { lines[index] = line } else { lines.append(line) }
        }
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        activityTitle = activity.activityTitle
        modelID = activity.modelID
        fallbackLogin = activity.fallbackLogin
        revision = activity.revision
    }

    /// Empties the screen only: the Hub keeps its log, and new lines keep coming.
    public func clear() {
        lines.removeAll()
    }

    /// Every line, as Copy All copies it.
    public var text: String { lines.map(\.text).joined() }
}

extension HubActivityLine {
    /// The line as Copy copies it, as the Mac's activity window does: its time and title, then any output under it.
    public var text: String {
        let time = date.formatted(.dateTime.hour().minute().second())
        let output = detail.trimmingCharacters(in: .newlines)
        return "[\(time)] \(title)\n" + (output.isEmpty ? "" : "\(output)\n")
    }
}

extension LinkBot {
    /// Whether a device offers Show Activity for the bot: one of the person's own, on a Hub whose status says it shows
    /// activity. Never one shared with them.
    public func showsActivity(on status: LinkStatus?) -> Bool {
        owner == nil && status?.showsActivity == true
    }
}

extension HubPairing {
    /// Follows one of the person's own bots' activity while a screen shows it: `take` gets each frame, first what changed
    /// since `revision`, or every line the Hub keeps when nil. A channel that drops opens again from the last frame's
    /// revision. Cancelling closes it, so the Hub stops sending.
    public func followActivity(of botID: UUID, after revision: Int? = nil, take: (LinkActivity) -> Void) async {
        await Self.followActivity(after: revision, take: take) { after in
            let channel = try await self.channel(.watchActivity(LinkActivityQuery(botID: botID, after: after)))
            return (channel.frames, { channel.cancel() })
        }
    }

    static func followActivity(after revision: Int?, retry: Duration = .seconds(5), take: (LinkActivity) -> Void,
                               open: (Int?) async throws -> (frames: AsyncThrowingStream<Data, Error>, close: () -> Void)) async {
        var revision = revision
        while !Task.isCancelled {
            do {
                let channel = try await open(revision)
                defer { channel.close() }
                for try await frame in channel.frames {
                    guard let activity = LinkActivity(frame: frame) else { continue }
                    take(activity)
                    revision = activity.revision
                }
            } catch {}
            try? await Task.sleep(for: retry)
        }
    }
}
