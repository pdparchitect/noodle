// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import UWP
import WinAppSDK
import WindowsFoundation
import WinSDK
import WinUI

/// The computer expects each drag and its release in the displayed surface’s points.
struct DesktopInput {
    private var drag: (secondary: Bool, point: CGPoint, count: Int)?
    private var highSurrogate: UInt16?
    private var click: (time: TimeInterval, point: CGPoint, count: Int)?

    mutating func clickCount(at point: CGPoint, secondary: Bool, now: TimeInterval, interval: TimeInterval) -> Int {
        var count = 1
        if !secondary, let click, now - click.time <= interval,
           abs(point.x - click.point.x) <= 4, abs(point.y - click.point.y) <= 4 {
            count = click.count + 1
        }
        click = secondary || count == 3 ? nil : (now, point, count)
        return count
    }

    mutating func pointer(_ phase: SurfaceInput.Phase, at point: CGPoint?, secondary: Bool = false, count: Int = 1) -> SurfaceInput? {
        if phase == .down, let point { drag = (secondary, point, count) }
        let moving = phase == .move && drag != nil
        if phase == .up, drag == nil { return nil }
        guard let target = point ?? (phase == .up ? drag?.point : nil) else { return nil }
        let button = drag?.secondary ?? secondary, clicks = drag?.count ?? count
        if phase == .up { drag = nil } else { drag?.point = target }
        let action = moving ? SurfaceInput.Phase.drag : phase
        if button { return .secondary(action, x: target.x, y: target.y) }
        return .pointer(action, x: target.x, y: target.y, clickCount: clicks)
    }

    mutating func character(_ unit: UInt16) -> SurfaceInput? {
        let high = highSurrogate
        highSurrogate = nil
        if (0xd800...0xdbff).contains(unit) { highSurrogate = unit; return nil }
        if (0xdc00...0xdfff).contains(unit), let high {
            return .text(String(decoding: [high, unit], as: UTF16.self))
        }
        // Space, tab, backspace, enter and escape have already travelled as named keys.
        guard unit > 32, unit != 127, let scalar = UnicodeScalar(unit) else { return nil }
        return .text(String(scalar))
    }

    static let keys: [Int32: SurfaceInput.Key] = [
        Int32(VK_RETURN): .enter, Int32(VK_TAB): .tab, Int32(VK_ESCAPE): .escape,
        Int32(VK_BACK): .backspace, Int32(VK_SPACE): .space, Int32(VK_LEFT): .left,
        Int32(VK_RIGHT): .right, Int32(VK_UP): .up, Int32(VK_DOWN): .down
    ]
}

/// The image is updated in place. Its surrounding grid takes pointer input across the entire viewport.
@MainActor final class DesktopCanvas {
    private let area: Grid
    private let image: WinUI.Image
    private let session: LiveSession
    private var bitmap: WriteableBitmap?
    private var input = DesktopInput()
    private var shown: UInt64?
    var paste: (() -> Void)?

