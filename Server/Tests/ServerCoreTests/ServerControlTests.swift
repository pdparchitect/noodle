// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
import HubWire
import NoodleCore
import NoodleRuntime
@testable import ServerCore
import XCTest
#if os(Windows)
import WinSDK
#elseif os(Linux)
import Glibc
#else
import Darwin
#endif

/// `noodlectl user invite` asks the running server, through a socket only its own account can open, for a link
/// that pairs one device for someone in the file.
@MainActor final class ServerControlTests: XCTestCase {
    private var root: URL!
    private var hub: ServerHub!

    override func setUp() async throws {
        // Socket paths are short everywhere; the temporary folder on a Mac is not.
        root = URL(fileURLWithPath: "/tmp/nd-\(Foundation.UUID().uuidString.prefix(8))")
        let configuration = try ServerConfiguration(yaml: """
        name: Test Server
        data: \(root.path)
        network:
          bindings:
            - interface: all
              port: 38415
          addresses:
            - host: hub.example.com
              port: 38415
        """)
        hub = try ServerHub(configuration: configuration, listen: { _, _, _, _ in throw LinkError("not listening") })
        try hub.add("Ada")
        let control = ServerControl(hub: hub, socket: root.appendingPathComponent("noodled.sock"))
        try control.start()
        addTeardownBlock { @MainActor in control.stop() }
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func invite(_ name: String, socket: URL? = nil) async throws -> String {
        let socket = socket ?? root.appendingPathComponent("noodled.sock")
        return try await Task.detached { try ServerControl.invite(name, socket: socket) }.value
    }

    #if !os(Windows)
    func testServerCanRestartOnItsStaleSocket() async throws {
        let path = root.appendingPathComponent("stale.sock")
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.path.utf8) }
        #if os(Linux)
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        let bindSocket = Glibc.bind
        #else
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        let bindSocket = Darwin.bind
        #endif
        XCTAssertGreaterThanOrEqual(fd, 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bindSocket(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(fd)
        XCTAssertEqual(bound, 0)

        let control = ServerControl(hub: hub, socket: path)
        try control.start()
        defer { control.stop() }
        let invitation = try await invite("Ada", socket: path)
        XCTAssertFalse(invitation.isEmpty)
    }

    func testControlSocketCannotReplaceAnExistingFile() throws {
        let path = root.appendingPathComponent("existing")
        let contents = Data("keep this file".utf8)
        try contents.write(to: path)
        let control = ServerControl(hub: hub, socket: path)
        XCTAssertThrowsError(try control.start())
        control.stop()
        XCTAssertEqual(try Data(contentsOf: path), contents)
    }

    /// A request is answered once it is whole, whether or not the client says it has no more to send: macOS now and
    /// then does not tell the server that it did.
    func testARequestIsAnsweredWithoutWaitingForTheClientToFinish() async throws {
        let socket = root.appendingPathComponent("noodled.sock")
        let reply = await Task.detached { () -> Data in
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(socket.path.utf8)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
            #if os(Linux)
            let client = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
            let connect = Glibc.connect
            #else
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            let client = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            let connect = Darwin.connect
            #endif
            defer { close(client) }
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            let request = Array(#"{"signedIn":"nobody"}"#.utf8)
            guard connected == 0, send(client, request, request.count, 0) == request.count else { return Data() }
            // The client's side stays open.
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = recv(client, &buffer, buffer.count, 0)
            return count > 0 ? Data(buffer[..<count]) : Data()
        }.value
        XCTAssertTrue(String(decoding: reply, as: UTF8.self).contains("nobody"), "It said: \(String(decoding: reply, as: UTF8.self))")
    }

    func testStoppingASecondControlLeavesTheRunningServerReachable() async throws {
        let socket = root.appendingPathComponent("noodled.sock")
        let second = ServerControl(hub: hub, socket: socket)
        XCTAssertThrowsError(try second.start())
        second.stop()
        let invitation = try await invite("Ada")
        XCTAssertFalse(invitation.isEmpty)
    }

    func testStoppingAfterTheSocketWasReplacedPreservesItsReplacement() throws {
        let path = root.appendingPathComponent("other.sock")
        let control = ServerControl(hub: hub, socket: path)
        try control.start()
        try FileManager.default.removeItem(at: path)
        let contents = Data("replacement".utf8)
        try contents.write(to: path)
        control.stop()
        XCTAssertEqual(try Data(contentsOf: path), contents)
    }

    /// Whoever can reach the socket, only noodled's own account and root are answered, as ncomputerd answers only
    /// those it serves: where the socket is no longer decides who may ask.
    func testOnlyTheServersOwnAccountAndRootAreAnswered() {
        XCTAssertTrue(ServerControl.answers(peer: getuid()))
        XCTAssertTrue(ServerControl.answers(peer: 0))
        if getuid() != 0 { XCTAssertFalse(ServerControl.answers(peer: getuid() + 1)) }
    }
    #endif

    func testAnInvitationPairsADeviceForThatPerson() async throws {
        let invitation = try LinkInvitation(text: try await invite("Ada"))
        XCTAssertEqual(invitation.userName, "Ada")
        XCTAssertEqual(invitation.hubName, "Test Server")
        XCTAssertEqual(invitation.hubKey, try hub.link.key)
        XCTAssertTrue(invitation.endpoints.isEmpty, "No addresses before the listener starts")
    }

    func testInviteCommandOnlyCreatesAPictureForAKnownPerson() async throws {
        let picture = root.appendingPathComponent("person.png")
        let socket = root.appendingPathComponent("noodled.sock")
        func issue(to person: String) async -> Int32 {
            await Task.detached {
                ServerInviteCommand.run([person, "--png", picture.path], socket: socket, command: "noodlectl user")
            }.value
        }
        let missing = await issue(to: "Nobody")
        XCTAssertNotEqual(missing, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: picture.path))
        let issued = await issue(to: "Ada")
        XCTAssertEqual(issued, 0)
        XCTAssertTrue(try Data(contentsOf: picture).starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    }

    func testInviteCommandWritesTheAdvertisedPictureAndReportsOutputErrors() async throws {
        let config = root.appendingPathComponent("config.yaml")
        try Data("data: \(root.path)\nsocket: \(root.path)/noodled.sock\n".utf8).write(to: config)
        #if os(macOS)
        let tool = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("noodlectl")
        #elseif os(Windows)
        let tool = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("noodlectl.exe")
        #else
        let tool = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("noodlectl")
        #endif
        func inviteCommand(_ options: [String]) async throws -> (Int32, Data, Data) {
            try await Task.detached {
                let process = Process(), output = Pipe(), errors = Pipe()
                process.executableURL = tool
                process.arguments = ["--config", config.path, "--json", "user", "invite", "Ada", "--png"] + options
                process.standardOutput = output
                process.standardError = errors
                try process.run()
                process.waitUntilExit()
                return (process.terminationStatus, output.fileHandleForReading.readDataToEndOfFile(),
                        errors.fileHandleForReading.readDataToEndOfFile())
            }.value
        }
        let picture = root.appendingPathComponent("invite.png")
        let (status, data, errors) = try await inviteCommand([picture.path])
        XCTAssertEqual(status, 0, String(decoding: errors, as: UTF8.self))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let link = try XCTUnwrap(document["link"] as? String)
        XCTAssertEqual(try LinkInvitation(text: link).userName, "Ada")
        XCTAssertEqual(document["picture"] as? String, picture.path)
        XCTAssertEqual(try Data(contentsOf: picture), try InvitationCode(link: link).png())
        #if !os(Windows)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: picture.path)[.posixPermissions] as? Int, 0o600)
        #endif
        for (options, expectedStatus, code) in [([], Int32(64), "invalid"), ([root.path], 1, "refused")] {
            let (status, output, error) = try await inviteCommand(options)
            XCTAssertEqual(status, expectedStatus)
            XCTAssertTrue(output.isEmpty)
            // The Swift runtime can write startup diagnostics to stderr before noodlectl runs.
            let start = try XCTUnwrap(error.firstIndex(of: UInt8(ascii: "{")), String(decoding: error, as: UTF8.self))
            let failure = try XCTUnwrap(JSONSerialization.jsonObject(with: error[start...]) as? [String: Any])
            XCTAssertEqual(failure["code"] as? String, code)
        }
    }

    func testOnlyTheServersOwnAccountCanAsk() throws {
        #if os(Windows)
        // A named pipe there, which only this account, SYSTEM and Administrators may open.
        let name = ServerControl.pipeName(root.appendingPathComponent("noodled.sock").path)
        let pipe = try XCTUnwrap(name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(READ_CONTROL), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        })
        XCTAssertNotEqual(pipe, INVALID_HANDLE_VALUE)
        defer { CloseHandle(pipe) }
        var acl: PACL?, descriptor: PSECURITY_DESCRIPTOR?
        XCTAssertEqual(GetSecurityInfo(pipe, SE_KERNEL_OBJECT, SECURITY_INFORMATION(DACL_SECURITY_INFORMATION), nil, nil, &acl, nil, &descriptor),
                       DWORD(ERROR_SUCCESS))
        defer { LocalFree(descriptor) }
        var token: HANDLE?
        XCTAssertTrue(OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token))
        defer { CloseHandle(token) }
        var size: DWORD = 0
        GetTokenInformation(token, TokenUser, nil, 0, &size)
        let user = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { user.deallocate() }
        XCTAssertTrue(GetTokenInformation(token, TokenUser, user, size, &size))
        let own = user.assumingMemoryBound(to: TOKEN_USER.self).pointee.User.Sid
        let list = try XCTUnwrap(acl)
        XCTAssertGreaterThan(list.pointee.AceCount, 0)
        for index in 0..<DWORD(list.pointee.AceCount) {
            var entry: LPVOID?
            XCTAssertTrue(GetAce(list, index, &entry))
            let ace = try XCTUnwrap(entry).assumingMemoryBound(to: ACCESS_ALLOWED_ACE.self)
            let sid = PSID(withUnsafeMutablePointer(to: &ace.pointee.SidStart) { UnsafeMutableRawPointer($0) })
            XCTAssertTrue(EqualSid(sid, own) || IsWellKnownSid(sid, WinLocalSystemSid) || IsWellKnownSid(sid, WinBuiltinAdministratorsSid),
                          "someone else may open the control pipe")
        }
        #else
        let permissions = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("noodled.sock").path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        #endif
    }

