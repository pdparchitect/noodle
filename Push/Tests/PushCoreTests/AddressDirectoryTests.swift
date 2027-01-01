// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Crypto
import Foundation
import PushCore
import PushWire
import XCTest

final class AddressDirectoryTests: XCTestCase {
    func testPublicationExpiryDeletionReplayAndCapacity() async throws {
        let directory = AddressDirectory(capacity: 1)
        let key = P256.Signing.PrivateKey()
        let now = Date(timeIntervalSince1970: 1000)
        let slot = key.publicKey.x963Representation
        let ask = try JSONEncoder().encode(PushAddressLookup(slot: slot))
        func write(_ offset: Int64, _ bytes: Data, signer: P256.Signing.PrivateKey) throws -> Data {
            try JSONEncoder().encode(PushAddress(issued: 1_000_000 + offset, blob: bytes, by: signer))
        }
        func expect(_ body: Data, _ code: Int, at date: Date) async {
            let answer = await directory.publish(body, address: "192.0.2.1", now: date)
            XCTAssertEqual(answer.status, code)
        }
        let first = try write(0, Data([17]), signer: key)
        await expect(first, 200, at: now)
        let answer = await directory.lookup(ask, address: "192.0.2.2", now: now)
        XCTAssertEqual(try JSONDecoder().decode(PushAddress.self, from: answer.body).blob, Data([17]))
        await expect(first, 409, at: now)
        try await expect(write(60_001, Data([1]), signer: key), 400, at: now)
        try await expect(write(1, Data(count: 4097), signer: key), 400, at: now)
        try await expect(write(1, Data(), signer: key), 200, at: now)
        await expect(first, 409, at: now)
        let missing = await directory.lookup(ask, address: "192.0.2.2", now: now)
        XCTAssertEqual(missing.status, 404)
        let second = P256.Signing.PrivateKey()
        try await expect(write(2, Data([1]), signer: second), 503, at: now)
        try await expect(write(3, Data([1]), signer: key), 200, at: now)
        let later = now.addingTimeInterval(601)
        let expired = await directory.lookup(ask, address: "192.0.2.2", now: later)
        XCTAssertEqual(expired.status, 404)
        await expect(first, 400, at: later)
        try await expect(write(601_000, Data([1]), signer: second), 200, at: later)
    }

    func testTrafficBudgetsAndChangedBlob() async throws {
        let now = Date(timeIntervalSince1970: 1000)
        let key = P256.Signing.PrivateKey()
        let directory = AddressDirectory()
        let slot = key.publicKey.x963Representation
        let ask = try JSONEncoder().encode(PushAddressLookup(slot: slot))
        for i in 0...12 {
            let record = try PushAddress(issued: 1_000_000 + Int64(i), blob: Data([1]), by: key)
            let bytes = try JSONEncoder().encode(record)
            let answer = await directory.publish(bytes, address: "192.0.2.1", now: now)
            XCTAssertEqual(answer.status, i == 12 ? 429 : 200)
            if i == 0 {
                var modified = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                modified["blob"] = "Ag=="
                let invalid = try await directory.publish(JSONSerialization.data(withJSONObject: modified), address: "192.0.2.1", now: now)
                XCTAssertEqual(invalid.status, 400)
            }
        }
        for i in 0...30 {
            let answer = await directory.lookup(ask, address: "192.0.2.2", now: now)
            XCTAssertEqual(answer.status, i == 30 ? 429 : 200)
        }
        for i in 0...120 {
            let answer = await directory.lookup(Data(), address: i == 120 ? "2001:db8::2" : "2001:db8::1", now: now)
            XCTAssertEqual(answer.status, i == 120 ? 429 : 400)
        }
    }
}
