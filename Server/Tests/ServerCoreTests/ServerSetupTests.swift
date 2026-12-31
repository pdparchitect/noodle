// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NoodleCore
@testable import ServerCore
import XCTest

/// `noodled setup`: it checks the machine, asks a few questions, writes the file and starts the server,
/// doing exactly what the README's manual route does.
final class ServerSetupTests: XCTestCase {
    func testSetupWritesExplicitBindingsWithRouterMappingOff() throws {
        for interface in ["127.0.0.1", "all", "192.168.1.20", "Ethernet 2"] {
            let yaml = ServerSetup.yaml(name: "Test", address: "hub.example.com:443", harnesses: [], interface: interface)
            let configuration = try ServerConfiguration(yaml: yaml)
            XCTAssertEqual(configuration.network.bindings.first?.interface, interface)
            XCTAssertEqual(configuration.network.bindings.first?.openRouterPort, false)
            XCTAssertEqual(configuration.network.addresses.first?.host, "hub.example.com")
            XCTAssertEqual(configuration.network.addresses.first?.port, 443)
        }
    }
    /// Answers given in order, and everything setup said, ran and wrote.
    private final class Machine: SetupConversation, SetupSystem, @unchecked Sendable {
        var answers: [String]
        var said: [String] = []
        var ran: [[String]] = []
        var programs: [String: String]
        var packages: Set<String>
        var users: Set<String> = []
        var sandbox: String?
        /// The package manager this machine has, by its program.
        var manager = "apt-get"

        init(answers: [String], programs: [String: String] = [:], packages: Set<String> = ["bubblewrap"]) {
            self.answers = answers
            self.programs = programs
            self.packages = packages
        }

        /// What each package manager installs with, without asking.
        static let installs = [["apt-get", "install", "-y"], ["dnf", "install", "-y"], ["zypper", "--non-interactive", "install"],
                               ["pacman", "-S", "--needed", "--noconfirm"]]

        func say(_ text: String) { said.append(text) }
        func ask(_ question: String, default value: String?) -> String {
            said.append(question)
            if question.hasPrefix("Which interface or IP") { return "all" }
            let answer = answers.isEmpty ? "" : answers.removeFirst()
            return answer.isEmpty ? value ?? "" : answer
        }
        func confirm(_ question: String, default value: Bool) -> Bool {
            let answer = ask(question, default: value ? "y" : "n")
            return answer.lowercased().hasPrefix("y")
        }

        func run(_ command: [String], interactive: Bool) -> Int32 {
            ran.append(command)
            if let install = Self.installs.first(where: { command.starts(with: $0) }) {
                packages.formUnion(command.dropFirst(install.count))
                if command.contains("npm") { programs["npm"] = "/usr/bin/npm" }
            }
            if command.first == "npm" {
                if command.contains("@anthropic-ai/claude-code") { programs["claude"] = "/usr/local/bin/claude" }
                if command.contains("@openai/codex") { programs["codex"] = "/usr/local/bin/codex" }
            }
            if command.first == "useradd", let name = command.last { users.insert(name) }
            return 0
        }
        func program(_ name: String) -> String? { name == manager ? "/usr/bin/\(name)" : programs[name] }
        /// Where noodled would find each harness itself, as the service: the system's folders.
        var found: [HarnessProvider: String] = [:]
        func noodledFinds(_ provider: HarnessProvider) -> String? { found[provider] }
        func isProgram(_ path: String) -> Bool { programs.values.contains(path) }
        func hasPackage(_ name: String) -> Bool { packages.contains(name) }
        func hasUser(_ name: String) -> Bool { users.contains(name) }
        func sandboxProblem() -> String? { sandbox }
        func hostName() -> String { "studio" }
        func waitForServer(_ socket: URL) -> Bool { true }
    }

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("setup-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func paths() -> SetupPaths {
        SetupPaths(configuration: root.appendingPathComponent("etc/noodled/noodled.yaml"),
                   service: root.appendingPathComponent("etc/systemd/system/noodled.service"),
                   installed: root.appendingPathComponent("usr/local/bin/noodled"),
                   running: root.appendingPathComponent("download/noodled"))
    }

