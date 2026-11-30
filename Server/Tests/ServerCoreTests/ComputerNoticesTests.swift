#if os(Linux)
import ComputerBridge
import Foundation
import HubCompanions
import HubCore
import NoodleCore
import XCTest

/// What Noodle Computer says of a computer reaches the bots it concerns: the one it names, or every bot the computer
/// is assigned to when it is for them all, as when it finished installing.
@MainActor final class ComputerNoticesTests: XCTestCase {
    func testANoticeForAComputersBotsWakesEachBotItIsAssignedTo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("notices-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = HubAccess(url: root.appendingPathComponent("access.json"))
        let ada = try access.addUser(named: "Ada")
        let computer = UUID(), alice = UUID(), bob = UUID(), elsewhere = UUID()
        let notices = NoticeBox()
        let computers = HubComputers(root: root, access: access, tools: ToolProviderRegistry(), assignments: ToolAssignmentStore(),
                                     stagingRoot: { root }, call: { request in
            var response = ComputerResponse()
            response.capabilities = ComputerCapabilities()
            switch request.operation {
            case .create: response.computers = [RemoteComputer(id: computer, name: "Build box", kind: "Windows", state: "Installing…", symbol: "pc")]
            case .idle: response.idle = notices.all
            default: break
            }
            return response
        }, openSurface: { _ in throw ComputerBridgeError("No live view here.") })
        _ = try await computers.create(ComputerDraft(template: "windows", name: "Build box", description: nil, symbol: "pc", colour: 0), for: ada)
        for bot in [alice, bob, elsewhere] { access.setOwner(ada, ofBot: bot) }
        try computers.assign([computer], to: alice, for: ada)
        try computers.assign([computer], to: bob, for: ada)

        notices.all = [ComputerIdleNotice(computerID: computer, agentID: nil, note: "Build box finished installing.", assigned: true),
                       ComputerIdleNotice(computerID: computer, agentID: bob, note: "Build box has been running unused.")]
        let woken = await computers.idleNotices()
        XCTAssertEqual(Set(woken.filter { $0.note == "Build box finished installing." }.compactMap(\.agentID)), [alice, bob])
        XCTAssertEqual(woken.filter { $0.note == "Build box has been running unused." }.compactMap(\.agentID), [bob])
    }
}

private final class NoticeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var notices: [ComputerIdleNotice] = []
    var all: [ComputerIdleNotice] {
        get { lock.withLock { notices } }
        set { lock.withLock { notices = newValue } }
    }
}
#endif
