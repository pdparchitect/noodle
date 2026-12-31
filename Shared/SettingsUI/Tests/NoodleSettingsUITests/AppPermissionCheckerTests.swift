// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import XCTest
@testable import NoodleSettingsUI

@MainActor final class AppPermissionCheckerTests: XCTestCase {
    func testRefreshReportsEveryPermissionAndCountsOnlyRefusals() async {
        let system: [AppPermission: AppPermissionStatus] = [
            .microphone: .denied, .screenRecording: .notRequested, .accessibility: .notRequested, .notifications: .allowed
        ]
        let checker = AppPermissionChecker(status: { system[$0] ?? .denied }, ask: { _ in })
        XCTAssertTrue(checker.statuses.isEmpty)
        XCTAssertEqual(checker.needingAttention, 0)

        await checker.refresh().value

        XCTAssertEqual(checker.statuses, system)
        XCTAssertEqual(checker.needingAttention, 1)
    }

    func testRequestAsksTheSystemOnceThenRereadsTheStatus() async {
        var system: [AppPermission: AppPermissionStatus] = [:]
        var asked: [AppPermission] = []
        let checker = AppPermissionChecker(
            status: { system[$0] ?? .notRequested },
            ask: { asked.append($0); system[$0] = $0 == .microphone ? .allowed : .denied })
        await checker.refresh().value
        XCTAssertEqual(checker.statuses[.microphone], .notRequested)

        await checker.request(.microphone)
        XCTAssertEqual(asked, [.microphone])
        XCTAssertEqual(checker.statuses[.microphone], .allowed)
        XCTAssertEqual(checker.needingAttention, 0)

        await checker.request(.screenRecording)
        XCTAssertEqual(asked, [.microphone, .screenRecording])
        XCTAssertEqual(checker.statuses[.screenRecording], .denied)
        XCTAssertEqual(checker.needingAttention, 1)
    }

    func testAllowAllOnlyAsksUnansweredPermissionsInOrderAndChecksEachAgain() async {
        var system: [AppPermission: AppPermissionStatus] = [
            .camera: .denied, .microphone: .allowed, .localNetwork: .unknown
        ]
        var asked: [AppPermission] = []
        let checker = AppPermissionChecker(
            permissions: [.bluetooth, .camera, .microphone, .speechRecognition, .screenRecording, .localNetwork],
            status: { system[$0] ?? .notRequested },
            ask: { permission in
                asked.append(permission)
                await Task.yield()
                XCTAssertEqual(asked.last, permission)
                system[permission] = permission == .bluetooth ? .denied : .allowed
                // A separate Settings change while the first prompt is up.
                if permission == .bluetooth { system[.speechRecognition] = .allowed }
            })
        await checker.refresh().value
        XCTAssertTrue(asked.isEmpty)
        XCTAssertEqual(checker.needingAttention, 1)
        await checker.request()
        XCTAssertEqual(asked, [.bluetooth, .screenRecording])
        XCTAssertNil(checker.requesting)
        XCTAssertEqual(checker.needingAttention, 2)
        system[.camera] = .allowed
        system[.bluetooth] = .allowed
        await checker.refresh().value
        XCTAssertEqual(checker.needingAttention, 0)
        XCTAssertEqual(checker.statuses, system)
        await checker.request(.notifications)
        await checker.request()
        XCTAssertEqual(asked, [.bluetooth, .screenRecording])
    }

    func testEveryPermissionOpensASystemSettingsPane() {
        for permission in AppPermission.allCases {
            XCTAssertEqual(permission.settingsURL?.scheme, "x-apple.systempreferences", permission.name)
        }
    }
}
