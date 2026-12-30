// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import Combine
import XCTest
@testable import NoodleSettingsUI

@MainActor final class CompanionAppVisibilityTests: XCTestCase {
    func testIndependentChoicesSurviveRelaunchWithoutChangingAnotherApp() throws {
        let defaults = try isolatedDefaults()
        let other = CompanionAppVisibility(defaults: try isolatedDefaults(), setPolicy: { _ in }, openWindows: { [] })
        var policies: [NSApplication.ActivationPolicy] = []
        let settings = CompanionAppVisibility(defaults: defaults, setPolicy: { policies.append($0) }, openWindows: { [] })
        XCTAssertTrue(settings.showInDock)
        XCTAssertFalse(settings.showMenuBar)
        XCTAssertTrue(policies.isEmpty, "Constructing settings must not activate the app before launch")
        settings.start()
        XCTAssertEqual(policies, [.regular])

        for dock in [false, true] {
            for menu in [false, true] {
                settings.showInDock = dock
                let policyCount = policies.count
                settings.showMenuBar = menu
                XCTAssertEqual(policies.count, policyCount, "Menu visibility must not change Dock visibility")
                let restored = CompanionAppVisibility(defaults: defaults, setPolicy: { policies.append($0) }, openWindows: { [] })
                XCTAssertEqual(restored.showInDock, dock)
                XCTAssertEqual(restored.showMenuBar, menu)
                restored.start()
                XCTAssertEqual(policies.last, dock ? .regular : .accessory)
            }
        }
        XCTAssertTrue(other.showInDock)
        XCTAssertFalse(other.showMenuBar)
    }

    func testExistingAppletMenuPreferenceIsPreserved() throws {
        let defaults = try isolatedDefaults()
        defaults.set(true, forKey: "showMenuBar")
        let settings = CompanionAppVisibility(defaults: defaults, setPolicy: { _ in }, openWindows: { [] })
        XCTAssertTrue(settings.showMenuBar)
        XCTAssertTrue(settings.showInDock)
        settings.showInDock = false
        XCTAssertTrue(defaults.bool(forKey: "showMenuBar"))
    }

    func testRepeatedMenuInsertionValuesDoNotInvalidateTheAppGraph() throws {
        let settings = CompanionAppVisibility(defaults: try isolatedDefaults(), setPolicy: { _ in }, openWindows: { [] })
        var changes = 0
        let observation = settings.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        settings.showMenuBar = false
        settings.showInDock = true
        XCTAssertEqual(changes, 0)
        settings.showMenuBar = true
        XCTAssertEqual(changes, 1)
        settings.showMenuBar = true
        XCTAssertEqual(changes, 1)
    }

    func testFixturesRemainAccessoryWhenDockPreferenceChanges() throws {
        var policies: [NSApplication.ActivationPolicy] = []
        let settings = CompanionAppVisibility(defaults: try isolatedDefaults(), setPolicy: { policies.append($0) }, openWindows: { [] })
        settings.start(permitsDock: false)
        settings.showInDock = false
        settings.showInDock = true
        XCTAssertEqual(policies, [.accessory, .accessory, .accessory])
    }

    func testHiddenDockChoiceIsRestoredAfterLaunchServicesResetsThePolicy() throws {
        var current = NSApplication.ActivationPolicy.regular
        var policies: [NSApplication.ActivationPolicy] = []
        let settings = CompanionAppVisibility(defaults: try isolatedDefaults(),
            setPolicy: { policies.append($0); current = $0 }, currentPolicy: { current }, openWindows: { [] })
        settings.restoreDockVisibility()
        XCTAssertTrue(policies.isEmpty, "Visibility must not change before launch")
        settings.start()
        settings.showInDock = false
        XCTAssertEqual(policies, [.regular, .accessory])
        settings.restoreDockVisibility()
        XCTAssertEqual(policies.count, 2, "A matching policy must not be applied again")

        current = .regular // An open or reopen request restored the bundle's type.
        settings.restoreDockVisibility()
        XCTAssertEqual(policies, [.regular, .accessory, .accessory])
        XCTAssertEqual(current, .accessory)
    }

