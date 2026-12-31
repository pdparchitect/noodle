// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit

/// Window Server and Accessibility both measure from the top left of the main display.
/// Only the drawing and popover code uses AppKit's bottom-left coordinates.
struct ScreenPoint: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect
    }

    let point: CGPoint
    let window: Window?
    let source: CGRect
    let mark: CGRect

    /// Front to back. No titles, field values, selection or pixels are needed to aim.
    static func window(at point: CGPoint, in windows: [[String: Any]], excluding overlays: Set<CGWindowID>,
                       display: CGRect, systemHit: (pid_t) -> CGRect?) -> Window? {
        for item in windows {
            guard let id = item[kCGWindowNumber as String] as? CGWindowID, !overlays.contains(id),
                  let pid = item[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = item[kCGWindowLayer as String] as? Int, layer >= 0,
                  (item[kCGWindowAlpha as String] as? Double) != 0,
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point) else { continue }
            if layer >= CGWindowLevelForKey(.dockWindow) {
                // The Dock and Notification Center use a transparent window spanning the display.
                // Their controls have a smaller AX frame. The menu bar has its own narrow window.
                if !frame.contains(display) { return nil }
                if let hit = systemHit(pid), hit.contains(point), !hit.contains(display) { return nil }
                continue
            }
            return Window(id: id, pid: pid, frame: frame)
        }
        return nil
    }

    init(point: CGPoint, display: CGRect, window: Window?, element: CGRect?) {
        self.point = point
        self.window = window
        let source = window?.frame ?? display
        self.source = source
        if let element, element.contains(point), element.intersection(source) != source {
            mark = element.intersection(source)
        } else {
            mark = Self.centered(on: point, inside: source, edge: min(80, source.width, source.height))
        }
    }

    /// Preserve native pixels, moving the crop inward at the edges instead of shrinking it.
    func crop(scale: CGFloat) -> CGRect {
        Self.centered(on: point, inside: source, edge: WindowSnapshot.longestEdge / max(1, scale))
    }

    private static func centered(on point: CGPoint, inside frame: CGRect, edge: CGFloat) -> CGRect {
        let w = min(edge, frame.width), h = min(edge, frame.height)
        return CGRect(x: min(max(frame.minX, floor(point.x - w / 2)), frame.maxX - w),
                      y: min(max(frame.minY, floor(point.y - h / 2)), frame.maxY - h), width: w, height: h)
    }

    static func commentEdge(at point: CGPoint, size: CGSize, visible: CGRect) -> NSRectEdge {
        let space: [(NSRectEdge, CGFloat)] = [
            (.maxX, visible.maxX - point.x - size.width), (.minX, point.x - visible.minX - size.width),
            (.minY, point.y - visible.minY - size.height), (.maxY, visible.maxY - point.y - size.height)
        ]
        return space.first { $0.1 >= 30 }?.0 ?? space.max { $0.1 < $1.1 }!.0
    }
}
