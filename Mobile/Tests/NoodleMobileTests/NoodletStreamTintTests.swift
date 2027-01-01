// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import SwiftUI
import XCTest
@testable import NoodleMobile

@MainActor final class NoodletStreamTintTests: XCTestCase {
    func testOnlyTheTopFourRowsTintTheStrip() throws {
        // Row zero of this synthetic frame is the top. The lower rows have a different colour.
        let width = 24, height = 20
        let bytes: [UInt8] = (0..<height).flatMap { row -> [UInt8] in
            let pixel: [UInt8] = row < 4 ? [255, 0, 0, 255] : [0, 0, 255, 255]
            return Array(repeating: pixel, count: width).flatMap { $0 }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let frame = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8,
            bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let color = try XCTUnwrap(NoodletStreamTint.top(of: frame)).resolve(in: .init())
        XCTAssertEqual(color.red, 1, accuracy: 0.01)
        XCTAssertEqual(color.green, 0, accuracy: 0.01)
        XCTAssertEqual(color.blue, 0, accuracy: 0.01)
    }
}
