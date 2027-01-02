// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Testing
import WinSDK
@testable import NoodleWindowsApp

/// How Noodle sets WinSparkle up: never started without a public key it accepted, since WinSparkle would then install
/// unsigned updates; its own feed, not the Mac's; and the version it compares with the feed's.
@MainActor struct UpdaterTests {
    /// A WinSparkle that records what it was asked.
    final class Recorder {
        var calls: [String] = []
        var acceptsKey = true
        var automaticSetting = false

        var sparkle: WinSparkle {
            WinSparkle(
                setPublicKey: { self.calls.append("key \($0)"); return self.acceptsKey },
                setAppDetails: { self.calls.append("details \($0) \($1) \($2)") },
                setAppcastURL: { self.calls.append("feed \($0)") },
                setLanguage: { self.calls.append("language \($0)") },
                setRegistryPath: { self.calls.append("settings \($0)") },
                hasAutomaticChecksSetting: { _ in self.automaticSetting },
                setAutomaticChecks: { self.calls.append("automatic \($0)") },
                automaticChecks: { true },
                setCallbacks: { self.calls.append("callbacks") },
                initialize: { self.calls.append("init") },
                checkWithUI: { self.calls.append("check") },
                cleanup: { self.calls.append("cleanup") }
            )
        }
    }

    private let key = "pVEUrqi8vy8tfSvKJYwW5uUjpz4UAULWVsfkwKbhbjI="

    /// Its window comes forward for these words alone, not for the progress before them.
    @Test func onlyAFinishedDownloadIsReady() throws {
        let label = try #require(CreateWindowExW(0, "STATIC".wide, "Downloading…".wide, 0, 0, 0, 0, 0, nil, nil, nil, nil))
        defer { DestroyWindow(label) }
        #expect(!Updater.saysReady(label))
        SetWindowTextW(label, "Ready to install.".wide)
        #expect(Updater.saysReady(label))
    }

    @Test func withoutAPublicKeyWinSparkleNeverStarts() {
        let recorder = Recorder()
        #expect(throws: Updater.Refusal.noPublicKey) {
            try Updater.start(recorder.sparkle, feed: Updater.feed, publicKey: "", version: "0.113.0", settings: "Software\\Test")
        }
        #expect(recorder.calls.isEmpty, "Nothing is set, least of all a feed to check.")
    }

    @Test func aKeyWinSparkleRejectsLeavesItStopped() {
        let recorder = Recorder()
        recorder.acceptsKey = false
        #expect(throws: Updater.Refusal.publicKeyRejected) {
            try Updater.start(recorder.sparkle, feed: Updater.feed, publicKey: "not a key", version: "0.113.0", settings: "Software\\Test")
        }
        #expect(recorder.calls == ["key not a key"])
    }

    @Test func withAKeyItStartsLastAndChecksDailyWithoutAsking() throws {
        let recorder = Recorder()
        try Updater.start(recorder.sparkle, feed: Updater.feed, publicKey: key, version: "0.113.0", settings: "Software\\Test")
        #expect(recorder.calls == [
            "key \(key)", "details Noodle Noodle 0.113.0", "feed \(Updater.feed)", "language en", "settings Software\\Test",
            "automatic true", "callbacks", "init",
        ])
        // The person's own choice, once made, is kept.
        let again = Recorder()
        again.automaticSetting = true
        try Updater.start(again.sparkle, feed: Updater.feed, publicKey: key, version: "0.113.0", settings: "Software\\Test")
        #expect(!again.calls.contains("automatic true"))
    }

    /// Only an MSI runs, always with Noodle's own arguments, as the feed is not signed and its installerArguments are not
    /// used; Noodle opens again whatever msiexec returned, as a failed update leaves the version before, unless the
    /// program is gone.
    @Test func onlyAnMSIRunsWithFixedArgumentsThenNoodleOpensAgain() {
        let msiexec = "C:\\Windows\\System32\\msiexec.exe", program = "C:\\Users\\a&b\\AppData\\Local\\Programs\\Noodle\\NoodleWindows.exe"
        let file = "C:\\Users\\a&b\\AppData\\Local\\Temp\\Update-1\\Noodle-windows-arm64.msi"
        #expect(Updater.updateCommand(installer: file, msiexec: msiexec, program: program)
                == "/d /c start \"\" /wait \"\(msiexec)\" /i \"\(file)\" /passive /norestart & if exist \"\(program)\" start \"\" \"\(program)\" --after-update")
        #expect(Updater.updateCommand(installer: "C:\\Temp\\Noodle-windows-arm64.MSI", msiexec: msiexec, program: program) != nil)
        #expect(Updater.updateCommand(installer: "C:\\Temp\\setup.exe", msiexec: msiexec, program: program) == nil)
        #expect(Updater.updateCommand(installer: "C:\\Temp\\a\" TRANSFORMS=x.mst \".msi", msiexec: msiexec, program: program) == nil)
        #expect(Updater.updateCommand(installer: "C:\\Temp\\%PATH%.msi", msiexec: msiexec, program: program) == nil)
        #expect(Updater.updateCommand(installer: file, msiexec: msiexec, program: "C:\\%USERNAME%\\Noodle.exe") == nil)
    }

    /// The key Noodle ships with is an Ed25519 public key, so WinSparkle accepts it and updates are on.
    @Test func theShippedKeyIsAnEd25519PublicKey() throws {
        let key = try #require(Data(base64Encoded: Updater.publicKey))
        #expect(key.count == 32)
    }

    @Test func theFeedIsWindowsOwn() {
        #expect(Updater.feed.hasSuffix("/releases/latest/download/appcast-windows.xml"))
        #expect(Updater.feed.hasPrefix("https://"))
    }

    /// No DLL, or one that is not WinSparkle, gives no WinSparkle.
    @Test func onlyWinSparkleItselfLoads() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/WinSparkle.dll")
        #expect(WinSparkle.load(from: missing.withUnsafeFileSystemRepresentation { String(cString: $0!) }) == nil)
        let root = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
        #expect(WinSparkle.load(from: root + "\\System32\\kernel32.dll") == nil)
    }

    /// The folder WinSparkle loads from is the program's own, as Windows has it, with backslashes.
    @Test func theProgramsPathComesFromWindows() {
        let path = Updater.programPath
        #expect(path.lowercased().hasSuffix(".exe"))
        #expect(path.contains("\\") && !path.contains("/"))
        #expect(FileManager.default.fileExists(atPath: path))
    }

    /// WinSparkle asks from its own thread; the app quits through the quit it was given, Quit Noodle's, on the main actor.
    @Test(.timeLimit(.minutes(1))) func anUpdateQuitsThroughTheAppsQuit() async {
        let previous = Updater.shared.quit
        defer { Updater.shared.quit = previous }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Updater.shared.quit = {
                MainActor.preconditionIsolated()
                done.resume()
            }
            Thread.detachNewThread { Updater.shutdownRequested() }
        }
    }
}
