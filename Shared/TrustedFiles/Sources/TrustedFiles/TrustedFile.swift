// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

public struct TrustedFileError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
}

/// Whether a service may read its settings from a file: only when nobody but its own account and root can change the
/// file, or replace it through a folder on its way, as sshd's StrictModes asks. Otherwise another account, a person
/// or an agent, could point the service elsewhere or let itself in.
public enum TrustedFile {
    /// Throws, naming what to fix, when `url` (followed through any links) is not `service`'s own to trust.
    public static func check(_ url: URL, service: String) throws {
        #if os(Windows)
        return
        #else
        guard let resolved = realpath(url.path, nil) else { return }  // Not there: reading it says so.
        let path = String(cString: resolved)
        free(resolved)
        if let problem = problem(path) {
            throw TrustedFileError(message: "\(service) will not read \(url.path): other accounts can change it. "
                                   + "Make it writable only by its owner, as with chmod go-w.\(problem.isEmpty ? "" : " " + problem)")
        }
        var folder = (path as NSString).deletingLastPathComponent
        while true {
            if let problem = problem(folder, folder: true) {
                throw TrustedFileError(message: "\(service) will not read \(url.path): other accounts can replace it, through \(folder). "
                                       + "Make that folder writable only by its owner, as with chmod go-w.\(problem.isEmpty ? "" : " " + problem)")
            }
            guard folder != "/", !folder.isEmpty else { return }
            folder = (folder as NSString).deletingLastPathComponent
        }
        #endif
    }

    #if !os(Windows)
    /// Nil when only root or this account can change it; else an empty string, or what else to know.
    private static func problem(_ path: String, folder: Bool = false) -> String? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let me = geteuid()
        guard info.st_uid == 0 || info.st_uid == me else {
            return "It belongs to another account (\(info.st_uid)); it must be root's or this account's."
        }
        let groupWrites = info.st_mode & mode_t(S_IWGRP) != 0 && !isPrivateGroup(info.st_gid, of: info.st_uid)
        let othersWrite = info.st_mode & mode_t(S_IWOTH) != 0
        // In a sticky folder, as /tmp, others may add their own entries but never remove or rename ours.
        if folder, info.st_mode & mode_t(S_ISVTX) != 0 { return nil }
        return groupWrites || othersWrite ? "" : nil
    }

    /// Whether `group` is `owner`'s own: their primary group, with nobody else in it.
    static func isPrivateGroup(_ group: gid_t, of owner: uid_t) -> Bool {
        guard let account = getpwuid(owner), account.pointee.pw_gid == group, let entry = getgrgid(group) else { return false }
        guard let members = entry.pointee.gr_mem else { return true }
        var index = 0
        while let member = members[index] {
            if String(cString: member) != String(cString: account.pointee.pw_name) { return false }
            index += 1
        }
        return true
    }
    #endif
}
