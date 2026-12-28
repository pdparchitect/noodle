// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import WinSDK

/// The key this PC's tool sign-ins are encrypted with, kept under DPAPI for the person's Windows account, so only
/// they can unwrap it, on this PC. It is made once. A key that cannot be unwrapped is kept as it is and reported,
/// never replaced: a new one would lose every sign-in.
@MainActor enum ToolCredentialKey {
    static var file: URL { HubSource.folder.appendingPathComponent("ToolCredentials.key") }

    static func load() throws -> Data {
        let file = self.file
        if FileManager.default.fileExists(atPath: file.path) { return try unprotect(Data(contentsOf: file)) }
        var generator = SystemRandomNumberGenerator()
        let key = Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Written whole beside it and moved in, never over another: a launch that lost the race uses the key that won.
        let pending = file.deletingLastPathComponent().appendingPathComponent("ToolCredentials-\(UUID().uuidString).key")
        try protect(key).write(to: pending, options: .withoutOverwriting)
        do {
            try FileManager.default.moveItem(at: pending, to: file)
            return key
        } catch {
            try? FileManager.default.removeItem(at: pending)
            guard FileManager.default.fileExists(atPath: file.path) else { throw error }
            return try unprotect(Data(contentsOf: file))
        }
    }

    private static func protect(_ data: Data) throws -> Data {
        try transform(data, "Windows could not protect the key for tool sign-ins") { input, output in CryptProtectData(input, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), output) }
    }

    private static func unprotect(_ data: Data) throws -> Data {
        try transform(data, "Windows could not unlock the key for tool sign-ins. It was kept as it is") { input, output in CryptUnprotectData(input, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), output) }
    }

    private static func transform(_ data: Data, _ failure: String, _ call: (UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>) -> Bool) throws -> Data {
        var bytes = [UInt8](data)
        return try bytes.withUnsafeMutableBufferPointer { buffer in
            var input = DATA_BLOB(cbData: DWORD(buffer.count), pbData: buffer.baseAddress)
            var output = DATA_BLOB()
            guard call(&input, &output) else {
                throw ToolCredentialKeyError("\(failure) (error \(GetLastError())).")
            }
            defer { LocalFree(output.pbData) }
            return Data(bytes: output.pbData, count: Int(output.cbData))
        }
    }
}

struct ToolCredentialKeyError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
