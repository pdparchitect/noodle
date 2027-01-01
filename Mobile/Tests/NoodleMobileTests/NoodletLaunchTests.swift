// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodletRuntime
@testable import NoodleMobile
import SwiftUI
import Testing

struct NoodletLaunchTests {
    @Test func loadingUntilTheFirstPictureEvenIfThePageExists() {
        let download = NoodletArrival.downloading(received: 42, total: 100)
        #expect(NoodletLaunch(arrival: nil) == .loading(.preparing))
        for stage in [NoodletArrival.preparing, download, .unpacking] {
            #expect(NoodletLaunch(arrival: stage) == .loading(.arriving(stage)))
            #expect(NoodletLaunch(arrival: stage, failure: "Offline") == .failed("Offline"))
        }
        #expect(NoodletLaunch(arrival: download, packageReady: true) == .loading(.starting))
        #expect(NoodletLaunch(arrival: nil, packageReady: true) == .loading(.starting))
        #expect(NoodletLaunch(arrival: .unpacking, drawn: false) == .loading(.starting))
        #expect(NoodletLaunch(arrival: download, drawn: true) == .playing)
        #expect(NoodletLaunch(arrival: nil, drawn: true, failure: "Stopped") == .failed("Stopped"))
    }

    /// When a TV joins or leaves, the current progress goes with it. Only the first
    /// frame removes the preview, even if the download failed or the page is starting.
    @MainActor @Test func bothDisplaysCoverThePageUntilItDraws() throws {
        let stages: [NoodletLaunch] = [.loading(.preparing), .loading(.arriving(.downloading(received: 42, total: 100))),
                                      .loading(.arriving(.unpacking)), .loading(.starting), .failed("Offline"), .playing]
        for stage in stages {
            for tv in [false, true] {
                let view = NoodletLaunchView(launch: stage, tvTitle: tv ? "Summit" : nil) {
                    Color.black
                } actions: {}
                .frame(width: tv ? 960 : 390, height: tv ? 540 : 320)
                .background(.white)
                let image = try #require(ImageRenderer(content: view).cgImage)
                var pixel = [UInt8](repeating: 0, count: 4)
                try pixel.withUnsafeMutableBytes { bytes in
                    let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                         bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                }
                #expect(pixel[0] == (stage == .playing ? 255 : 0))
            }
        }
    }
}
