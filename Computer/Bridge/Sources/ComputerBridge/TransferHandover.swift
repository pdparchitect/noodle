// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import Foundation
import Glibc
import SurfaceWire

/// A computer transfer's file handed over on its request's connection, as `TransferHandover` does it for every provider.
extension ComputerConnection {
    /// The client's staged file for `request`, open to send, when it is a transfer staged in `staging`.
    static func handover(for request: ComputerRequest, staging: URL?) throws -> Int32? {
        guard let staging, request.operation.isFileTransfer, let id = request.transferID else { return nil }
        let upload = request.operation == .fileUpload
        guard let fd = TransferHandover.open(try ComputerTransferFiles.staging(root: staging, id: id, create: false), toProvider: upload) else {
            throw ComputerBridgeError(upload ? "Cannot open the staged upload." : "Cannot stage the download.")
        }
        return fd
    }

    /// Answers `request` with `answer` once a client's `file` is in the provider's own folder `transfers`, and copies a
    /// download back into it. A file that does not belong to a transfer here is closed unused.
    static func answer(_ request: ComputerRequest, file: Int32?, transfers: URL?,
                       _ answer: () async -> ComputerResponse) async -> ComputerResponse {
        guard let file else { return await answer() }
        defer { close(file) }
        guard let transfers, request.operation.isFileTransfer, let id = request.transferID else { return await answer() }
        do {
            let payload = try ComputerTransferFiles.staging(root: transfers, id: id, create: true)
            var (response, count) = try await TransferHandover.answer(
                file: file, payload: payload, toProvider: request.operation == .fileUpload,
                limit: ComputerTransferFiles.limit, copy: { try ComputerTransferFiles.copy(source: $0, destination: $1) }, answered: { $0.error == nil }, answer)
            if let count, let expected = response.byteCount, expected != count { response = ComputerResponse(error: "The downloaded file is incomplete.") }
            return response
        } catch { return ComputerResponse(error: error.localizedDescription) }
    }
}
#endif
