// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
@testable import HubLink
import SwiftASN1
import X509
import XCTest

final class LinkCertificateTests: XCTestCase {
    /// The server's certificate carries its link key, which is what devices pin.
    func testACertificateCarriesTheIdentitysKey() throws {
        let identity = LinkIdentity(postQuantumPrivateKey: nil)
        let pem = try LinkCertificate.pem(for: identity)
        let certificate = try Certificate(pemEncoded: pem.certificate)
        XCTAssertEqual(LinkCertificate.key(of: try certificate.serializeAsPEM().derBytes), identity.publicKey)
        XCTAssertTrue(pem.key.hasPrefix("-----BEGIN PRIVATE KEY-----") || pem.key.hasPrefix("-----BEGIN EC PRIVATE KEY-----"))
    }

    func testMLDSACertificateBindsItsPublicKeyToThePairedIdentity() throws {
        let identity = LinkIdentity()
        let pem = try LinkCertificate.pem(for: identity)
        let leaf = try XCTUnwrap(PEMDocument.parseMultiple(pemString: pem.certificate).last)
        let pq = try XCTUnwrap(identity.postQuantumPrivateKey?.publicKey.rawRepresentation)
        XCTAssertEqual(LinkCertificate.peer(of: leaf.derBytes)?.key, identity.publicKey)
        XCTAssertEqual(LinkCertificate.peer(of: leaf.derBytes)?.postQuantumKey, pq)
        var changed = Data(leaf.derBytes)
        let range = try XCTUnwrap(changed.range(of: pq))
        changed[range.lowerBound] ^= 1
        XCTAssertNil(LinkCertificate.peer(of: Array(changed)))
    }

    func testAnExistingPairingAndItsPostQuantumPinSurviveRestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("device.key")
        let previous = LinkIdentity()
        try previous.privateKey.rawRepresentation.write(to: url)
        let device = try LinkIdentity.loadOrCreate(at: url)
        XCTAssertEqual(device.publicKey, previous.publicKey)
        let hub = LinkIdentity()
        let key = try XCTUnwrap(hub.postQuantumPrivateKey?.publicKey.rawRepresentation)
        XCTAssertTrue(device.peerTrust.allows(hub.publicKey, postQuantumKey: nil))
        try device.peerTrust.commit(hub.publicKey, postQuantumKey: key)
        let reloaded = try LinkIdentity.loadOrCreate(at: url)
        XCTAssertEqual(reloaded.postQuantumPrivateKey?.seedRepresentation, device.postQuantumPrivateKey?.seedRepresentation)
        XCTAssertTrue(reloaded.peerTrust.allows(hub.publicKey, postQuantumKey: key))
        XCTAssertFalse(reloaded.peerTrust.allows(hub.publicKey, postQuantumKey: nil))
        XCTAssertThrowsError(try reloaded.peerTrust.commit(hub.publicKey, postQuantumKey: previous.postQuantumPrivateKey?.publicKey.rawRepresentation))
        let pins = try FileManager.default.contentsOfDirectory(at: url.appendingPathExtension("trusted-peers"), includingPropertiesForKeys: nil)
        try Data([0]).write(to: try XCTUnwrap(pins.first))
        XCTAssertFalse(reloaded.peerTrust.allows(hub.publicKey, postQuantumKey: nil))
        XCTAssertThrowsError(try reloaded.peerTrust.commit(hub.publicKey, postQuantumKey: key))
    }

    func testInvitationCanRetryWithoutPinningAnEphemeralKey() throws {
        let trust = LinkPeerTrust()
        let invitation = LinkIdentity()
        trust.setTemporaryPeers([invitation.publicKey])
        try trust.commit(invitation.publicKey, postQuantumKey: invitation.postQuantumPrivateKey?.publicKey.rawRepresentation)
        XCTAssertTrue(trust.allows(invitation.publicKey, postQuantumKey: nil))
    }

    func testAnythingButACertificateHasNoKey() {
        XCTAssertNil(LinkCertificate.key(of: Array("not a certificate".utf8)))
        XCTAssertNil(LinkCertificate.key(of: []))
    }
}