    init(session: LiveSession) {
        self.session = session
        area = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Background="Black" IsTabStop="True"
              AutomationProperties.Name="Computer desktop" IsRightTapEnabled="False">
          <Image x:Name="Picture" Stretch="Fill" VerticalAlignment="Center" HorizontalAlignment="Center"/>
        </Grid>
        """) as! Grid
        image = Xaml.find(area, "Picture")
        area.sizeChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.layout() } }
        area.pointerPressed.addHandler { [weak self] _, args in MainActor.assumeIsolated { self?.pointer(.down, args) } }
        area.pointerMoved.addHandler { [weak self] _, args in MainActor.assumeIsolated { self?.pointer(.move, args) } }
        area.pointerReleased.addHandler { [weak self] _, args in MainActor.assumeIsolated { self?.pointer(.up, args) } }
        area.pointerCaptureLost.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.release() } }
        area.pointerCanceled.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.release() } }
        area.lostFocus.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.release(); self?.input = DesktopInput() } }
        area.pointerWheelChanged.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let args, let point = try? args.getCurrentPoint(self.area),
                      let p = self.target(point), let properties = point.properties else { return }
                let delta = Double(properties.mouseWheelDelta) / 12
                let horizontal = properties.isHorizontalMouseWheel
                self.session.send(.input(.scroll(x: p.x, y: p.y, dx: horizontal ? delta : 0, dy: horizontal ? 0 : -delta)))
                args.handled = true
            }
        }
        area.previewKeyDown.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let args else { return }
                let code = Int32(args.key.rawValue)
                if Shortcuts.pressed(code) == Shortcuts.Key(code: 86, control: true, shift: false, alt: false) {
                    args.handled = true
                    if !args.keyStatus.wasKeyDown { self.paste?() }
                    return
                }
                guard let key = DesktopInput.keys[code] else { return }
                self.session.send(.input(.key(key)))
                args.handled = true
            }
        }
    }

    /// WinUI projects CharacterReceived as a single Character. Keep both UTF-16 units of supplementary characters.
    func type(_ unit: UInt16) -> Bool {
        guard area.focusState != .unfocused, session.picture != nil else { return false }
        if let event = input.character(unit) { session.send(.input(event)) }
        return true
    }

    var root: Grid { area }
    private var size: CGSize { CGSize(width: area.actualWidth, height: area.actualHeight) }

    private func layout() {
        let scale = area.xamlRoot?.rasterizationScale ?? 1
        session.size = CGSize(width: size.width * scale, height: size.height * scale)
        guard let picture = session.picture else { return }
        let fit = SurfaceGeometry.fitted(picture.surface, in: size)
        image.width = fit.width
        image.height = fit.height
    }

    func refresh() throws {
        guard let picture = session.picture, picture.sequence != shown else { return }
        if bitmap?.pixelWidth != Int32(picture.width) || bitmap?.pixelHeight != Int32(picture.height) {
            bitmap = WriteableBitmap(Int32(picture.width), Int32(picture.height))
            image.source = bitmap
        }
        guard let bitmap, let buffer = bitmap.pixelBuffer, Int(buffer.length) >= picture.pixels.count,
              let address = try buffer.buffer else { throw LinkError("Windows couldn’t display the computer’s picture.") }
        picture.pixels.copyBytes(to: address, count: picture.pixels.count)
        try bitmap.invalidate()
        if shown == nil { _ = try? area.focus(.programmatic) }
        layout()
        shown = picture.sequence
        session.send(.shown(sequence: picture.sequence))
    }

    private func target(_ point: WinAppSDK.PointerPoint) -> CGPoint? {
        guard let surface = session.picture?.surface else { return nil }
        return SurfaceGeometry.surfacePoint(CGPoint(x: Double(point.position.x), y: Double(point.position.y)),
                                            in: size, surface: surface)
    }

    private func pointer(_ phase: SurfaceInput.Phase, _ args: WinUI.PointerRoutedEventArgs?) {
        guard let args, let point = try? args.getCurrentPoint(area) else { return }
        let target = target(point)
        let secondary = point.properties?.isRightButtonPressed == true
        var count = 1
        if phase == .down {
            guard target != nil else { return }
            _ = try? area.focus(.pointer)
            _ = try? area.capturePointer(args.pointer)
            let now = ProcessInfo.processInfo.systemUptime
            let p = CGPoint(x: Double(point.position.x), y: Double(point.position.y))
            count = input.clickCount(at: p, secondary: secondary, now: now, interval: Double(GetDoubleClickTime()) / 1000)
        }
        if let event = input.pointer(phase, at: target, secondary: secondary, count: count) { session.send(.input(event)) }
        if phase == .up { try? area.releasePointerCapture(args.pointer) }
        args.handled = true
    }

    private func release() {
        if let event = input.pointer(.up, at: nil) { session.send(.input(event)) }
    }
}