    func testOpenWindowsKeepTheAppInTheDockWhenItIsOtherwiseLeftOut() throws {
        var current = NSApplication.ActivationPolicy.regular
        var windows: [NSWindow]? = []
        let settings = CompanionAppVisibility(defaults: try isolatedDefaults(),
            setPolicy: { current = $0 }, currentPolicy: { current }, openWindows: { windows }, setIcon: { _ in })
        settings.showInDock = false
        settings.start()
        XCTAssertEqual(current, .accessory)
        XCTAssertFalse(settings.isInDockForWindows)

        windows = [NSWindow()]
        settings.restoreDockVisibility()
        XCTAssertEqual(current, .regular)
        XCTAssertTrue(settings.isInDockForWindows)

        windows = nil // The app is hidden, and its windows with it.
        settings.restoreDockVisibility()
        XCTAssertEqual(current, .regular, "Hiding the app must not take away the icon that brings it back")

        windows = []
        settings.restoreDockVisibility()
        XCTAssertEqual(current, .accessory)

        settings.showInDock = true
        XCTAssertEqual(current, .regular)
        windows = [NSWindow()]
        settings.restoreDockVisibility()
        XCTAssertFalse(settings.isInDockForWindows, "An app always in the Dock is not there for its windows")
    }

    func testVerificationRunsStayOutOfTheDockWithAWindowOpen() throws {
        var current = NSApplication.ActivationPolicy.regular
        let window = NSWindow()
        let settings = CompanionAppVisibility(defaults: try isolatedDefaults(),
            setPolicy: { current = $0 }, currentPolicy: { current }, openWindows: { [window] }, setIcon: { _ in })
        settings.start(permitsDock: false)
        XCTAssertEqual(current, .accessory)
        XCTAssertFalse(settings.isInDockForWindows)
    }

    func testWindowsGiveTheirIconOnlyWhileTheyAloneKeepTheAppInTheDock() throws {
        let first = NSWindow(), second = NSWindow(), picture = NSImage(size: NSSize(width: 8, height: 8))
        var windows: [NSWindow] = [], icons: [NSImage?] = [], asked = 0
        let settings = CompanionAppVisibility(defaults: try isolatedDefaults(),
            setPolicy: { _ in }, currentPolicy: { .regular }, openWindows: { windows }, setIcon: { icons.append($0) })
        settings.windowIcon = { asked += 1; return $0 == [first] ? picture : nil }
        settings.start()
        windows = [first]
        settings.restoreDockVisibility()
        XCTAssertTrue(icons.isEmpty, "An app always in the Dock keeps its own icon")

        settings.showInDock = false
        XCTAssertEqual(icons, [picture])
        settings.restoreDockVisibility()
        XCTAssertEqual(asked, 1, "The icon is drawn only when the windows change")
        windows = [first, second]
        settings.restoreDockVisibility()
        XCTAssertEqual(icons, [picture, nil])
        windows = [first]
        settings.restoreDockVisibility()
        windows = []
        settings.restoreDockVisibility()
        XCTAssertEqual(icons, [picture, nil, picture, nil])
        windows = [first]
        settings.restoreDockVisibility()
        settings.showInDock = true
        XCTAssertEqual(icons.count, 6)
        XCTAssertEqual(icons.last, .some(nil), "The app's own icon comes back")
    }

    func testOnlyWindowsThePersonCanSeeCountAsOpen() {
        func window(_ style: NSWindow.StyleMask) -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: style, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            addTeardownBlock { @MainActor in window.orderOut(nil) }
            return window
        }
        let seen = window([.titled, .closable])
        XCTAssertFalse(CompanionAppVisibility.isOpen(seen), "Not on screen yet")
        seen.orderBack(nil)
        XCTAssertTrue(CompanionAppVisibility.isOpen(seen))
        seen.level = .floating
        XCTAssertTrue(CompanionAppVisibility.isOpen(seen))
        seen.level = .statusBar
        XCTAssertFalse(CompanionAppVisibility.isOpen(seen))
        seen.level = .normal
        seen.alphaValue = 0
        XCTAssertFalse(CompanionAppVisibility.isOpen(seen), "A bot's window is on screen, but transparent")
        let bare = window([.borderless])
        bare.orderBack(nil)
        XCTAssertFalse(CompanionAppVisibility.isOpen(bare))
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let name = "NoodleVisibilityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }
}
