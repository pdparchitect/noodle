// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ServiceManagement
import Testing
@testable import NoodleLaunchChecks

@Suite struct AppKeeperTests {
    @Test func anAppIsKeptRunningOnlyWithBothItsLoginItemAndItsHelper() {
        #expect(AppKeeper.State(app: .enabled, helper: .enabled) == .on)
        #expect(AppKeeper.State(app: .enabled, helper: .notRegistered) == .off)
        #expect(AppKeeper.State(app: .notRegistered, helper: .enabled) == .off)
        #expect(AppKeeper.State(app: .notFound, helper: .notFound) == .off, "how macOS reports one never registered")
    }

    @Test func oneTurnedOffInLoginItemsNeedsApprovalThere() {
        #expect(AppKeeper.State(app: .requiresApproval, helper: .enabled) == .needsApproval)
        #expect(AppKeeper.State(app: .enabled, helper: .requiresApproval) == .needsApproval)
    }

    @Test func aHelperFollowsOpenAtLoginButStaysOffOnceTurnedOff() {
        #expect(AppKeeper.registers(helper: .notRegistered, opensAtLogin: true) == true)
        #expect(AppKeeper.registers(helper: .notFound, opensAtLogin: true) == true)
        #expect(AppKeeper.registers(helper: .requiresApproval, opensAtLogin: true) == nil)
        #expect(AppKeeper.registers(helper: .enabled, opensAtLogin: true) == nil)
        #expect(AppKeeper.registers(helper: .enabled, opensAtLogin: false) == false)
        #expect(AppKeeper.registers(helper: .notRegistered, opensAtLogin: false) == nil)
    }
}
