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
        var allowPush = false
        var allowAlerts = false
        var said: [String] = []
        var ran: [[String]] = []
        var programs: [String: String]
        var packages: Set<String>
        var users: Set<String> = []
        var sandbox: String?
        var needsProfile = false
        var loadStatus: Int32 = 0
        var probeStatus: Int32 = 78
        var failHelperCopy = false
        func shouldProbeInstalledSandbox(_ installed: URL) -> Bool { needsProfile }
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
            if question.hasPrefix("Wake sleeping phones") { return allowPush ? "y" : (value ?? "") }
            if question.hasPrefix("Alert sleeping phones") { return allowAlerts ? "y" : (value ?? "") }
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
            if failHelperCopy && command.first == "/usr/bin/install" && command.contains(where: { $0.hasSuffix("/webrtc-helper") }) {
                return 1
            }
            if command.last == "--probe-sandbox" { return probeStatus }
            if command.first == "/usr/sbin/apparmor_parser" { return loadStatus }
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
        /// What the service runs, and what setup installs.
        var runs: String?
        var installs = "Noodle Server 0.31.0 (release, commit b)"
        func runningServer() -> String? { runs == nil ? nil : "/proc/7/exe" }
        func version(of program: String) -> String? { program == "/proc/7/exe" ? runs : installs }
        func waitForServer(_ socket: URL) -> Bool { true }
    }

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("setup-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func paths() -> SetupPaths {
        var paths = SetupPaths(configuration: root.appendingPathComponent("etc/noodled/noodled.yaml"),
                   service: root.appendingPathComponent("etc/systemd/system/noodled.service"),
                   installed: root.appendingPathComponent("usr/local/bin/noodled"),
                   running: root.appendingPathComponent("download/noodled"))
        paths.profile = root.appendingPathComponent("noodled.apparmor")
        return paths
    }

    #if os(Linux)
    private func setupWithProfile(needed: Bool = true, status: Int32 = 0, probe: Int32 = 78) throws -> Machine {
        let machine = Machine(answers: [""], programs: [:])
        machine.needsProfile = needed
        machine.loadStatus = status
        machine.probeStatus = probe
        try FileManager.default.createDirectory(at: paths().configuration.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("name: Trial\n".utf8).write(to: paths().configuration)
        try ServerSetup(conversation: machine, system: machine, paths: paths()).run()
        return machine
    }

    /// Setup over a server that runs is how one updates it. Starting a service that runs does nothing, so the old version
    /// would go on: setup says so and asks, as a restart interrupts bots.
    func testAnUpdateRestartsTheServerOnlyForAnotherVersionAndWithAYes() throws {
        try FileManager.default.createDirectory(at: paths().configuration.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("name: Trial\n".utf8).write(to: paths().configuration)
        func update(from running: String?, answer: String = "") throws -> (ran: [String], said: String) {
            let machine = Machine(answers: ["", answer])
            machine.runs = running
            try ServerSetup(conversation: machine, system: machine, paths: paths()).run()
            return (machine.ran.map { $0.joined(separator: " ") }, machine.said.joined(separator: "\n"))
        }
        let restart = "systemctl restart noodled", start = "systemctl start noodled"

        var result = try update(from: "Noodle Server 0.30.0 (release, commit a)")
        XCTAssertTrue(result.said.contains("The server still runs Noodle Server 0.30.0. Noodle Server 0.31.0 is installed."), result.said)
        let installed = try XCTUnwrap(result.ran.lastIndex { $0.hasPrefix("install -m 755") && $0.hasSuffix(paths().installed.path) })
        let reloaded = try XCTUnwrap(result.ran.firstIndex(of: "systemctl daemon-reload")), restarted = try XCTUnwrap(result.ran.firstIndex(of: restart))
        XCTAssertLessThan(installed, reloaded)
        XCTAssertLessThan(reloaded, restarted, "Return says yes")
        XCTAssertTrue(result.said.contains("Noodle Server is running"))

        result = try update(from: "Noodle Server 0.30.0 (release, commit a)", answer: "n")
        XCTAssertFalse(result.ran.contains(restart))
        XCTAssertTrue(result.said.contains("until you run: sudo systemctl restart noodled"))
        XCTAssertFalse(result.said.contains("Noodle Server is running"))

        result = try update(from: "Noodle Server 0.31.0 (release, commit a)")
        XCTAssertTrue(result.said.contains("runs Noodle Server 0.31.0 (release, commit a)."), "Another build of it")
        XCTAssertTrue(result.ran.contains(restart))

        result = try update(from: "Noodle Server 0.31.0 (release, commit b)")
        XCTAssertFalse(result.said.contains("Restart it now?"))
        XCTAssertFalse(result.ran.contains(restart) || result.ran.contains(start), "It runs already")
        XCTAssertTrue(result.said.contains("Noodle Server is running"))

        result = try update(from: nil)
        XCTAssertFalse(result.said.contains("Restart it now?"))
        XCTAssertTrue(result.ran.contains(start))
    }

    func testSandboxProbeRunsFromRootAndUnexpectedStatusIsExplainedOnce() throws {
        let machine = try setupWithProfile(probe: 126)
        XCTAssertTrue(machine.ran.contains(["/usr/bin/env", "-C", "/", "/usr/sbin/runuser", "-u", "noodled", "--",
                                            paths().installed.path, "--probe-sandbox"]))
        XCTAssertEqual(machine.said.filter { $0.contains("probe exit 126") }.count, 1)
        XCTAssertTrue(machine.ran.contains(["systemctl", "start", "noodled"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths().profile.path))
        let working = try setupWithProfile(probe: 0)
        XCTAssertFalse(working.said.contains { $0.contains("probe exit") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths().profile.path))
    }

    func testOnlyTheShippedProfileIsAddedWhenTheDaemonNeedsIt() throws {
        let shipped = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("noodled.apparmor")
        let expected = try Data(contentsOf: shipped)
        let load = ["/usr/sbin/apparmor_parser", "-a", paths().profile.path]
        let working = try setupWithProfile(needed: false)
        XCTAssertFalse(working.ran.contains(load))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths().profile.path))
        let first = try setupWithProfile()
        XCTAssertEqual(try Data(contentsOf: paths().profile), expected)
        XCTAssertTrue(first.ran.contains(load))
        XCTAssertTrue(first.said.contains { $0.contains("Loaded the AppArmor profile") })
        let second = try setupWithProfile(status: 1)
        XCTAssertTrue(second.said.contains { $0.contains("Could not load") })
        XCTAssertTrue(second.ran.contains(["systemctl", "start", "noodled"]))
        XCTAssertEqual(try Data(contentsOf: paths().profile), expected)
    }

    func testSetupLeavesForeignFilesAndSymlinksAlone() throws {
        let profile = paths().profile
        let other = root.appendingPathComponent("other")
        let foreign = Data("local policy".utf8)
        try foreign.write(to: profile)
        for attempt in 0...2 {
            if attempt == 1 {
                try FileManager.default.moveItem(at: profile, to: other)
                try FileManager.default.createSymbolicLink(at: profile, withDestinationURL: other)
            } else if attempt == 2 {
                try FileManager.default.removeItem(at: other)
            }
            let machine = try setupWithProfile()
            XCTAssertFalse(machine.ran.contains { $0.first == "/usr/sbin/apparmor_parser" })
            XCTAssertTrue(machine.said.contains { $0.contains("Left ") })
            if attempt < 2 { XCTAssertEqual(try Data(contentsOf: profile), foreign) }
            if attempt > 0 { XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: profile.path), other.path) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
    }
    #endif

    #if os(Linux)
    private func callSetup(_ machine: Machine, includeHelper: Bool = true, includeNotice: Bool = true) throws {
        let download = paths().running.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: download, withIntermediateDirectories: true)
        try manager.createDirectory(at: paths().configuration.deletingLastPathComponent(), withIntermediateDirectories: true)
        if includeHelper { try Data("test helper".utf8).write(to: download.appendingPathComponent("webrtc-helper")) }
        if includeNotice { try Data("test notices".utf8).write(to: download.appendingPathComponent("webrtc-helper.NOTICE")) }
        try Data("name: Trial\n".utf8).write(to: paths().configuration)
        try ServerSetup(conversation: machine, system: machine, paths: paths()).run()
    }

    func testLinuxCallHelperStagesBothFilesAsRootBeforeUpgrading() throws {
        let machine = Machine(answers: ["", "yes"])
        try callSetup(machine)
        XCTAssertTrue(machine.ran.contains(["apt-get", "install", "-y", "libopus0"]))
        let copies = machine.ran.filter { $0.first == "/usr/bin/install" }
        let moves = machine.ran.filter { $0.first == "/usr/bin/mv" }
        XCTAssertEqual(copies.count, 2)
        XCTAssertEqual(moves.count, 2)
        let download = paths().running.deletingLastPathComponent()
        let bin = paths().installed.deletingLastPathComponent()
        for (name, mode) in [("webrtc-helper", "755"), ("webrtc-helper.NOTICE", "644")] {
            let source = download.appendingPathComponent(name).path
            let copy = try XCTUnwrap(copies.first { $0.contains(source) })
            let temporary = try XCTUnwrap(copy.last)
            XCTAssertEqual(copy, ["/usr/bin/install", "-T", "-o", "root", "-g", "root", "-m", mode, source, temporary])
            XCTAssertTrue(temporary.hasPrefix(bin.path + "/." + name + "."))
            XCTAssertTrue(moves.contains(["/usr/bin/mv", "-fT", temporary, bin.appendingPathComponent(name).path]))
        }
        let lastCopy = try XCTUnwrap(machine.ran.lastIndex { $0.first == "/usr/bin/install" })
        let firstMove = try XCTUnwrap(machine.ran.firstIndex { $0.first == "/usr/bin/mv" })
        let daemon = try XCTUnwrap(machine.ran.firstIndex { $0.contains(paths().running.path) })
        XCTAssertLessThan(lastCopy, firstMove)
        XCTAssertLessThan(firstMove, daemon)
    }

    func testIncompleteOrLinkedDownloadDoesNotReplaceInstalledBinaries() throws {
        let machine = Machine(answers: ["", ""])
        XCTAssertThrowsError(try callSetup(machine, includeHelper: false))
        let helper = paths().running.deletingLastPathComponent().appendingPathComponent("webrtc-helper")
        try FileManager.default.createSymbolicLink(at: helper, withDestinationURL: paths().configuration)
        XCTAssertThrowsError(try callSetup(machine, includeHelper: false))
        XCTAssertTrue(machine.ran.isEmpty)
    }

    func testStandaloneUpgradeCannotReuseAnOldHelper() throws {
        let machine = Machine(answers: [""])
        let bin = paths().installed.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let old = bin.appendingPathComponent("webrtc-helper")
        try Data("old".utf8).write(to: old)
        XCTAssertThrowsError(try callSetup(machine, includeHelper: false, includeNotice: false))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
        XCTAssertTrue(machine.ran.isEmpty)
    }

    func testFailedHelperCopyLeavesPreviousInstallAlone() throws {
        let machine = Machine(answers: [""], packages: ["bubblewrap", "libopus0"])
        machine.failHelperCopy = true
        XCTAssertThrowsError(try callSetup(machine))
        XCTAssertEqual(machine.ran.filter { $0.first == "/usr/bin/install" }.count, 2)
        XCTAssertFalse(machine.ran.contains { $0.first == "/usr/bin/mv" || $0.contains(paths().running.path) })
        XCTAssertFalse(machine.ran.contains { $0.first == "apt-get" })
    }

    func testDecliningOpusStillInstallsServer() throws {
        let machine = Machine(answers: ["", "n"])
        try callSetup(machine)
        XCTAssertFalse(machine.ran.contains { $0.first == "apt-get" })
        XCTAssertTrue(machine.said.contains { $0.contains("Calls are unavailable") })
        XCTAssertTrue(machine.ran.contains { $0.contains(paths().running.path) })
    }
    #endif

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

    func testSetupSavesCallPushOnlyWhenAccepted() throws {
        let machine = Machine(answers: ["y", "", "noodle.example.com", "y", "y", "Ada", "n", "n"], packages: [])
        machine.allowPush = true
        try ServerSetup(conversation: machine, system: machine, paths: paths(), now: Date(timeIntervalSince1970: 0)).run()
        #if os(Linux)
        XCTAssertTrue(try ServerConfiguration(contentsOf: paths().configuration).callPush)
        #else
        XCTAssertFalse(machine.said.contains { $0.hasPrefix("Wake sleeping phones") })
        XCTAssertFalse(try ServerConfiguration(contentsOf: paths().configuration).callPush)
        #endif
    }

    /// Alerts are off unless asked for, and then turned on in the running server.
    func testSetupTurnsAlertsOnOnlyWhenAsked() throws {
        for asked in [false, true] {
            let machine = Machine(answers: ["y", "", "noodle.example.com", "y", "y", "Ada", "y", "y"], packages: [])
            machine.allowAlerts = asked
            try ServerSetup(conversation: machine, system: machine, paths: paths(), now: Date(timeIntervalSince1970: 0)).run()
            let ran = machine.ran.map { $0.joined(separator: " ") }
            let start = try XCTUnwrap(ran.firstIndex { $0.contains("systemctl start noodled") })
            let alerts = ran.firstIndex { $0.contains("noodlectl alerts on") }
            XCTAssertEqual(alerts != nil, asked)
            if let alerts { XCTAssertGreaterThan(alerts, start) }
            try? FileManager.default.removeItem(at: paths().configuration)
        }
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
        XCTAssertFalse(configuration.callPush)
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
            "/usr/bin/env -C / /usr/sbin/runuser -u noodled -- \(paths().installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path) harness login claude-code --config \(paths().configuration.path)",
            "/usr/bin/env -C / /usr/sbin/runuser -u noodled -- \(paths().installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path) harness login codex --config \(paths().configuration.path)",
            "systemctl daemon-reload",
            "systemctl enable noodled",
            "systemctl start noodled",
            // The admin is added as noodlectl adds anyone, once the server runs.
            "/usr/bin/env -C / /usr/sbin/runuser -u noodled -- \(paths().installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path) user add Ada --plan Everyone --admin --config \(paths().configuration.path)",
            "/usr/bin/env -C / /usr/sbin/runuser -u noodled -- \(paths().installed.deletingLastPathComponent().appendingPathComponent("noodlectl").path) user invite Ada --qr --config \(paths().configuration.path)",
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