    /// The running server lists each login the file names, with what it knows of their usage.
    func testTheRunningServerListsItsLogins() async throws {
        let other = URL(fileURLWithPath: "/tmp/nd-\(Foundation.UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: other) }
        let configuration = try ServerConfiguration(yaml: """
        data: \(other.path)
        harnesses:
          codex: { path: /bin/sh, profiles: [Work] }
        plans:
          Family:
            harnesses: [codex/Work]
        """)
        let hub = try ServerHub(configuration: configuration, listen: { _, _, _, _ in throw LinkError("not listening") })
        let socket = other.appendingPathComponent("noodled.sock")
        let control = ServerControl(hub: hub, socket: socket)
        try control.start()
        addTeardownBlock { @MainActor in control.stop() }
        let listed = try await Task.detached { try ServerControl.harnesses(socket: socket) }.value
        XCTAssertEqual(listed.map(\.name), ["codex", "codex/Work"])
        XCTAssertEqual(listed.map(\.plans), [[], ["Family"]])
        XCTAssertEqual(listed.map(\.signedIn), [false, false])
        XCTAssertEqual(listed.map(\.windows), [nil, nil], "Neither the harness nor the running server knows any usage yet")
    }

    /// noodlectl tells the running server when someone signs in to one of its logins, so bots waiting on it start
    /// again; a login the file does not name is refused.
    func testTheServerHearsOfASignIn() async throws {
        let other = URL(fileURLWithPath: "/tmp/nd-\(Foundation.UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: other) }
        let configuration = try ServerConfiguration(yaml: "data: \(other.path)\nharnesses:\n  codex: { path: /bin/sh, profiles: [Work] }\n")
        let hub = try ServerHub(configuration: configuration, listen: { _, _, _, _ in throw LinkError("not listening") })
        let socket = other.appendingPathComponent("noodled.sock")
        let control = ServerControl(hub: hub, socket: socket)
        try control.start()
        addTeardownBlock { @MainActor in control.stop() }
        try await Task.detached { try ServerControl.signedIn("codex/Work", socket: socket) }.value
        do {
            try await Task.detached { try ServerControl.signedIn("codex/Home", socket: socket) }.value
            XCTFail("A login the file does not name was taken")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Codex has no profile called Home; add it under harnesses.codex.profiles first.")
        }
    }

    /// noodlectl user manages people as the Hub's Settings do, through the running server: added safely again,
    /// renamed keeping their ID, suspended, moved, and removed; names however typed, and the activity log says who.
    func testTheAdminManagesPeopleThroughTheServer() async throws {
        let socket = root.appendingPathComponent("noodled.sock")
        func run(_ words: [String]) async -> (code: Int32, said: String) {
            await Task.detached {
                var said: [String] = []
                let code = ServerPeopleCommand.run(words, socket: socket, confirm: { _ in true },
                                                   say: { said.append($0) }, complain: { said.append($0) })
                return (code, said.joined(separator: "\n"))
            }.value
        }
        let id = Foundation.UUID()
        var result = await run(["add", "Bea", "--admin", "--id", id.uuidString])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(result.said, "Added Bea.")
        result = await run(["add", "bea", "--admin", "--id", id.uuidString])
        XCTAssertEqual(result.said, "Bea is on Test Server already.", "Safe to repeat")
        result = await run(["add", "Bea"])
        XCTAssertEqual(result.code, 0, "The same person, settings left out")
        result = await run(["add", "Bea", "--no-pairing"])
        XCTAssertEqual(result.code, 1)
        XCTAssertEqual(result.said, "Bea is on Test Server already, with other settings; change them one at a time.")

        result = await run(["rename", "BEA", "Beatrice"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(hub.access.users.first { $0.id == id }?.name, "Beatrice", "Renamed, with the same ID")
        result = await run(["suspend", "beatrice"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(hub.access.users.first { $0.id == id }?.isSuspended, true)
        XCTAssertEqual(hub.access.log?.entries.last?.who, "The server's admin")
        result = await run(["plan", "Beatrice", "Nowhere"])
        XCTAssertEqual(result.said, "There is no plan called Nowhere on Test Server.")

        result = await run([])
        XCTAssertTrue(result.said.contains("Beatrice"), result.said)
        XCTAssertTrue(result.said.contains("admin, suspended"), result.said)
        XCTAssertTrue(result.said.contains(id.uuidString), result.said)

        result = await run(["remove", "Beatrice"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertNil(hub.access.users.first { $0.id == id })
        result = await run(["promote", "Ada"])
        XCTAssertEqual(result.code, 64)
    }

    /// Moving someone to a plan without their bots' harness names those bots and asks first, unless told not to ask. Checking
    /// a changed file names them too, and changes nothing.
    func testTheAdminHearsWhichBotsAPlanStops() async throws {
        let other = URL(fileURLWithPath: "/tmp/nd-\(Foundation.UUID().uuidString.prefix(8))")
        addTeardownBlock { try? FileManager.default.removeItem(at: other) }
        func file(family: String) -> String {
            "data: \(other.path)\nharnesses:\n  codex: { path: /bin/sh }\nplans:\n  Family: { harnesses: \(family) }\n  Guests: { harnesses: [] }\n"
        }
        let hub = try ServerHub(configuration: ServerConfiguration(yaml: file(family: "[codex]")), listen: { _, _, _, _ in throw LinkError("not listening") })
        let family = try XCTUnwrap(hub.access.plans.first { $0.name == "Family" }), guests = try XCTUnwrap(hub.access.plans.first { $0.name == "Guests" })
        let ada = try hub.access.addUser(named: "Ada")
        hub.access.move(ada, to: family)
        hub.access.setOwner(ada, ofBot: try hub.repository.createAgent(named: "Alfred", harnessIdentifier: "codex").agent.id)
        let socket = other.appendingPathComponent("noodled.sock"), control = ServerControl(hub: hub, socket: socket)
        try control.start()
        addTeardownBlock { @MainActor in control.stop() }
        func run(_ words: [String], answer: Bool) async -> (code: Int32, said: String, asked: [String]) {
            await Task.detached {
                var said: [String] = [], asked: [String] = []
                let code = ServerPeopleCommand.run(words, socket: socket, confirm: { asked.append($0); return answer },
                                                   say: { said.append($0) }, complain: { said.append($0) })
                return (code, said.joined(separator: "\n"), asked)
            }.value
        }
        func plan() -> Foundation.UUID? { hub.access.users.first { $0.id == ada.id }?.plan }

        var result = await run(["plan", "ada", "Guests"], answer: false)
        XCTAssertEqual(result.code, 1)
        XCTAssertEqual(result.asked.count, 1)
        XCTAssertTrue(result.asked.first?.contains("Alfred would stop on the Guests plan") == true, "\(result.asked)")
        XCTAssertEqual(result.said, "Nothing was changed.")
        XCTAssertEqual(plan(), family.id)
        result = await run(["plan", "ada", "Guests"], answer: true)
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(plan(), guests.id)
        result = await run(["plan", "ada", "Family"], answer: false)
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(result.asked, [], "Nothing stops on the way back")
        result = await run(["plan", "ada", "Guests", "--yes"], answer: false)
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(result.asked, [])
        XCTAssertEqual(plan(), guests.id)
        _ = await run(["plan", "ada", "Family"], answer: false)
        result = await run(["plan", "nobody", "Guests"], answer: true)
        XCTAssertEqual(result.code, 1, result.said)
        XCTAssertEqual(result.asked, [])
        let gone = await Task.detached { ServerPeopleCommand.run(["plan", "ada", "Guests"], socket: other.appendingPathComponent("gone.sock"),
                                                                 confirm: { _ in true }, say: { _ in }, complain: { _ in }) }.value
        XCTAssertEqual(gone, 69, "Not running is not a mistake in the command")

        let changed = other.appendingPathComponent("changed.yaml")
        func stopping(_ yaml: String) async throws -> [String] {
            try Data(yaml.utf8).write(to: changed)
            // As a draft in the admin's own folder may be: one the server would not start with, which says nothing about its plans.
            try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: changed.path)
            return try await Task.detached { try ServerControl.stopping(with: changed, socket: socket) }.value
        }
        let same = try await stopping(file(family: "[codex]")), without = try await stopping(file(family: "[]"))
        XCTAssertEqual(same, [])
        XCTAssertEqual(without, ["Ada: Alfred"])
        XCTAssertEqual(plan(), family.id)
        XCTAssertTrue(hub.access.plans.first { $0.id == family.id }?.lendsHarness == true, "Asking changes no plan")
        do {
            _ = try await stopping("plans: [")
            XCTFail("A file that cannot be read stops nobody?")
        } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
    }

    /// A plan that lends only a login nobody has signed in to yet is not one without a harness: it is not ready.
    func testAPlanWhoseLoginIsNotSignedInStillLendsAHarness() throws {
        let other = root.appendingPathComponent("NotReady")
        let hub = try ServerHub(configuration: ServerConfiguration(yaml: """
        data: \(other.path)
        harnesses:
          codex: { path: /bin/sh, profiles: [Work] }
        plans:
          Family: { harnesses: [codex/Work] }
          Guests: { harnesses: [] }
        """), listen: { _, _, _, _ in throw LinkError("not listening") })
        let ada = try hub.add("Ada", plan: "Family"), bea = try hub.add("Bea", plan: "Guests")
        XCTAssertFalse(hub.access.lendsNoHarness(to: ada))
        XCTAssertTrue(hub.access.lendsNoHarness(to: bea))
        XCTAssertEqual(hub.access.plans.first { $0.name == "Family" }?.lendsHarness, true)
    }

    /// noodlectl bot log shows what a bot has been doing, as Show Activity does on the Mac: each line with its time,
    /// and its output under it, a line repeated with nothing under it folded into one.
    func testTheAdminReadsABotsActivityThroughTheServer() async throws {
        let socket = root.appendingPathComponent("noodled.sock")
        func run(_ words: [String]) async -> (code: Int32, said: String) {
            await Task.detached {
                var said: [String] = []
                let code = ServerBotCommand.run(words, socket: socket, confirm: { _ in false },
                                                say: { said.append($0) }, complain: { said.append($0) })
                return (code, said.joined(separator: "\n"))
            }.value
        }
        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let alfred = try hub.repository.createAgent(named: "Alfred", harnessIdentifier: "codex").agent
        hub.access.setOwner(ada, ofBot: alfred.id)

        var result = await run(["log", "Alfred"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(result.said, "Alfred has done nothing since the server started.")

        let log = hub.runtime.activity.log(for: alfred.id)
        log.record(ActivityEvent(title: "Ran swift test", detail: "Executed 12 tests\nAll passed"))
        for _ in 0..<3 { log.record(ActivityEvent(title: "Checked the inbox")) }
        result = await run(["log", "alfred", "--person", "Ada"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertTrue(result.said.contains("] Ran swift test\nExecuted 12 tests\nAll passed"), result.said)
        XCTAssertTrue(result.said.contains("] Checked the inbox (3 times since "), result.said)
        XCTAssertEqual(result.said.components(separatedBy: "Checked the inbox").count, 2, "Repeats fold into one line")

        result = await run(["log", "Nobody"])
        XCTAssertEqual(result.said, "There is no bot called Nobody.")
        AdminCommandLine.json = true
        defer { AdminCommandLine.json = false }
        result = await run(["log", "Alfred", "--follow"])
        XCTAssertEqual(result.code, 64, "Following says lines as they come, not JSON: \(result.said)")
    }

    /// Following a log says each new line once, and only what a line gained since, as a harness's output streams in.
    func testFollowingALogSaysOnlyWhatIsNew() {
        let start = Date(timeIntervalSince1970: 0)
        func line(_ id: Int, _ title: String, _ detail: String = "") -> HubActivityLine {
            HubActivityLine(id: UUID(uuidString: "00000000-0000-0000-0000-\(String(format: "%012d", id))")!, date: start,
                            title: title, detail: detail)
        }
        var follower = ServerBotCommand.Follower(time: { _ in "12:00:00" })
        XCTAssertEqual(follower.next([line(1, "Started")]), "[12:00:00] Started\n")
        XCTAssertEqual(follower.next([line(1, "Started")]), "", "Nothing new, nothing said")
        XCTAssertEqual(follower.next([line(1, "Started"), line(2, "Output", "Compiling")]), "[12:00:00] Output\nCompiling")
        XCTAssertEqual(follower.next([line(1, "Started"), line(2, "Output", "Building…\nDone")]), "\n[12:00:00] Output\nBuilding…\nDone",
                       "A line that changed other than by growing is said again")
        XCTAssertEqual(follower.next([line(2, "Output", "Building…\nDone\nLinked")]), "\nLinked", "It grew: only the new part")
        XCTAssertEqual(follower.next([line(2, "Output", "Building…\nDone\nLinked"), line(3, "Ready")]), "\n[12:00:00] Ready\n",
                       "A new line starts on a line of its own")
    }

    /// noodlectl bot manages anyone's bot as its owner would in the apps: listed with whose it is, its heartbeat
    /// turned off, archived and brought back, and deleted; extended access only where the Hub allows it.
    func testTheAdminManagesPeoplesBotsThroughTheServer() async throws {
        let socket = root.appendingPathComponent("noodled.sock")
        func run(_ words: [String]) async -> (code: Int32, said: String) {
            await Task.detached {
                var said: [String] = []
                let code = ServerBotCommand.run(words, socket: socket, confirm: { _ in true },
                                                say: { said.append($0) }, complain: { said.append($0) })
                return (code, said.joined(separator: "\n"))
            }.value
        }
        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let bea = try hub.add("Bea")
        func bot(_ name: String, of owner: HubUser) throws -> AgentRecord {
            let agent = try hub.repository.createAgent(named: name, harnessIdentifier: "codex").agent
            hub.access.setOwner(owner, ofBot: agent.id)
            return agent
        }
        let alfred = try bot("Alfred", of: ada)
        _ = try bot("Alfred", of: bea)

        var result = await run([])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertTrue(result.said.contains("Ada's") && result.said.contains("Bea's"), result.said)
        result = await run(["heartbeat", "alfred", "off"])
        XCTAssertEqual(result.said, "Several people's bots are called alfred; say whose with --person, or name it by its ID.")

        result = await run(["heartbeat", "alfred", "off", "--person", "ada"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertFalse(hub.runtime.heartbeatConfiguration.isEnabled(for: alfred.id))
        XCTAssertEqual(hub.access.log?.entries.last?.what, "Turned off the heartbeat of Ada's bot Alfred")
        result = await run(["access", alfred.id.uuidString, "extended"])
        XCTAssertEqual(result.said, "Extended access is not allowed on this Hub.")

        result = await run(["archive", alfred.id.uuidString])
        XCTAssertEqual(result.code, 0, result.said)
        result = await run(["--person", "Ada"])
        XCTAssertFalse(result.said.contains("Alfred"), "Archived bots are left out: \(result.said)")
        result = await run(["--person", "Ada", "--archived"])
        XCTAssertTrue(result.said.contains("archived"), result.said)
        result = await run(["unarchive", alfred.id.uuidString])
        XCTAssertEqual(result.code, 0, result.said)

        result = await run(["delete", alfred.id.uuidString])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertNil(try hub.repository.loadAgents().first { $0.id == alfred.id })
        let refused = await Task.detached {
            ServerBotCommand.run(["delete", "Alfred"], socket: socket, confirm: { _ in false }, say: { _ in }, complain: { _ in })
        }.value
        XCTAssertEqual(refused, 1, "Nothing is deleted without a yes")
    }

    /// noodlectl import takes bots and groups exported on a Mac, under their own IDs, for the person named: on their own
    /// login and model when their plan lends them, or on one given when it does not. An export whose bot is there
    /// already is refused. noodlectl export packs them again, with their group, and archives them on the server.
    func testTheAdminImportsAndExportsBotsAndGroups() async throws {
        let configuration = try ServerConfiguration(yaml: """
        name: Test Server
        data: \(root.appendingPathComponent("Imports").path)
        harnesses:
          claude-code: /bin/sh
          codex: /bin/sh
        plans:
          Family:
            harnesses: [codex]
        """)
        let hub = try ServerHub(configuration: configuration, listen: { _, _, _, _ in throw LinkError("not listening") })
        let ada = try hub.add("Ada", plan: "Family")
        let socket = root.appendingPathComponent("imports.sock")
        let control = ServerControl(hub: hub, socket: socket)
        try control.start()
        defer { control.stop() }
        func run(_ words: [String]) async -> (code: Int32, said: String) {
            await Task.detached {
                var said: [String] = []
                let code = ServerTransferCommand.run(words, socket: socket, confirm: { _ in false },
                                                say: { said.append($0) }, complain: { said.append($0) })
                return (code, said.joined(separator: "\n"))
            }.value
        }
        let mac = WorkspaceRepository(rootURL: root.appendingPathComponent("Mac"))
        try mac.prepare()
        let diego = try mac.createAgent(named: "Diego", harnessIdentifier: "claude-code", modelIdentifier: "opus").agent
        let theo = try mac.createAgent(named: "Theo", harnessIdentifier: "claude-code", modelIdentifier: "opus").agent
        let group = try mac.createGroup(named: "CBK Dev", participantIDs: [diego.id, theo.id], existingAgents: mac.loadAgents())
        let bundle = try mac.export(bots: [], groups: [group.id], into: root.appendingPathComponent("Bundles"))

        var result = await run(["import", bundle.path, "--person", "Ada"])
        XCTAssertEqual(result.code, 1, result.said)
        XCTAssertTrue(result.said.hasPrefix("Ada's plan does not lend the harness"), result.said)
        XCTAssertFalse(try hub.repository.loadAgents().contains { [diego.id, theo.id].contains($0.id) }, "Nothing is left of a refused import")
        XCTAssertFalse(try hub.repository.loadConversations().contains { $0.id == group.id })

        result = await run(["import", bundle.path, "--person", "Ada", "--harness", "codex"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertTrue(result.said.hasSuffix(", with the group CBK Dev for Ada, on codex."), result.said)
        let imported = try XCTUnwrap(hub.repository.loadAgents().first { $0.id == diego.id })
        XCTAssertEqual(imported.harnessIdentifier, "codex")
        XCTAssertEqual(hub.access.owner(ofBot: diego.id), ada.id)
        XCTAssertEqual(hub.access.owner(ofBot: theo.id), ada.id)
        XCTAssertEqual(Set(try XCTUnwrap(hub.repository.loadConversations().first { $0.id == group.id }).participantIDs), [diego.id, theo.id])

        result = await run(["import", bundle.path, "--person", "Ada", "--harness", "codex"])
        XCTAssertTrue(result.said.hasSuffix(" is here already. Delete it here first to import this."), result.said)

        result = await run(["export", root.appendingPathComponent("Out").path, "--person", "Ada"])
        XCTAssertEqual(result.code, 1, "Nothing is exported without a yes")
        result = await run(["export", root.appendingPathComponent("Out").path, "--person", "Ada", "--yes"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertTrue(result.said.contains(", with the group CBK Dev to "), result.said)
        XCTAssertTrue(hub.repository.isMovedOut(diego.id))
        let again = WorkspaceRepository(rootURL: root.appendingPathComponent("Again"))
        try again.prepare()
        // By path: on Windows, Foundation lists a folder named without a drive, as root is, as empty by URL.
        let packed = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Out").path).first)
        let out = root.appendingPathComponent("Out").appendingPathComponent(packed)
        XCTAssertEqual(Set(try again.importExport(from: out).bots.map(\.id)), [diego.id, theo.id])
    }

    /// noodlectl bot create makes a bot for someone, bot edit changes it, as its owner would in the apps, and bot
    /// transfer gives it to someone else: on a login and model their plan lends, named as the file names them, and in
    /// the activity log.
    func testTheAdminCreatesChangesAndTransfersPeoplesBotsThroughTheServer() async throws {
        let configuration = try ServerConfiguration(yaml: """
        name: Test Server
        data: \(root.appendingPathComponent("Plans").path)
        harnesses:
          claude-code: /bin/sh
          codex:
            path: /bin/sh
            profiles: [Work]
        plans:
          Family:
            harnesses: [claude-code, codex/Work]
            models:
              codex: [gpt-5-codex]
        """)
        let hub = try ServerHub(configuration: configuration, listen: { _, _, _, _ in throw LinkError("not listening") })
        let ada = try hub.add("Ada", plan: "Family")
        try hub.add("Bea")
        let socket = root.appendingPathComponent("plans.sock")
        let control = ServerControl(hub: hub, socket: socket)
        try control.start()
        defer { control.stop() }
        func run(_ words: [String]) async -> (code: Int32, said: String) {
            await Task.detached {
                var said: [String] = []
                let code = ServerBotCommand.run(words, socket: socket, confirm: { _ in false },
                                                say: { said.append($0) }, complain: { said.append($0) })
                return (code, said.joined(separator: "\n"))
            }.value
        }
        func agent(_ name: String) throws -> AgentRecord? { try hub.repository.loadAgents().first { $0.displayName == name } }

        var result = await run(["create", "Alfred", "--harness", "claude-code"])
        XCTAssertEqual(result.code, 64, result.said)
        result = await run(["create", "Alfred", "--person", "Bea", "--harness", "claude-code"])
        XCTAssertEqual(result.said, "Bea's plan has no harness, so bots can't run here for them.")
        result = await run(["create", "Alfred", "--person", "Ada", "--harness", "codex"])
        XCTAssertEqual(result.said, "Ada's plan does not lend codex. It lends claude-code and codex/Work.")
        result = await run(["create", "Alfred", "--person", "Ada", "--harness", "codex/work", "--model", "gpt-4"])
        XCTAssertEqual(result.said, "Ada's plan does not lend gpt-4 on codex/Work. It lends gpt-5-codex.")

        result = await run(["create", "Alfred", "--person", "Ada", "--harness", "codex/work", "--model", "gpt-5-codex",
                            "--description", "Butler"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(result.said, "Created Alfred for Ada, on codex/Work.")
        let alfred = try XCTUnwrap(try agent("Alfred"))
        XCTAssertEqual(hub.access.owner(ofBot: alfred.id), ada.id)
        XCTAssertEqual(alfred.harnessIdentifier, "codex")
        XCTAssertEqual(alfred.modelIdentifier, "gpt-5-codex")
        XCTAssertEqual(alfred.publicDescription, "Butler")
        XCTAssertNotNil(try hub.repository.loadAgentHarnessProfile(alfred))
        XCTAssertEqual(hub.access.log?.entries.last?.what, "Created Ada's bot Alfred")

        result = await run(["edit", "Alfred"])
        XCTAssertEqual(result.code, 64, result.said)
        result = await run(["edit", "alfred", "--name", "Jeeves", "--harness", "claude-code"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(result.said, "Saved Jeeves, Ada's bot, on claude-code.")
        let jeeves = try XCTUnwrap(try agent("Jeeves"))
        XCTAssertEqual(jeeves.id, alfred.id)
        XCTAssertEqual(jeeves.harnessIdentifier, "claude-code")
        XCTAssertNil(jeeves.modelIdentifier, "A new harness starts on its default model")
        XCTAssertNil(try hub.repository.loadAgentHarnessProfile(jeeves))
        XCTAssertEqual(jeeves.publicDescription, "Butler", "What is not given stays")
        XCTAssertEqual(hub.access.log?.entries.last?.what, "Changed Ada's bot Jeeves")

        AdminCommandLine.json = true
        defer { AdminCommandLine.json = false }
        result = await run(["create", "Wooster", "--person", "Ada", "--harness", "claude-code"])
        XCTAssertEqual(result.code, 0, result.said)
        let created = try JSONDecoder().decode(HubAdminAnswer.self, from: Data(result.said.utf8))
        XCTAssertEqual(created.bots?.map(\.name), ["Wooster"], "A script gets the bot it made, with its ID")
        AdminCommandLine.json = false

        // What only Ada chose for Jeeves stays Ada's: their group, and whom they shared it with.
        let cy = try hub.add("Cy", plan: "Family")
        let wooster = try XCTUnwrap(try agent("Wooster"))
        let staff = try hub.bots.createGroup(LinkGroupDraft(name: "Staff", botIDs: [jeeves.id, wooster.id], leadID: jeeves.id), for: ada)
        _ = try hub.bots.share(jeeves.id, with: [cy.id], for: ada)

        result = await run(["transfer", "Jeeves", "Cy"])
        XCTAssertEqual(result.code, 1, "Nothing is given away without a yes: \(result.said)")
        result = await run(["transfer", "Jeeves", "Ada", "--yes"])
        XCTAssertEqual(result.said, "Jeeves is Ada's already.")
        result = await run(["transfer", "Jeeves", "Bea", "--yes"])
        XCTAssertEqual(result.said, "Bea's plan has no harness, so bots can't run here for them.")
        XCTAssertEqual(hub.access.owner(ofBot: jeeves.id), ada.id)

        result = await run(["transfer", "Jeeves", "Cy", "--harness", "codex/Work", "--yes"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(result.said, "Gave Jeeves to Cy, on codex/Work. It is no longer Ada's.")
        XCTAssertEqual(hub.access.owner(ofBot: jeeves.id), cy.id)
        let given = try XCTUnwrap(try agent("Jeeves"))
        XCTAssertEqual(given.harnessIdentifier, "codex")
        XCTAssertEqual(given.modelIdentifier, "gpt-5-codex", "Cy's plan lends only that model on codex/Work")
        XCTAssertEqual(try hub.bots.groups(for: ada).map(\.draft), [LinkGroupDraft(name: "Staff", botIDs: [wooster.id])],
                       "It leaves Ada's group, which keeps her other bot")
        XCTAssertEqual(try hub.bots.groups(for: ada).map(\.id), [staff.id])
        XCTAssertEqual(try hub.bots.bots(for: cy).map(\.id), [jeeves.id], "Cy has it as their own, not shared")
        XCTAssertEqual(try hub.bots.bots(for: cy).first?.sharedWith, [])
        XCTAssertFalse(try hub.bots.bots(for: ada).contains { $0.id == jeeves.id })
        XCTAssertEqual(hub.access.log?.entries.last?.what, "Gave Ada's bot Jeeves to Cy")
    }

    /// noodlectl notify tells people in their conversations, as the Hub's own line, and wakes their bots with it as
    /// the admin's notice; it says who it is for, and is in the activity log.
    /// Alerts turn on and off in the running server, which says how they are; anything else is refused before it is asked.
    func testAlertsTurnOnWithoutARestart() async throws {
        let socket = root.appendingPathComponent("noodled.sock")
        func run(_ words: [String]) async -> (code: Int32, said: String) {
            await Task.detached {
                var said: [String] = []
                let code = ServerAlertsCommand.run(words, socket: socket, say: { said.append($0) }, complain: { said.append($0) })
                return (code, said.joined(separator: "\n"))
            }.value
        }
        XCTAssertFalse(hub.link.alertsThroughPush)
        var result = await run([])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(result.said, "Alerts for sleeping phones are off. Turn them on with: noodlectl alerts on")
        result = await run(["on"])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertTrue(hub.link.alertsThroughPush)
        XCTAssertEqual(hub.access.log?.entries.last?.what, "Turned alerts for sleeping phones on")
        result = await run(["maybe"])
        XCTAssertEqual(result.code, 64)
        XCTAssertTrue(hub.link.alertsThroughPush)
        result = await run(["off"])
        XCTAssertEqual(result.said, "Alerts for sleeping phones are off.")
        XCTAssertFalse(hub.link.alertsThroughPush)
    }

    func testTheAdminsNoticeReachesPeopleInTheirConversationsAndWakesTheirBots() async throws {
        let socket = root.appendingPathComponent("noodled.sock")
        func run(_ words: [String]) async -> (code: Int32, said: String) {
            await Task.detached {
                var said: [String] = []
                let code = ServerNoticeCommand.run(words, socket: socket, say: { said.append($0) }, complain: { said.append($0) })
                return (code, said.joined(separator: "\n"))
            }.value
        }
        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let bea = try hub.add("Bea")
        func bot(_ name: String, of owner: HubUser) throws -> (AgentRecord, BotConversation) {
            let made = try hub.repository.createAgent(named: name, harnessIdentifier: "codex")
            hub.access.setOwner(owner, ofBot: made.agent.id)
            return (made.agent, made.conversation)
        }
        let (alfred, adas) = try bot("Alfred", of: ada)
        let (_, beas) = try bot("Jeeves", of: bea)

        var result = await run(["Maintenance at 22:00."])
        XCTAssertEqual(result.code, 64)
        XCTAssertEqual(result.said, "Say who the notice is for: --bot, --group, --person or --everyone.")

        result = await run(["--person", "ada", "Maintenance at 22:00."])
        XCTAssertEqual(result.code, 0, result.said)
        XCTAssertEqual(result.said, "Sent to 1 bot and posted in 1 conversation.")
        let line = try XCTUnwrap(hub.repository.loadMessages(conversationID: adas.id).last)
        XCTAssertEqual(line.author, .system)
        XCTAssertEqual(line.body, "From this Hub's admin: Maintenance at 22:00.")
        XCTAssertNotEqual(try hub.repository.loadMessages(conversationID: beas.id).last?.body, line.body, "Bea's are not Ada's")
        XCTAssertEqual(hub.access.log?.entries.last?.what, "Sent a notice to Ada: Maintenance at 22:00.")
        var notes: [String] = []
        for _ in 0..<100 where notes.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            notes += try hub.repository.listWakes(agentID: alfred.id).due.map(\.note)
        }
        XCTAssertTrue(notes.contains { $0.contains("A notice from this Hub's admin, not a request") && $0.contains("Maintenance at 22:00.") },
                      "Alfred is woken with it as the admin's notice: \(notes)")

        result = await run(["--everyone", "Back by 23:00."])
        XCTAssertEqual(result.said, "Sent to 2 bots and posted in 2 conversations.")
        XCTAssertEqual(try hub.repository.loadMessages(conversationID: beas.id).last?.body, "From this Hub's admin: Back by 23:00.")
    }

    /// noodlectl usage sums what the server's bots used, by the Usage window's own report: by person by default,
    /// largest first, or one person's alone.
    func testTheAdminSeesTheServersUsageByPerson() async throws {
        let socket = root.appendingPathComponent("noodled.sock")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date()
        func run(_ words: [String]) async -> (code: Int32, said: String) {
            await Task.detached {
                var said: [String] = []
                let code = ServerUsageCommand.run(words, socket: socket, now: now, calendar: calendar,
                                                  say: { said.append($0) }, complain: { said.append($0) })
                return (code, said.joined(separator: "\n"))
            }.value
        }
        let ada = try XCTUnwrap(hub.access.users.first { $0.name == "Ada" })
        let bea = try hub.add("Bea")
        for (owner, name, tokens) in [(ada, "Alfred", 30_000), (bea, "Jeeves", 10_000)] {
            let agent = try hub.repository.createAgent(named: name, harnessIdentifier: "codex").agent
            hub.access.setOwner(owner, ofBot: agent.id)
            hub.runtime.onUsage?(UsageSample(date: now, agentID: agent.id, agentName: name, harness: "codex", model: "gpt-5",
                                             tokens: UsageTokens(input: tokens), costUSD: nil, session: nil, owner: owner.id))
        }

        // Kept, and read back through both of the history's connections, before noodlectl sums it.
        let history = try XCTUnwrap(hub.bots.tokenLimits?.usage)
        let week = UsageReport.range(.week, now: now, calendar: calendar)
        XCTAssertEqual(history.days(from: week.lowerBound, to: week.upperBound, agentID: nil).reduce(0) { $0 + $1.tokens.total }, 40_000,
                       "recorded")
        let loaded = await history.loadDays(from: week.lowerBound, to: week.upperBound, agentID: nil)
        XCTAssertEqual(loaded.reduce(0) { $0 + $1.tokens.total }, 40_000, "read by the second connection")

        var result = await run([])
        XCTAssertEqual(result.code, 0, result.said)
        let lines = result.said.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 4 else { return XCTFail(result.said) }
        XCTAssertTrue(lines[0].hasSuffix(": 40k tokens."), result.said)
        XCTAssertTrue(lines[2].hasPrefix("Ada") && lines[2].contains("30k") && lines[2].contains("75%"), result.said)
        XCTAssertTrue(lines[3].hasPrefix("Bea") && lines[3].contains("10k"), result.said)

        result = await run(["--person", "bea", "--by", "bot", "--period", "day"])
        XCTAssertTrue(result.said.contains("Jeeves") && !result.said.contains("Alfred"), result.said)
        result = await run(["--by", "plan"])
        XCTAssertEqual(result.code, 64)
        result = await run(["--from", "2026-11-30", "--to", "2026-11-01"])
        XCTAssertEqual(result.said, "--to is before --from.")
    }

    /// With --json, each admin command prints one document of the answer's own fields and the version, for scripts;
    /// a server that does not answer is status 69, a panel's offline.
    func testScriptsGetOneJSONDocumentAndACodedStatus() async throws {
        let socket = root.appendingPathComponent("noodled.sock")
        AdminCommandLine.json = true
        defer { AdminCommandLine.json = false }
        let (code, said) = await Task.detached {
            var said: [String] = []
            let code = ServerPeopleCommand.run([], socket: socket, say: { said.append($0) }, complain: { _ in })
            return (code, said)
        }.value
        XCTAssertEqual(code, 0)
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(said.joined().utf8)) as? [String: Any])
        XCTAssertEqual(document["version"] as? Int, 1)
        let people = try XCTUnwrap(document["people"] as? [[String: Any]])
        XCTAssertEqual(people.first?["name"] as? String, "Ada")
        XCTAssertEqual(Set(people.first?.keys.map { $0 } ?? []), ["id", "name", "plan", "isAdmin", "isSuspended", "canPairDevices", "devices", "bots"])

        let elsewhere = URL(fileURLWithPath: "/tmp/nd-\(Foundation.UUID().uuidString.prefix(8))/noodled.sock")
        let offline = await Task.detached { ServerPeopleCommand.run([], socket: elsewhere, say: { _ in }, complain: { _ in }) }.value
        XCTAssertEqual(offline, 69)
        let misused = await Task.detached { ServerPeopleCommand.run(["promote"], socket: socket, say: { _ in }, complain: { _ in }) }.value
        XCTAssertEqual(misused, 64)
    }

    func testSomeoneNotOnTheServerIsNotInvited() async {
        do {
            _ = try await invite("Zed")
            XCTFail("Zed was invited")
        } catch {
            XCTAssertEqual(error.localizedDescription, "There is nobody called Zed on Test Server.")
        }
    }

    func testAskingWhenTheServerIsNotRunningSaysSo() async {
        let elsewhere = URL(fileURLWithPath: "/tmp/nd-\(Foundation.UUID().uuidString.prefix(8))/noodled.sock")
        do {
            _ = try await invite("Ada", socket: elsewhere)
            XCTFail("an invitation came from nowhere")
        } catch {
            XCTAssertEqual(error.localizedDescription, "noodled is not running, or not answering at \(elsewhere.path).")
        }
    }
}
