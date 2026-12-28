// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// AWS Signature Version 4, which every AWS API but IAM Identity Center's asks of a request.
enum AWSSignature {
    static func sign(_ request: inout URLRequest, accessKeyID: String, secretAccessKey: String, sessionToken: String?,
                     region: String, service: String, date: Date = Date()) {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host else { return }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: "UTC")
        stamp.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let time = stamp.string(from: date), day = String(time.prefix(8))
        request.setValue(time, forHTTPHeaderField: "X-Amz-Date")
        if let sessionToken { request.setValue(sessionToken, forHTTPHeaderField: "X-Amz-Security-Token") }

        var headers = ["host": parts.port.map { "\(host):\($0)" } ?? host]
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            headers[name.lowercased()] = value.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        }
        let names = headers.keys.sorted()
        let signed = names.joined(separator: ";")
        // Services other than S3 encode the already encoded path once more.
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            .map { encode(String($0)) }.joined(separator: "/")
        let query = (parts.queryItems ?? []).map { (encode($0.name), encode($0.value ?? "")) }.sorted { $0 < $1 }
            .map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        let canonical = [request.httpMethod ?? "GET", path, query, names.map { "\($0):\(headers[$0]!)\n" }.joined(), signed,
                         hex(SHA256.hash(data: request.httpBody ?? Data()))].joined(separator: "\n")
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", time, scope, hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var key = SymmetricKey(data: Data("AWS4\(secretAccessKey)".utf8))
        for part in [day, region, service, "aws4_request"] { key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key))) }
        let signature = hex(HMAC<SHA256>.authenticationCode(for: Data(toSign.utf8), using: key))
        request.setValue("AWS4-HMAC-SHA256 Credential=\(accessKeyID)/\(scope), SignedHeaders=\(signed), Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
    }

    /// RFC 3986's unreserved characters stay; every other byte is percent-encoded.
    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")) ?? text
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// The models an AWS account can run on Bedrock in one region: those offered on demand or through a cross-region
/// inference profile, less any AWS reports as unauthorised, unentitled or not in the region. A model AWS gives
/// no answer about stays, since only calling it would tell.
struct BedrockCatalog: Sendable {
    let region: String
    let keys: AWSSSOClient.RoleKeys
    let transport: any RemoteTransport

    func models() async throws -> Set<String> {
        var onDemand = Set<String>()
        for model in try await get("foundation-models")["modelSummaries"] as? [[String: Any]] ?? [] {
            guard let id = model["modelId"] as? String,
                  (model["modelLifecycle"] as? [String: Any])?["status"] as? String ?? "ACTIVE" == "ACTIVE",
                  (model["inferenceTypesSupported"] as? [String])?.contains("ON_DEMAND") == true else { continue }
            onDemand.insert(id)
        }
        var profiles: [String: String] = [:]
        var next: String?
        repeat {
            let body = try await get("inference-profiles", query: [URLQueryItem(name: "maxResults", value: "1000"),
                                                                   URLQueryItem(name: "type", value: "SYSTEM_DEFINED")]
                                     + (next.map { [URLQueryItem(name: "nextToken", value: $0)] } ?? []))
            for profile in body["inferenceProfileSummaries"] as? [[String: Any]] ?? [] {
                guard let id = profile["inferenceProfileId"] as? String, profile["status"] as? String ?? "ACTIVE" == "ACTIVE",
                      let arn = (profile["models"] as? [[String: Any]])?.first?["modelArn"] as? String,
                      let base = arn.components(separatedBy: "foundation-model/").last, base != arn else { continue }
                profiles[id] = base
            }
            next = (body["nextToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        } while next != nil && profiles.count < 10_000
        let refused = await refused(onDemand.union(profiles.values))
        return onDemand.subtracting(refused).union(profiles.filter { !refused.contains($0.value) }.keys)
    }

    /// Asks about a few models at a time.
    private func refused(_ models: Set<String>) async -> Set<String> {
        await withTaskGroup(of: String?.self) { group in
            var pending = Array(models), refused = Set<String>()
            for _ in 0..<min(8, pending.count) {
                let model = pending.removeLast()
                group.addTask { await isRefused(model) ? model : nil }
            }
            for await result in group {
                if let result { refused.insert(result) }
                if let model = pending.popLast() { group.addTask { await isRefused(model) ? model : nil } }
            }
            return refused
        }
    }

    private func isRefused(_ model: String) async -> Bool {
        guard let body = try? await get("foundation-model-availability/" + AWSSignature.encode(model)) else { return false }
        return body["authorizationStatus"] as? String == "NOT_AUTHORIZED"
            || body["entitlementAvailability"] as? String == "NOT_AVAILABLE"
            || body["regionAvailability"] as? String == "NOT_AVAILABLE"
    }

    private func get(_ path: String, query: [URLQueryItem] = []) async throws -> [String: Any] {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "bedrock.\(region).amazonaws.com"
        parts.percentEncodedPath = "/" + path
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { throw HarnessSetupError("Amazon Bedrock’s region is not valid.") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        AWSSignature.sign(&request, accessKeyID: keys.accessKeyID, secretAccessKey: keys.secretAccessKey,
                          sessionToken: keys.sessionToken, region: region, service: "bedrock")
        let response = try await transport.send(request)
        var text = ""
        for try await line in response.lines { text += line + "\n"; if text.utf8.count > 8_388_608 { break } }
        guard (200..<300).contains(response.status) else {
            throw HarnessSetupError("Amazon Bedrock did not list its models (HTTP \(response.status)).")
        }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }
}
