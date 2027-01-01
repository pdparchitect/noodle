// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink

/// Pion lays out in points. SurfaceControl.view still describes decoder pixels,
/// including pinch zoom, and never changes the layout of the applet.
struct PionViewport {
    private(set) var id: UInt64 = 0
    private var requested: CGSize?
    private var applied: SurfaceViewportApplied?
    private var displayed: (sequence: UInt64, size: CGSize)?
    private(set) var ready = false
    var wide: Bool { ready && applied?.wide == true }

    mutating func request(size: CGSize, wide: Bool, streamOnly: Bool) -> SurfaceControl? {
        guard streamOnly, size.width.isFinite, size.height.isFinite,
              wide || (size.width > 0 && size.height > 0) else { return nil }
        let points = wide ? nil : CGSize(width: size.width.rounded(), height: size.height.rounded())
        guard id == 0 || requested != points else { return nil }
        id += 1
        requested = points
        ready = false
        displayed = nil
        applied = nil
        return .viewport(width: points.map { Double($0.width) }, height: points.map { Double($0.height) }, id: id)
    }

    mutating func acknowledge(_ reply: SurfaceViewportApplied) {
        guard reply.id == id, id != 0 else { return }
        applied = reply
        check()
    }

    mutating func display(sequence: UInt64, size: CGSize) {
        displayed = (sequence, size)
        check()
    }

    private mutating func check() {
        guard let applied, let displayed else { return }
        ready = displayed.sequence >= applied.sequence && displayed.size == CGSize(width: applied.width, height: applied.height)
    }

    func allows(_ control: SurfaceControl, streamOnly: Bool) -> Bool {
        guard streamOnly, !ready, case .input = control else { return true }
        return false
    }
}
