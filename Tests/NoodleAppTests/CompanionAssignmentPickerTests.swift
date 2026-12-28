// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import BrowserBridge
import ComputerBridge
import NoodleCore
import SwiftUI
import XCTest
@testable import Noodle

@MainActor final class CompanionAssignmentPickerTests: HiddenViewTests {
    func testSearchAddRemoveAndUnavailableAssignmentsStayInTheDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let agent = try repository.createAgent(named: "Fixture").agent
        let work = RemoteBrowser(id: UUID(), name: "Work"), personal = RemoteBrowser(id: UUID(), name: "Personal", colour: 1)
        let controller = BrowserController(repository: repository, connection: { _ in
            var response = BrowserResponse(); response.browsers = [work, personal]; return response
        })
        await controller.refresh(); try controller.assign([work.id], to: agent, synchronizeWorkspace: false)
        let before = try Data(contentsOf: root.appendingPathComponent("browsers.json"))
        let selection = MemberSelection(); selection.ids = [work.id]
        let items = [work, personal].map { CompanionAssignmentItem(id: $0.id, name: $0.name, state: "Ready", symbol: $0.symbol, colour: $0.colour) }
        let chooser = host(CompanionAssignmentChooser(title: "Browsers", items: items, selectedIDs: selection.idsBinding,
            search: selection.searchBinding, createPrompt: Text("No browsers"), openLibraryButton: Button("Open Noodle Browser") {}))
        let search = try await textField("Search browsers", in: chooser)
        edit(search, text: "nobody")
        _ = try await control("No matching browsers", in: chooser)
        edit(search, text: "PERSON")
        let add = try await control("Add Personal to bot", in: chooser)
        press(add); press(add)
        try await wait { selection.ids == [work.id, personal.id] }
        XCTAssertFalse(hasControl("Done", in: chooser), "Clicking outside the popover closes it")
        let missing = UUID(); selection.ids.insert(missing)
        let picker = host(BrowserAssignmentPicker(controller: controller, bot: "Fixture", selectedIDs: selection.idsBinding))
        _ = try await control("Add Browsers", in: picker)
        let window = try XCTUnwrap(picker.window)
        func confirmation(_ name: String) async throws -> NSView {
            press(try await control("Remove \(name) from bot", in: picker))
            try await wait { !window.sheets.isEmpty }
            let content = try XCTUnwrap(window.sheets.first?.contentView)
            _ = try await control("Remove “\(name)”?", in: content)
            return content
        }
        press(try await control("Cancel", in: try await confirmation("Work")))
        try await wait { window.sheets.isEmpty }
        XCTAssertEqual(selection.ids, [work.id, personal.id, missing], "Cancel must keep the browser")
        press(try await control("Remove Browser", in: try await confirmation("Work")))
        try await wait { window.sheets.isEmpty && !selection.ids.contains(work.id) }
        press(try await control("Remove Browser", in: try await confirmation("Unavailable browser")))
        try await wait { selection.ids == [personal.id] }
        XCTAssertEqual(controller.selectedIDs(for: agent), [work.id])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("browsers.json")), before)
    }

    func testBrowserAndComputerAssignmentPreviews() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let browser = RemoteBrowser(id: UUID(), name: "Browser")
        let computer = RemoteComputer(id: UUID(), name: "My Local Mac", kind: "Mac", state: "Running", symbol: "person.crop.square", colour: 0)
        let browsers = BrowserController(repository: repository, connection: { _ in
            var response = BrowserResponse(); response.browsers = [browser]; return response
        })
        let computers = ComputerController(repository: repository, applicationLookup: { nil }, connection: { _ in
            var response = ComputerResponse(computers: [computer]); response.capabilities = ComputerCapabilities(); return response
        })
        await browsers.refresh(); await computers.refresh()
        let preview = host(VStack(alignment: .leading, spacing: 24) {
            BrowserAssignmentPicker(controller: browsers, bot: "Fixture", selectedIDs: .constant([browser.id]))
            ComputerAssignmentPicker(controller: computers, bot: "Fixture", selectedIDs: .constant([computer.id]))
        }.padding(20).frame(width: 520).preferredColorScheme(.dark))
        preview.window?.setContentSize(.init(width: 520, height: 460))
        _ = try await control("Remove Browser from bot", in: preview)
        _ = try await control("Remove My Local Mac from bot", in: preview)
        preview.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(preview.bitmapImageRepForCachingDisplay(in: preview.bounds))
        preview.effectiveAppearance.performAsCurrentDrawingAppearance { preview.cacheDisplay(in: preview.bounds, to: bitmap) }
        let image = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/browser-assignment-preview.png")
        try image.write(to: output)
        print("BROWSER_ASSIGNMENT_PREVIEW: \(output.path)")
    }

    /// With no computers yet the tab looks as it does with some; the chooser offers New and Open App.
    func testNoComputersShowsTheUsualAddButton() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let computers = ComputerController(repository: repository, applicationLookup: { root }, connection: { _ in
            var response = ComputerResponse(computers: []); response.capabilities = ComputerCapabilities(); return response
        })
        await computers.refresh()
        let picker = host(ComputerAssignmentPicker(controller: computers, bot: "Fixture", selectedIDs: .constant([])))
        _ = try await control("Add computers to this bot", in: picker)
        XCTAssertFalse(hasControl("Open Noodle Computer to create one, then return here to add it.", in: picker))
        let chooser = host(CompanionAssignmentChooser(title: "Computers", items: [], selectedIDs: .constant([]),
            search: .constant(""), createPrompt: Text("No computers yet"), openLibraryButton: Button("Open App") {},
            newTitle: "New Computer"))
        _ = try await control("New Computer", in: chooser)
        _ = try await control("Open App", in: chooser)
    }

    /// A bot's profile offers the computers and browsers it is assigned, in catalogue order.
    func testAssignedComputersAndBrowsersAreListedForTheProfile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let agent = try repository.createAgent(named: "Fixture").agent
        let work = RemoteBrowser(id: UUID(), name: "Work"), personal = RemoteBrowser(id: UUID(), name: "Personal")
        let mac = RemoteComputer(id: UUID(), name: "Mac", kind: "Mac", state: "Running", symbol: "desktopcomputer", colour: 0)
        let linux = RemoteComputer(id: UUID(), name: "Linux", kind: "Linux", state: "Stopped", symbol: "terminal", colour: 1)
        let browsers = BrowserController(repository: repository, connection: { _ in
            var response = BrowserResponse(); response.browsers = [work, personal]; return response
        })
        let computers = ComputerController(repository: repository, applicationLookup: { nil }, connection: { _ in
            var response = ComputerResponse(computers: [mac, linux]); response.capabilities = ComputerCapabilities(); return response
        })
        await browsers.refresh(); await computers.refresh()
        XCTAssertEqual(browsers.assigned(to: agent), [])
        XCTAssertEqual(computers.assigned(to: agent), [])
        try browsers.assign([personal.id, work.id], to: agent, synchronizeWorkspace: false)
        try computers.assign([linux.id], to: agent, synchronizeWorkspace: false)
        XCTAssertEqual(browsers.assigned(to: agent), [work, personal])
        XCTAssertEqual(computers.assigned(to: agent), [linux])
    }

    /// A computer made from the bot editor is Computer's own, listed like any other.
    func testANewComputerIsMadeThroughComputerAndListedHere() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let made = RemoteComputer(id: UUID(), name: "Workbench", kind: "Linux", state: "Stopped", symbol: "hammer", colour: 3)
        let listed = LockedBox<[RemoteComputer]>([]), sent = LockedBox<[ComputerRequest]>([])
        let computers = ComputerController(repository: repository, applicationLookup: { nil }, connection: { request in
            sent.mutate { $0.append(request) }
            var response = ComputerResponse(computers: listed.value)
            response.capabilities = ComputerCapabilities()
            switch request.operation {
            case .templates: response.templates = [ComputerTemplateSummary(id: "ubuntu", name: "Ubuntu", description: "", symbol: "terminal")]
            case .create: listed.mutate { $0.append(made) }; response.computers = [made]
            default: break
            }
            return response
        })
        let templates = try await computers.templates()
        XCTAssertEqual(templates.map(\.id), ["ubuntu"])
        let created = try await computers.create(ComputerDraft(template: "ubuntu", name: "Workbench", symbol: "hammer", colour: 3))
        XCTAssertEqual(created, made)
        XCTAssertEqual(sent.value.last(where: { $0.operation == .create })?.computer?.name, "Workbench")
        XCTAssertEqual(computers.registry.computers, [made])
    }

    /// A browser made or deleted from the bot editor is Noodle Browser's own, listed like any other.
    func testABrowserIsMadeAndDeletedThroughNoodleBrowser() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root); try repository.prepare()
        let listed = LockedBox<[RemoteBrowser]>([])
        let browsers = BrowserController(repository: repository, connection: { request in
            var response = BrowserResponse()
            switch request.operation {
            case .create:
                let made = RemoteBrowser(id: UUID(), name: request.profile?.name ?? "", colour: request.profile?.colour ?? 0)
                listed.mutate { $0.append(made) }
                response.browser = made
            case .delete:
                listed.mutate { $0.removeAll { $0.id == request.browserID } }
            default: break
            }
            response.browsers = listed.value
            return response
        })
        let made = try await browsers.create(BrowserDraft(name: "Work"))
        XCTAssertEqual(made.name, "Work")
        XCTAssertEqual(browsers.registry.browsers.map(\.id), [made.id])
        try await browsers.delete(made.id)
        XCTAssertEqual(browsers.registry.browsers, [])
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}
