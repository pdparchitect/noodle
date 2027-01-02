// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import NoodleCore
@testable import ServerCore
import TrustedFiles
import XCTest

final class ServerConfigurationTests: XCTestCase {
    #if os(Linux)
    func testCallPushRequiresExplicitConsent() throws {
        XCTAssertFalse(try ServerConfiguration(yaml: "").callPush)
        XCTAssertFalse(try ServerConfiguration(yaml: "calls: {}").callPush)
        XCTAssertFalse(try ServerConfiguration(yaml: "calls:\n  push: false").callPush)
        XCTAssertTrue(try ServerConfiguration(yaml: "calls:\n  push: true").callPush)
        XCTAssertThrowsError(try ServerConfiguration(yaml: "calls:\n  push: sometimes"))
        XCTAssertThrowsError(try ServerConfiguration(yaml: "calls:\n  other: true"))
    }

    func testNoodletSharingRequiresOptIn() throws {
        XCTAssertFalse(try ServerConfiguration(yaml: "applets: {}").applets?.allowSharing ?? true)
        XCTAssertTrue(try ServerConfiguration(yaml: "applets:\n  allow-sharing: true").applets?.allowSharing == true)
        XCTAssertThrowsError(try ServerConfiguration(yaml: "applets:\n  allow-sharing: sometimes"))
    }
    #endif

