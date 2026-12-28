// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Screens diagnostic material before it is written to a log. Prefer logging known metadata over passing a payload here.
public enum DiagnosticScrubber {
    private static let masked = "[redacted]"
    private static let maximumBytes = 32 * 1024
    private static let credentialKeys: Set<String> = [
        "authorization", "proxyauthorization", "cookie", "setcookie", "password", "passwd", "passphrase",
        "secret", "clientsecret", "token", "accesstoken", "refreshtoken", "idtoken", "sessiontoken",
        "apikey", "xapikey", "privatekey", "secretaccesskey", "accesskeyid", "xamzsecuritytoken", "credential", "credentials",
    ]
    private static let diagnosticIDKeys: Set<String> = ["connectionid", "correlationid", "requestid", "spanid", "traceid"]
    private static let tokens = try! NSRegularExpression(pattern: #"[A-Za-z0-9_+/-]+(?:\.[A-Za-z0-9_+/-]+)*={0,2}"#)
    private static let bearer = try! NSRegularExpression(pattern: #"(?i)\b(?:Bearer|Basic)\s+([A-Za-z0-9_+./=-]+)"#)

    /// Preserves JSON structure, masks credential fields regardless of entropy, and scrubs strings inside objects and arrays.
    /// Invalid or oversized input is omitted instead of being logged verbatim.
    public static func json(_ data: Data) -> Data? {
        guard data.count <= maximumBytes,
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return try? JSONSerialization.data(withJSONObject: scrub(object, depth: 0), options: [.fragmentsAllowed, .sortedKeys])
    }

    /// Masks only token-like spans in a message, preserving the surrounding text and canonical UUIDs.
    public static func text(_ text: String) -> String {
        guard text.utf8.count <= maximumBytes else { return masked }
        let clean = NSMutableString(string: text)
        for match in bearer.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            clean.replaceCharacters(in: match.range(at: 1), with: masked)
        }
        let remaining = clean as String
        for match in tokens.matches(in: remaining, range: NSRange(remaining.startIndex..., in: remaining)).reversed() {
            if looksLikeSecret(clean.substring(with: match.range)) {
                clean.replaceCharacters(in: match.range, with: masked)
            }
        }
        return clean as String
    }

    private static func scrub(_ value: Any, depth: Int) -> Any {
        guard depth < 32 else { return masked }
        switch value {
        case let fields as [String: Any]:
            var cleaned: [String: Any] = [:]
            for (key, value) in fields {
                let normalized = key.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
                if credentialKeys.contains(normalized) {
                    cleaned[text(key)] = masked
                } else if diagnosticIDKeys.contains(normalized), let id = value as? String, let verified = identifier(id) {
                    cleaned[text(key)] = verified
                } else {
                    cleaned[text(key)] = scrub(value, depth: depth + 1)
                }
            }
            return cleaned
        case let items as [Any]: return items.map { scrub($0, depth: depth + 1) }
        case let value as String: return text(value)
        default: return value
        }
    }

    /// A value from a known diagnostic ID field. Other text goes through the normal scrubber.
    public static func identifier(_ value: String) -> String? {
        if UUID(uuidString: value) != nil { return value }
        guard [16, 32].contains(value.utf8.count), value.utf8.allSatisfy(isHex) else { return nil }
        return value
    }

    private static func isHex(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    private static func looksLikeSecret(_ token: String) -> Bool {
        let bytes = Array(token.utf8)
        guard bytes.count >= 16, UUID(uuidString: token) == nil else { return false }
        let knownPrefix = ["ghp_", "github_pat_", "xoxb-", "xoxp-", "sk_live_", "sk-proj_", "AKIA", "ASIA", "eyJ"]
        if knownPrefix.contains(where: token.hasPrefix) { return true }
        let hasDigit = bytes.contains { (48...57).contains($0) }
        let hasUppercase = bytes.contains { (65...90).contains($0) }
        let hasLowercase = bytes.contains { (97...122).contains($0) }
        let hexadecimal = bytes.allSatisfy(isHex)
        guard (hasDigit && (hasUppercase || hasLowercase)) || (hasUppercase && hasLowercase) else { return false }
        let frequencies = Dictionary(grouping: bytes, by: { $0 }).values
        let entropy = frequencies.reduce(0.0) { total, group in
            let probability = Double(group.count) / Double(bytes.count)
            return total - probability * log2(probability)
        }
        return hexadecimal ? bytes.count >= 24 && entropy >= 3.5 : entropy >= 3.8
    }
}
