// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleCore
import PionCore
import XCTest

@MainActor final class InvestigationLibraryTests: XCTestCase {
    private var root: URL!
    private var model: PionModel!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PionInvestigationLibrary-\(UUID())")
        model = PionModel(root: root.appendingPathComponent("Repository"), messenger: nil, isScripted: true)
        try model.repository.prepare()
    }

    override func tearDownWithError() throws { model = nil; try? FileManager.default.removeItem(at: root) }

    /// Include In takes a case out of a window and says so there, while its own threats are still its own.
    func testAnInvestigationLeftOutOfAWindowIsCountedThereAndKeepsItsThreats() throws {
        let agent = try model.createAgent(name: "Avery", description: nil, instructions: "Investigate.", provider: nil, model: nil)
        let investigation = try model.open(.init(title: "Mac fleet review", staff: [agent.id])), actor = CaseActor.champion("Ada")
        try model.store.updateCase(investigation.id, by: actor) { record, _ in
            let start = record.record(entity: .service, name: "VPN", detail: nil, by: actor, at: Date())
            let end = record.record(entity: .service, name: "Payroll", detail: nil, by: actor, at: Date())
            try record.record(mark: start.id, entryPoint: true, exposure: .credentials, target: nil, why: "Staff", by: actor, at: Date())
            try record.record(mark: end.id, entryPoint: nil, exposure: nil, target: .high, why: "Loss", by: actor, at: Date())
            try record.record(link: start.id, to: end.id, how: "Grant", evidence: [], by: actor, at: Date())
            return ((), "setup", "")
        }
        func current() throws -> Investigation { try XCTUnwrap(model.store.investigation(investigation.id)) }
        model.reload()
        XCTAssertEqual(model.assets.count, 2)
        XCTAssertEqual(model.threatModel.threats.count, 1)
        XCTAssertEqual(model.subtitle("2 assets", in: .assets), "2 assets")

        for overview in Investigation.Overview.allCases { model.setIncluded(false, in: overview, of: try current()) }
        model.reload()
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.assets.count, 0)
        XCTAssertEqual(model.threatModel.threats.count, 0)
        XCTAssertEqual(model.subtitle("0 threats", in: .threats), "0 threats · 1 investigation left out")
        XCTAssertEqual(model.threatModel(for: try current()).threats(of: investigation.id).count, 1)

        model.setIncluded(true, in: .assets, of: try current())
        model.reload()
        XCTAssertEqual(model.assets.count, 2)
        XCTAssertEqual(model.threatModel.threats.count, 0)
    }

    func testCreatingEditingAndRemovingLibraryItemsUsesTheExistingReadOnlyFolderGrants() throws {
        let agent = try model.createAgent(name: "Avery", description: nil, instructions: "Investigate.", provider: nil, model: nil)
        let library = try PionLibrary.bundled()
        let item = try XCTUnwrap(library.items.first)
        let workingURL = root.appendingPathComponent("Evidence")
        try FileManager.default.createDirectory(at: workingURL, withIntermediateDirectories: true)
        let working = AgentFolder(path: workingURL.path)
        let investigation = try model.open(.init(title: "Estate review", staff: [agent.id], folders: [working], libraryItems: [item]))
        let attachments = try XCTUnwrap(investigation.libraryItems)
        XCTAssertEqual(attachments.map(\.item), [item])
        let grants = try AgentFolder.granted(workspace: model.repository.directory(for: agent), protecting: [model.repository.rootURL])
        XCTAssertTrue(grants.contains(attachments[0].folder))
        XCTAssertFalse(grants.first { $0.path == attachments[0].path }!.writable)
        let instructions = try String(contentsOf: model.repository.directory(for: agent).appendingPathComponent("AGENTS.md"), encoding: .utf8)
        XCTAssertTrue(instructions.contains(attachments[0].path))
        XCTAssertTrue(instructions.contains("GUIDE.md"))
        XCTAssertTrue(instructions.contains("(`\(investigation.id.uuidString.lowercased())`)"))
        XCTAssertTrue(instructions.contains("#### Folders\n"))
        XCTAssertTrue(instructions.contains("#### Library\n"))
        try assertReadableButNotWritable(attachments[0], agent: agent, grants: grants)

        let relaunched = PionModel(root: model.repository.rootURL, messenger: nil, isScripted: true)
        relaunched.start()
        let draft = try relaunched.draft(for: investigation)
        XCTAssertEqual(draft.libraryItems, [item])
        XCTAssertEqual(draft.folders, [working], "The ordinary folder picker must never edit Library grants.")
        var removing = draft
        removing.libraryItems = []
        let updated = try relaunched.updateInvestigation(investigation, draft: removing)
        XCTAssertTrue(updated.libraryItems?.isEmpty ?? true)
        XCTAssertEqual(relaunched.conversation(investigation.id)?.folders, [working])
        let revoked = try AgentFolder.granted(workspace: relaunched.repository.directory(for: agent), protecting: [relaunched.repository.rootURL])
        XCTAssertFalse(revoked.contains { $0.path == attachments[0].path })
        XCTAssertTrue(relaunched.audit(investigation.id).contains { $0.event == "library" })
    }

    func testAnInvalidLibrarySelectionCannotCreateAnInvestigationOrGrantFolders() throws {
        let agent = try model.createAgent(name: "Avery", description: nil, instructions: "", provider: nil, model: nil)
        let unknown = PionLibrary.Item(id: "missing", title: "Missing", summary: "", category: "Custom", tags: [])
        XCTAssertThrowsError(try model.open(.init(title: "Review", staff: [agent.id], libraryItems: [unknown])))
        XCTAssertTrue(model.investigations.isEmpty)
        XCTAssertTrue(try AgentFolder.granted(workspace: model.repository.directory(for: agent), protecting: [model.repository.rootURL]).isEmpty)
    }

    private func assertReadableButNotWritable(_ attachment: PionLibrary.Attachment, agent: AgentRecord, grants: [AgentFolder]) throws {
        let workspace = model.repository.directory(for: agent)
        let profile = RestrictedAgentSandbox.profile(workspace: workspace, repository: model.repository.rootURL,
            codexHome: workspace, executableDirectory: URL(fileURLWithPath: "/bin"), application: workspace,
            temporary: workspace, folders: grants)
        let probe = ".pion-write-probe-\(UUID())"
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: attachment.path).appendingPathComponent(probe)) }
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", profile, "/bin/sh", "-c", """
            set -e
            cat "$1/GUIDE.md" >/dev/null
            if touch "$1/$2" 2>/dev/null; then exit 42; fi
            """, "probe", attachment.path, probe]
        process.standardError = errors
        try process.run()
        let details = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, details)
    }

}
