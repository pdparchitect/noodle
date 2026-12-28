// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin) || canImport(Glibc)
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

/// Who is at the other end of a local socket, as the kernel saw them connect: the check a provider and
/// its clients on one machine make of each other, as no claim in a message can be trusted. On Linux, also
/// how one hands the other a file it could not open itself.
public enum LocalPeer {
    /// The account at the other end of `fd`, or nil when the kernel does not say.
    public static func account(of fd: Int32) -> uid_t? {
        #if canImport(Glibc)
        var credentials = Credentials()
        var size = socklen_t(MemoryLayout<Credentials>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &credentials, &size) == 0 else { return nil }
        return credentials.uid
        #else
        var user = uid_t(), group = gid_t()
        guard getpeereid(fd, &user, &group) == 0 else { return nil }
        return user
        #endif
    }

    #if canImport(Glibc)
    /// Sends `packet` on `socket` with `file` attached to its first bytes, for a provider that runs as another
    /// account and cannot open the sender's files: how many bytes went, or nil when the connection failed.
    public static func send(_ packet: Data, on socket: Int32, attaching file: Int32) -> Int? {
        let space = MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.stride * 2
        var control = [UInt8](repeating: 0, count: space)
        var result = -1
        packet.withUnsafeBytes { bytes in
            control.withUnsafeMutableBytes { raw in
                let header = raw.baseAddress!.assumingMemoryBound(to: cmsghdr.self)
                header.pointee.cmsg_len = MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.size
                header.pointee.cmsg_level = SOL_SOCKET
                header.pointee.cmsg_type = Int32(SCM_RIGHTS)
                raw.storeBytes(of: file, toByteOffset: MemoryLayout<cmsghdr>.size, as: Int32.self)
                var vector = iovec(iov_base: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), iov_len: bytes.count)
                withUnsafeMutablePointer(to: &vector) { vector in
                    var message = msghdr()
                    message.msg_iov = vector
                    message.msg_iovlen = 1
                    message.msg_control = raw.baseAddress
                    message.msg_controllen = space
                    repeat { result = sendmsg(socket, &message, Int32(MSG_NOSIGNAL)) } while result < 0 && errno == EINTR
                }
            }
        }
        return result > 0 ? result : nil
    }

    /// Reads up to `count` bytes from `socket`, and the file attached to them, if any; files beyond the first are
    /// closed. Nil when the connection failed.
    public static func receive(_ count: Int, from socket: Int32) -> (Data, Int32?)? {
        let space = MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.stride * 4
        var control = [UInt8](repeating: 0, count: space)
        var data = Data(count: count)
        var file: Int32?
        var result = -1
        data.withUnsafeMutableBytes { bytes in
            control.withUnsafeMutableBytes { raw in
                var vector = iovec(iov_base: bytes.baseAddress, iov_len: count)
                withUnsafeMutablePointer(to: &vector) { vector in
                    var message = msghdr()
                    message.msg_iov = vector
                    message.msg_iovlen = 1
                    message.msg_control = raw.baseAddress
                    message.msg_controllen = space
                    repeat { result = recvmsg(socket, &message, Int32(MSG_CMSG_CLOEXEC)) } while result < 0 && errno == EINTR
                    guard result > 0, message.msg_controllen >= MemoryLayout<cmsghdr>.size else { return }
                    let header = raw.baseAddress!.assumingMemoryBound(to: cmsghdr.self).pointee
                    guard header.cmsg_level == SOL_SOCKET, header.cmsg_type == Int32(SCM_RIGHTS) else { return }
                    let files = (header.cmsg_len - MemoryLayout<cmsghdr>.size) / MemoryLayout<Int32>.size
                    for index in 0..<files {
                        let fd = raw.load(fromByteOffset: MemoryLayout<cmsghdr>.size + index * MemoryLayout<Int32>.size, as: Int32.self)
                        if file == nil { file = fd } else { close(fd) }
                    }
                }
            }
        }
        guard result > 0 else {
            if let file { close(file) }
            return nil
        }
        return (data.prefix(result), file)
    }
    #endif

    #if canImport(Glibc)
    /// Linux's `struct ucred`, which Glibc's module leaves out without `_GNU_SOURCE`.
    private struct Credentials {
        var pid: pid_t = 0
        var uid: uid_t = 0
        var gid: gid_t = 0
    }
    #endif
}
#endif