    #if !os(Windows)
    func testHarnessVersionsShareOneTimeoutAndKeepProviderOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("versions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func tool(_ name: String, _ command: String) throws -> String {
            let file = directory.appendingPathComponent(name)
            try Data("#!/bin/sh\n[ \"$1\" = --version ] || exit 1\n\(command)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            return file.path
        }
        var configuration = try ServerConfiguration(yaml: "")
        configuration.harnesses = [
            .codex: try tool("codex", "sleep 1; echo version 1.2.3"),
            .claudeCode: try tool("claude", "exec sleep 10"),
            .openCode: try tool("opencode", "exec sleep 10"),
        ]
        let start = Date()
        let line = configuration.startupCapabilities(sandboxProblem: nil, groups: nil)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3.5)
        XCTAssertTrue(line.contains("claude-code unknown, codex 1.2.3, \(HarnessProvider.openCode.rawValue) unknown"), line)
    }
    #endif

    func testIncompletePlanLoginCannotSelectTheDefaultAccount() throws {
        for key in ["harnesses", "fallback"] {
            for entry in ["codex/", "/codex", "/"] {
                XCTAssertThrowsError(try ServerConfiguration(yaml: "plans:\n  Family:\n    \(key): ['\(entry)']")) {
                    XCTAssertTrue($0.localizedDescription.contains("plans.Family.\(key)"))
                }
            }
        }
    }

    private let example = """
    name: Home Server
    data: /srv/noodled
    network:
      bindings:
        - interface: all
          port: 39000
      addresses:
        - host: noodle.example.com
          port: 443
    harnesses:
      claude-code: /opt/claude/bin/claude
      codex: /usr/local/bin/codex
    plans:
      Family:
        harnesses: [claude-code, codex]
        models:
          claude-code: [sonnet, opus]
        tokens:
          limit: 2000000
          per: week
      Guests:
        harnesses: [codex]
        tokens:
          limit: 50000
          per: 2 days
    """

    func testAWholeFileReadsAsWritten() throws {
        let configuration = try ServerConfiguration(yaml: example)
        XCTAssertEqual(configuration.name, "Home Server")
        XCTAssertEqual(configuration.data, URL(fileURLWithPath: "/srv/noodled"))
        XCTAssertEqual(configuration.port, 39000)
        XCTAssertEqual(configuration.network.addresses, [LinkEndpoint(host: "noodle.example.com", port: 443)])
        XCTAssertEqual(configuration.harnesses, [.claudeCode: "/opt/claude/bin/claude", .codex: "/usr/local/bin/codex"])
        XCTAssertEqual(configuration.plans, [
            .init(name: "Family", harnesses: [.claudeCode, .codex], models: [.claudeCode: ["sonnet", "opus"]],
                  tokens: TokenLimit(tokens: 2_000_000, length: 1, unit: .weeks)),
            .init(name: "Guests", harnesses: [.codex], models: [:], tokens: TokenLimit(tokens: 50_000, length: 2, unit: .days)),
        ])
    }


    func testAlmostEverythingHasADefault() throws {
        let configuration = try ServerConfiguration(yaml: "")
        #if os(macOS)
        // On a Mac, with the account that runs it.
        let folder = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/Noodle Server"
        XCTAssertEqual(configuration.data.path, folder + "/Data")
        XCTAssertEqual(ServerConfiguration.defaultFile.path, folder + "/noodled.yaml")
        XCTAssertEqual(configuration.socket.path, folder + "/Data/noodled.sock")
        #elseif os(Windows)
        // On Windows too, with the account that runs it.
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LOCALAPPDATA"]!).appendingPathComponent("Noodle Server")
        XCTAssertEqual(configuration.data.standardizedFileURL.path, folder.appendingPathComponent("Data").standardizedFileURL.path)
        XCTAssertEqual(ServerConfiguration.defaultFile.path, folder.appendingPathComponent("noodled.yaml").path)
        #else
        // Where ncomputerd's would be for the same account: a person's own folders, or the system's for noodled.
        let places = ServicePlaces.current("noodled")
        XCTAssertEqual(configuration.data, places.data)
        XCTAssertEqual(ServerConfiguration.defaultFile, places.configuration)
        XCTAssertEqual(configuration.socket, places.socket)
        #endif
        XCTAssertEqual(configuration.port, 38_415)
        XCTAssertEqual(configuration.network, .localOnly)
        XCTAssertFalse(configuration.name.isEmpty)
        XCTAssertEqual(configuration.harnesses, [:])
        XCTAssertEqual(configuration.plans, [])
    }

    /// A plan may lend no harness. Checking asks about one that does not say so, and names settings it has no use for.
    func testAPlanCanLendNoHarness() throws {
        let configuration = try ServerConfiguration(yaml: """
        harnesses:
          codex: {}
        plans:
          Family: { harnesses: [codex], tokens: { limit: 2000000, per: week } }
          Guests: { harnesses: [] }
          Forgotten: {}
          Idle: { harnesses: [], tokens: { limit: 2000000, per: week } }
        """)
        XCTAssertEqual(configuration.plans.map(\.lendsHarness), [true, false, false, false])
        XCTAssertEqual(configuration.notices(), [
            "plans.Forgotten names no harnesses, so bots can't run here for the people on it. If that is what you want, write harnesses: [].",
            "plans.Idle: tokens does nothing on a plan that lends no harness.",
        ])
        XCTAssertFalse(configuration.problems().contains { $0.contains("plans.") })
    }

    /// Limits on what bots may use: all of them together, and each person on a plan. Neither unless the file says.
    func testLimitsAreForAllBotsAndForEachPersonOnAPlan() throws {
        let configuration = try ServerConfiguration(yaml: """
        limits:
          memory: 75%
          processes: 4096
        plans:
          Family:
            limits:
              memory: 8G
              processes: 512
          Guests:
            limits:
              memory: 512M
          Open: {}
        """)
        XCTAssertEqual(configuration.limits, ResourceLimits(memory: .share(75), processes: 4096))
        XCTAssertEqual(configuration.plans.map(\.limits), [
            ResourceLimits(memory: .bytes(8 << 30), processes: 512), ResourceLimits(memory: .bytes(512 << 20)), nil,
        ])
        let capabilities = configuration.startupCapabilities(sandboxProblem: "not available", groups: nil)
        XCTAssertTrue(capabilities.contains("unavailable"))
        XCTAssertTrue(capabilities.contains("4096 processes"))
        XCTAssertTrue(capabilities.contains("Family 8589934592 bytes, 512 processes"))
        XCTAssertTrue(configuration.limitsBots)
        let unlimited = try ServerConfiguration(yaml: "plans:\n  Family: {}\n")
        XCTAssertNil(unlimited.limits)
        XCTAssertFalse(unlimited.limitsBots)
        XCTAssertEqual(ResourceLimits.Memory.share(25).bytes(of: 16 << 30), 4 << 30)

        let mistakes: [(String, String)] = [
            ("limits:\n  memory: 0%\n", "limits.memory: expected a size such as 8G or 512M, or a share of the machine such as 50%."),
            ("limits:\n  memory: 101%\n", "limits.memory: expected a size such as 8G or 512M, or a share of the machine such as 50%."),
            ("limits:\n  memory: lots\n", "limits.memory: expected a size such as 8G or 512M, or a share of the machine such as 50%."),
            ("plans:\n  Family:\n    limits:\n      processes: 0\n", "plans.Family.limits.processes: expected a number above 0."),
            ("limits:\n  cpu: 2\n", "limits.cpu: noodled has no such setting."),
        ]
        for (yaml, message) in mistakes {
            XCTAssertThrowsError(try ServerConfiguration(yaml: yaml), yaml) { XCTAssertEqual($0.localizedDescription, message, yaml) }
        }
    }

    /// Bots doing nothing are woken every 30 minutes, as on a Mac, unless the file says otherwise or turns it off.
    /// A plan falls back, in order, to logins it lends when a bot's own runs out; one it does not lend is a problem.
    func testAPlanFallsBackOnlyToLoginsItLends() throws {
        let configuration = try ServerConfiguration(yaml: """
        harnesses:
          claude-code: /bin/sh
          codex: { path: /bin/sh, profiles: [Work] }
        plans:
          Family:
            harnesses: [claude-code, codex, codex/Work]
            fallback: [codex, codex/Work]
          Guests:
            harnesses: [codex/Work]
            fallback: [claude-code]
        """)
        XCTAssertEqual(configuration.plans.first { $0.name == "Family" }?.fallback,
                       [.init(provider: .codex, profile: nil), .init(provider: .codex, profile: "Work")])
        XCTAssertEqual(configuration.plans.first { $0.name == "Guests" }?.fallback, [.init(provider: .claudeCode, profile: nil)])
        XCTAssertEqual(configuration.problems(isProgram: { _ in true }),
                       ["plans.Guests.fallback: claude-code is not one the plan lends; add it to plans.Guests.harnesses first."])
        XCTAssertEqual(try ServerConfiguration(yaml: "plans:\n  Family:\n    harnesses: [codex]\n").plans.first?.fallback, [],
                       "No fallback unless the file says")
    }

    /// The socket noodlectl reaches the server through can be anywhere the file says, as ncomputerd's can, but no
    /// longer than a socket's path may be.
    func testTheSocketIsWhereTheFileSaysAndFits() throws {
        XCTAssertEqual(try ServerConfiguration(yaml: "socket: /run/noodle/noodled.sock\n").socket.path, "/run/noodle/noodled.sock")
        let long = "/tmp/" + String(repeating: "folder/", count: 20) + "noodled.sock"
        XCTAssertEqual(try ServerConfiguration(yaml: "socket: \(long)\n").problems(isProgram: { _ in true }),
                       ["socket: \(long) is too long for a socket; a socket's path has at most 107 characters."])
    }

    func testBotsReviewOldTasksEveryDayUnlessTheFileSays() throws {
        XCTAssertEqual(try ServerConfiguration(yaml: "").taskReview, 1)
        XCTAssertEqual(try ServerConfiguration(yaml: "task-review: 7\n").taskReview, 7)
        XCTAssertNil(try ServerConfiguration(yaml: "task-review: off\n").taskReview)
        for yaml in ["task-review: 0\n", "task-review: 31\n", "task-review: often\n", "task-review: on\n"] {
            XCTAssertThrowsError(try ServerConfiguration(yaml: yaml), yaml) {
                XCTAssertEqual($0.localizedDescription, "task-review: expected a number of days from 1 to 30, or off.", yaml)
            }
        }
    }

    func testHeartbeatsComeEveryThirtyMinutesUnlessTheFileSays() throws {
        XCTAssertEqual(try ServerConfiguration(yaml: "").heartbeat, 30)
        XCTAssertEqual(try ServerConfiguration(yaml: "heartbeat: 10\n").heartbeat, 10)
        XCTAssertNil(try ServerConfiguration(yaml: "heartbeat: off\n").heartbeat)
        XCTAssertNil(try ServerConfiguration(yaml: "heartbeat: false\n").heartbeat)
        for yaml in ["heartbeat: 0\n", "heartbeat: 1441\n", "heartbeat: often\n", "heartbeat: on\n"] {
            XCTAssertThrowsError(try ServerConfiguration(yaml: yaml), yaml) {
                XCTAssertEqual($0.localizedDescription, "heartbeat: expected a number of minutes from 1 to 1440, or off.", yaml)
            }
        }
    }

    /// A misspelt setting or a wrong kind of value is named with where it is, never left out quietly.
    func testMistakesInTheFileSayWhereTheyAre() {
        let cases: [(String, String)] = [
            ("plans:\n  Family:\n    harnessez: [codex]\n", "plans.Family.harnessez: noodled has no such setting."),
            ("network:\n  bindings:\n    - interface: all\n      port: lots\n", "network.bindings[0].port: expected a number from 1 to 65535."),
            ("network:\n  bindings:\n    - interface: all\n      port: 70000\n", "network.bindings[0].port: expected a number from 1 to 65535."),
            ("plans:\n  Family:\n    tokens:\n      limit: 10\n      per: fortnight\n",
             "plans.Family.tokens.per: expected a period such as week, 2 days or month."),
            ("plans:\n  Family:\n    tokens:\n      limit: 0\n      per: week\n", "plans.Family.tokens.limit: expected a number above 0."),
            ("harnesses:\n  claude-code: [a, b]\n", "harnesses.claude-code: expected the path to the harness."),
            ("name: [\n", "noodled.yaml is not valid YAML"),
        ]
        for (yaml, message) in cases {
            XCTAssertThrowsError(try ServerConfiguration(yaml: yaml), yaml) {
                XCTAssertTrue($0.localizedDescription.hasPrefix(message), "\($0.localizedDescription) — \(yaml)")
            }
        }
    }

    /// What reads fine can still not work here: each problem is listed, so one check finds them all.
    func testACheckListsEveryProblem() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Windows runs what is named as a program.
        #if os(Windows)
        let claude = root.appendingPathComponent("claude.exe"), notes = root.appendingPathComponent("notes.txt")
        #else
        let claude = root.appendingPathComponent("claude"), notes = root.appendingPathComponent("notes.txt")
        #endif
        #if os(Windows)
        // Windows also asks that it really is one.
        try FileManager.default.copyItem(atPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#) + #"\System32\whoami.exe"#,
                                         toPath: claude.path)
        #else
        FileManager.default.createFile(atPath: claude.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        #endif
        FileManager.default.createFile(atPath: notes.path, contents: Data(), attributes: [.posixPermissions: 0o644])
        let configuration = try ServerConfiguration(yaml: """
        harnesses:
          claude-code: \(claude.path)
          codex: \(notes.path)
          muse: /usr/bin/muse
        plans:
          Family:
            harnesses: [claude-code, opencode]
        """)
        XCTAssertEqual(configuration.problems(), [
            "harnesses.codex: \(notes.path) is not a program noodled can run.",
            "harnesses.muse: noodled runs only codex and claude-code for now.",
            "plans.Family.harnesses: opencode is not one of the harnesses this server has.",
        ])
        XCTAssertEqual(try ServerConfiguration(yaml: "harnesses:\n  claude-code: \(claude.path)\n").problems(), [])
    }

    /// A harness given without a path is found where noodled looks, each time it reads the file, so one installed again
    /// elsewhere, as by another installer, is still found; one found nowhere is a problem to fix.
    func testAHarnessWithoutAPathIsFoundWhereNoodledLooks() throws {
        let configuration = try ServerConfiguration(yaml: """
        harnesses:
          claude-code:
          codex:
            profiles: [Work]
        """, find: { $0 == .claudeCode ? "/usr/bin/claude" : nil })
        XCTAssertEqual(configuration.harnesses, [.claudeCode: "/usr/bin/claude", .codex: ""])
        XCTAssertEqual(configuration.profiles, [.codex: ["Work"]])
        XCTAssertEqual(configuration.problems(isProgram: { _ in true }), [
            "harnesses.codex: noodled finds no Codex where it looks; install it for the whole system, or give its path.",
        ])
    }

    #if os(Linux)
    /// On Linux noodled looks where installers put a harness with all it runs beside it, so a bot's sandbox can reach
    /// it: the account's own folders first, as on a Mac, then the system's, then its PATH.
    func testNoodledFindsHarnessesWhereLinuxInstallersPutThem() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        func install(_ path: String) throws -> String {
            let program = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: program.path, contents: Data(), attributes: [.posixPermissions: 0o755])
            return program.path
        }
        let claude = try install(".npm-global/bin/claude"), codex = try install(".bun/bin/codex")
        XCTAssertEqual(ServerConfiguration.find(.claudeCode, home: home, path: ""), claude)
        XCTAssertEqual(ServerConfiguration.find(.codex, home: home, path: ""), codex)

        let elsewhere = try install("elsewhere/claude")
        try FileManager.default.removeItem(atPath: claude)
        let system = ["/usr/local/bin/claude", "/usr/bin/claude"].first { FileManager.default.isExecutableFile(atPath: $0) }
        XCTAssertEqual(ServerConfiguration.find(.claudeCode, home: home, path: "/nonexistent:" + home.appendingPathComponent("elsewhere").path),
                       system ?? elsewhere)
    }
    #endif

    /// A harness may have profiles, each its own login; a plan lends a harness's own login, or a profile of it.
    func testHarnessesCanHaveProfilesThatPlansLend() throws {
        let configuration = try ServerConfiguration(yaml: """
        harnesses:
          claude-code:
            path: /opt/claude/bin/claude
            profiles: [Work, Family]
          codex: /usr/local/bin/codex
        plans:
          Family:
            harnesses: [claude-code/Family, codex]
            models:
              claude-code: [sonnet]
        """)
        XCTAssertEqual(configuration.harnesses, [.claudeCode: "/opt/claude/bin/claude", .codex: "/usr/local/bin/codex"])
        XCTAssertEqual(configuration.profiles, [.claudeCode: ["Work", "Family"]])
        let plan = try XCTUnwrap(configuration.plans.first)
        XCTAssertEqual(plan.harnesses, [.codex])
        XCTAssertEqual(plan.profiles, [.claudeCode: ["Family"]])
        XCTAssertEqual(plan.models, [.claudeCode: ["sonnet"]])
    }

    func testAProfileAPlanLendsMustBeInTheFile() throws {
        let configuration = try ServerConfiguration(yaml: """
        harnesses:
          claude-code:
            path: /opt/claude/bin/claude
            profiles: [Work]
        plans:
          Family:
            harnesses: [claude-code/Home, codex/Work]
        """)
        XCTAssertEqual(configuration.problems(isProgram: { _ in true }), [
            "plans.Family.harnesses: claude-code/Home is not one of the profiles in harnesses.claude-code.",
            "plans.Family.harnesses: codex is not one of the harnesses this server has.",
        ])
        XCTAssertThrowsError(try ServerConfiguration(yaml: "harnesses:\n  codex:\n    pth: /bin/codex\n")) { error in
            XCTAssertEqual(error.localizedDescription, "harnesses.codex.pth: noodled has no such setting.")
        }
    }

    /// A plan says how many computers each person on it keeps and which kinds they make.
    func testAPlanSaysHowManyComputersAndWhichKinds() throws {
        let configuration = try ServerConfiguration(yaml: """
        plans:
          Family:
            computers:
              limit: 2
              types: [windows, shell]
          Guests: {}
        """)
        XCTAssertEqual(configuration.plans.first { $0.name == "Family" }?.computers,
                       ServerConfiguration.ComputerAllowance(limit: 2, types: ["windows", "shell"]))
        XCTAssertNil(configuration.plans.first { $0.name == "Guests" }?.computers)
        XCTAssertThrowsError(try ServerConfiguration(yaml: "plans:\n  Family:\n    computers:\n      limit: 0\n")) {
            XCTAssertEqual($0.localizedDescription, "plans.Family.computers.limit: expected a number above 0.")
        }
        XCTAssertThrowsError(try ServerConfiguration(yaml: "plans:\n  Family:\n    computers:\n      kinds: [shell]\n")) {
            XCTAssertEqual($0.localizedDescription, "plans.Family.computers.kinds: noodled has no such setting.")
        }
    }

    /// Computers come from Noodle Computer on the same machine, ncomputerd, once the file asks for them.
    func testComputersComeFromNoodleComputerOnceTheFileAsks() throws {
        XCTAssertNil(try ServerConfiguration(yaml: "name: Box\n").computers)
        let defaults = try XCTUnwrap(try ServerConfiguration(yaml: "computers: {}\n").computers)
        XCTAssertEqual(defaults.socket, URL(fileURLWithPath: "/run/ncomputerd/ncomputerd.sock"))
        XCTAssertEqual(defaults.account, "ncomputerd")
        XCTAssertEqual(try ServerConfiguration(yaml: "computers:\n").computers, defaults)
        XCTAssertEqual(try ServerConfiguration(yaml: """
        computers:
          socket: /run/other/c.sock
          account: computers
        """).computers, ServerConfiguration.Computers(socket: URL(fileURLWithPath: "/run/other/c.sock"), account: "computers"))
        // Files pass to ncomputerd on each transfer's connection, so there is no folder for the two to share.
        XCTAssertThrowsError(try ServerConfiguration(yaml: "computers:\n  transfers: /srv/transfers\n")) {
            XCTAssertEqual($0.localizedDescription, "computers.transfers: noodled has no such setting.")
        }
    }

    /// The server and each plan say whether people may run noodlets here, and a plan cannot allow what the server refuses.
    func testWhoMayRunNoodletsOnTheServer() throws {
        let defaults = try ServerConfiguration(yaml: "applets: {}\nplans:\n  Family: {}\n")
        XCTAssertEqual(defaults.applets?.runsOnHub, true)
        XCTAssertNil(defaults.plans.first?.applets?.runsOnHub)
        let refused = try ServerConfiguration(yaml: """
        applets:
          run-on-hub: false
        plans:
          Family:
            applets:
              run-on-hub: true
          Guests:
            applets:
              run-on-hub: false
        """)
        XCTAssertEqual(refused.applets?.runsOnHub, false)
        XCTAssertEqual(refused.plans.map { $0.applets?.runsOnHub }, [true, false])
        XCTAssertEqual(refused.problems().filter { $0.contains("run-on-hub") },
                       ["plans.Family.applets.run-on-hub: the server refuses it for everyone in applets.run-on-hub, which a plan can only narrow."])
        XCTAssertThrowsError(try ServerConfiguration(yaml: "applets:\n  run-on-hub: perhaps\n")) {
            XCTAssertEqual($0.localizedDescription, "applets.run-on-hub: expected true or false.")
        }
    }

    /// Computers and noodlets each turn off with one line, for the server or a plan, keeping the rest of their settings;
    /// a plan cannot turn on what the server turned off.
    func testBrowsersComeFromNbrowserdWithALimitPerPlan() throws {
        let defaults = try ServerConfiguration(yaml: "browsers: {}\n")
        XCTAssertEqual(defaults.browsers?.socket.path, "/run/nbrowserd/nbrowserd.sock")
        XCTAssertEqual(defaults.browsers?.account, "nbrowserd")
        XCTAssertNil(try ServerConfiguration(yaml: "name: Home\n").browsers, "No browsers unless the file asks for them")
        let set = try ServerConfiguration(yaml: """
        browsers:
          socket: /run/b.sock
          account: browser
        plans:
          Guests:
            browsers:
              limit: 2
        """)
        XCTAssertEqual(set.browsers?.socket.path, "/run/b.sock")
        XCTAssertEqual(set.browsers?.account, "browser")
        XCTAssertEqual(set.plans.first?.browsers?.limit, 2)
        XCTAssertThrowsError(try ServerConfiguration(yaml: "plans:\n  Guests:\n    browsers:\n      limit: 0\n")) {
            XCTAssertEqual($0.localizedDescription, "plans.Guests.browsers.limit: expected a number above 0.")
        }
        XCTAssertThrowsError(try ServerConfiguration(yaml: "browsers:\n  colour: blue\n"))
    }

    func testComputersBrowsersAndNoodletsTurnOffWithOneLine() throws {
        let defaults = try ServerConfiguration(yaml: "computers: {}\nbrowsers: {}\napplets: {}\nplans:\n  Family: {}\n")
        XCTAssertEqual(defaults.computers?.enabled, true)
        XCTAssertEqual(defaults.browsers?.enabled, true)
        XCTAssertNil(defaults.plans.first?.browsers)
        XCTAssertEqual(defaults.applets?.enabled, true)
        XCTAssertNil(defaults.plans.first?.computers)
        XCTAssertNil(defaults.plans.first?.applets)
        let off = try ServerConfiguration(yaml: """
        computers:
          enabled: false
          socket: /run/c.sock
        browsers:
          enabled: false
        applets:
          enabled: false
          run-on-hub: false
        plans:
          Family:
            computers:
              enabled: true
              limit: 2
            browsers:
              enabled: true
            applets:
              enabled: true
          Guests:
            computers:
              enabled: false
            browsers:
              enabled: false
              limit: 1
            applets:
              enabled: false
              run-on-hub: false
        """)
        XCTAssertEqual(off.computers?.enabled, false)
        XCTAssertEqual(off.computers?.socket.path, "/run/c.sock")
        XCTAssertEqual(off.browsers?.enabled, false)
        XCTAssertEqual(off.applets?.enabled, false)
        XCTAssertEqual(off.applets?.runsOnHub, false)
        XCTAssertEqual(off.plans.map { $0.computers?.enabled }, [true, false])
        XCTAssertEqual(off.plans.map { $0.browsers?.enabled }, [true, false])
        XCTAssertEqual(off.plans.map { $0.browsers?.limit }, [nil, 1])
        XCTAssertEqual(off.plans.first?.computers?.limit, 2)
        XCTAssertEqual(off.plans.map { $0.applets?.enabled }, [true, false])
        XCTAssertEqual(off.plans.map { $0.applets?.runsOnHub }, [nil, false])
        XCTAssertEqual(off.problems().filter { $0.contains("enabled") }, [
            "plans.Family.computers.enabled: the server turns computers off for everyone in computers.enabled, which a plan can only narrow.",
            "plans.Family.browsers.enabled: the server turns browsers off for everyone in browsers.enabled, which a plan can only narrow.",
            "plans.Family.applets.enabled: the server turns noodlets off for everyone in applets.enabled, which a plan can only narrow."
        ])
        XCTAssertThrowsError(try ServerConfiguration(yaml: "computers:\n  enabled: later\n")) {
            XCTAssertEqual($0.localizedDescription, "computers.enabled: expected true or false.")
        }
        XCTAssertThrowsError(try ServerConfiguration(yaml: "browsers:\n  enabled: later\n")) {
            XCTAssertEqual($0.localizedDescription, "browsers.enabled: expected true or false.")
        }
        XCTAssertThrowsError(try ServerConfiguration(yaml: "plans:\n  Family:\n    applets:\n      enabled: 1\n")) {
            XCTAssertEqual($0.localizedDescription, "plans.Family.applets.enabled: expected true or false.")
        }
    }

    /// Bots' noodlets run in Noodle Applet on the same machine, nappletd, once the file asks for it.
    func testNoodletsRunInNoodleAppletOnceTheFileAsks() throws {
        XCTAssertNil(try ServerConfiguration(yaml: "name: Box\n").applets)
        let defaults = try XCTUnwrap(try ServerConfiguration(yaml: "applets: {}\n").applets)
        XCTAssertEqual(defaults.socket, URL(fileURLWithPath: "/run/nappletd/nappletd.sock"))
        XCTAssertEqual(defaults.account, "nappletd")
        XCTAssertEqual(try ServerConfiguration(yaml: """
        applets:
          socket: /run/other/a.sock
          account: applets
        """).applets, ServerConfiguration.Applets(socket: URL(fileURLWithPath: "/run/other/a.sock"), account: "applets"))
        XCTAssertThrowsError(try ServerConfiguration(yaml: "applets:\n  data: /srv/noodlets\n")) {
            XCTAssertEqual($0.localizedDescription, "applets.data: noodled has no such setting.")
        }
    }

    /// The example that ships beside noodled reads, and has no problem but the harnesses it names.
    func testTheShippedExampleIsSound() throws {
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("noodled.yaml")
        // Its text, read without the trust check: a checkout may belong to another account, as CI's does.
        // It leaves the harnesses' paths out, and the machine that tests it may have none of them.
        let configuration = try ServerConfiguration(yaml: String(decoding: try Data(contentsOf: example), as: UTF8.self),
                                                    find: { "/usr/bin/\($0.rawValue)" })
        XCTAssertEqual(configuration.problems(isProgram: { _ in true }), [])
    }

    #if !os(Windows)
    /// noodled reads its file only when nobody but its own account and root can change it: otherwise any account on
    /// the machine, a person or an agent, could let itself in or move the server's data.
    func testAFileOtherAccountsCanChangeIsNotRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodled-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("noodled.yaml")
        try Data("name: Box\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertEqual(try ServerConfiguration(contentsOf: file).name, "Box")
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
        XCTAssertThrowsError(try ServerConfiguration(contentsOf: file)) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("noodled will not read \(file.path): other accounts can change it."), $0.localizedDescription)
        }
    }
    #endif
}
