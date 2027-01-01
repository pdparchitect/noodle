// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(SwiftUI)
import SwiftUI
import XCTest
@testable import HubLink

final class PrivateShareMessageTests: XCTestCase {
    func testWaitingColourStaysPurpleAndGainsContrast() {
        for scheme in [ColorScheme.light, .dark] {
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            let regular = Color.awaitingAnswer(in: scheme, contrast: .standard).resolve(in: environment)
            let increased = Color.awaitingAnswer(in: scheme, contrast: .increased).resolve(in: environment)
            for ink in [regular, increased] {
                XCTAssertGreaterThan(ink.red, ink.green)
                XCTAssertGreaterThan(ink.blue, ink.red)
            }
            if scheme == .dark {
                XCTAssertGreaterThan(regular.blue - regular.red, 0.1)
                XCTAssertGreaterThan(increased.green, regular.green)
            } else {
                XCTAssertLessThan(increased.red, regular.red)
            }
        }
    }
}
#endif
