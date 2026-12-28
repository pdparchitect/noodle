// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import HubWire
import SwiftASN1
import X509

/// The certificates the link carries keys in. Nothing checks their names or dates: peers are pinned
/// by key, as Noodle Hub on a Mac does.
public enum LinkCertificate {
    /// The self-signed TLS leaves and matching private keys in the same PEM order.
    public static func pem(for identity: LinkIdentity) throws -> (certificate: String, key: String) {
        let name = try DistinguishedName { CommonName("Noodle") }
        let now = Date()
        let certificate = try Certificate(
            version: .v3, serialNumber: Certificate.SerialNumber(),
            publicKey: Certificate.PublicKey(identity.privateKey.publicKey),
            notValidBefore: now.addingTimeInterval(-86_400), notValidAfter: now.addingTimeInterval(86_400 * 365 * 20),
            issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: Certificate.Extensions {}, issuerPrivateKey: Certificate.PrivateKey(identity.privateKey))
        // TODO: after about ten releases with native ML-DSA on all supported hosts, retire
        // the legacy TLS leaf and P-256 bootstrap together with LinkPeerTrust's unpinned fallback.
        // Offline peers that missed migration will need to pair again with a PQ trust anchor.
        let legacy = (try certificate.serializeAsPEM().pemString, identity.privateKey.pemRepresentation)
        guard let pq = try postQuantumPEM(for: identity, template: certificate) else { return legacy }
        return (legacy.0 + "\n" + pq.certificate, legacy.1 + "\n" + pq.key)
    }

    /// The stable pairing key carried by a supported TLS certificate.
    public static func key(of der: [UInt8]) -> LinkPublicKey? {
        peer(of: der)?.key
    }
}

/// A TLS certificate's stable pairing ID and its native authentication key.
/// P-256 signs the initial binding only; a persisted ML-DSA pin controls every later connection.
struct LinkCertificatePeer: Sendable {
    let key: LinkPublicKey
    let postQuantumKey: Data?
}

extension LinkCertificate {
    private static let mlDSA: ASN1ObjectIdentifier = [2, 16, 840, 1, 101, 3, 4, 3, 18]
    private static let bindingPrefix = "urn:noodle:tls-mldsa65-v1:"

    private static func bindingMessage(_ key: LinkPublicKey, _ pq: Data) -> Data {
        Data("Noodle TLS ML-DSA-65 identity v1\0".utf8) + key.x963 + pq
    }

