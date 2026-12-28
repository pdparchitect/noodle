// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CTerminalCanvas
import Foundation
import HubLink
import Observation
import UWP
import WinAppSDK
import WindowsFoundation
import WinSDK
import WinUI

/// The shell and its scrollback stay alive while the computer window shows Files or Desktop.
@MainActor final class ComputerTerminalPane {
    let root: Grid
    private let area: Grid
    private let image: Image
    private let status: Grid
    private let message: TextBlock
    private let again: Button
    private let makeShell: () -> HubComputerTerminal
    private var shell: HubComputerTerminal
    private let screen = TerminalScreen()
    private var canvas: OpaquePointer?
    private var bitmap: WriteableBitmap?
    private var cellWidth: Int32 = 0
    private var cellHeight: Int32 = 0
    private var scale = 1.0
    private var input = DesktopInput()
    private var anchor: Int?
    private var scheduled = false
    private var closed = false
    private var active = true

    init(_ makeShell: @escaping () -> HubComputerTerminal) {
        self.makeShell = makeShell
        shell = makeShell()
        root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Background="Black" Padding="12">
          <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <Grid x:Name="Area" Background="Black" IsTabStop="True" AutomationProperties.Name="Computer terminal">
            <Image x:Name="Picture" Stretch="Fill" IsHitTestVisible="False"/>
          </Grid>
          <Grid Grid.Row="1" x:Name="Status" ColumnSpacing="12" Padding="0,10,0,0" RequestedTheme="Dark">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBlock x:Name="Message" VerticalAlignment="Center" TextWrapping="Wrap" IsTextSelectionEnabled="True" Foreground="White"/>
            <Button x:Name="Again" Grid.Column="1" Content="Open again" Visibility="Collapsed"/>
          </Grid>
        </Grid>
        """) as! Grid
        area = Xaml.find(root, "Area")
        image = Xaml.find(root, "Picture")
        status = Xaml.find(root, "Status")
        message = Xaml.find(root, "Message")
        again = Xaml.find(root, "Again")
        screen.reply = { [weak self] in self?.shell.type($0) }
        area.sizeChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.layout() } }
        area.loaded.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.focus() } }
        area.gotFocus.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } }
        area.lostFocus.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.input = DesktopInput()
                self?.anchor = nil
                self?.refresh()
            }
        }
        again.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.reopen() } }
        area.previewKeyDown.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let args, let self else { return }
                if self.press(Shortcuts.pressed(Int32(args.key.rawValue))) { args.handled = true }
            }
        }
        area.pointerPressed.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let args, let point = try? args.getCurrentPoint(self.area) else { return }
                _ = try? self.area.focus(.pointer)
                guard point.properties?.isLeftButtonPressed == true else { return }
                self.anchor = self.index(point)
                self.screen.selection = nil
                _ = try? self.area.capturePointer(args.pointer)
                self.refresh()
                args.handled = true
            }
        }
        area.pointerMoved.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let start = self.anchor, let args, let point = try? args.getCurrentPoint(self.area) else { return }
                let end = self.index(point)
                self.screen.selection = min(start, end)...max(start, end)
                self.refresh()
            }
        }
        area.pointerReleased.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let args, self.anchor != nil else { return }
                self.anchor = nil
                try? self.area.releasePointerCapture(args.pointer)
            }
        }
        area.pointerCaptureLost.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.anchor = nil } }
        area.pointerWheelChanged.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, let args, let point = try? args.getCurrentPoint(self.area),
                      let properties = point.properties, !properties.isHorizontalMouseWheel else { return }
                let delta = properties.mouseWheelDelta
                self.screen.scroll(by: Int(delta / 40 == 0 ? delta.signum() : delta / 40))
                self.refresh()
                args.handled = true
            }
        }
        let menu = MenuFlyout()
        for title in ["Copy", "Paste"] {
            let item = MenuFlyoutItem()
            item.text = title
            item.keyboardAcceleratorTextOverride = title == "Copy" ? "Ctrl+Shift+C" : "Ctrl+Shift+V"
            item.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated { if title == "Copy" { self?.copy() } else { self?.paste() } }
            }
            menu.items.append(item)
        }
        area.contextFlyout = menu
        observe()
    }

    func focus() {
        guard !closed else { return }
        active = true
        _ = try? area.focus(.programmatic)
        layout()
    }

    func hide() { active = false }

    func close() {
        closed = true
        shell.onOutput = nil
        shell.close()
        TerminalCanvasDestroy(canvas)
        canvas = nil
        image.source = nil
        bitmap = nil
    }

    private func layout() {
        guard active, !closed, area.actualWidth > 0, area.actualHeight > 0 else { return }
        let dpi = area.xamlRoot?.rasterizationScale ?? 1
        let width = Int32((area.actualWidth * dpi).rounded())
        let height = Int32((area.actualHeight * dpi).rounded())
        if bitmap?.pixelWidth != width || bitmap?.pixelHeight != height || scale != dpi {
            guard let next = TerminalCanvasCreate(width, height, Int32((16 * dpi).rounded()), &cellWidth, &cellHeight) else {
                message.text = "Windows couldn’t draw the terminal."
                status.visibility = .visible
                return
            }
            TerminalCanvasDestroy(canvas)
            canvas = next
            scale = dpi
            bitmap = WriteableBitmap(width, height)
            image.source = bitmap
            screen.resize(columns: min(500, max(2, Int(width / cellWidth))), rows: min(200, max(1, Int(height / cellHeight))))
        }
        shell.open(columns: screen.columns, rows: screen.rows)
        refresh()
    }

    private func observe() {
        shell.onOutput = { [weak self] bytes in
            self?.screen.feed(bytes)
            self?.refresh()
        }
        track()
    }

    private func track() {
        guard !closed else { return }
        let state = withObservationTracking { shell.state } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        status.visibility = state == .open ? .collapsed : .visible
        if case .ended(let reason) = state {
            message.text = reason ?? "The shell ended."
            again.visibility = .visible
        } else {
            message.text = "Opening terminal…"
            again.visibility = .collapsed
        }
        refresh()
    }

    private func reopen() {
        guard !closed, case .ended = shell.state else { return }
        screen.follow()
        screen.feed(Data("\u{1b}[?1049l\u{1b}[0m\u{1b}[?25h\r\n".utf8))
        shell = makeShell()
        observe()
        focus()
    }

    /// Coalesce the output of a busy shell into a single draw per display interval.
    private func refresh() {
        guard active, !scheduled, !closed else { return }
        scheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self else { return }
            scheduled = false
            guard active, !closed, let canvas, let bitmap, let buffer = bitmap.pixelBuffer, let bytes = try? buffer.buffer else { return }
            screen.draw(on: canvas, focused: area.focusState != .unfocused && shell.state == .open)
            TerminalCanvasCopy(canvas, bytes, buffer.length)
            try? bitmap.invalidate()
        }
    }

    private func index(_ point: WinAppSDK.PointerPoint) -> Int {
        let x = Int(Double(point.position.x) * scale) / max(1, Int(cellWidth))
        let y = Int(Double(point.position.y) * scale) / max(1, Int(cellHeight))
        return min(screen.rows - 1, max(0, y)) * screen.columns + min(screen.columns - 1, max(0, x))
    }

    private func copy() {
        if let range = screen.selection { Clipboard.copy(screen.text(in: range)) }
    }

    private func paste() {
        guard shell.state == .open, let text = Clipboard.text() else { return }
        screen.follow()
        shell.paste(text, bracketed: screen.bracketedPaste)
        refresh()
    }

    private func send(_ bytes: Data) {
        screen.follow()
        shell.type(bytes)
        refresh()
    }

    private func press(_ key: Shortcuts.Key) -> Bool {
        if key.control && key.shift && !key.alt {
            if key.code == 67 { copy(); return true }
            if key.code == 86 { paste(); return true }
        }
        if key.shift && (key.code == VK_PRIOR || key.code == VK_NEXT) {
            screen.scroll(by: key.code == VK_PRIOR ? screen.rows : -screen.rows)
            refresh()
            return true
        }
        guard let bytes = screen.keys(key) else { return false }
        send(bytes)
        return true
    }

    func type(_ unit: UInt16) -> Bool {
        guard !closed, active, area.focusState != .unfocused else { return false }
        if unit == 32 { send(Data([32])) }
        else if case .text(let text)? = input.character(unit) { send(Data(text.utf8)) }
        return true
    }
}
