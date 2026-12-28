// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
@testable import NoodleRuntime
import XCTest

/// An app that names where each harness is found, as the Windows app does, can name a new place once one is installed,
/// and the coordinator finds it without restarting.
@MainActor final class HarnessDiscoveryReplacementTests: XCTestCase {
    func testAHarnessInstalledAfterStartIsFoundOnceTheAppSaysWhere() {
        let suite = "Noodle.HarnessDiscoveryReplacementTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: [:]), defaults: defaults,
                                              inspectHost: { _ in throw CancellationError() })
        XCTAssertNil(runtime.installations.first { $0.provider == .codex }?.executablePath)

        let program = CommandLine.arguments[0]
        runtime.replaceDiscovery(HarnessDiscovery(fixed: [.codex: program]))

        XCTAssertEqual(runtime.installations.first { $0.provider == .codex }?.executablePath, program)
        XCTAssertNil(runtime.installations.first { $0.provider == .claudeCode }?.executablePath)
    }
}
