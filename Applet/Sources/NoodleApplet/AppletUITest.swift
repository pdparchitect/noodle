// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import NoodletRuntime

@MainActor enum AppletUITest {
    /// Run in a signed bundle with --noodle-background --background-launch-ui-test.
    /// Exercise Launch Services against this process without starting the shared provider.
    static func runBackgroundLaunch() async throws {
        setbuf(stdout, nil)
        func libraryIsVisible() -> Bool {
            NSApp.windows.contains { $0.identifier?.rawValue == "library" && $0.isVisible }
        }
        func open(_ configuration: NSWorkspace.OpenConfiguration) async throws {
            configuration.allowsRunningApplicationSubstitution = false
            let app = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                configuration: configuration)
            guard app.processIdentifier == getpid() else { throw AppletError("Launch did not reuse the test process") }
            try await Task.sleep(for: .milliseconds(700))
        }
        func openInBackground() async throws {
            let app = try await AppletLaunch.openInBackground(at: Bundle.main.bundleURL)
            guard app.processIdentifier == getpid() else { throw AppletError("Background launch did not reuse the test process") }
            try await Task.sleep(for: .milliseconds(700))
        }
        try await Task.sleep(for: .milliseconds(700))
        guard !libraryIsVisible() else { throw AppletError("Background startup opened the library") }
        for _ in 0..<3 { try await openInBackground() }
        guard !libraryIsVisible(), !NSApp.isActive else {
            throw AppletError("Background reuse opened the library or activated the app")
        }
        print("PASS: background startup and repeated Launch Services requests keep the catalogue closed")

        try await open(NSWorkspace.OpenConfiguration())
        guard libraryIsVisible() else { throw AppletError("Explicit app open did not show the library") }
        try await openInBackground()
        guard libraryIsVisible() else { throw AppletError("Background request hid an already open library") }
        NSApp.windows.first { $0.identifier?.rawValue == "library" }?.close()
        NSApp.hide(nil)
        try await openInBackground()
        guard !libraryIsVisible() else {
            throw AppletError("Background request reopened a closed library")
        }
        print("PASS: explicit app open shows the library; a later background request leaves it closed")

