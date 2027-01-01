// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import XCTest
@testable import NoodleMobile

@MainActor final class NoodletStripColorTests: XCTestCase {
    private func palette(_ theme: Color? = nil, page: Color? = nil, fallback: Color = .white,
                         appearance: ColorScheme = .light) -> NoodletStripPalette {
        var environment = EnvironmentValues()
        environment.colorScheme = appearance
        return NoodletStripPalette(theme: theme, page: page, fallback: fallback, environment: environment)
    }

    func testThemeWinsUntilRemovedAndThenFollowsThePage() {
        let dark = palette(.black, page: .white)
        XCTAssertEqual(dark.background.resolve(in: .init()), Color.black.resolve(in: .init()))
        XCTAssertEqual(dark.scheme, .dark)
        XCTAssertEqual(palette(page: .white, fallback: .black).scheme, .light)
        XCTAssertEqual(palette(page: .black).scheme, .dark)
    }

    func testTransparentLayersKeepTheVisibleBackdrop() {
        XCTAssertEqual(palette(.clear, page: .clear, fallback: .black).scheme, .dark)
        let blended = palette(.black.opacity(0.25), page: .white, fallback: .black)
        let color = blended.background.resolve(in: .init())
        XCTAssertEqual(color.red, 0.75, accuracy: 0.001)
        XCTAssertEqual(color.opacity, 1)
        XCTAssertEqual(blended.scheme, .light)
    }

    func testFallbackResolvesInTheCurrentAppearance() {
        XCTAssertEqual(palette(fallback: .clear, appearance: .dark).scheme, .dark)
        XCTAssertEqual(palette(fallback: .clear, appearance: .light).scheme, .light)
        XCTAssertEqual(palette(fallback: .black, appearance: .light).scheme, .dark)
    }

    func testInkChangesWhereContrastRatiosCross() {
        XCTAssertEqual(palette(Color(white: 117.0 / 255)).scheme, .dark)
        XCTAssertEqual(palette(Color(white: 118.0 / 255)).scheme, .light)
        XCTAssertEqual(palette(Color(red: 0, green: 0, blue: 1)).scheme, .dark)
        XCTAssertEqual(palette(Color(red: 0, green: 1, blue: 0)).scheme, .light)
    }
}
