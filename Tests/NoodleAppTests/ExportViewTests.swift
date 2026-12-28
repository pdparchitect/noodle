// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import NoodleCore
@testable import NoodleRuntimeSettings
import SwiftUI
import XCTest

@MainActor final class ExportViewTests: HiddenViewTests {
    func testExportKeepsSelectionsAcrossSearchesAndDefersFolderChoice() async throws {
        let ada = AgentRecord(displayName: "Ada")
        let grace = AgentRecord(displayName: "Grace")
        let group = BotConversation(displayName: "Launch Team", kind: .group, participantIDs: [ada.id, grace.id])
        let destination = URL(fileURLWithPath: "/tmp/Exports")
        var prompts = 0, exports = 0
        var dialog = ExportView(agents: [ada, grace], groups: [group], afterward: "",
            picture: { _ in AnyView(EmptyView()) }, export: { bots, groups, folder in
                exports += 1
                XCTAssertEqual(bots, [grace.id])
                XCTAssertTrue(groups.isEmpty)
                XCTAssertEqual(folder, destination)
                return folder.appendingPathComponent("Grace.noodleexport")
            })
        dialog.chooseFolder = {
            prompts += 1
            return prompts == 1 ? nil : destination
        }
        let view = host(dialog)
        _ = try await control("Launch Team", in: view)
        XCTAssertFalse(hasControl("Choose…", in: view))
        XCTAssertTrue(hasControl("Cancel", in: view))
        let export = try await control("Export…", in: view)
        XCTAssertFalse(enabled(export))

        let search = try await textField("Search", in: view)
        edit(search, text: "team launch")
        try await wait { !self.hasControl("Grace", in: view) }
        press(try await control("Launch Team", in: view))
        _ = try await control("2 bots and 1 group", in: view)

        edit(search, text: "ada")
        let bot = try await control("Ada", in: view)
        XCTAssertFalse(hasControl("Launch Team", in: view))
        press(bot)
        _ = try await control("1 bot", in: view)
        edit(search, text: "missing")
        _ = try await control("No results", in: view)
        let stillSelected = try await control("Export…", in: view)
        XCTAssertTrue(enabled(stillSelected))
        XCTAssertEqual(prompts, 0)
        press(stillSelected)
        try await wait { prompts == 1 }
        XCTAssertEqual(exports, 0)
        press(try await control("Export…", in: view))
        _ = try await control("Show in Finder", in: view)
        XCTAssertEqual(exports, 1)
    }
}