        let creation = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 240, height: 180),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        creation.isReleasedWhenClosed = false
        creation.title = "Background launch test creation"
        creation.makeKeyAndOrderFront(nil)
        NSApp.unhide(nil)
        defer { creation.close() }
        try await openInBackground()
        guard creation.isVisible, !NSApp.isHidden, !libraryIsVisible() else {
            throw AppletError("Background request hid an existing window or opened the library")
        }
        print("PASS: background requests preserve existing creation windows")
    }

    #if NOODLE_DEV_HOOKS
    /// Opt-in observation for real Launch Services app/URL launches. No window actions.
    static func captureLaunch(isDefault: Bool?, external: Bool) {
        let windows = NSApp.windows.filter(\.isVisible).map {
            ["title": $0.title, "id": $0.identifier?.rawValue ?? ""]
        }
        let report: [String: Any] = ["defaultLaunch": isDefault ?? false, "external": external,
            "windows": windows, "processID": ProcessInfo.processInfo.processIdentifier]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-applet-launch-check.json")
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
    }
    #endif
    private static func attribute(_ node: NSObject, _ key: NSAccessibility.Attribute) -> Any? {
        if let value = node.accessibilityAttributeValue(key) { return value }
        let names: [NSAccessibility.Attribute: String] = [.children: "accessibilityChildren", .title: "accessibilityTitle",
            .description: "accessibilityLabel", .role: "accessibilityRole",
            .init(rawValue: "AXChildrenInNavigationOrder"): "accessibilityChildrenInNavigationOrder"]
        guard let name = names[key], node.responds(to: NSSelectorFromString(name)) else { return nil }
        return node.value(forKey: name)
    }
    private static func elements(_ root: NSView) -> [NSObject] {
        var pending: [NSObject] = [root], visited = Set<ObjectIdentifier>(), result: [NSObject] = []
        while let node = pending.popLast() {
            guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
            result.append(node)
            pending.append(contentsOf: attribute(node, .children) as? [NSObject] ?? [])
            pending.append(contentsOf: attribute(node, .init(rawValue: "AXChildrenInNavigationOrder")) as? [NSObject] ?? [])
            if let view = node as? NSView { pending.append(contentsOf: view.subviews) }
        }
        return result
    }
    /// Reads the frames until they stop moving, so the toolbar is measured once it has finished
    /// rearranging. A fixed pause after pressing a button is a race with the sidebar animation:
    /// a loaded machine takes longer than the pause and the old layout is read as the new one.
    /// Gives up after `attempts` and returns what it last saw, because the toolbar legitimately
    /// drops items when the window is too narrow for them and those never arrive.
    static func settle(
        attempts: Int = 60, expecting: Int, sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        frames: () -> [CGRect]
    ) async -> [CGRect] {
        var last: [CGRect] = [], stable = 0
        for attempt in 0..<attempts {
            if attempt > 0 { await sleep(.milliseconds(100)) }
            let current = frames()
            stable = current == last && !current.isEmpty ? stable + 1 : 0
            last = current
            // Two readings the same is enough once everything expected is on screen; while
            // something is still missing, keep looking in case it is on its way.
            if stable >= 1, current.count >= expecting { return current }
        }
        return last
    }

    /// Presses a toolbar button until the state it leads to shows up. A press through
    /// accessibility is sometimes dropped on a loaded machine, leaving the old layout in place.
    /// The button is pressed again only while the old state is plainly still there, because a
    /// second press on top of one that is merely slow would undo it.
    @discardableResult
    static func toggle(
        attempts: Int = 3, polls: Int = 20, sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        press: () async throws -> Void, arrived: () -> Bool, unchanged: () -> Bool
    ) async throws -> Bool {
        for _ in 0..<attempts {
            try await press()
            for _ in 0..<polls {
                if arrived() { return true }
                await sleep(.milliseconds(100))
            }
            guard unchanged() else { break }
        }
        return arrived()
    }

    /// Open Noodlet follows the sidebar toggle inside the sidebar's toolbar section. Both leave
    /// with the sidebar, where the system toggle and the detail toolbar's Open Noodlet return.
    private static func verifySidebarToolbar(_ window: NSWindow) async throws {
        // macOS 26 hosts SwiftUI toolbar buttons without an NSButton, so items are also
        // found by their accessibility label and pressed through accessibility.
        func item(_ label: String) -> NSToolbarItem? {
            let items = (window.toolbar?.items ?? []).filter { $0.isVisible && $0.view != nil }
            return items.first(where: { $0.label == label }) ?? items.first(where: { item in
                item.toolTip == label || item.view.map(elements)?.contains(where: {
                    attribute($0, .description) as? String == label || attribute($0, .title) as? String == label
                }) == true
            })
        }
        func frames(_ labels: [String]) -> [CGRect] {
            labels.compactMap { item($0)?.view.map { $0.convert($0.bounds, to: nil) } }
        }
        func press(_ label: String) async throws {
            guard let toggle = item(label)?.view.map(elements)?.first(where: {
                $0 is NSButton || attribute($0, .role) as? String == "AXButton"
            }) else {
                let toolbar = (window.toolbar?.items ?? []).map {
                    "\($0.itemIdentifier.rawValue) label=\($0.label) visible=\($0.isVisible) view=\($0.view.map { String(describing: type(of: $0)) } ?? "nil")"
                }
                throw AppletError("Missing \(label) toolbar button. Toolbar: \(toolbar)")
            }
            let perform = NSSelectorFromString("accessibilityPerformPress")
            if let button = toggle as? NSButton { button.performClick(nil) }
            else if toggle.responds(to: perform) {
                typealias Press = @convention(c) (AnyObject, Selector) -> Bool
                _ = unsafeBitCast(toggle.method(for: perform), to: Press.self)(toggle, perform)
            } else { toggle.accessibilityPerformAction(.press) }
        }
        // Both the toggle and Open Noodlet, once the toolbar has stopped rearranging.
        func settled(_ labels: [String]) async -> [CGRect] {
            await settle(expecting: labels.count) { frames(labels) }
        }
        func flip(_ from: String, to: String) async throws {
            try await toggle(press: { try await press(from) },
                             arrived: { !frames([to]).isEmpty }, unchanged: { !frames([from]).isEmpty })
        }
        // An aborted run can leave a collapsed sidebar persisted; start expanded.
        if !frames(["Show Sidebar"]).isEmpty {
            try await flip("Show Sidebar", to: "Hide Sidebar")
            _ = await settled(["Hide Sidebar", "Open Noodlet"])
        }
        let ordered: ([CGRect]) -> Bool = { zip($0, $0.dropFirst()).allSatisfy { $0.maxX < $1.minX } }
        let expanded = await settled(["Hide Sidebar", "Open Noodlet"])
        try await flip("Hide Sidebar", to: "Show Sidebar")
        let collapsed = await settled(["Show Sidebar", "Open Noodlet"])
        try await flip("Show Sidebar", to: "Hide Sidebar")
        let restored = await settled(["Hide Sidebar", "Open Noodlet"])
        print("APPLET_UI_SIDEBAR_TOOLBAR: expanded=\(expanded) collapsed=\(collapsed) restored=\(restored)")
        // The toolbar drops Open Noodlet while there is no room for it; the toggle must
        // always be there, and Open Noodlet must follow it whenever it is shown.
        guard [expanded, collapsed, restored].allSatisfy({ !$0.isEmpty && ordered($0) }), !frames(["Hide Sidebar"]).isEmpty else {
            throw AppletError("Open Noodlet must follow the sidebar toggle in every sidebar state")
        }
        print("PASS: Open Noodlet follows the sidebar toggle with the sidebar open, collapsed and reopened")
    }
    static func run() async throws {
        setbuf(stdout, nil)
        // SwiftUI builds its toolbar buttons' accessibility elements only once a client asks.
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        var options = NoodletWindowOptions()
        options.type = .preview; options.background = .translucent
        options.width = 320; options.height = 350; options.minWidth = 260; options.minHeight = 300
        options.maxWidth = 480; options.maxHeight = 520; options.resizable = false; options.rememberFrame = true
        let key = "ui-test-" + UUID().uuidString
        let panel = WindowPresentation.make(options, size: options.size())
        WindowPresentation.apply(options, to: panel, content: NSView(), size: options.size(), key: key, remember: false)
        guard panel is NSPanel, panel.level == .floating, !panel.styleMask.contains(.resizable),
            !panel.isOpaque, panel.contentView is NSVisualEffectView,
            panel.contentMinSize == CGSize(width:260,height:300), panel.contentMaxSize == CGSize(width:480,height:520),
            panel.frameAutosaveName.isEmpty else { throw AppletError("Preview window policy mismatch") }
        panel.close()
        options.type = .standard; options.resizable = true
        let first = WindowPresentation.make(options, size: options.size())
        WindowPresentation.apply(options, to: first, content: NSView(), size: options.size(), key: key, remember: true)
        first.setContentSize(CGSize(width:400,height:440)); first.saveFrame(usingName: "Noodlet." + key); first.close()
        let restored = WindowPresentation.make(options, size: options.size())
        WindowPresentation.apply(options, to: restored, content: NSView(), size: options.size(), key: key, remember: true)
        guard restored.contentRect(forFrameRect:restored.frame).size == CGSize(width:400,height:440) else { throw AppletError("Saved window size was not restored") }
        restored.close(); NSWindow.removeFrame(usingName: "Noodlet." + key)
        print("PASS: preview panel, native translucency, resize limits and frame restoration")
        NSApp.activate()
        try await Task.sleep(for: .milliseconds(600))
        guard let menu = NSApp.mainMenu?.items.first?.submenu else {
            throw AppletError("Application menu missing")
        }
        menu.update()
        guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu,
              file.items.contains(where: { $0.title == "Open Library" }),
              file.items.contains(where: { $0.title == "Open Noodlet…" }) else {
            throw AppletError("File menu must expose Open Library and Open Noodlet")
        }
        let titles = menu.items.map(\.title)
        print("APPLICATION MENU: \(titles)")
        guard titles.contains("About \(AppletBuildIdentity.current.appName)"), titles.contains("Check for Updates"),
            let settings = menu.items.firstIndex(where: {
                $0.keyEquivalent == "," && $0.keyEquivalentModifierMask.contains(.command)
            })
        else {
            throw AppletError(
                "Application menu must expose About, Settings (⌘,) and Check for Updates")
        }
        guard let update = titles.firstIndex(of: "Check for Updates"), update > 0, update + 1 < settings,
            titles[update - 1] == "About \(AppletBuildIdentity.current.appName)",
            menu.items[(update + 1)..<settings].allSatisfy({ $0.isSeparatorItem }),
            let help = NSApp.mainMenu?.items.first(where: { $0.title == "Help" })?.submenu,
            help.items.contains(where: { $0.title == "\(AppletBuildIdentity.current.appName) Help" })
        else {
            throw AppletError("Update menu ordering or repository Help item differs from Computer")
        }
        guard let library = NSApp.windows.first(where: { $0.identifier?.rawValue == "library" }),
            library.toolbar != nil
        else { throw AppletError("Native library toolbar missing") }
        let search = library.toolbar?.items.first(where: { $0.itemIdentifier.rawValue.contains("applet-search") })?.view
        if let search {
            guard search.convert(search.bounds, to:nil).midX > library.frame.width * 0.65 else {
                throw AppletError("Search must be on the right of the toolbar")
            }
            print("PASS: search is on the right of the actual native toolbar")
        } else { throw AppletError("Search toolbar item is missing") }
        if #available(macOS 26.0, *) { try await verifySidebarToolbar(library) }
        menu.performActionForItem(at: settings)
        try await Task.sleep(for: .milliseconds(800))
        guard
            let window = NSApp.windows.first(where: {
                $0.isVisible
                    && ($0.identifier?.rawValue.contains("Settings") == true
                        || $0.title == "Settings" || $0.title == "Update")
            }), let content = window.contentView
        else {
            throw AppletError("Settings command did not open the native Settings scene")
        }
        content.layoutSubtreeIfNeeded()
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else {
            throw AppletError("Settings snapshot unavailable")
        }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent(
            "noodle-applet-update-settings.png")
        try bitmap.representation(using: .png, properties: [:])?.write(to: snapshot)
        print(
            "PASS: actual application menu includes Check for Updates and Settings; ⌘, command opens native Settings scene"
        )
        print("SETTINGS SNAPSHOT: \(snapshot.path)")
    }

}
