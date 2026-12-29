// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import Foundation
import HubCore
import NoodleAppletTools
import NoodleCore
import NoodleRuntime
import NoodleToolConnections

/// The applet tool for a Hub's bots, whichever app runs their noodlets: Noodle Applet on the Hub's Mac, nappletd on a
/// server. The app says which bots may have it, and which sessions a bot opened and left running unused.
@MainActor public final class HubAppletTool {
    private let assignments: ToolAssignmentStore
    private weak var bots: HubBots?
    private let runtime: AgentRuntimeCoordinator
    private let repository: WorkspaceRepository

    /// Registers the tool, whose calls go through `transport`.
    public init(tools: ToolProviderRegistry, assignments: ToolAssignmentStore, bots: HubBots, runtime: AgentRuntimeCoordinator,
                repository: WorkspaceRepository, transport: @escaping AppletToolProvider.Transport) {
        self.assignments = assignments
        self.bots = bots
        self.runtime = runtime
        self.repository = repository
        try? tools.register(AppletToolProvider(transport: transport))
    }

    /// Gives the tool to the bots `granted` names, and takes it from every other.
    public func grant(_ granted: [UUID: Set<String>]) {
        assignments.replace(AppletToolGrant.kind, with: granted)
        bots?.synchronizeToolSkills()
    }

    /// Asks each bot to close a session it opened and then left running unused, unless it has lost the tool to do so.
    public func wake(_ notices: [AppletIdleNotice]) {
        for notice in notices where !assignments.assignments(for: notice.agentID).ids(AppletToolGrant.kind).isEmpty {
            runtime.wake(notice.agentID, note: notice.note, repository: repository)
        }
    }
}
