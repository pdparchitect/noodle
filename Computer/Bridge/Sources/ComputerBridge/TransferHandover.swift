// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import Foundation
import Glibc

/// A file transfer's staged file handed from a client to the provider on the request's own connection, for Linux,
/// where the two may be separate accounts, each with a staging folder the other cannot open: noodled and ncomputerd
/// as system services. The client opens its staged file (the upload, or a new empty file for the download) and
/// sends it with the request; the provider puts a copy in its own folder under the same transfer, where it looks as
/// when both share one, and copies a download back once it is answered. On the Mac both apps share a folder.
enum TransferHandover {
    /// The client's staged file for `request`, open to send, when it is a transfer staged in `staging`.
    static func open(for request: ComputerRequest, staging: URL?) throws -> Int32? {
        guard let staging, request.operation.isFileTransfer, let id = request.transferID else { return nil }
        let payload = try ComputerTransferFiles.staging(root: staging, id: id, create: false)
        let upload = request.operation == .fileUpload
        let fd = upload ? Glibc.open(payload.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                        : Glibc.open(payload.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ComputerBridgeError(upload ? "Cannot open the staged upload." : "Cannot stage the download.") }
        return fd
    }

    /// Sends `packet` on `socket` with `file` attached to its first bytes.
    static func send(_ packet: Data, on socket: Int32, attaching file: Int32) throws -> Int {
        let space = MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.stride * 2
        var control = [UInt8](repeating: 0, count: space)
        var sent = 0
        try packet.withUnsafeBytes { bytes in
            try control.withUnsafeMutableBytes { raw in
                let header = raw.baseAddress!.assumingMemoryBound(to: cmsghdr.self)
                header.pointee.cmsg_len = MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.size
                header.pointee.cmsg_level = SOL_SOCKET
                header.pointee.cmsg_type = Int32(SCM_RIGHTS)
                raw.storeBytes(of: file, toByteOffset: MemoryLayout<cmsghdr>.size, as: Int32.self)
                var vector = iovec(iov_base: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), iov_len: bytes.count)
                try withUnsafeMutablePointer(to: &vector) { vector in
                    var message = msghdr()
                    message.msg_iov = vector
                    message.msg_iovlen = 1
                    message.msg_control = raw.baseAddress
                    message.msg_controllen = space
                    var result = -1
                    repeat { result = sendmsg(socket, &message, Int32(MSG_NOSIGNAL)) } while result < 0 && errno == EINTR
                    guard result > 0 else { throw ComputerBridgeError("Computer disconnected or timed out. Check its state before retrying.") }
                    sent = result
                }
            }
        }
        return sent
    }

    /// Reads up to `count` bytes from `socket`, and any file attached to them; files beyond the first are closed.
    static func receive(_ count: Int, from socket: Int32) throws -> (Data, Int32?) {
        let space = MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.stride * 4
        var control = [UInt8](repeating: 0, count: space)
        var data = Data(count: count)
        var file: Int32?
        let received = try data.withUnsafeMutableBytes { bytes in
            try control.withUnsafeMutableBytes { raw in
                var vector = iovec(iov_base: bytes.baseAddress, iov_len: count)
                return try withUnsafeMutablePointer(to: &vector) { vector in
                    var message = msghdr()
                    message.msg_iov = vector
                    message.msg_iovlen = 1
                    message.msg_control = raw.baseAddress
                    message.msg_controllen = space
                    var result = -1
                    repeat { result = recvmsg(socket, &message, Int32(MSG_CMSG_CLOEXEC)) } while result < 0 && errno == EINTR
                    guard result > 0 else { throw ComputerBridgeError("Computer disconnected or timed out. Check its state before retrying.") }
                    if message.msg_controllen >= MemoryLayout<cmsghdr>.size {
                        let header = raw.baseAddress!.assumingMemoryBound(to: cmsghdr.self).pointee
                        if header.cmsg_level == SOL_SOCKET, header.cmsg_type == Int32(SCM_RIGHTS) {
                            let files = (header.cmsg_len - MemoryLayout<cmsghdr>.size) / MemoryLayout<Int32>.size
                            for index in 0..<files {
                                let fd = raw.load(fromByteOffset: MemoryLayout<cmsghdr>.size + index * MemoryLayout<Int32>.size, as: Int32.self)
                                if file == nil { file = fd } else { close(fd) }
                            }
                        }
                    }
                    return result
                }
            }
        }
        return (data.prefix(received), file)
    }

    /// Answers `request` with `answer` once a client's `file` is in the provider's own folder `transfers`, and copies a
    /// download back into it. A file that does not belong to a transfer here is closed unused.
    static func answer(_ request: ComputerRequest, file: Int32?, transfers: URL?,
                       _ answer: () async -> ComputerResponse) async -> ComputerResponse {
        guard let file else { return await answer() }
        defer { close(file) }
        guard let transfers, request.operation.isFileTransfer, let id = request.transferID else { return await answer() }
        let payload: URL
        do {
            payload = try ComputerTransferFiles.staging(root: transfers, id: id, create: true)
        } catch { return ComputerResponse(error: error.localizedDescription) }
        defer { try? FileManager.default.removeItem(at: payload.deletingLastPathComponent()) }
        do {
            if request.operation == .fileUpload {
                let staged = Glibc.open(payload.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard staged >= 0 else { throw ComputerBridgeError("Cannot stage the upload.") }
                defer { close(staged) }
                try copy(file, to: staged)
            }
            var response = await answer()
            if request.operation == .fileDownload, response.error == nil {
                let staged = Glibc.open(payload.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard staged >= 0 else { throw ComputerBridgeError("The downloaded file is missing.") }
                defer { close(staged) }
                let count = try copy(staged, to: file)
                if let expected = response.byteCount, expected != count { response = ComputerResponse(error: "The downloaded file is incomplete.") }
            }
            return response
        } catch { return ComputerResponse(error: error.localizedDescription) }
    }

    /// A clone where the file system makes one, as btrfs and XFS do within themselves, else a whole copy.
    @discardableResult static func copy(_ source: Int32, to destination: Int32) throws -> Int64 {
        let size = try ComputerTransferFiles.size(source)
        // FICLONE, _IOW(0x94, 9, int): the same on every Linux architecture.
        if ioctl(destination, 0x4004_9409, source) == 0 { return size }
        _ = lseek(source, 0, SEEK_SET)
        return try ComputerTransferFiles.copy(source: source, destination: destination)
    }
}
#endif
