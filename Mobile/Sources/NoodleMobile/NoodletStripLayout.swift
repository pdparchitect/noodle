// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The camera band always belongs to the controls. Elsewhere a transient
/// toolbar can float over the page without resizing it on each reveal.
struct NoodletStripLayout: Equatable {
    let height: CGFloat
    let controlsTop: CGFloat
    let leading: CGFloat
    let trailing: CGFloat
    let usesCorners: Bool
    let targetWidth: CGFloat
    let targetHeight: CGFloat
    let safeTop: CGFloat

    func pageTop(autoHide: Bool) -> CGFloat {
        autoHide && !usesCorners ? safeTop : height
    }

    init(width: CGFloat, height: CGFloat, top: CGFloat, leading: CGFloat, trailing: CGFloat,
         phone: Bool, compactPlayer: Bool, largeText: Bool) {
        let top = max(0, top)
        let left = max(0, leading), right = max(0, trailing)
        let landscape = width > height
        safeTop = top
        // UIKit provides the top inset but no live width for the camera or an activity.
        // Reserve the middle and both trailing hit targets, falling back for narrow notches.
        let center: CGFloat = top >= 51 ? 180 : 208
        let room = (width - center) / 2 - max(left, right)
        let tightNotch = top < 51 && room < 104
        let edge: CGFloat = tightNotch ? 8 : 16
        let target: CGFloat = tightNotch ? 40 : 44
        usesCorners = phone && !compactPlayer && !landscape && !largeText &&
            top >= 44 && room >= edge + 2 * target && height >= top + 88
        targetWidth = usesCorners ? target : 44
        targetHeight = usesCorners && tightNotch ? top : 44
        if usesCorners {
            self.height = top
            controlsTop = (top - targetHeight) / 2
            self.leading = left + edge
            self.trailing = right + edge
        } else {
            let margin: CGFloat = compactPlayer ? 4 : (landscape && phone ? 16 : 10)
            let extra: CGFloat = compactPlayer ? 0 : 4
            controlsTop = top + extra
            self.height = controlsTop + 44 + extra
            self.leading = left + margin
            self.trailing = right + margin
        }
    }
}
