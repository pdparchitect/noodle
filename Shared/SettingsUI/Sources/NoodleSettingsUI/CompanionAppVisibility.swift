// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI

/// Each companion uses its own defaults domain. Keep Applet's existing menu key.
///
/// An app kept out of the Dock is one macOS gives no menu bar and leaves out of the app switcher, so its windows do not
/// behave as any other app's. It is therefore in the Dock while the person has one of its windows open, and only then.
@MainActor public final class CompanionAppVisibility: ObservableObject {
    public static let shared = CompanionAppVisibility()
    public static let dockKey = "showInDock"
    public static let menuBarKey = "showMenuBar"

    @Published private var dockVisible: Bool
    @Published private var menuBarVisible: Bool

    public var showInDock: Bool {
        get { dockVisible }
        set {
            guard newValue != dockVisible else { return }
            dockVisible = newValue
            defaults.set(newValue, forKey: Self.dockKey)
            if started { applyDockVisibility(); applyIcon() }
        }
    }
    public var showMenuBar: Bool {
        get { menuBarVisible }
        set {
            // MenuBarExtra can write its current insertion state during scene
            // reconciliation. Publishing that unchanged value loops the app graph.
            guard newValue != menuBarVisible else { return }
            menuBarVisible = newValue
            defaults.set(newValue, forKey: Self.menuBarKey)
        }
    }

    private let defaults: UserDefaults
    private let setPolicy: @MainActor (NSApplication.ActivationPolicy) -> Void
    private let currentPolicy: @MainActor () -> NSApplication.ActivationPolicy
    private let openWindows: @MainActor () -> [NSWindow]?
    private let setIcon: @MainActor (NSImage?) -> Void
    private var started = false
    /// The windows the person had open when last looked, by identity, so none is kept alive.
    private var open: [ObjectIdentifier] = []
    private var showsWindowIcon = false
    /// The Dock icon for `windows`, when they alone keep the app in the Dock; nil for the app's own.
    public var windowIcon: (@MainActor (_ windows: [NSWindow]) -> NSImage?)?
    /// Whether only open windows keep the app in the Dock, so that its icon stands for them.
    public var isInDockForWindows: Bool { started && permitsDock && !showInDock && !open.isEmpty }
    private var permitsDock = true
    private var observers: [NSObjectProtocol] = []

    public init(defaults: UserDefaults = .standard,
                setPolicy: @escaping @MainActor (NSApplication.ActivationPolicy) -> Void = CompanionAppVisibility.setApplicationPolicy,
                currentPolicy: @escaping @MainActor () -> NSApplication.ActivationPolicy = { NSApplication.shared.activationPolicy() },
                openWindows: @escaping @MainActor () -> [NSWindow]? = CompanionAppVisibility.openApplicationWindows,
                setIcon: @escaping @MainActor (NSImage?) -> Void = { NSApplication.shared.applicationIconImage = $0 }) {
        self.defaults = defaults
        self.setPolicy = setPolicy
        self.currentPolicy = currentPolicy
        self.openWindows = openWindows
        self.setIcon = setIcon
        dockVisible = defaults.object(forKey: Self.dockKey) as? Bool ?? true
        menuBarVisible = defaults.object(forKey: Self.menuBarKey) as? Bool ?? false
    }

