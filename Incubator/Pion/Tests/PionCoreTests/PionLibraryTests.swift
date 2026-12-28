// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import NoodleCore
@testable import PionCore
import XCTest

final class PionLibraryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PionLibrary-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testBundledItemsUseUnversionedFoldersAndMetadata() throws {
        let library = try PionLibrary.bundled()
        for attachment in try library.attach(library.items) {
            XCTAssertEqual(attachment.path, library.root.appendingPathComponent(attachment.item.id).path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: attachment.path).appendingPathComponent("1").path))
            let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(attachment.item)) as? [String: Any])
            XCTAssertNil(metadata["version"])
        }
        let catalogue = try JSONDecoder().decode([String].self, from: Data(contentsOf: library.root.appendingPathComponent("catalogue.json")))
        XCTAssertEqual(catalogue, library.items.map(\.id))
    }

    func testBundledCatalogueContainsUsableGuidesAndTemplatesAcrossCategories() throws {
        let library = try PionLibrary.bundled()
        XCTAssertEqual(Set(library.items.map(\.category)), ["Compliance", "Best Practices", "Assessments", "Procedures", "Guides"])
        XCTAssertTrue(Set(["soc2", "iso27001", "cyber-essentials", "aws-review", "google-workspace-review", "post-quantum", "containment"])
            .isSubset(of: Set(library.items.map(\.id))))
        let attachments = try library.attach(library.items)
        XCTAssertEqual(attachments.count, library.items.count)
        for attachment in attachments {
            XCTAssertFalse(attachment.folder.writable)
            let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(attachment.folder)) as? [String: Any])
            XCTAssertEqual(metadata["kind"] as? String, "library")
            XCTAssertLessThanOrEqual(attachment.folder.description?.count ?? 0, AgentFolder.descriptionLimit)
            let folder = URL(fileURLWithPath: attachment.path)
            XCTAssertFalse(try String(contentsOf: folder.appendingPathComponent("GUIDE.md"), encoding: .utf8).isEmpty)
            // Guidance for work has a report to fill in; Pion's own guides are read only.
            guard attachment.item.category != "Guides" else { continue }
            XCTAssertFalse(try String(contentsOf: folder.appendingPathComponent("report-template.md"), encoding: .utf8).isEmpty)
        }
        for id in ["soc2", "iso27001", "cyber-essentials"] {
            let questionnaire = library.root.appendingPathComponent(id).appendingPathComponent("QUESTIONNAIRE.md")
            XCTAssertTrue(try String(contentsOf: library.root.appendingPathComponent(id).appendingPathComponent("GUIDE.md"), encoding: .utf8)
                .contains("QUESTIONNAIRE.md"))
            XCTAssertFalse(try String(contentsOf: questionnaire, encoding: .utf8).isEmpty)
        }
    }

    /// Pion's Setup and User Guides, which the app's build copies from docs/ into this item, so an agent can say what a
    /// tool needs. Each page its GUIDE.md names is one docs/ has.
    func testThePionGuidesItemNamesPagesDocsHas() throws {
        let library = try PionLibrary.bundled()
        XCTAssertEqual(library.items.first { $0.id == "pion-guides" }?.category, "Guides")
        let guide = try String(contentsOf: library.root.appendingPathComponent("pion-guides/GUIDE.md"), encoding: .utf8)
        let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../docs").standardizedFileURL
        for page in ["setup-guide.md", "user-guide.md", "getting-help.md", "tools/github.md"] {
            XCTAssertTrue(guide.contains("`\(page)`"), page)
            XCTAssertTrue(FileManager.default.fileExists(atPath: docs.appendingPathComponent(page).path), page)
        }
    }

    func testSelectedFilterDefaultsToAllAndCombinesWithSearchAndCategory() throws {
        let library = try PionLibrary.bundled()
        let selected = try XCTUnwrap(library.items.first)
        let other = try XCTUnwrap(library.items.last)
        let ids: Set<String> = [selected.id]
        XCTAssertTrue(other.matches(search: "", category: "", selectedIDs: ids))
        XCTAssertTrue(selected.matches(search: "", category: "", selectedIDs: ids, selectedOnly: true))
        XCTAssertFalse(other.matches(search: "", category: "", selectedIDs: ids, selectedOnly: true))
        XCTAssertFalse(selected.matches(search: "", category: "", selectedOnly: true))
        XCTAssertFalse(selected.matches(search: "no matching phrase", category: "", selectedIDs: ids, selectedOnly: true))
        XCTAssertFalse(selected.matches(search: "", category: "Another Category", selectedIDs: ids, selectedOnly: true))
        XCTAssertTrue(selected.matches(search: selected.title, category: selected.category, selectedIDs: ids, selectedOnly: true))
    }

    func testSelectionsResolveCurrentMetadataByStableID() throws {
        let first = try fixture()
        let attached = try XCTUnwrap(PionLibrary(root: root).attach([first]).first)
        let metadata = URL(fileURLWithPath: attached.path).appendingPathComponent("item.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
        object["summary"] = "Updated assessment guidance."
        try JSONSerialization.data(withJSONObject: object).write(to: metadata)
        let current = try XCTUnwrap(PionLibrary(root: root).attach([first]).first)
        XCTAssertEqual(current.item.id, first.id)
        XCTAssertEqual(current.item.summary, "Updated assessment guidance.")
    }

    func testLibraryFoldersAreReadOnlyAndCannotBeMadeWritableByAWorkingFolder() throws {
        let item = try fixture()
        let attachments = try PionLibrary(root: root).attach([item, item])
        XCTAssertEqual(attachments.count, 1)
        let working = AgentFolder(path: root.appendingPathComponent("Work").path)
        let folders = try PionLibrary.folders(working: [working], attachments: attachments)
        XCTAssertEqual(folders, [working, attachments[0].folder])
        XCTAssertEqual(PionLibrary.workingFolders(folders, attachments: attachments), [working])
        XCTAssertThrowsError(try PionLibrary.folders(working: [AgentFolder(path: root.path)], attachments: attachments))
        XCTAssertThrowsError(try PionLibrary.folders(working: [AgentFolder(path: attachments[0].path)], attachments: attachments))
    }

    func testSelectionSurvivesSavingAnInvestigationAndIsVisibleToTheCaseTool() throws {
        let library = try PionLibrary.bundled()
        let attached = try library.attach([try XCTUnwrap(library.items.first)])
        let store = PionStore(root: root)
        let investigation = try store.open(id: UUID(), title: "Review", objective: "Review the estate", champion: "Avery")
        XCTAssertNil(investigation.libraryItems)
        try store.update(investigation.id, by: .champion("Avery")) {
            $0.libraryItems = attached
            return [("library", "Selected guidance.")]
        }
        let saved = try XCTUnwrap(PionStore(root: root).investigation(investigation.id))
        XCTAssertEqual(saved.libraryItems, attached)
        let description = CaseToolProvider.describe(saved, CaseRecord(), lead: nil, agentName: { _ in nil })
        XCTAssertTrue(description.contains(attached[0].item.title))
        XCTAssertTrue(description.contains(attached[0].path))
        XCTAssertTrue(description.contains("GUIDE.md"))
    }

    func testAnInvestigationWithoutLibrarySelectionsStillDecodes() throws {
        let store = PionStore(root: root)
        let investigation = try store.open(id: UUID(), title: "Existing", objective: "Review", champion: "Avery")
        let url = store.folder(investigation.id).appendingPathComponent("investigation.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object.removeValue(forKey: "libraryItems")
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        XCTAssertNil(try XCTUnwrap(store.investigation(investigation.id)).libraryItems)
    }

    func testExistingAgentsReceiveGuideInstructionsThroughTheCaseSkill() {
        let skill = CaseToolProvider(store: PionStore(root: root), leadOf: { _ in nil }, agentName: { _ in nil }).manifest.instructions
        XCTAssertTrue(skill.contains("Library"))
        XCTAssertTrue(skill.contains("GUIDE.md"))
        XCTAssertTrue(skill.contains("approval"))
    }

    func testCatalogueRejectsPathsOutsideItsOwnFoldersAndMissingGuides() throws {
        _ = try fixture()
        let catalogue = root.appendingPathComponent("catalogue.json")
        try Data(#"["../outside"]"#.utf8).write(to: catalogue)
        XCTAssertThrowsError(try PionLibrary(root: root))
        _ = try fixture()
        try FileManager.default.removeItem(at: root.appendingPathComponent("example/GUIDE.md"))
        XCTAssertThrowsError(try PionLibrary(root: root))
    }

    private func fixture() throws -> PionLibrary.Item {
        let folder = root.appendingPathComponent("example")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let item = PionLibrary.Item(id: "example", title: "Example", summary: "Assess this estate.",
                                    category: "Assessments", tags: ["estate"])
        try JSONEncoder().encode(item).write(to: folder.appendingPathComponent("item.json"))
        try Data("Read the evidence and report findings.".utf8).write(to: folder.appendingPathComponent("GUIDE.md"))
        try Data("# Findings".utf8).write(to: folder.appendingPathComponent("report-template.md"))
        try Data(#"["example"]"#.utf8).write(to: root.appendingPathComponent("catalogue.json"))
        return item
    }
}
