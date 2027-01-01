// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import Testing
import UIKit
@testable import NoodleMobile

@MainActor struct ConnectionBannerTests {
    let short = "Family AI Hub"
    let long = "North Harbour Family and Friends Research Studio"

    private func height(_ states: [(String, Bool)], size: DynamicTypeSize, width: CGFloat) -> CGFloat {
        let banners = VStack(spacing: 0) {
            ForEach(states.indices, id: \.self) { index in
                ConnectionBanner(hubName: states[index].0, isConnecting: states[index].1, retry: {})
            }
        }
        .environment(\.dynamicTypeSize, size)
        let host = UIHostingController(rootView: banners)
        return host.sizeThatFits(in: CGSize(width: width, height: 4000)).height
    }

    @Test func retriesKeepTheHeightOfOneOrTwoOfflineHubs() {
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility1, .accessibility5] {
            for width: CGFloat in [320, 390] {
                let first = height([(short, false)], size: size, width: width)
                let second = height([(long, false)], size: size, width: width)
                #expect(first > 0)
                if size.isAccessibilitySize { #expect(second > first) }
                else { #expect(second == first) }
                for a in [false, true] {
                    #expect(height([(short, a)], size: size, width: width) == first)
                    #expect(height([(long, a)], size: size, width: width) == second)
                    for b in [false, true] {
                        let stacked = height([(short, a), (long, b)], size: size, width: width)
                        #expect(abs(stacked - first - second) < 1)
                    }
                }
            }
        }
    }
}
