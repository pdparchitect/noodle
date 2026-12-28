// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import XCTest

/// View › Audit Log hides kinds of entry from every log, and offers each kind in the open log or already hidden.
final class AuditLogTests: XCTestCase {
    func testHiddenKindsAreKeptOnePerLineAndOfferedByTitle() {
        let hidden: Set<String> = ["approval", "entity removed"]
        XCTAssertEqual(AuditLog.hidden(AuditLog.stored(hidden)), hidden)
        XCTAssertEqual(AuditLog.hidden(""), [])
        XCTAssertEqual(AuditLog.kinds(in: ["status", "approval", "finding", "approval"], hidden: hidden),
                       ["approval", "entity removed", "finding", "status"])
        XCTAssertEqual(AuditLog.title("entity removed"), "Entity Removed")
        XCTAssertEqual(AuditLog.title("status"), "Status Changed")
    }
}
