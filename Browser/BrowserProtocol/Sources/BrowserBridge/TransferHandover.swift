// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import Foundation
import Glibc
import SurfaceWire

/// A browser transfer's file handed over on its request's connection, as `TransferHandover` does it for every provider.
extension BrowserConnection {
    /// The client's staged file for `request`, open to send, when it is a transfer staged in `staging`.
    static func handover(for request: BrowserRequest, staging: URL?) throws -> Int32? {
        guard let staging, request.operation.isFileTransfer, let id = request.transferID else { return nil }
        let upload = request.operation == .upload
        guard let fd = TransferHandover.open(try BrowserTransferFiles.staging(root: staging, id: id, create: false), toProvider: upload) else {
            throw BrowserError(upload ? "Cannot open the staged upload." : "Cannot stage the transferred file.")
        }
        return fd
    }

    /// Answers `request` with `answer` once a client's `file` is in the provider's own folder `transfers`, and copies a
    /// download or screenshot back into it. A file that does not belong to a transfer here is closed unused.
    static func answer(_ request: BrowserRequest, file: Int32?, transfers: URL?,
                       _ answer: () async -> BrowserResponse) async -> BrowserResponse {
        guard let file else { return await answer() }
        defer { close(file) }
        guard let transfers, request.operation.isFileTransfer, let id = request.transferID else { return await answer() }
        do {
            let payload = try BrowserTransferFiles.staging(root: transfers, id: id, create: true)
            var (response, count) = try await TransferHandover.answer(
                file: file, payload: payload, toProvider: request.operation == .upload,
                limit: BrowserTransferFiles.limit, copy: { try BrowserTransferFiles.copy(source: $0, destination: $1) }, answered: { $0.error == nil }, answer)
            if let count, let expected = response.byteCount, expected != count { response = BrowserResponse(error: "The transferred file is incomplete.") }
            return response
        } catch { return BrowserResponse(error: error.localizedDescription) }
    }
}
#endif
