// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

extension LinkNoodletUpload {
    /// Retrying starts at zero with a new ID. Only an acknowledged piece advances progress.
    @MainActor public static func send(_ data: Data, request: @MainActor (LinkRequest) async throws -> LinkResponse,
                                       progress: @MainActor (Double) -> Void) async throws {
        guard !data.isEmpty, data.count <= LinkNoodletUpload.maximumBytes else {
            throw LinkError("Send up to 48 MiB of files in one noodlet.")
        }
        let id = UUID()
        for offset in stride(from: 0, to: data.count, by: LinkProtocol.chunkSize) {
            try Task.checkCancellation()
            let end = min(offset + LinkProtocol.chunkSize, data.count)
            let piece = LinkNoodletUpload(id: id, offset: offset, total: data.count, data: data.subdata(in: (data.startIndex + offset)..<(data.startIndex + end)))
            guard case .done = try await request(.shareNoodlet(piece)) else { throw LinkError("The Hub didn’t confirm the upload.") }
            progress(Double(end) / Double(data.count))
        }
    }
}
