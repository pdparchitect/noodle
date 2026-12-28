// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if os(Linux)
import Glibc
#endif

/// A program run in noodled's own terminal, such as a harness's sign-in, which talks to the person there.
public enum TerminalCommand {
    /// Runs `executable` until it ends, with the terminal, and returns its exit status; nil environment keeps noodled's.
    public static func run(_ executable: String, arguments: [String], environment: [String: String]? = nil) throws -> Int32 {
        #if os(Linux)
        // Foundation's Process gives the program a process group of its own, which the terminal stops
        // as soon as it reads or writes there, so it is started in noodled's group instead.
        func strings(_ values: [String]) -> [UnsafeMutablePointer<CChar>?] { values.map { strdup($0) } + [nil] }
        let argv = strings([executable] + arguments)
        let envp = strings((environment ?? ProcessInfo.processInfo.environment).map { "\($0.key)=\($0.value)" })
        defer { (argv + envp).forEach { free($0) } }

        // Signals noodled ignores or blocks are the program's own again, as Process does.
        var attributes = posix_spawnattr_t()
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        var pid = pid_t()
        let spawned = posix_spawn(&pid, executable, nil, &attributes, argv, envp)
        guard spawned == 0 else { throw CocoaError(.executableLoad, userInfo: [NSFilePathErrorKey: executable]) }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            guard errno == EINTR else { return -1 }
        }
        // An exit's own status, or a signal's number past 128 as shells report it.
        return status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        #else
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
        #endif
    }
}