    /// RFC 9881 ML-DSA certificate and PKCS#8 seed. Swift X509 currently has no ML-DSA public-key
    /// representation, so this small self-signed profile uses its shared ASN.1 serializer directly.
    /// Authentication remains TLS CertificateVerify, not an application-level challenge protocol.
    private static func postQuantumPEM(for identity: LinkIdentity, template: Certificate) throws -> (certificate: String, key: String)? {
        guard let signingKey = identity.postQuantumPrivateKey else { return nil }
        let pq = signingKey.publicKey.rawRepresentation
        let proof = try identity.privateKey.signature(for: bindingMessage(identity.publicKey, pq)).rawRepresentation
        let uri = bindingPrefix + (identity.publicKey.x963 + proof).base64EncodedString()
        let san = try SubjectAlternativeNames([.uniformResourceIdentifier(uri)]).makeCertificateExtension()
        // Reuse X509's encoding of the certificate name and validity interval.
        let fields = try children(DER.parse(template.tbsCertificateBytes))
        func algorithm(_ serializer: inout DER.Serializer) throws {
            try serializer.appendConstructedNode(identifier: .sequence) { try $0.serialize(mlDSA) }
        }
        var tbs = DER.Serializer()
        try tbs.appendConstructedNode(identifier: .sequence) { sequence in
            try sequence.serialize(2, explicitlyTaggedWithTagNumber: 0, tagClass: .contextSpecific)
            try sequence.serialize(UInt64.random(in: 1...UInt64.max))
            try algorithm(&sequence)
            try sequence.serialize(template.issuer)
            sequence.serialize(fields[4]) // validity
            try sequence.serialize(template.subject)
            try sequence.appendConstructedNode(identifier: .sequence) {
                try algorithm(&$0)
                try $0.serialize(ASN1BitString(bytes: Array(pq)[...]))
            }
            try sequence.appendConstructedNode(identifier: ASN1Identifier(tagWithNumber: 3, tagClass: .contextSpecific)) {
                try $0.appendConstructedNode(identifier: .sequence) {
                    try $0.serialize(san)
                }
            }
        }
        var certificate = DER.Serializer()
        try certificate.appendConstructedNode(identifier: .sequence) {
            $0.serializeRawBytes(tbs.serializedBytes)
            try algorithm(&$0)
            try $0.serialize(ASN1BitString(bytes: Array(try signingKey.signature(for: Data(tbs.serializedBytes)))[...]))
        }
        var privateKey = DER.Serializer()
        try privateKey.appendConstructedNode(identifier: .sequence) {
            try $0.serialize(0)
            try algorithm(&$0)
            var seed = DER.Serializer()
            try ASN1OctetString(contentBytes: Array(signingKey.seedRepresentation)[...]).serialize(
                into: &seed, withIdentifier: ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific))
            try $0.serialize(ASN1OctetString(contentBytes: seed.serializedBytes[...]))
        }
        return (PEMDocument(type: "CERTIFICATE", derBytes: certificate.serializedBytes).pemString,
                PEMDocument(type: "PRIVATE KEY", derBytes: privateKey.serializedBytes).pemString)
    }

    private static func children(_ node: ASN1Node) throws -> [ASN1Node] {
        guard case .constructed(let children) = node.content else { throw LinkError("Invalid authentication certificate.") }
        return Array(children)
    }

    static func peer(of der: [UInt8]) -> LinkCertificatePeer? {
        if let certificate = try? Certificate(derEncoded: der), let key = P256.Signing.PublicKey(certificate.publicKey) {
            return LinkCertificatePeer(key: LinkPublicKey(key), postQuantumKey: nil)
        }
        return try? postQuantumPeer(of: der)
    }

    private static func postQuantumPeer(of der: [UInt8]) throws -> LinkCertificatePeer {
        let certificate = try children(DER.parse(der))
        guard certificate.count == 3 else { throw LinkError("Invalid authentication certificate.") }
        let algorithm = try children(certificate[1])
        guard algorithm.count == 1, try ASN1ObjectIdentifier(derEncoded: algorithm[0]) == mlDSA else {
            throw LinkError("Unsupported authentication certificate.")
        }
        let tbs = try children(certificate[0])
        guard tbs.count == 8, tbs[0].identifier == ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific),
              tbs[7].identifier == ASN1Identifier(tagWithNumber: 3, tagClass: .contextSpecific) else {
            throw LinkError("Invalid authentication certificate.")
        }
        let spki = try children(tbs[6])
        guard spki.count == 2 else { throw LinkError("Invalid authentication certificate.") }
        let publicAlgorithm = try children(spki[0])
        guard publicAlgorithm.count == 1, try ASN1ObjectIdentifier(derEncoded: publicAlgorithm[0]) == mlDSA else {
            throw LinkError("Unsupported authentication key.")
        }
        let bits = try ASN1BitString(derEncoded: spki[1])
        guard bits.paddingBits == 0 else { throw LinkError("Invalid authentication key.") }
        let pq = Data(bits.bytes)
        _ = try MLDSA65.PublicKey(rawRepresentation: pq)
        let explicitExtensions = try children(tbs[7])
        guard explicitExtensions.count == 1 else { throw LinkError("Invalid authentication certificate.") }
        let extensions = try children(explicitExtensions[0])
        guard extensions.count == 1 else { throw LinkError("Invalid authentication certificate.") }
        let names = try SubjectAlternativeNames(Certificate.Extension(derEncoded: extensions[0]))
        guard names.count == 1, case .uniformResourceIdentifier(let uri) = names[0], uri.hasPrefix(bindingPrefix),
              let binding = Data(base64Encoded: String(uri.dropFirst(bindingPrefix.count))), binding.count == 129 else {
            throw LinkError("Invalid authentication key binding.")
        }
        let key = try LinkPublicKey(x963: binding.prefix(65))
        let p256 = try P256.Signing.PublicKey(x963Representation: key.x963)
        let proof = try P256.Signing.ECDSASignature(rawRepresentation: binding.suffix(64))
        guard p256.isValidSignature(proof, for: bindingMessage(key, pq)) else {
            throw LinkError("Invalid authentication key binding.")
        }
        return LinkCertificatePeer(key: key, postQuantumKey: pq)
    }
}
