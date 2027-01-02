// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Crypto
import Foundation
import Logging
@testable import PushCore
import PushWire

/// Records pushes instead of sending them, and answers with `delivery`.
actor RecordingSender: VoIPSending {
    private(set) var pushes: [VoIPPush] = []
    var delivery: VoIPDelivery = .sent
    private(set) var widgets: [Data] = []

    func refreshWidgets(token: Data, environment: PushAPNsEnvironment) async -> VoIPDelivery {
        widgets.append(token)
        return delivery
    }

    func answer(_ delivery: VoIPDelivery) { self.delivery = delivery }

    private(set) var alerts: [AlertPush] = []

    func alert(_ push: AlertPush) async -> VoIPDelivery {
        alerts.append(push)
        return delivery
    }

    func send(_ push: VoIPPush) async -> VoIPDelivery {
        pushes.append(push)
        return delivery
    }
}

/// Keeps every log line, with its metadata, so tests can look for secrets in them.
final class LogRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var lines: [String] { lock.withLock { storage } }

    func append(_ line: String) { lock.withLock { storage.append(line) } }

    var logger: Logger {
        Logger(label: "test") { _ in RecordingHandler(recorder: self) }
    }
}

struct RecordingHandler: LogHandler {
    let recorder: LogRecorder
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .trace

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        let merged = metadata.merging(event.metadata ?? [:]) { $1 }
        recorder.append("\(event.message) \(merged.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
    }
}

/// A phone, a Hub and a Push service with a fixed clock.
struct Fixture {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let sealKey = SymmetricKey(size: .bits256)
    let phone = P256.Signing.PrivateKey()
    let hub = P256.Signing.PrivateKey()
    let token = Data((0..<32).map { UInt8(255 - $0) })
    /// The Hub's address as the Worker forwards it.
    let address = "198.51.100.23"
    let sender = RecordingSender()
    let logs = LogRecorder()
    let service: PushService

    init(limits: PushLimits = PushLimits()) {
        service = PushService(sealer: try! TokenSealer(key: sealKey), sender: sender, limits: limits, logger: logs.logger)
    }

    /// Push after a restart: the same seal key and phone, and nothing remembered.
    init(like other: Fixture) {
        service = PushService(sealer: try! TokenSealer(key: other.sealKey), sender: sender, logger: logs.logger)
    }

    /// The phone's note that it left the Hub, or with `until` 0 that it is back.
    func leave(_ hub: P256.Signing.PrivateKey? = nil, token: Data? = nil, until: Int64? = nil, at offset: Int64 = 0,
               by key: P256.Signing.PrivateKey? = nil) throws -> Data {
        try JSONEncoder().encode(PushRevocation.signed(
            sealed: sealed(token: token), hubKey: (hub ?? self.hub).publicKey.x963Representation,
            expiresAt: until ?? seconds + offset + 14 * 86_400, timestamp: seconds + offset, by: key ?? phone))
    }

    var seconds: Int64 { Int64(now.timeIntervalSince1970) }

    func sealed(token: Data? = nil, environment: PushAPNsEnvironment = .production,
                for key: P256.Signing.PrivateKey? = nil, issuedAt: Int64? = nil) throws -> Data {
        let deviceKey = (key ?? phone).publicKey.x963Representation
        return try TokenSealer(key: sealKey).seal(SealedDestination(
            token: token ?? self.token, environment: environment,
            deviceKeyHash: Data(SHA256.hash(data: deviceKey)), issuedAt: issuedAt ?? seconds))
    }

    func grant(sealed: Data? = nil, hub: P256.Signing.PrivateKey? = nil, expiresIn: Int64 = 14 * 86_400,
               by phone: P256.Signing.PrivateKey? = nil) throws -> CallGrant {
        try CallGrant.signed(sealed: sealed ?? self.sealed(), hubKey: (hub ?? self.hub).publicKey.x963Representation,
                             expiresAt: seconds + expiresIn, by: phone ?? self.phone)
    }

    func ring(_ grant: CallGrant? = nil, callID: UUID = UUID(), secondsLeft: Int = 45, skew: Int64 = 0,
              signer: P256.Signing.PrivateKey? = nil) throws -> Data {
        try JSONEncoder().encode(PushRingRequest.signed(
            grant: grant ?? self.grant(), callID: callID, secondsLeft: secondsLeft, timestamp: seconds + skew,
            blob: Data("encrypted caller".utf8), by: signer ?? hub))
    }

    /// A grant for alerts, for a token registered for them.
    func alertGrant(token: Data? = nil, hub: P256.Signing.PrivateKey? = nil, expiresIn: Int64 = 14 * 86_400) throws -> CallGrant {
        var destination = SealedDestination(token: token ?? self.token, environment: .production,
                                            deviceKeyHash: Data(SHA256.hash(data: phone.publicKey.x963Representation)), issuedAt: seconds)
        destination.alerts = true
        return try CallGrant.signed(sealed: TokenSealer(key: sealKey).seal(destination), hubKey: (hub ?? self.hub).publicKey.x963Representation,
                                    expiresAt: seconds + expiresIn, alerts: true, by: phone)
    }

    func alert(_ grant: CallGrant? = nil, id: UUID = UUID(), secondsLeft: Int = 86_400, collapse: Data = Data(repeating: 7, count: 32),
               at offset: Int64 = 0, signer: P256.Signing.PrivateKey? = nil) throws -> Data {
        try JSONEncoder().encode(PushAlertRequest.signed(
            grant: grant ?? alertGrant(), id: id, secondsLeft: secondsLeft, collapse: collapse, timestamp: seconds + offset,
            blob: Data("encrypted chat".utf8), by: signer ?? hub))
    }

    func result(_ response: PushHTTPResponse) throws -> PushRingResult {
        try JSONDecoder().decode(PushRingResult.self, from: response.body)
    }
}
