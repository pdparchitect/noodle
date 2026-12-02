#if os(Linux) || os(Windows)
import CNoodleQUIC
import Foundation
import HubWire
@testable import HubLink
import XCTest

final class ExplicitBindingTests: XCTestCase {
    func testTheNativeBridgeRejectsInvalidAddressesBeforeLoadingMsquic() {
        var error = [CChar](repeating: 0, count: 256)
        for host in ["not-an-ip", "127.0.0.1:9999", "[::1]:9999"] {
            let listener = nq_listen_at("unused", "unused", host, 38415, 30, nq_callbacks(), &error, error.count)
            XCTAssertNil(listener)
            XCTAssertTrue(String(cString: error).contains("numeric IP"), host)
        }
    }
    func testTheTransportAcceptsNumericBindingsAndRefusesHostnames() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = try QUICListener.listen(certificates: directory)(LinkIdentity(), 0, { _ in false }, { _, _ in .response(Data()) })
        XCTAssertNoThrow(try listener.bind(to: "127.0.0.1"))
        XCTAssertNoThrow(try listener.bind(to: "::1"))
        XCTAssertThrowsError(try listener.bind(to: "localhost"))
        XCTAssertThrowsError(try listener.bind(to: "missing-interface"))
    }
}
#endif
