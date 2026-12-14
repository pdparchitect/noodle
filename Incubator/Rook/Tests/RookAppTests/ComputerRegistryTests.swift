import ComputerCore
import Foundation
import XCTest

final class ComputerRegistryTests: XCTestCase {
    func testBuiltInComputersUseRookHostname() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Support/container-registry.json"))
        XCTAssertEqual(try ContainerRegistry(data: data).hostname, "rook-computer")
    }
}
