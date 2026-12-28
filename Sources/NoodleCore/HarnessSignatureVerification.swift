// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if canImport(Security)
import Security
#endif
#if os(Windows)
import CWindowsTrust
#endif

/// Keep the vendor requirement enforced while preserving the reason a check failed.
enum HarnessSignatureVerification {
    static func verify(_ url: URL, requirement rule: String, signatureName: String) throws {
        try VerifiedExecutables.verify(url, requirement: rule) {
            if let unmet = unmet(url, requirement: rule) { throw failure(signatureName, stage: unmet.stage, status: unmet.status) }
        }
    }

    /// Where checking `url` against the code-signing `rule` stopped, with the system's status, or
    /// nil when it meets it. `strict` is the check for code shipped inside the app. Only macOS
    /// signs code this way, so elsewhere nothing meets a rule.
    static func unmet(_ url: URL, requirement rule: String, strict: Bool = false) -> (stage: String, status: Int32)? {
        #if canImport(Security)
        var code: SecStaticCode?
        let loadStatus = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard loadStatus == errSecSuccess, let code else { return ("loading the executable", loadStatus) }

        var requirement: SecRequirement?
        let requirementStatus = SecRequirementCreateWithString(rule as CFString, [], &requirement)
        guard requirementStatus == errSecSuccess, let requirement else { return ("preparing the signature requirement", requirementStatus) }

        let flags = SecCSFlags(rawValue: strict ? kSecCSStrictValidate : kSecCSCheckAllArchitectures)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        return status == errSecSuccess ? nil : ("checking the signature", status)
        #else
        return ("checking the signature", -1)
        #endif
    }

    /// Windows's own check of the file's Authenticode signature, its chain to a root Windows trusts and the
    /// certificates' revocation, then the signer pinned by name: its certificate's common name and organization are
    /// both exactly `publisher`. Each vendor's trust names its own publisher; nothing else chooses one.
    static func verifyAuthenticode(_ url: URL, publisher: String, signatureName: String) throws {
        try VerifiedExecutables.verify(url, requirement: "Authenticode: " + publisher) {
            if let unmet = unmetAuthenticode(url, publisher: publisher) {
                throw HarnessSetupError("\(signatureName) could not be verified: \(unmet)")
            }
        }
    }

    /// Why `url` is not signed by `publisher`, or nil when it is. Only Windows checks Authenticode. Tests leave out
    /// `checksRevocation`, which asks the certificates' issuers over the network.
    static func unmetAuthenticode(_ url: URL, publisher: String, checksRevocation: Bool = true) -> String? {
        #if os(Windows)
        let capacity = 256
        var name = [UInt16](repeating: 0, count: capacity), organization = [UInt16](repeating: 0, count: capacity)
        let path = url.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        let status = path.withCString(encodedAs: UTF16.self) { trust_verify($0, checksRevocation ? 1 : 0, &name, &organization, UInt32(capacity)) }
        guard status == 0 else {
            let code = String(format: "0x%08X", UInt32(bitPattern: status))
            switch UInt32(bitPattern: status) {
            case 0x800B0100: return "it is not signed (Windows error \(code))."
            case 0x80092010: return "its certificate was revoked (Windows error \(code))."
            default: return "Windows does not trust its signature (Windows error \(code))."
            }
        }
        func text(_ characters: [UInt16]) -> String { String(decoding: characters.prefix { $0 != 0 }, as: UTF16.self) }
        let signer = text(name), company = text(organization)
        // One full stop, after a publisher such as “GitHub, Inc.” too.
        guard signer == publisher, company == publisher else {
            return "it is signed by “\(signer)”, not \(publisher)" + (publisher.hasSuffix(".") ? "" : ".")
        }
        return nil
        #else
        return "only Windows checks Authenticode signatures."
        #endif
    }

    static func failure(_ signatureName: String, stage: String, status: Int32) -> HarnessSetupError {
        #if canImport(Security)
        let code = status == errSecSuccess ? errSecInternalComponent : status
        let detail = SecCopyErrorMessageString(code, nil).map { $0 as String } ?? "Unknown macOS security error"
        return HarnessSetupError("\(signatureName) could not be verified. macOS error \(code) while \(stage): \(detail)")
        #else
        return HarnessSetupError("\(signatureName) could not be verified: only macOS checks code signatures.")
        #endif
    }
}
