// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import XCTest
@testable import ComputerBridge

final class ProtocolTests: XCTestCase {
    func testDocumentPreviewCapabilityDoesNotBlockExistingCLICommands() throws {
        var old = ComputerCapabilities()
        old.features.remove("document-preview-v1")
        XCTAssertNoThrow(try ComputerCapabilities.requireCompatible(old))
        XCTAssertNoThrow(try ComputerCapabilities.requireFileTransfer(old))
        XCTAssertThrowsError(try ComputerCapabilities.requireDocumentPreview(old))
        XCTAssertNoThrow(try ComputerCapabilities.requireDocumentPreview(ComputerCapabilities()))
    }
    func testHumanReferenceOmitsAgentIdentityAndAcceptsLegacyCards() throws {
        let card = ComputerCard(computer: .init(id: UUID(), name: "Desktop", kind: "Desktop", state: "Running", symbol: "desktopcomputer"),
            agentID: UUID(), terminalPreview: "", view: "web", previewImage: Data([1, 2]))
        let data = try JSONEncoder().encode(card.reference)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["version", "computer", "capturedAt", "terminalPreview", "view", "previewImage"])
        XCTAssertNil(fields["agentID"])
        XCTAssertEqual(try JSONDecoder().decode(ComputerReference.self, from: data), card.reference)
        XCTAssertEqual(try JSONDecoder().decode(ComputerReference.self, from: JSONEncoder().encode(card)), card.reference)
    }
    func testDescriptionsReachTheCatalogueAndStayOutOfCards() throws {
        let computer = RemoteComputer(id: UUID(), name: "Build box", description: "Release builds only.", kind: "Shell", state: "Running", symbol: "terminal")
        XCTAssertEqual(try JSONDecoder().decode(RemoteComputer.self, from: JSONEncoder().encode(computer)).description, "Release builds only.")
        let legacy = try JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "name": "Old", "kind": "Shell", "state": "Stopped", "symbol": "terminal", "colour": 0])
        XCTAssertNil(try JSONDecoder().decode(RemoteComputer.self, from: legacy).description)
        XCTAssertNil(try JSONDecoder().decode(RemoteComputer.self, from: legacy).owner)
        // Every conversation member can read a card; the description is for assigned agents.
        XCTAssertNil(ComputerReference(computer: computer, terminalPreview: "").computer.description)
        let card = ComputerCard(computer: computer, agentID: UUID(), terminalPreview: "")
        XCTAssertNil(card.computer.description)
        XCTAssertNil(card.reference.computer.description)
    }
    func testTransferCapabilityIsOptionalForExistingOperations() throws {
        var legacy = ComputerCapabilities()
        legacy.features.remove("file-transfer-v1")
        XCTAssertNoThrow(try ComputerCapabilities.requireCompatible(legacy))
        XCTAssertThrowsError(try ComputerCapabilities.requireFileTransfer(legacy))
        XCTAssertNoThrow(try ComputerCapabilities.requireFileTransfer(ComputerCapabilities()))
    }
    func testTransferWireFieldsRoundTripAndRejectInvalidPaths() throws {
        for operation in [ComputerOperation.fileUpload, .fileDownload] {
            var request = ComputerRequest(operation, computerID: UUID(), agentID: UUID())
            XCTAssertThrowsError(try request.validate())
            request.path = "/workspace/binary ' $()\n.dat"; request.transferID = UUID()
            XCTAssertNoThrow(try request.validate())
            let encoded = try JSONEncoder().encode(request)
            let fields = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
            XCTAssertEqual(fields["path"] as? String, request.path)
            XCTAssertEqual(fields["transferID"] as? String, request.transferID?.uuidString)
            XCTAssertNil(fields["data"])
            let decoded = try JSONDecoder().decode(ComputerRequest.self, from: encoded)
            XCTAssertEqual(decoded.path, request.path); XCTAssertEqual(decoded.transferID, request.transferID)
            for path in ["relative", "", "/a\0b", "/" + String(repeating: "x", count: 4096), "~other/file", "~file"] {
                request.path = path; XCTAssertThrowsError(try request.validate(), path)
            }
            // The computer's own home, which only the computer knows.
            for path in ["~", "~/.ssh/key.pem"] {
                request.path = path; XCTAssertNoThrow(try request.validate(), path)
            }
            request.path = "/valid"; request.data = Data([1])
            XCTAssertThrowsError(try request.validate())
        }
        var response = ComputerResponse(); response.path = "/workspace/file"; response.byteCount = 1_250_000
        let decoded = try JSONDecoder().decode(ComputerResponse.self, from: JSONEncoder().encode(response))
        XCTAssertEqual(decoded.path, response.path); XCTAssertEqual(decoded.byteCount, response.byteCount)
    }
    /// A person browsing a computer's files: a folder's entries, and making a folder, renaming or moving, removing and
    /// copying, as Noodle Computer's Files does on the Mac. A provider announces it; an older one goes on working.
    func testFilesAreListedAndChangedThroughTheConnection() throws {
        var legacy = ComputerCapabilities()
        legacy.features.remove(ComputerCapabilities.fileBrowser)
        XCTAssertNoThrow(try ComputerCapabilities.requireCompatible(legacy))
        XCTAssertTrue(ComputerCapabilities().features.contains(ComputerCapabilities.fileBrowser))

        var list = ComputerRequest(.fileList, computerID: UUID())
        XCTAssertThrowsError(try list.validate(), "A folder is needed")
        for path in ["~", "/", "C:\\Users", "/home/me"] { list.path = path; XCTAssertNoThrow(try list.validate(), path) }
        list.path = "relative"; XCTAssertThrowsError(try list.validate())
        list.path = "/"; list.terminalID = UUID(); XCTAssertThrowsError(try list.validate())

        var change = ComputerRequest(.fileChange, computerID: UUID())
        change.path = "/home/me/a"
        XCTAssertThrowsError(try change.validate(), "Which change is needed")
        for (kind, destination, version, valid) in [("mkdir", nil, nil, true), ("remove", nil, nil, true), ("rename", "/home/me/b", nil, true),
                                                    ("rename", nil, nil, false), ("rename", "b", nil, false), ("copy", "~/b", "7", true),
                                                    ("copy", "/home/me/b", nil, false), ("chmod", nil, nil, false)] as [(String, String?, String?, Bool)] {
            change.change = kind; change.destination = destination; change.fileVersion = version
            if valid { XCTAssertNoThrow(try change.validate(), kind) } else { XCTAssertThrowsError(try change.validate(), kind) }
        }
        var transfer = ComputerRequest(.fileUpload, computerID: UUID()); transfer.path = "/a"; transfer.change = "mkdir"
        XCTAssertThrowsError(try transfer.validate(), "Changes belong to fileChange")

        var response = ComputerResponse(); response.path = "/home/me"
        response.files = [RemoteFile(name: "notes.txt", kind: "file", size: 12, modified: 1_700_000_000, version: "v1"),
                          RemoteFile(name: "src", kind: "directory", size: 0, modified: 0, version: "")]
        let decoded = try JSONDecoder().decode(ComputerResponse.self, from: JSONEncoder().encode(response))
        XCTAssertEqual(decoded.files, response.files); XCTAssertEqual(decoded.path, "/home/me")
        XCTAssertFalse(ComputerOperation.agentCases.contains(.fileList), "Bots keep their own tools")
    }
    // Bots write a Windows computer's paths as Windows does; a path relative to a drive's current folder is still refused.
    func testTransfersTakeWindowsDrivePaths() {
        for operation in [ComputerOperation.fileUpload, .fileDownload] {
            var request = ComputerRequest(operation, computerID: UUID(), agentID: UUID())
            request.transferID = UUID()
            for path in [#"C:\Users\noodle\a.txt"#, "c:/Users/noodle/a.txt", "/C/Users/noodle/a.txt", #"D:\"#] {
                request.path = path; XCTAssertNoThrow(try request.validate(), path)
            }
            for path in ["C:a.txt", "C:", #"Users\noodle\a.txt"#, #"\\server\share\a.txt"#, "1:/a.txt", "CD:/a.txt"] {
                request.path = path; XCTAssertThrowsError(try request.validate(), path)
            }
        }
    }
    func testTransferStagingRejectsSymlinksAndRecoversAbandonedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID(), first = try ComputerTransferFiles.staging(root: root, id: id, create: true)
        XCTAssertEqual(try ComputerTransferFiles.staging(root: root, id: id, create: false), first)
        XCTAssertThrowsError(try ComputerTransferFiles.staging(root: root, id: id, create: true))
        try Data([1]).write(to: first)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: first.deletingLastPathComponent().path)
        let current = try ComputerTransferFiles.staging(root: root, id: UUID(), create: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        let linkID = UUID(), link = current.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(linkID.uuidString.lowercased())
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        XCTAssertThrowsError(try ComputerTransferFiles.staging(root: root, id: linkID, create: false))
    }
    func testTransferCopiesTheWholeSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source"), copy = root.appendingPathComponent("copy")
        let bytes = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 * 7) })
        try bytes.write(to: source)
        FileManager.default.createFile(atPath: copy.path, contents: nil)
        let input = try ComputerTransferFiles.openSource(source)
        defer { close(input) }
        let output = try FileHandle(forWritingTo: copy)
        defer { try? output.close() }
        XCTAssertEqual(try ComputerTransferFiles.copy(source: input, destination: output.fileDescriptor), Int64(bytes.count))
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertThrowsError(try ComputerTransferFiles.openSource(root), "a folder opened as a transfer source")
    }
    func testCompatibilityNegotiationDoesNotRequireMatchingAppVersions() throws {
        XCTAssertNoThrow(try ComputerCapabilities.requireCompatible(ComputerCapabilities()))
        var newer = ComputerCapabilities()
        newer.maximumProtocol = 4; newer.features.insert("future-feature")
        XCTAssertNoThrow(try ComputerCapabilities.requireCompatible(newer))
        newer.minimumProtocol = 2
        XCTAssertThrowsError(try ComputerCapabilities.requireCompatible(newer)) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("Update Noodle:"))
        }
        var older = ComputerCapabilities()
        older.features.remove("presentation-v2")
        XCTAssertThrowsError(try ComputerCapabilities.requireCompatible(older)) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("Update Noodle Computer:"))
        }
        XCTAssertThrowsError(try ComputerCapabilities.requireCompatible(nil))
        older.minimumProtocol = 0; older.maximumProtocol = 0
        XCTAssertThrowsError(try ComputerCapabilities.requireCompatible(older))
        older.minimumProtocol = 3; older.maximumProtocol = 1
        XCTAssertThrowsError(try ComputerCapabilities.requireCompatible(older))
        XCTAssertEqual(try JSONDecoder().decode(ComputerCapabilities.self, from: JSONEncoder().encode(newer)), newer)
    }
    func testSimplifiedPresentationAndExplicitSessionSelection() throws {
        let id = UUID()
        XCTAssertNoThrow(try ComputerRequest(.preview, terminalID: id).validate())
        XCTAssertNoThrow(try ComputerRequest(.preview, computerID: id).validate())
        XCTAssertThrowsError(try ComputerRequest(.preview).validate())
        XCTAssertThrowsError(try ComputerRequest(.terminalResolve).validate())
        XCTAssertNoThrow(try ComputerRequest(.terminalResolve, terminalID: id).validate())
        var invalid = ComputerRequest(.preview, computerID: id)
        invalid.view = "other"
        XCTAssertThrowsError(try invalid.validate())
        XCTAssertEqual(try ComputerPresentation.terminal(explicit: nil, active: [id]), id)
        XCTAssertEqual(try ComputerPresentation.terminal(explicit: id, active: [id, UUID()]), id)
        XCTAssertThrowsError(try ComputerPresentation.terminal(explicit: nil, active: []))
        XCTAssertThrowsError(try ComputerPresentation.terminal(explicit: nil, active: [id, UUID()]))
    }
    func testWebCardWithoutTerminalAndLegacyTerminalCardDecode() throws {
        let computer = RemoteComputer(id: UUID(), name: "Saved Computer", kind: "Desktop", state: "Running", symbol: "desktopcomputer")
        let card = ComputerCard(computer: computer, agentID: UUID(), terminalPreview: "", view: "web", previewImage: Data([1, 2]))
        let encoded = try JSONEncoder().encode(card)
        XCTAssertEqual(try JSONDecoder().decode(ComputerCard.self, from: encoded), card)
        XCTAssertNil((try JSONSerialization.jsonObject(with: encoded) as! [String: Any])["terminalID"])
        var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        let terminal = UUID()
        legacy["terminalID"] = terminal.uuidString
        legacy.removeValue(forKey: "view")
        let decoded = try JSONDecoder().decode(ComputerCard.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(decoded.terminalID, terminal)
        XCTAssertNil(decoded.view)
        XCTAssertEqual(decoded.computer, computer)
    }
    func testComputerUpdatesHaveIndependentChannel() {
        XCTAssertEqual(ComputerDistribution.feed.path, "/pdparchitect/noodle/releases/download/computer-latest/appcast.xml")
    }
    func testReplayReadersAreIndependentAndBounded() {
        var replay = TerminalReplay(limit: 8)
        replay.append(Data("abcdef".utf8))
        XCTAssertEqual(replay.read(from: 0).data, Data("abcdef".utf8))
        XCTAssertEqual(replay.read(from: 0).data, replay.read(from: 0).data)
        replay.append(Data("ghijkl".utf8))
        let old = replay.read(from: 0)
        XCTAssertEqual(old.data, Data("efghijkl".utf8)); XCTAssertEqual(old.offset, 12)
        XCTAssertEqual(old.truncated, true)
        XCTAssertEqual(replay.read(from: 6).data, Data("ghijkl".utf8))
        XCTAssertEqual(replay.read(from: 12).data, Data())
        XCTAssertEqual(replay.read(from: 99).truncated, true)
    }
    func testRequestsValidateVersionPayloadAndDimensions() throws {
        XCTAssertNoThrow(try ComputerRequest(.list).validate())
        XCTAssertThrowsError(try ComputerRequest(.terminalOpen).validate())
        XCTAssertThrowsError(try ComputerRequest(.terminalRead, computerID: UUID()).validate())
        var request = ComputerRequest(.terminalResize, computerID: UUID(), terminalID: UUID(), columns: 80, rows: 24)
        XCTAssertNoThrow(try request.validate())
        request.rows = 0; XCTAssertThrowsError(try request.validate())
        request.rows = 24; request.columns = 501; XCTAssertThrowsError(try request.validate())
        request.columns = 80; request.version = 99; XCTAssertThrowsError(try request.validate())
        request.version = 1; request.data = Data(count: 65_537); XCTAssertThrowsError(try request.validate())
        request.data = nil; request.offset = -1; XCTAssertThrowsError(try request.validate())
    }
    /// Noodle and the Hub make and edit computers the same way, through the connection.
    func testComputersAreCreatedAndEditedThroughTheConnection() throws {
        let draft = ComputerDraft(template: "ubuntu-desktop", name: "Workbench", description: "Builds.", symbol: "hammer", colour: 3)
        var create = ComputerRequest(.create)
        XCTAssertThrowsError(try create.validate(), "A computer was made from nothing")
        create.computer = draft
        XCTAssertNoThrow(try create.validate())
        create.computer?.template = nil
        XCTAssertThrowsError(try create.validate(), "A computer was made without a template")
        create.computer?.template = "ubuntu-desktop"
        create.computer?.name = " "
        XCTAssertThrowsError(try create.validate())
        create.computer?.name = "Workbench"
        create.computer?.description = String(repeating: "x", count: RemoteComputer.maximumDescriptionLength + 1)
        XCTAssertThrowsError(try create.validate())

        var update = ComputerRequest(.update)
        update.computer = ComputerDraft(name: "Renamed")
        XCTAssertThrowsError(try update.validate(), "An edit named no computer")
        update.computerID = UUID()
        XCTAssertNoThrow(try update.validate())
        XCTAssertNoThrow(try ComputerRequest(.templates).validate())
        XCTAssertThrowsError(try ComputerRequest(.delete).validate(), "A delete named no computer")
        XCTAssertNoThrow(try ComputerRequest(.delete, computerID: UUID()).validate())
        XCTAssertGreaterThanOrEqual(ComputerOperation.create.timeout, 1800)

        var capabilities = ComputerCapabilities()
        XCTAssertNoThrow(try ComputerCapabilities.requireManagement(capabilities))
        capabilities.features.remove("computer-management-v1")
        XCTAssertThrowsError(try ComputerCapabilities.requireManagement(capabilities))

        var response = ComputerResponse()
        response.templates = [ComputerTemplateSummary(id: "ubuntu-desktop", name: "Ubuntu Desktop", description: "A desktop.", symbol: "desktopcomputer")]
        let decoded = try JSONDecoder().decode(ComputerResponse.self, from: JSONEncoder().encode(response))
        XCTAssertEqual(decoded.templates, response.templates)
    }
    /// A person watching a computer from Noodle or the Hub, whatever its bots are doing.
    /// A request from a newer app says which app to update, not that data could not be read.
    func testARequestFromANewerAppNamesTheAppToUpdate() {
        let newer = #"{"version":1,"id":"00000000-0000-0000-0000-00000000000A","operation":"surfaceTeleport"}"#
        XCTAssertThrowsError(try ComputerRequest.read(Data(newer.utf8))) { error in
            XCTAssertEqual(error.localizedDescription, "This needs a newer \(ComputerBuildIdentity.current.appName). Update it.")
        }
        XCTAssertTrue(ComputerCapabilities().features.contains(SurfaceSocket.feature))
    }

    /// A bot lists its own terminals on a computer; an older Noodle Computer is asked to update first.
    func testTerminalsIsABotOperationThatNeedsANewerComputer() throws {
        XCTAssertEqual(ComputerOperation.terminalList.command, "terminal")
        XCTAssertEqual(ComputerOperation.templates.command, "template")
        XCTAssertEqual(ComputerOperation.terminalList.options, [])
        XCTAssertTrue(ComputerOperation.agentCases.contains(.terminalList))
        XCTAssertThrowsError(try ComputerRequest(.terminalList).validate(), "terminals names its computer")
        XCTAssertNoThrow(try ComputerRequest(.terminalList, computerID: UUID()).validate())
        XCTAssertNoThrow(try ComputerCapabilities.requireTerminalList(ComputerCapabilities()))
        var older = ComputerCapabilities()
        older.features.remove("terminal-list-v1")
        XCTAssertNoThrow(try ComputerCapabilities.requireCompatible(older))
        XCTAssertThrowsError(try ComputerCapabilities.requireTerminalList(older)) { error in
            XCTAssertEqual(error.localizedDescription, "Update Noodle Computer to list your terminals.")
        }
        var response = ComputerResponse()
        response.terminals = [RemoteTerminal(id: UUID(), opened: Date(timeIntervalSince1970: 100), used: Date(timeIntervalSince1970: 200), running: nil, exited: false)]
        XCTAssertEqual(try JSONDecoder().decode(ComputerResponse.self, from: JSONEncoder().encode(response)).terminals, response.terminals)
    }

    func testSurfacesNameTheirComputer() throws {
        XCTAssertThrowsError(try ComputerRequest(.surfaceStream).validate())
        XCTAssertNoThrow(try ComputerRequest(.surfaceStream, computerID: UUID()).validate())
    }
    /// A terminal shows its latest output, without colour codes, and takes keys as the bytes a shell expects.
    func testTerminalsBecomeSurfaces() throws {
        #if canImport(CoreGraphics)
        let frame = try XCTUnwrap(TerminalSurface.picture(Data("\u{1b}[32muser@box\u{1b}[0m:~$ ls\r\nnotes.txt\r\n".utf8)))
        XCTAssertGreaterThan(frame.size.width, 0)
        XCTAssertGreaterThan(frame.image.width, 0)
        #endif
        XCTAssertEqual(TerminalSurface.plainText(Data("\u{1b}[1;31mred\u{1b}[0m text".utf8)), "red text")
        // Vim's modifyOtherKeys, the kitty keyboard protocol and colours written with colons.
        XCTAssertEqual(TerminalSurface.plainText(Data("\u{1b}[>4;2mvim\u{1b}[<u \u{1b}[38:2:255:0:0mred\u{1b}[=1;1u".utf8)), "vim red")
        // Windows' console: its window's title, its cursor and screen codes, then the output.
        XCTAssertEqual(TerminalSurface.plainText(Data("\u{1b}]0;Administrator: C:\\WINDOWS\\powershell.exe\u{07}\u{1b}[?25l\u{1b}[2J\u{1b}[HPS C:\\Users\\agent> ".utf8)),
                       "PS C:\\Users\\agent> ")
        XCTAssertEqual(TerminalSurface.bytes(for: .text("ls")), Data("ls".utf8))
        XCTAssertEqual(TerminalSurface.bytes(for: .key(.enter)), Data("\r".utf8))
        XCTAssertEqual(TerminalSurface.bytes(for: .key(.up)), Data("\u{1b}[A".utf8))
        XCTAssertNil(TerminalSurface.bytes(for: .pointer(.down, x: 1, y: 1)))
    }
    func testCardRoundTripAndBoundedSnapshot() throws {
        let card = ComputerCard(computer: .init(id: UUID(), name: "Shared", kind: "Shell", state: "Running", symbol: "terminal"),
            agentID: UUID(), terminalID: UUID(), terminalPreview: String(repeating: "x", count: 5000))
        XCTAssertEqual(card.terminalPreview.count, 2000)
        XCTAssertEqual(try JSONDecoder().decode(ComputerCard.self, from: JSONEncoder().encode(card)), card)
    }
    func testSocketPathLimitAndUnsafeExistingFile() throws {
        XCTAssertThrowsError(try ComputerConnection.withAddress(URL(fileURLWithPath: "/" + String(repeating: "x", count: 300))) { _, _ in 0 })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("keep".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try ComputerConnectionServer(socket: url, authenticate: { _ in "test" }) { _, _ in .init() })
        XCTAssertEqual(try Data(contentsOf: url), Data("keep".utf8))
    }

    #if canImport(Darwin)
    /// A long home folder name must not push the connection past the platform's socket path limit.
    func testLongConnectionPathRegistersAndAnswers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(String(repeating: "x", count: 110))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("c.sock")
        let server = try ComputerConnectionServer(socket: url, team: "1234567890") { _, _ in .init() }
        XCTAssertThrowsError(try ComputerConnectionServer(socket: url, team: "1234567890") { _, _ in .init() }) {
            XCTAssertEqual($0.localizedDescription, "A computer provider is already running.")
        }
        withExtendedLifetime(server) {}
    }
    #endif

    /// Whom Noodle Hub keeps a computer for travels in its list, never in a card anyone in a conversation can read.
    func testOwnersReachTheListAndStayOutOfCards() throws {
        let owner = ComputerOwner(id: UUID(), name: "Ada")
        let computer = RemoteComputer(id: UUID(), name: "Build box", kind: "Shell", state: "Running", symbol: "terminal", owner: owner)
        XCTAssertEqual(try JSONDecoder().decode(RemoteComputer.self, from: JSONEncoder().encode(computer)).owner, owner)
        XCTAssertNil(ComputerReference(computer: computer, terminalPreview: "").computer.owner)
        let card = ComputerCard(computer: computer, agentID: UUID(), terminalPreview: "")
        XCTAssertNil(card.computer.owner)
        XCTAssertNil(card.reference.computer.owner)
    }

    /// A request from a Noodle Hub carries its owner; one without it clears the owner.
    func testOwnerRequestsTravelAndDecodeWithoutOne() throws {
        var request = ComputerRequest(.setOwner, computerID: UUID())
        request.owner = ComputerOwner(id: UUID(), name: "Ada")
        XCTAssertNoThrow(try request.validate())
        XCTAssertEqual(try ComputerRequest.read(JSONEncoder().encode(request)).owner, request.owner)
        request.owner = nil
        XCTAssertNil(try ComputerRequest.read(JSONEncoder().encode(request)).owner)
        XCTAssertThrowsError(try ComputerRequest(.setOwner).validate(), "An owner for no computer")
    }

    /// A request goes out and its answer comes back whole, with the caller named as the provider's check named it,
    /// through the same socket calls on the Mac and on Linux.
    func testARequestAndItsAnswerCrossTheConnection() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("c.sock")
        let large = String(repeating: "x", count: 600_000)
        let server = try ComputerConnectionServer(socket: url, authenticate: { _ in "client" }) { request, caller in
            .init(computers: [.init(id: UUID(), name: caller, description: large, kind: "Shell", state: "Running", symbol: "terminal")])
        }
        let checked = DispatchSemaphore(value: 0)
        let response = try await ComputerConnection.call(.init(.list), socket: url) { _ in checked.signal(); return "provider" }
        XCTAssertEqual(checked.wait(timeout: .now()), .success, "The client checks whoever answers before sending")
        XCTAssertEqual(response.computers?.first?.name, "client")
        XCTAssertEqual(response.computers?.first?.description, large)
        withExtendedLifetime(server) {}
    }

    /// A notice can be for every bot a computer is assigned to, as when it finished installing; one from a provider
    /// that never says so is for the bot it names alone.
    func testANoticeCanBeForEveryBotTheComputerIsAssignedTo() throws {
        let notice = ComputerIdleNotice(computerID: UUID(), agentID: nil, note: "Build box finished installing.", assigned: true)
        XCTAssertEqual(try JSONDecoder().decode(ComputerIdleNotice.self, from: JSONEncoder().encode(notice)), notice)
        let older = try JSONDecoder().decode(ComputerIdleNotice.self, from: Data(#"{"computerID":"\#(UUID().uuidString)","note":"Stop it."}"#.utf8))
        XCTAssertNil(older.assigned)
    }

    /// Calls waiting on slow computers, more of them than this machine has cores, leave Swift's own threads, about one
    /// a core, to everything else.
    func testSlowCallsLeaveOtherTasksRunning() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("c.sock")
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        let released = Task { for await _ in held {} }
        defer { release.finish() }
        let arrived = DispatchSemaphore(value: 0), ran = DispatchSemaphore(value: 0), answered = DispatchSemaphore(value: 0)
        let server = try ComputerConnectionServer(socket: url, authenticate: { _ in "test" }) { _, _ in
            arrived.signal()
            await released.value
            return .init()
        }
        let calls = ProcessInfo.processInfo.activeProcessorCount + 2
        for call in 1...calls {
            Task.detached(priority: .userInitiated) {
                _ = try await ComputerConnection.call(.init(.list), socket: url) { _ in "provider" }
                answered.signal()
            }
            // One at a time: the provider reads only so many requests at once.
            guard arrived.wait(timeout: .now() + 10) == .success else {
                XCTFail("Call \(call) could not be answered while \(call - 1) others waited")
                return
            }
        }
        Task.detached(priority: .userInitiated) { ran.signal() }
        XCTAssertEqual(ran.wait(timeout: .now() + 10), .success, "An unrelated task waited for the calls")
        XCTAssertEqual(answered.wait(timeout: .now()), .timedOut, "The calls were all still waiting")
        release.finish()
        for _ in 1...calls { XCTAssertEqual(answered.wait(timeout: .now() + 10), .success, "Every call gets its answer") }
        withExtendedLifetime(server) {}
    }

    /// Requests waiting on a computer that never answers must not turn other callers away.
    func testStuckRequestsLeaveRoomForOthers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("c.sock")
        let stuck = DispatchSemaphore(value: 0)
        let server = try ComputerConnectionServer(socket: url, authenticate: { _ in "test" }) { request, _ in
            guard request.operation == .list else { return .init() }
            stuck.signal()
            try? await Task.sleep(for: .seconds(86_400))
            return .init()
        }
        func dial() throws -> Int32 {
            #if canImport(Darwin)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            #else
            let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
            #endif
            ComputerConnection.configure(fd, seconds: 5)
            XCTAssertEqual(try ComputerConnection.withAddress(url) { connect(fd, $0, $1) }, 0)
            return fd
        }
        let waiting = try (0..<16).map { _ in
            let fd = try dial()
            try ComputerConnection.send(JSONEncoder().encode(ComputerRequest(.list)), fd)
            XCTAssertEqual(stuck.wait(timeout: .now() + 5), .success)
            return fd
        }
        defer { waiting.forEach { _ = close($0) } }
        let fd = try dial()
        defer { _ = close(fd) }
        try ComputerConnection.send(JSONEncoder().encode(ComputerRequest(.templates)), fd)
        XCTAssertNoThrow(try ComputerConnection.receive(fd), "Sixteen stuck requests turn the next caller away")
        withExtendedLifetime(server) {}
    }

    /// What a terminal's live view shows, on the Mac and in ncomputerd alike: its last screenful of plain text, a
    /// line rewritten by a carriage return showing as rewritten, and each line cut to the screen's width.
    func testATerminalShowsItsLastScreenfulOfText() {
        let output = (1...40).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n\u{1b}[32mprogress 10%\rprogress 90%\r\n" + String(repeating: "x", count: 200)
        let screen = TerminalSurface.screen(Data(output.utf8))
        XCTAssertEqual(screen.count, TerminalSurface.rows)
        XCTAssertEqual(screen.first, "line 9")
        XCTAssertEqual(screen[screen.count - 2], "progress 90%")
        XCTAssertEqual(screen.last, String(repeating: "x", count: TerminalSurface.columns))
    }
}
