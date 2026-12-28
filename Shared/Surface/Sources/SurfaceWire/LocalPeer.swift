// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin) || canImport(Glibc)
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Who is at the other end of a local socket, as the kernel saw them connect: the check a provider and
/// its clients on one machine make of each other, as no claim in a message can be trusted.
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
    /// Linux's `struct ucred`, which Glibc's module leaves out without `_GNU_SOURCE`.
    private struct Credentials {
        var pid: pid_t = 0
        var uid: uid_t = 0
        var gid: gid_t = 0
    }
    #endif
}
#endif