    /// Call after AppKit launches, including launches that create no windows.
    public func start(permitsDock: Bool = true) {
        self.permitsDock = permitsDock
        started = true
        lookAtWindows()
        applyDockVisibility()
        guard observers.isEmpty else { return }
        // Launch Services resets a running app to its Info.plist type whenever it
        // delivers an open or reopen request, including background provider starts.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreDockVisibility() }
        })
        // A window can also come and go without an event for the app, as when a bot closes a noodlet. It is still
        // there while it says it will close, so look once that is over.
        for name in [NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.restoreDockVisibility() }
            })
        }
    }

    private var policy: NSApplication.ActivationPolicy { permitsDock && (showInDock || !open.isEmpty) ? .regular : .accessory }

    private func applyDockVisibility() { setPolicy(policy) }

    func restoreDockVisibility() {
        guard started else { return }
        lookAtWindows()
        if currentPolicy() != policy { applyDockVisibility() }
    }

    /// Hiding the app hides its windows without closing them, so they keep it in the Dock, where the person finds it again.
    private func lookAtWindows() {
        guard let windows = openWindows() else { return }
        let found = windows.map(ObjectIdentifier.init)
        guard found != open else { return }
        open = found
        applyIcon(windows)
    }

    private func applyIcon() { applyIcon(openWindows() ?? []) }

    private func applyIcon(_ windows: [NSWindow]) {
        let icon = isInDockForWindows ? windowIcon?(windows) : nil
        guard icon != nil || showsWindowIcon else { return }
        showsWindowIcon = icon != nil
        setIcon(icon)
    }

    /// The app's windows the person can see or has minimised; nil while the app is hidden.
    public static func openApplicationWindows() -> [NSWindow]? {
        let app = NSApplication.shared
        return app.isHidden ? nil : app.windows.filter(isOpen)
    }

    /// Whether `window` is one the person has open. Those kept transparent, for a bot or someone watching from another
    /// device, are not, nor are menus, popovers, sheets and the menu bar icon.
    static func isOpen(_ window: NSWindow) -> Bool {
        (window.isVisible || window.isMiniaturized) && window.alphaValue > 0 && window.sheetParent == nil
            && window.level.rawValue <= NSWindow.Level.floating.rawValue
            && (window.styleMask.contains(.titled) || window.canBecomeMain)
    }

    public static func setApplicationPolicy(_ policy: NSApplication.ActivationPolicy) {
        let app = NSApplication.shared
        guard app.activationPolicy() != policy else { return }
        let active = app.isActive
        let window = app.keyWindow
        guard app.setActivationPolicy(policy) else { return }
        // Changing policy must not strand the window in use behind other apps. Without one, as when the last closed,
        // the app the person used before comes forward.
        if active, let window, isOpen(window) {
            app.unhide(nil)
            window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
        }
    }
}

@MainActor public struct CompanionVisibilitySettings: View {
    @ObservedObject private var visibility: CompanionAppVisibility

    public init(visibility: CompanionAppVisibility? = nil) { self.visibility = visibility ?? .shared }

    public var body: some View {
        Section {
            Toggle("Show in Dock", isOn: $visibility.showInDock)
                .help("Show the app in the Dock and app switcher. When this is off, it’s there only while one of its windows is open.")
            Toggle("Show in Menu Bar", isOn: $visibility.showMenuBar)
        }
    }
}

/// The packaged symbol SVG supplies a monochrome, appearance-aware status icon.
public struct CompanionMenuBarLabel: View {
    private let name: String
    // Keep the image identity stable when SwiftUI rebuilds its scene list.
    private static let image: NSImage? = {
        let image = Bundle.main.url(forResource: "AppSymbol", withExtension: "svg")
            .flatMap { NSImage(contentsOf: $0) }
        image?.size = NSSize(width: 24, height: 24)
        image?.isTemplate = true
        return image
    }()

    public init(_ name: String) { self.name = name }

    public var body: some View {
        if let image = Self.image {
            Image(nsImage: image).accessibilityLabel(name)
        } else {
            Text(name)
        }
    }
}

public struct CompanionMenuSettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    public init() {}

    public var body: some View {
        Button("Settings…") {
            NSApp.unhide(nil)
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }.keyboardShortcut(",")
    }
}

public extension View {
    /// Keep preferences reachable even when the user disables both entry points.
    func companionSettingsAccess() -> some View { modifier(CompanionSettingsAccess()) }
}

private struct CompanionSettingsAccess: ViewModifier {
    @ObservedObject private var visibility = CompanionAppVisibility.shared

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .automatic) {
                if !visibility.showInDock && !visibility.showMenuBar { CompanionSettingsButton() }
            }
        }
    }
}

/// The same fallback for toolbars that must order it themselves: a root-level
/// item lands ahead of a column's own items, so declare this one last instead.
/// A toolbar without its own flexible space passes `.flexible` to push the item
/// to the window's trailing edge; items otherwise pack against the sidebar.
@available(macOS 26.0, *)
@MainActor public struct CompanionSettingsToolbarItem: ToolbarContent {
    @ObservedObject private var visibility = CompanionAppVisibility.shared
    private let spacing: SpacerSizing
    public init(spacing: SpacerSizing = .fixed) { self.spacing = spacing }

    public var body: some ToolbarContent {
        if !visibility.showInDock && !visibility.showMenuBar {
            ToolbarSpacer(spacing, placement: .primaryAction)
            ToolbarItem(id: "companion-settings", placement: .primaryAction) { CompanionSettingsButton() }
        }
    }
}

private struct CompanionSettingsButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("App Settings", systemImage: "gearshape", action: { openSettings() })
            .help("App Settings")
    }
}
