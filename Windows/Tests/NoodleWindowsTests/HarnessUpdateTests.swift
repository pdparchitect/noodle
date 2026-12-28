// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
import NoodleRuntime
import Testing
@testable import NoodleWindowsApp

/// Harness versions, Update and Choose Harnesses on this PC, as on the Mac. Nothing here runs a harness, an installer
/// or PowerShell: the update runs on a stand-in, and the runtimes are never started.
@MainActor
struct HarnessUpdateTests {
    private let claude = #"C:\Users\Ada\.local\bin\claude.exe"#

    /// A card's version line says where the harness is and its version, as the Mac's row does, with Update available and
    /// the newer release, or Update required, beside it; an up-to-date harness has neither and offers no Update.
    @Test func theVersionLineShowsTheMacsStates() {
        let installed = HarnessInstallation(provider: .claudeCode, executablePath: claude)
        #expect(HarnessCards.versionLine(.init(provider: .claudeCode, executablePath: nil), nil, refreshing: false) == nil)
        #expect(HarnessCards.versionLine(installed, nil, refreshing: false)
                == .init(text: "\(claude) · Version not checked yet", badge: nil, notes: []))
        // Found where Foundation spells it with forward slashes, it is still shown the Windows way.
        let found = HarnessInstallation(provider: .claudeCode, executablePath: claude.replacingOccurrences(of: "\\", with: "/"))
        #expect(HarnessCards.versionLine(found, nil, refreshing: false)?.text == "\(claude) · Version not checked yet")
        #expect(HarnessCards.versionLine(installed, .init(installedVersion: "2.1.0", latestVersion: "2.1.0"), refreshing: false)
                == .init(text: "\(claude) · 2.1.0", badge: nil, notes: []))
        #expect(HarnessCards.versionLine(installed, .init(installedVersion: "2.0.0", latestVersion: "2.1.0"), refreshing: false)
                == .init(text: "\(claude) · 2.0.0", badge: "Update available — 2.1.0", notes: []))
        let old = HarnessVersionReport(installedVersion: "1.0.0", latestVersion: "2.1.0", compatibilityIssue: "Missing --session-id.")
        #expect(HarnessCards.versionLine(installed, old, refreshing: false)
                == .init(text: "\(claude) · 1.0.0", badge: "Update required", notes: ["Missing --session-id."]))
        // A failed release check is said once the check is over, not while it runs again.
        let unchecked = HarnessVersionReport(installedVersion: "2.0.0", checkError: "Could not check the latest release.")
        #expect(HarnessCards.versionLine(installed, unchecked, refreshing: false)?.notes == ["Could not check the latest release."])
        #expect(HarnessCards.versionLine(installed, unchecked, refreshing: true)?.notes == [])
    }

    /// Update runs each vendor's own way for Windows: Claude Code updates itself, and Codex runs OpenAI's installer for
    /// Windows again. A harness not installed yet gets its installer.
    @Test func updateRunsEachVendorsWindowsCommand() {
        let codex = #"C:\Users\Ada\AppData\Local\Programs\OpenAI\Codex\bin\codex.exe"#
        #expect(HarnessVersionPolicy.updateGuide(for: .init(provider: .codex, executablePath: codex)).command
                == "irm https://chatgpt.com/codex/install.ps1 | iex")
        #expect(HarnessVersionPolicy.updateGuide(for: .init(provider: .claudeCode, executablePath: claude)).command == "claude update")
        #expect(LocalHarnessInstaller.command(.claudeCode, installedAt: claude) == "claude update")
        #expect(LocalHarnessInstaller.command(.codex, installedAt: codex) == "irm https://chatgpt.com/codex/install.ps1 | iex")
        #expect(LocalHarnessInstaller.command(.claudeCode, installedAt: nil) == "irm https://claude.ai/install.ps1 | iex")
        #expect(LocalHarnessInstaller.command(.codex, installedAt: nil) == "irm https://chatgpt.com/codex/install.ps1 | iex")
    }

    /// Updating a harness the person installed runs its update in PowerShell, with the harness's folder first on the PATH
    /// so its own command is found, and a failed update says what the command said.
    @Test func updateRunsTheCommandAndSaysWhyItFailed() async throws {
        var ran: [(program: URL, arguments: [String], environment: [String: String], command: String?)] = []
        var status: Int32 = 0
        let store = ManagedHarnessStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let installer = LocalHarnessInstaller(managed: ManagedHarnessInstaller(store: store), ownExecutable: { [claude] _ in claude },
                                              elevated: false) { program, arguments, environment, command in
            ran.append((program, arguments, environment, command))
            return (status, "Checking for updates\nupdate failed: disk full")
        }

        try await installer.installByVendor(.claudeCode) { _ in }

        let first = try #require(ran.first)
        #expect(first.program.lastPathComponent.lowercased() == "powershell.exe")
        #expect(first.command == "claude update")
        let path = first.environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
        #expect(path.hasPrefix(#"C:\Users\Ada\.local\bin;"#))
        #expect(first.environment.keys.filter { $0.uppercased() == "PATH" }.count == 1)

        status = 1
        do {
            try await installer.installByVendor(.claudeCode) { _ in }
            Issue.record("A failed update must say so.")
        } catch {
            #expect(error.localizedDescription == "Claude Code was not updated. Checking for updates update failed: disk full")
        }
    }

    /// Claude Code and Codex are on until the person turns one off in Choose Harnesses, and the choice is kept for the
    /// next launch, as the Mac keeps it. One turned off has no card and no place in New Bot.
    @Test func chosenHarnessesAreKept() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "HarnessUpdateTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? manager.removeItem(at: folder)
            defaults.removePersistentDomain(forName: suite)
        }
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        try Data("MZ".utf8).write(to: messenger)
        func runtime() throws -> LocalRuntime {
            try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                             credentialKey: { Data(repeating: 7, count: 32) }, defaults: defaults)
        }

        let first = try runtime()
        #expect(first.offeredHarnesses == [.codex, .claudeCode, .muse, .grokBuild])
        #expect(LocalRuntime.harnesses.map(\.provider) == [.codex, .claudeCode, .muse, .grokBuild, .antigravity, .copilot, .devin])
        first.coordinator.setHarness(.codex, on: false)
        first.coordinator.setHarness(.muse, on: false)
        first.coordinator.setHarness(.grokBuild, on: false)
        #expect(first.offeredHarnesses == [.claudeCode])

        let next = try runtime()
        #expect(!next.coordinator.harnesses.isOn(.codex))
        #expect(next.offeredHarnesses == [.claudeCode])
        // Copilot, Devin and Antigravity are off until the person turns them on, as on the Mac.
        next.coordinator.setHarness(.copilot, on: true)
        #expect(next.offeredHarnesses == [.claudeCode, .copilot])
        // A harness this PC cannot run yet stays off the cards even when turned on.
        next.coordinator.setHarness(.fx, on: true)
        #expect(next.offeredHarnesses == [.claudeCode, .copilot])
    }
}
