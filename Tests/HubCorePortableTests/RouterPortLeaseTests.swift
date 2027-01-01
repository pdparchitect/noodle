// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
@testable import HubCore
import XCTest

@MainActor final class RouterPortLeaseTests: XCTestCase {
    actor Mapper: RouterPortMapper {
        var failing = false
        var removed: [UInt16] = []
        func refuse() { failing = true }
        func map(port: UInt16) async throws -> RouterMapping {
            if failing { throw RouterMappingError("Fixture router unavailable") }
            return .init(endpoint: .init(host: "203.0.113.20", port: port), method: .natPMP, lifetime: 3600)
        }
        func renew(_ mapping: RouterMapping) async throws -> RouterMapping {
            if failing { throw RouterMappingError("Fixture router unavailable") }
            return mapping
        }
        func unmap(_ mapping: RouterMapping) async { removed.append(mapping.endpoint.port) }
    }
    func testLookupCapsTheNormalCheckButNeverLengthensAShorterLease() async throws {
        let lease = RouterPortLease(port: 38415, mapper: Mapper(), checks: .standard, changed: {})
        XCTAssertEqual(lease.delay(.seconds(180)), .seconds(180))
        lease.useAddressLookup(true)
        XCTAssertEqual(lease.delay(.seconds(180)), .seconds(30))
        XCTAssertEqual(lease.delay(.seconds(10)), .seconds(10))
        lease.useAddressLookup(false)
        XCTAssertEqual(lease.delay(.seconds(180)), .seconds(180))
    }
    func testTurningMappingOffStillClosesItsLastLeaseAfterAFailedRenewal() async throws {
        let mapper = Mapper()
        let lease = RouterPortLease(port: 38415, mapper: mapper, checks: .standard, changed: {})
        await lease.open()
        await mapper.refuse()
        await lease.refresh()
        guard case .failed = lease.state else { return XCTFail("Expected the fixture router's refusal") }
        await lease.close()?.value
        let removed = await mapper.removed
        XCTAssertEqual(removed, [38415])
    }
}
