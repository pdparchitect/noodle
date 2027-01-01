// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
@testable import NoodleMobile
import Testing

struct PionViewportTests {
    private let portrait = CGSize(width: 390, height: 750)
    private let landscape = CGSize(width: 844, height: 390)
    private let mac = CGSize(width: 1280, height: 720)
    private let tap = SurfaceControl.input(.pointer(.down, x: 30, y: 35))

    @Test func ordinarySurfaceUsesItsExistingControls() {
        var view = PionViewport()
        let request = view.request(size: portrait, wide: false, streamOnly: false)
        #expect(request == nil)
        #expect(view.allows(tap, streamOnly: false))
        #expect(view.allows(.view(width: 1170, height: 2250), streamOnly: false))
    }

    @Test func rotationsWaitForTheCorrectFrameAndIgnoreOldReplies() {
        var view = PionViewport()
        let first = view.request(size: portrait, wide: false, streamOnly: true)
        #expect(first == .viewport(width: 390, height: 750, id: 1))
        let rotated = view.request(size: landscape, wide: false, streamOnly: true)
        #expect(rotated == .viewport(width: 844, height: 390, id: 2))
        view.acknowledge(.init(id: 1, sequence: 2, width: 390, height: 750, wide: false))
        view.display(sequence: 2, size: portrait)
        #expect(!view.allows(tap, streamOnly: true))
        view.acknowledge(.init(id: 2, sequence: 8, width: 844, height: 390, wide: false))
        view.display(sequence: 7, size: landscape)
        #expect(!view.allows(tap, streamOnly: true))
        view.display(sequence: 8, size: portrait)
        #expect(!view.allows(tap, streamOnly: true))
        view.display(sequence: 9, size: landscape)
        #expect(view.allows(tap, streamOnly: true))
        let repeatSize = view.request(size: landscape, wide: false, streamOnly: true)
        #expect(repeatSize == nil && view.ready)
    }

    @Test func fixedWidthFallbackAndExplicitWideAndBack() {
        var view = PionViewport()
        _ = view.request(size: portrait, wide: false, streamOnly: true)
        view.display(sequence: 2, size: mac)
        view.acknowledge(.init(id: 1, sequence: 2, width: 1280, height: 720, wide: true))
        #expect(view.wide && view.ready)
        let wide = view.request(size: portrait, wide: true, streamOnly: true)
        #expect(wide == .viewport(width: nil, height: nil, id: 2))
        #expect(!view.allows(tap, streamOnly: true))
        view.acknowledge(.init(id: 2, sequence: 3, width: 1280, height: 720, wide: true))
        view.display(sequence: 3, size: mac)
        #expect(view.wide && view.ready)
        let compact = view.request(size: portrait, wide: false, streamOnly: true)
        #expect(compact == .viewport(width: 390, height: 750, id: 3))
        #expect(!view.allows(tap, streamOnly: true))
        view.display(sequence: 10, size: portrait)
        view.acknowledge(.init(id: 3, sequence: 10, width: 390, height: 750, wide: false))
        #expect(!view.wide && view.allows(tap, streamOnly: true))
    }
}
