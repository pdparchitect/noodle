// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import ComputerBridge
import Foundation
import HubCompanions
import HubCore
import HubWire
import NoodleCore
import XCTest

/// The server's administrator hands people computers they did not make, as one added to Noodle Computer with
/// ncomputerctl: it is theirs on the Hub, and their bots can be given it; taken back, it is nobody's again.
@MainActor final class ComputerLendingTests: XCTestCase {
    private final class Provider: @unchecked Sendable {
        let lock = NSLock()
        var owners: [UUID: ComputerOwner?] = [:]
        var revoked: [UUID] = []
        let box = RemoteComputer(id: UUID(), name: "Build box", kind: "SSH", state: "Stopped", symbol: "server.rack")
        func answer(_ request: ComputerRequest) -> ComputerResponse {
            lock.withLock {
                var response = ComputerResponse()
                response.capabilities = ComputerCapabilities()
                switch request.operation {
                case .list:
                    var box = box
                    box.owner = owners[box.id] ?? nil
                    response.computers = [box]
                case .setOwner: owners[request.computerID!] = request.owner
                case .revoke: revoked.append(request.agentID!)
                default: break
                }
                return response
            }
        }
        var revokedBots: [UUID] { lock.withLock { revoked } }
    }

    func testAComputerIsLentToAPersonAndTakenBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lending-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada"), bob = try access.addUser(named: "Bob")
        let provider = Provider()
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: ToolAssignmentStore(),
                                     stagingRoot: { root }, call: { provider.answer($0) },
                                     openSurface: { _ in throw ComputerBridgeError("No live view here.") })

        var all = try await computers.everyComputer()
        XCTAssertEqual(all.map(\.computer.name), ["Build box"])
        XCTAssertNil(all.first?.owner, "Nobody's yet")
        XCTAssertTrue(computers.computers(for: ada).isEmpty)

        var changed: [UUID] = []
        computers.onChanged = { changed.append($0) }
        let lent = try await computers.lend("build box", to: ada)
        XCTAssertEqual(changed, [ada.id], "Ada's devices hear she has it")
        XCTAssertEqual(lent.id, provider.box.id)
        XCTAssertEqual(computers.computers(for: ada).map(\.id), [provider.box.id])
        XCTAssertEqual(provider.owners[provider.box.id]??.name, "Ada", "Noodle Computer lists it as Ada's")
        all = try await computers.everyComputer()
        XCTAssertEqual(all.first?.owner?.name, "Ada")

        let bot = UUID()
        access.setOwner(ada, ofBot: bot)
        try computers.assign([provider.box.id], to: bot, for: ada)
        do {
            _ = try await computers.lend("Build box", to: bob)
            XCTFail("Lent Ada's computer to Bob")
        } catch { XCTAssertEqual(error.localizedDescription, "Build box is Ada's. Take it back first, with noodlectl computer return.") }

        var told: [(bot: UUID, note: String)] = []
        computers.onNote = { told.append(($0, $1)) }
        changed = []
        _ = try await computers.takeBack("Build box")
        XCTAssertEqual(changed, [ada.id], "Ada's devices hear she no longer has it")
        XCTAssertEqual(told.map(\.bot), [bot], "Ada's bot is told it lost it")
        XCTAssertTrue(told.first?.note.contains("You no longer have the computer Build box") == true, "\(told)")
        XCTAssertTrue(computers.computers(for: ada).isEmpty)
        XCTAssertNil(provider.owners[provider.box.id] ?? nil, "Noodle Computer lists it as nobody's")
        XCTAssertTrue(computers.assigned(to: bot, for: ada).isEmpty, "Ada's bot no longer has it")
        do {
            _ = try await computers.lend("Lab", to: ada)
            XCTFail("Lent a computer that is not there")
        } catch { XCTAssertEqual(error.localizedDescription, "Noodle Computer has no computer named Lab.") }
    }

    /// A plan without computers, or a Hub with them turned off, keeps a person's computers for later and lends them to
    /// nobody meanwhile: their devices list none and can use none, and their bots lose them until they are back.
    func testComputersLeftOutAreKeptButNotLent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lending-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada")
        let provider = Provider(), assignments = ToolAssignmentStore()
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: assignments,
                                     stagingRoot: { root }, call: { provider.answer($0) },
                                     openSurface: { _ in throw ComputerBridgeError("No live view here.") })
        let box = provider.box.id
        _ = try await computers.lend("Build box", to: ada)
        let bot = UUID()
        access.setOwner(ada, ofBot: bot)
        try computers.assign([box], to: bot, for: ada)
        func granted() -> Set<String> { assignments.assignments(for: bot).ids("computer") }
        XCTAssertEqual(granted(), [box.uuidString])

        for (refuse, why) in [({ access.setOffers(.computers, false, in: access.plans[0]) }, "Your plan does not include computers."),
                              ({ access.setOffers(.computers, false) }, "This Noodle Hub doesn’t offer computers right now.")] {
            refuse()
            for _ in 0..<1000 where !granted().isEmpty { await Task.yield() }
            XCTAssertEqual(granted(), [], "\(why): her bot loses it")
            XCTAssertEqual(computers.assigned(to: bot, for: ada), [], why)
            XCTAssertEqual(computers.link(for: ada), [], "\(why): her devices list none")
            XCTAssertEqual(computers.computers(for: ada).map(\.id), [box], "\(why): still hers")
            for attempt in [{ _ = try await computers.files(LinkComputerFiles(computerID: box, path: "/"), for: ada) },
                            { _ = try await computers.templates(for: ada) },
                            { _ = try await computers.create(ComputerDraft(template: "ssh", name: "Lab", description: nil, symbol: "server.rack", colour: 0), for: ada) },
                            { try computers.assign([box], to: bot, for: ada) }] {
                do {
                    try await attempt()
                    XCTFail("\(why): she used a computer")
                } catch { XCTAssertEqual(error.localizedDescription, why) }
            }
            access.setOffers(.computers, true)
            access.setOffers(.computers, true, in: access.plans[0])
            for _ in 0..<1000 where granted().isEmpty { await Task.yield() }
            XCTAssertEqual(granted(), [box.uuidString], "\(why): her bot has it again")
            XCTAssertEqual(computers.link(for: ada).map(\.id), [box])
        }
        for _ in 0..<1000 where provider.revokedBots.count < 2 { await Task.yield() }
        XCTAssertEqual(provider.revokedBots, [bot, bot], "Its terminals on the computer end each time")
    }
}
#endif
