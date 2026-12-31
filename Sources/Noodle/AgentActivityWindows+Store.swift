// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import NoodleRuntimeSettings

extension NoodleStore {
    func showActivity(for agent: AgentRecord) {
        guard let mirror = hubMirror(forAgent: agent.id) else {
            activityWindows.show(agent: agent, log: runtime.activity.log(for: agent.id))
            return
        }
        // A bot kept on a Noodle Hub runs there; the window follows the Hub's log.
        activityWindows.show(agent: agent) { log in
            await mirror.followActivity(localAgentID: agent.id) { frame in
                log.show(activityTitle: frame.activityTitle, modelID: frame.modelID, fallbackLogin: frame.fallbackLogin)
                for line in frame.lines { log.show(id: line.id, date: line.date, title: line.title, detail: line.detail) }
            }
        }
    }

    /// Whether this Mac may show the bot's activity: one it runs, or one of its own on a Hub that shows activity; never one
    /// shared with it.
    func canShowActivity(_ id: UUID) -> Bool {
        guard !isShared(id) else { return false }
        guard let mirror = hubMirror(forAgent: id) else { return runsHere(id) }
        return mirror.showsActivity
    }
}
