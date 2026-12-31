// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
#if os(Linux)
import Glibc
#elseif os(macOS)
import Darwin
#endif

/// Ask an installed program only for its version. Never pass the service's credentials
/// to a probe, or copy arbitrary program output into the journal.
public enum ProgramVersion {
    public static func read(_ program: URL, service: String) -> String? {
        start(program, service: service)?(.now() + 2)
    }

    /// Start each program before waiting for any. Collect answers in the original
    /// order, sharing a single timeout even when every program is unresponsive.
    public static func readAll(_ programs: [URL], service: String) -> [String?] {
        let deadline = DispatchTime.now() + 2
        let probes = programs.map { program in
            DispatchTime.now() < deadline ? start(program, service: service) : nil
        }
        return probes.map { $0?(deadline) }
    }

    private static func start(_ program: URL, service: String) -> ((DispatchTime) -> String?)? {
        let executable = program.resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              (try? TrustedFile.check(executable, service: service)) != nil else { return nil }

        let child = Process(), finished = DispatchSemaphore(value: 0)
        child.executableURL = executable
        child.arguments = ["--version"]
        child.environment = ProcessInfo.processInfo.environment.filter {
            ["PATH", "SYSTEMROOT", "WINDIR", "TEMP", "TMP"].contains($0.key.uppercased())
        }.merging(["DISABLE_AUTOUPDATER": "1", "OPENCODE_DISABLE_AUTOUPDATE": "true",
                    "AGY_CLI_DISABLE_AUTO_UPDATE": "true", "COPILOT_AUTO_UPDATE": "false",
                    "NO_COLOR": "1"]) { _, value in value }
        child.standardInput = FileHandle.nullDevice
        child.currentDirectoryURL = FileManager.default.temporaryDirectory
        // Some launchers leave children holding stdout. A regular file lets us read
        // the launcher's answer without waiting for an inherited pipe to close.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("version-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
        guard let output = try? FileHandle(forUpdating: file) else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        func cleanUp() {
            try? output.close()
            try? FileManager.default.removeItem(at: file)
        }
        child.standardOutput = output
        child.standardError = output
        child.terminationHandler = { _ in finished.signal() }
        guard (try? child.run()) != nil else {
            cleanUp()
            return nil
        }
        return { deadline in
            defer { cleanUp() }
            guard finished.wait(timeout: deadline) == .success else {
                #if os(Windows)
                child.terminate()
                #else
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                #endif
                return nil
            }
            guard child.terminationStatus == 0, (try? output.seek(toOffset: 0)) != nil,
                  let bytes = try? output.read(upToCount: 4096) else { return nil }
            return number(in: String(decoding: bytes, as: UTF8.self))
        }
    }

    static func number(in text: String) -> String? {
        guard let range = text.range(of: #"[0-9]{1,8}(\.[0-9]{1,8}){1,3}"#, options: .regularExpression) else { return nil }
        return String(text[range])
    }
}
