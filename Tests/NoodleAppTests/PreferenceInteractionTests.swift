// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import XCTest
import NoodleBrand
import NoodleCore
import HubLink
@testable import Noodle
@testable import NoodleRuntime
@testable import NoodleRuntimeSettings

@MainActor final class PreferenceInteractionTests: HiddenViewTests {
    private func reopenedDefaults(_ f: StoreFixture) throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: f.runtime.suite))
    }
    private func checked(_ node: NSObject) -> Bool {
        if let toggle = node as? NSSwitch { return toggle.state == .on }
        return (attribute(node, .value) as? NSNumber)?.boolValue == true
    }
    private func toggle(_ name: String, in root: NSView) async throws -> NSSwitch {
        var result: NSSwitch?
        do {
            try await wait {
                for node in self.elements(root) {
                    let children = self.elements(node)
                    guard children.contains(where: { self.matches(name, node: $0) }) else { continue }
                    let switches = children.compactMap { $0 as? NSSwitch }
                    if switches.count == 1 { result = switches[0]; return true }
                }
                // Labels-hidden SwiftUI toggles expose a virtual checkbox. Match
                // that public accessibility frame to the native switch beneath it.
                if let label = self.elements(root).first(where: { self.matches(name, node: $0) }),
                   label.responds(to: NSSelectorFromString("accessibilityFrame")),
                   let frame = (label.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue {
                    // A bot's row holds several switches; keep the one in this label's column.
                    let matches = self.elements(root).compactMap { $0 as? NSSwitch }.filter {
                        abs($0.accessibilityFrame().midY - frame.midY) < 2
                            && (frame.width < 1 || (frame.minX...frame.maxX).contains($0.accessibilityFrame().midX))
                    }
                    if matches.count == 1 { result = matches[0]; return true }
                }
                return false
            }
        } catch { print("Missing switch: \(name). " + describe(root)); throw error }
        return try XCTUnwrap(result)
    }
    private func flip(_ toggle: NSSwitch) {
        toggle.state = toggle.state == .on ? .off : .on
        _ = toggle.sendAction(toggle.action, to: toggle.target)
    }

    func testToolAssignmentsPopoverKeepsTheCountAndOtherToolsInSync() async throws {
        let f = try fixture(), controller = f.store.connectionsController
        let endpoint = try XCTUnwrap(URL(string: "https://example.com/mcp"))
        let tool = try ToolConnection(name: "Reports", endpoint: endpoint)
        let other = try ToolConnection(name: "Other", endpoint: endpoint)
        controller.start(agents: [f.a, f.b])
        try controller.save(tool)
        try controller.save(other)
        try controller.setAssigned(true, other, to: f.a)
        let settings = host(ToolConnectionsSettingsView(store: f.store).environment(f.store))
        let window = try XCTUnwrap(settings.window)
        window.orderFront(nil)
        _ = try await control("Reports", in: settings)
        let link = try XCTUnwrap(elements(settings).first { matches("Assignments", node: $0) }, describe(settings))
        press(link)
        var content: NSView?
        try await wait {
            content = NSApp.windows.filter { $0.isVisible && $0 !== window }.compactMap(\.contentView)
                .first { self.hasControl("Assign Reports to Ada", in: $0) }
            return content != nil
        }
        let picker = try XCTUnwrap(content)
        flip(try await toggle("Assign Reports to Ada", in: picker))
        try await wait { controller.selectedIDs(for: f.a) == [tool.id, other.id] }
        flip(try await toggle("Assign Reports to Grace", in: picker))
        _ = try await control("Assignments (2)", in: settings)
        // A change of host while the popover is open updates both the switches and the count.
        f.runtime.runtime.remoteAgentIDs = [f.b.id]
        _ = try await control("Assignments (1)", in: settings)
        try await wait { !self.hasControl("Assign Reports to Grace", in: picker) }
        f.runtime.runtime.remoteAgentIDs = []
        _ = try await control("Assignments (2)", in: settings)
        let restored = try await toggle("Assign Reports to Grace", in: picker)
        XCTAssertTrue(checked(restored))
        let search = try await textField("Search", in: picker)
        edit(search, text: "Ada")
        try await wait { !self.hasControl("Assign Reports to Grace", in: picker) }
        flip(try await toggle("Assign Reports to Ada", in: picker))
        try await wait { !self.hasControl("Assignments (2)", in: settings) }
        XCTAssertEqual(controller.selectedIDs(for: f.a), [other.id])
        XCTAssertEqual(controller.holders(of: tool).map(\.id), [f.b.id])
        let saved = try ToolConnectionRegistry.load(root: f.repository.rootURL)
        XCTAssertEqual(saved.assigned(to: f.b.id).map(\.id), [tool.id])
        edit(search, text: "Grace")
        let grace = try await toggle("Assign Reports to Grace", in: picker)
        XCTAssertTrue(checked(grace))
        try controller.setAssigned(false, tool, to: f.b)
        _ = try await control("Assignments", in: settings)
        try await wait { !self.checked(grace) }
        XCTAssertTrue(picker.window?.isVisible == true)
    }

    func testBotNameStylePersistsAndReopensWithTheSelectedChoice() async throws {
        let f = try fixture()
        let settings = host(GeneralSettingsView().environment(f.store).defaultAppStorage(f.runtime.defaults))
        for style in [BotNameStyle.playful, .real] {
            press(try await control(style.displayName, in: settings))
            try await wait { f.runtime.defaults.string(forKey: BotNameStyle.defaultsKey) == style.rawValue }
            let reopened = host(GeneralSettingsView().environment(f.store).defaultAppStorage(try reopenedDefaults(f)))
            let selection = try await control(style.displayName, in: reopened)
            XCTAssertTrue(checked(selection))
        }
    }

    /// On a managed Mac, General shows one row that opens the organisation's policies, not the policies themselves;
    /// on any other Mac it shows nothing about them.
    func testGeneralSettingsOpensOrganisationPoliciesFromOneRow() async throws {
        let f = try fixture()
        addTeardownBlock { @MainActor in Organisation.enforce(UnmanagedPolicy()) }
        let unmanaged = host(GeneralSettingsView().environment(f.store).defaultAppStorage(f.runtime.defaults))
        _ = try await control(BotNameStyle.real.displayName, in: unmanaged)
        XCTAssertFalse(hasControl("Show Policies", in: unmanaged))
        TestOrganisationPolicy.enforce { _ in false }
        let settings = host(GeneralSettingsView().environment(f.store).defaultAppStorage(f.runtime.defaults))
        _ = try await control("Show Policies", in: settings)
        XCTAssertFalse(hasControl("Enterprise feature", in: settings), "The list waits behind the row")
        XCTAssertFalse(hasControl("Set", in: settings))
    }

    /// View › Sidebar holds the order and the line shown; Settings no longer repeats them.
    func testGeneralSettingsNoLongerSortsOrChoosesTheSidebarLine() async throws {
        let f = try fixture()
        let settings = host(GeneralSettingsView().environment(f.store).defaultAppStorage(f.runtime.defaults))
        _ = try await control(BotNameStyle.real.displayName, in: settings)
        for name in ["Sort conversations", "Sidebar shows"] + ConversationOrder.allCases.map(\.name)
            + ConversationRowDetail.allCases.map(\.name) {
            XCTAssertFalse(hasControl(name, in: settings), name)
        }
    }

    func testAwakePreferencePersistsIntoANewRuntimeAndSettingsView() async throws {
        let f = try fixture()
        let settings = host(GeneralSettingsView().environment(f.store).defaultAppStorage(f.runtime.defaults))
        let toggle = try await toggle("Keep Mac awake while agents work", in: settings)
        for expected in [true, false] {
            flip(toggle)
            try await wait { f.runtime.runtime.preventIdleSleepWhileWorking == expected }
            let defaults = try reopenedDefaults(f)
            let runtime = AgentRuntimeCoordinator(discovery: f.runtime.discovery, defaults: defaults,
                makeProcess: { launch in XCTFail("Settings must not launch agents"); return RuntimeProcessFixture(launch) })
            let store = NoodleStore(repository: f.repository, runtime: runtime, connectsServices: false)
            addTeardownBlock { @MainActor in store.stopMonitoring(); runtime.stopAll() }
            XCTAssertEqual(runtime.preventIdleSleepWhileWorking, expected)
            let reopened = host(GeneralSettingsView().environment(store).defaultAppStorage(defaults))
            let restored = try await self.toggle("Keep Mac awake while agents work", in: reopened)
            XCTAssertEqual(checked(restored), expected)
        }
        XCTAssertTrue(f.runtime.factory.processes.isEmpty)
    }

    /// View › Conversation holds how attachments and long messages are laid out; Settings no longer repeats them.
    func testConversationSettingsNoLongerLayOutAttachmentsOrLongMessages() async throws {
        let f = try fixture()
        let settings = host(ChatSettingsView(microphoneDevices: { [] }, systemMicrophoneID: { 0 }).defaultAppStorage(f.runtime.defaults))
        _ = try await control("Message received sound", in: settings)
        for name in ["Attachment layout", "Long messages"] + ChatAttachmentLayout.allCases.map(\.displayName)
            + MessageTextLayout.allCases.map(\.displayName) {
            XCTAssertFalse(hasControl(name, in: settings), name)
        }
    }

    func testNameMenuDescriptionsCanBeDisabledAndRestoredAcrossReopen() async throws {
        let f = try fixture()
        let settings = host(ChatSettingsView(microphoneDevices: { [] }, systemMicrophoneID: { 0 }).defaultAppStorage(f.runtime.defaults))
        let toggle = try await toggle("Show descriptions in the @ name menu", in: settings)
        XCTAssertTrue(checked(toggle))
        for expected in [false, true] {
            flip(toggle)
            try await wait { f.runtime.defaults.object(forKey: ComposerNameCompletion.descriptionsDefaultsKey) as? Bool == expected }
            let reopened = host(ChatSettingsView(microphoneDevices: { [] }, systemMicrophoneID: { 0 })
                .defaultAppStorage(try reopenedDefaults(f)))
            let restored = try await self.toggle("Show descriptions in the @ name menu", in: reopened)
            XCTAssertEqual(checked(restored), expected)
        }
    }

    func testWebLinkPreviewIsOnByDefaultAndItsChoiceReachesLinkOpening() async throws {
        let f = try fixture()
        XCTAssertTrue(WebLinkPreview.isEnabled(in: f.runtime.defaults))
        let settings = host(ChatSettingsView(microphoneDevices: { [] }, systemMicrophoneID: { 0 }).defaultAppStorage(f.runtime.defaults))
        let toggle = try await toggle("Preview web links", in: settings)
        XCTAssertTrue(checked(toggle))
        for expected in [false, true] {
            flip(toggle)
            try await wait { f.runtime.defaults.object(forKey: WebLinkPreview.defaultsKey) as? Bool == expected }
            let defaults = try reopenedDefaults(f)
            XCTAssertEqual(WebLinkPreview.isEnabled(in: defaults), expected)
            let reopened = host(ChatSettingsView(microphoneDevices: { [] }, systemMicrophoneID: { 0 }).defaultAppStorage(defaults))
            let restored = try await self.toggle("Preview web links", in: reopened)
            XCTAssertEqual(checked(restored), expected)
        }
    }

    func testSavedDeliveryModesRestoreTheVisibleSelectionUsedByMessageRouting() async throws {
        let f = try fixture()
        for mode in MessageDeliveryMode.allCases {
            f.runtime.defaults.set(mode.rawValue, forKey: MessageDeliveryMode.defaultsKey)
            XCTAssertEqual(MessageDeliveryMode.load(from: try reopenedDefaults(f)), mode)
            let reopened = host(ChatSettingsView(microphoneDevices: { [] }, systemMicrophoneID: { 0 })
                .defaultAppStorage(try reopenedDefaults(f)))
            _ = try await control(mode.displayName, in: reopened)
        }
    }

    func testMicrophoneUIDSurvivesReopenDisconnectionAndReconnection() async throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Microphone settings require macOS 26") }
        let f = try fixture()
        let microphones = [VoiceInputDevice(id: "fixture-built-in", name: "Built-in fixture", audioID: 11),
            VoiceInputDevice(id: "fixture-usb", name: "USB fixture", audioID: 22)]
        f.runtime.defaults.set("fixture-usb", forKey: VoiceInputDevice.defaultsKey)
        let settings = host(ChatSettingsView(microphoneDevices: { microphones }, systemMicrophoneID: { 11 })
            .defaultAppStorage(try reopenedDefaults(f)))
        _ = try await control("USB fixture", in: settings)
        let disconnected = host(ChatSettingsView(microphoneDevices: { [microphones[0]] }, systemMicrophoneID: { 11 })
            .defaultAppStorage(try reopenedDefaults(f)))
        _ = try await control("Selected microphone unavailable", in: disconnected)
        XCTAssertEqual(try reopenedDefaults(f).string(forKey: VoiceInputDevice.defaultsKey), "fixture-usb")
        let reconnected = host(ChatSettingsView(microphoneDevices: { microphones }, systemMicrophoneID: { 11 })
            .defaultAppStorage(try reopenedDefaults(f)))
        _ = try await control("USB fixture", in: reconnected)
        XCTAssertEqual(try reopenedDefaults(f).string(forKey: VoiceInputDevice.defaultsKey), "fixture-usb")
        f.runtime.defaults.set("", forKey: VoiceInputDevice.defaultsKey)
        let systemDefault = host(ChatSettingsView(microphoneDevices: { microphones }, systemMicrophoneID: { 11 })
            .defaultAppStorage(try reopenedDefaults(f)))
        _ = try await control("System Default — Built-in fixture", in: systemDefault)
    }

    func testHeartbeatControlsPersistGlobalAndPerBotSettingsAcrossRuntimeRecreation() async throws {
        let f = try fixture()
        f.runtime.runtime.configureHeartbeats(intervalMinutes: 7)
        let settings = host(BotsSettingsView(store: f.store).environment(f.store))
        _ = try await control("7 minutes", in: settings)
        flip(try await toggle("Heartbeat for Ada", in: settings))
        try await wait { f.runtime.runtime.heartbeatConfiguration.disabledAgentIDs == [f.a.id] }
        let global = try await toggle("Wake idle agents", in: settings)
        flip(global)
        try await wait { !f.runtime.runtime.heartbeatConfiguration.isEnabled }
        let member = try await toggle("Heartbeat for Grace", in: settings)
        try await wait { !self.enabled(member) }
        // Whose heartbeat is off comes from each bot's agent.json.
        XCTAssertEqual(try f.repository.loadBotSettings(agentID: f.a.id).heartbeat, false)
        XCTAssertNil(try f.repository.loadBotSettings(agentID: f.b.id).heartbeat)
        let runtime = AgentRuntimeCoordinator(discovery: f.runtime.discovery, defaults: try reopenedDefaults(f))
        runtime.reloadAccess(agents: f.store.agents, repository: f.repository)
        XCTAssertEqual(runtime.heartbeatConfiguration, f.runtime.runtime.heartbeatConfiguration)
        XCTAssertEqual(runtime.heartbeatConfiguration.disabledAgentIDs, [f.a.id])
        XCTAssertEqual(runtime.heartbeatConfiguration.intervalMinutes, 7)
        flip(global)
        try await wait { f.runtime.runtime.heartbeatConfiguration.isEnabled }
        let ada = try await toggle("Heartbeat for Ada", in: settings)
        let grace = try await toggle("Heartbeat for Grace", in: settings)
        XCTAssertFalse(checked(ada)); XCTAssertTrue(checked(grace))
        let host = AgentHeartbeatConfiguration.load(from: try reopenedDefaults(f))
        XCTAssertEqual(host.isEnabled, f.runtime.runtime.heartbeatConfiguration.isEnabled)
        XCTAssertEqual(host.intervalMinutes, f.runtime.runtime.heartbeatConfiguration.intervalMinutes)
        XCTAssertEqual(try f.repository.loadBotSettings(agentID: f.a.id).heartbeat, false)
    }
}