    func testSetupInstallsTheStandaloneExecutable() throws {
        let machine = Machine(answers: ["", "n"], programs: ["codex": "/usr/local/bin/codex"], packages: ["bubblewrap"])
        machine.manager = "pacman"
        machine.users = ["noodled"]
        try FileManager.default.createDirectory(at: paths().configuration.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("name: Mine\nharnesses:\n  codex: /usr/local/bin/codex\n".utf8).write(to: paths().configuration)
        try ServerSetup(conversation: machine, system: machine, paths: paths()).run()
        XCTAssertTrue(machine.ran.contains(["install", "-m", "755", paths().running.path, paths().installed.path]))
        XCTAssertFalse(machine.ran.contains { $0.contains("libmsquic") || $0.contains("dpkg") })
    }

    /// Elsewhere than Ubuntu and Debian, setup installs what the distribution has with its own package manager.
    func testOtherDistributionsInstallWithTheirOwnPackageManager() throws {
        for (manager, install) in [("dnf", ["dnf", "install", "-y"]),
                                   ("zypper", ["zypper", "--non-interactive", "install"]),
                                   ("pacman", ["pacman", "-S", "--needed", "--noconfirm"])] {
            // Install bubblewrap, the name, the address, install Claude Code (with Node.js) but not Codex, the admin.
            let machine = Machine(answers: ["y", "", "", "y", "n", "Ada", "n"], packages: [])
            machine.manager = manager
            try FileManager.default.removeItem(at: root)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try ServerSetup(conversation: machine, system: machine, paths: paths(), now: Date(timeIntervalSince1970: 0)).run()
            XCTAssertTrue(machine.ran.contains(install + ["bubblewrap"]), "\(manager): \(machine.ran)")
            XCTAssertTrue(machine.ran.contains(install + ["nodejs", "npm"]), "\(manager): \(machine.ran)")
            XCTAssertFalse(machine.ran.contains { $0.first == "apt-get" }, "\(manager): \(machine.ran)")
            XCTAssertEqual(try ServerConfiguration(contentsOf: paths().configuration).harnesses.keys.sorted { $0.rawValue < $1.rawValue },
                           [.claudeCode], manager)
        }
    }

    /// noodlectl, which the download carries beside noodled, is installed beside it, for the admin to run.
    func testSetupInstallsNoodlectlBesideNoodled() throws {
        let download = paths().running.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: download, withIntermediateDirectories: true)
        try Data().write(to: download.appendingPathComponent("noodlectl"))
        let scripts = ["share/bash-completion/completions/noodlectl", "share/zsh/site-functions/_noodlectl",
                       "share/fish/vendor_completions.d/noodlectl.fish"]
        for script in scripts {
            let url = download.appendingPathComponent(script)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let machine = Machine(answers: ["y", "", "noodle.example.com", "y", "y", "Ada", "y", "y"], packages: [])
        try ServerSetup(conversation: machine, system: machine, paths: paths(), now: Date(timeIntervalSince1970: 0)).run()
        let installed = paths().installed.deletingLastPathComponent().appendingPathComponent("noodlectl")
        for script in scripts {
            let destination = root.appendingPathComponent("usr/local").appendingPathComponent(script)
            XCTAssertTrue(machine.ran.contains(["install", "-D", "-m", "644", download.appendingPathComponent(script).path, destination.path]))
        }
        XCTAssertTrue(machine.ran.contains(["install", "-m", "755", download.appendingPathComponent("noodlectl").path, installed.path]),
                      "\(machine.ran)")
    }

    func testAFreshMachineEndsWithARunningServerAndAnInvitation() throws {
        // Install bubblewrap, the name, the address, install both harnesses, the admin's name, and
        // sign in to each.
        let machine = Machine(answers: ["y", "", "noodle.example.com", "y", "y", "Ada", "y", "y"],
                              packages: [])
        // Where noodled finds Claude Code itself, the file leaves its path out, so noodled finds it again wherever it
        // goes; Codex is somewhere else, so the file names where.
        machine.found = [.claudeCode: "/usr/local/bin/claude"]
        try ServerSetup(conversation: machine, system: machine, paths: paths(), now: Date(timeIntervalSince1970: 0)).run()

        let text = try String(contentsOf: paths().configuration, encoding: .utf8)
        XCTAssertTrue(text.contains("  claude-code:\n"), text)
        XCTAssertTrue(text.contains("  codex: \"/usr/local/bin/codex\""), text)
        let configuration = try ServerConfiguration(contentsOf: paths().configuration, find: machine.noodledFinds(_:))
        XCTAssertEqual(configuration.name, "studio")
        XCTAssertEqual(configuration.network.addresses.first?.host, "noodle.example.com")
        XCTAssertEqual(configuration.harnesses, [.claudeCode: "/usr/local/bin/claude", .codex: "/usr/local/bin/codex"])
        XCTAssertFalse(try String(contentsOf: paths().configuration, encoding: .utf8).contains("users:"), "People are not in the file")
        XCTAssertEqual(configuration.problems(isProgram: { _ in true }), [])
        XCTAssertEqual(try String(contentsOf: paths().service, encoding: .utf8), ServerService.unit)

        let ran = machine.ran.map { $0.joined(separator: " ") }
        let expected = [
            "apt-get install -y bubblewrap",
            "apt-get install -y nodejs npm",
            "npm install -g @anthropic-ai/claude-code",
            "npm install -g @openai/codex",
            "useradd --system --no-create-home --shell /usr/sbin/nologin noodled",
            // The system service's own data folder, whoever runs setup.
            "install -d -m 700 -o noodled -g noodled /var/lib/noodled",
            "runuser -u noodled -- \(paths().installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path) harness login claude-code --config \(paths().configuration.path)",
            "runuser -u noodled -- \(paths().installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path) harness login codex --config \(paths().configuration.path)",
            "systemctl daemon-reload",
            "systemctl enable --now noodled",
            // The admin is added as noodlectl adds anyone, once the server runs.
            "runuser -u noodled -- \(paths().installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path) user add Ada --plan Everyone --admin --config \(paths().configuration.path)",
            "runuser -u noodled -- \(paths().installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path) user invite Ada --qr --config \(paths().configuration.path)",
        ]
        var remaining = ran[...]
        for step in expected {
            guard let found = remaining.firstIndex(where: { $0.hasPrefix(step) }) else {
                return XCTFail("\(step) did not run in order; ran:\n\(ran.joined(separator: "\n"))")
            }
            remaining = ran[(found + 1)...]
        }
        // noodled itself is put where the service runs it from.
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths().installed.path) || ran.contains { $0.hasPrefix("install -m 755") })
    }

    /// Setup does what it is asked and no more: nothing is installed without a yes.
    func testNothingIsInstalledWithoutAYes() throws {
        let machine = Machine(answers: ["n"], packages: [])
        XCTAssertThrowsError(try ServerSetup(conversation: machine, system: machine, paths: paths(), now: Date()).run()) {
            XCTAssertEqual($0.localizedDescription, "Noodle Server needs bubblewrap. Install it with: sudo apt-get install bubblewrap")
        }
        XCTAssertEqual(machine.ran, [])
    }

    func testAMachineThatCannotSandboxBotsIsToldWhy() throws {
        let machine = Machine(answers: [])
        machine.sandbox = "bubblewrap cannot make a sandbox for bots here."
        XCTAssertThrowsError(try ServerSetup(conversation: machine, system: machine, paths: paths(), now: Date()).run()) {
            XCTAssertEqual($0.localizedDescription, "bubblewrap cannot make a sandbox for bots here.")
        }
    }

    /// A server already set up keeps its file: setup only fills in what is missing and starts it. Its people are the
    /// server's already, so setup adds and invites nobody and says how.
    func testAnExistingFileIsKeptUnlessAskedToStartOver() throws {
        let file = paths().configuration
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mine = "name: Mine\nharnesses:\n  codex: /usr/local/bin/codex\n"
        try Data(mine.utf8).write(to: file)
        // Keep the file, and no sign-in now.
        let kept = Machine(answers: ["", "n"], programs: ["codex": "/usr/local/bin/codex"])
        kept.users = ["noodled"]
        try ServerSetup(conversation: kept, system: kept, paths: paths(), now: Date()).run()
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), mine)
        XCTAssertFalse(kept.ran.contains { $0.contains("invite") || $0.contains("user") }, "\(kept.ran)")
        XCTAssertTrue(kept.said.contains { $0.contains("noodlectl user add") }, "\(kept.said)")

        // Starting over moves the old file aside with the date, and writes a new one.
        // Start over, the name, no address, not Claude Code, the admin, and no sign-in now.
        let fresh = Machine(answers: ["start over", "", "", "n", "Ada", "n"], programs: ["codex": "/usr/local/bin/codex"])
        fresh.users = ["noodled"]
        let now = ISO8601DateFormatter().date(from: "2026-11-11T22:40:00Z")!
        try ServerSetup(conversation: fresh, system: fresh, paths: paths(), now: now).run()
        let aside = file.deletingLastPathComponent().appendingPathComponent("noodled.yaml.2026-11-11-2240")
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), mine)
        XCTAssertTrue(fresh.ran.contains { $0.joined(separator: " ").contains("user add Ada --plan Everyone --admin") }, "\(fresh.ran)")
    }

    func testServiceRequestsTheOptionalToolEncryptionKey() {
        XCTAssertTrue(ServerService.unit.contains("LoadCredential=noodle-tool-key\n"))
    }

    /// The service setup installs is the one the download carries.
    func testTheInstalledServiceIsTheShippedOne() throws {
        let shipped = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("noodled.service")
        XCTAssertEqual(try String(contentsOf: shipped, encoding: .utf8), ServerService.unit)
    }
}
