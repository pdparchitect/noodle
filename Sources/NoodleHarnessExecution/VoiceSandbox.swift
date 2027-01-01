// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(Linux)
import CLinuxSandbox
import Foundation

/// A single statically linked WebRTC peer. It needs the host network for ICE, but no
/// host filesystem, system directories, devices, /proc, login or bot environment.
public enum VoiceSandbox {
    public static func start(_ helper: URL, input: Pipe, output: Pipe) throws -> Process {
        var filter = [UInt8](repeating: 0, count: 4096)
        let size = noodle_bot_syscall_filter(&filter, filter.count)
        guard size > 0 else { throw CocoaError(.executableLoad) }

        // Pass the same filter as the bot sandbox without creating a file. The program
        // has no diagnostic stream. The shell passes fd 2 on as 9 and silences stderr.
        let rules = Pipe()
        try rules.fileHandleForWriting.write(contentsOf: Data(filter.prefix(size)))
        try rules.fileHandleForWriting.close()
        let process = Process()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = rules.fileHandleForReading
        process.environment = [:]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"exec /usr/bin/bwrap "$@" 9<&2 2>/dev/null"#, "sh",
                             "--seccomp", "9", "--unshare-all", "--unshare-user", "--disable-userns",
                             "--share-net", "--die-with-parent", "--new-session", "--cap-drop", "ALL",
                             "--clearenv", "--ro-bind", helper.path, "/peer", "--remount-ro", "/",
                             "--chdir", "/", "--", "/peer"]
        try process.run()
        return process
    }
}
#endif
