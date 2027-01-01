// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(Glibc)
import Glibc
#endif
import ComputerBridge
import ComputerCore
import Foundation
import XCTest
@testable import ComputerService
import ComputerServiceTesting

/// The Noodle agent in Windows as both hosts reach it: Noodle Computer over a virtio console on the Mac, ncomputerd
/// over QEMU's socket for the same port on Linux. A stand-in guest answers on the other end, as NoodleAgent.cs does.
final class WindowsAgentTests: XCTestCase {
    func testStandInGuestCanFinishAReplyAfterTheHostCloses() async throws {
        let ends = try Self.connectedSockets()
        let finished = expectation(description: "The guest finished answering")
        let guest = StandInGuest(ends.guest) { frame, guest in
            // A terminal request reached the guest just as the test tore down its host.
            ends.host.closeFile()
            guest.send(102, channel: frame.channel)
            finished.fulfill()
        }
        defer { withExtendedLifetime(guest) {} }
        try ends.host.write(contentsOf: WindowsAgentFrame(type: 1, channel: 7, payload: Data()).encoded)
        await fulfillment(of: [finished], timeout: 5)
    }

    func testPasteRequiresTheActiveGuestAndNeverReplaysOrEchoesFailures() async throws {
        let agent = WindowsAgent()
        let text = "private-clipboard-🪴\n" + String(repeating: "é", count: 6000)
        let sent = LockedFrames()
        agent.log = { message in XCTAssertFalse(message.contains("private-clipboard")) }
        let guest = StandInGuest(agent.guest!) { frame, guest in
            sent.append(frame)
            if sent.frames.count == 1 { guest.send(110, channel: frame.channel, payload: Data("true".utf8)) }
            else { guest.send(111, channel: frame.channel, payload: frame.payload) }
        }
        defer { withExtendedLifetime(guest) {} }
        guest.hello()
        _ = try await agent.waitForHello()
        XCTAssertFalse(agent.canPaste)
        do { try await agent.paste(text); XCTFail("Sent to an old guest") } catch {}
        agent.disconnected("Restarting")
        guest.send(100, channel: 0, payload: Data(#"{"agent":"test","computer":"desktop","user":"me","home":"/","canPaste":true}"#.utf8))
        _ = try await agent.waitForHello()
        XCTAssertTrue(agent.canPaste)
        try await agent.paste(text)
        do { try await agent.paste(text); XCTFail("Ignored refusal") }
        catch { XCTAssertFalse(error.localizedDescription.contains("private-clipboard")) }
        agent.disconnected("Stopped")
        XCTAssertFalse(agent.canPaste)
        XCTAssertEqual(sent.frames.map(\.type), [25, 25])
        XCTAssertTrue(sent.frames.allSatisfy { $0.payload == Data(text.utf8) })
    }

    func testItWaitsForTheAgentsHelloAndAnswersCalls() async throws {
        let agent = WindowsAgent()
        let guest = StandInGuest(agent.guest!) { frame, guest in
            if frame.type == 18 {
                let item = #"{"name":"a.txt","kind":"file","size":3,"modified":1,"version":"3:1"}"#
                guest.send(110, channel: frame.channel, payload: Data(item.utf8))
            }
        }
        guest.hello()
        let hello = try await agent.waitForHello()
        XCTAssertEqual(hello.user, "agent")
        XCTAssertEqual(hello.home, "C:\\Users\\agent")
        let item = try await agent.item(at: "C:\\a.txt")
        XCTAssertEqual(item, WindowsAgentItem(name: "a.txt", kind: "file", size: 3, modified: 1, version: "3:1", hidden: nil))
        withExtendedLifetime(guest) {}
    }

    @MainActor func testAClientsShellIsPowerShellOnAConsoleKeptForReadingBack() async throws {
        let agent = WindowsAgent()
        let opened = expectation(description: "opened")
        // The stand-in outlives the test, so a console opened again as the shell closes must not count twice.
        opened.assertForOverFulfill = false
        let guest = StandInGuest(agent.guest!) { frame, guest in
            switch frame.type {
            case 1:
                let request = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any]
                XCTAssertEqual(request?["cmd"] as? String, "powershell.exe -NoLogo")
                XCTAssertEqual(request?["pty"] as? Bool, true)
                opened.fulfill()
            case 2: guest.send(101, channel: frame.channel, payload: frame.payload)
            case 5: guest.send(102, channel: frame.channel, payload: Data([0, 0, 0, 0]))
            default: break
            }
        }
        guest.hello()
        _ = try await agent.waitForHello()
        let shell = WindowsAgentShell(agent: agent, current: { agent })
        await fulfillment(of: [opened], timeout: 5)
        try await shell.write(Data("dir\r\n".utf8))
        for _ in 0..<100 where String(decoding: try await shell.read(from: 0).data ?? Data(), as: UTF8.self) != "dir\r\n" {
            try await Task.sleep(for: .milliseconds(20))
        }
        let output = try await shell.read(from: 0).data
        XCTAssertEqual(output, Data("dir\r\n".utf8))
        XCTAssertFalse(shell.exited)
        XCTAssertTrue(WindowsAgentShell(agent: agent, current: { WindowsAgent() }).exited, "A shell goes with the agent it was opened through")
        await shell.close()
        XCTAssertTrue(shell.exited)
        withExtendedLifetime(guest) {}
    }

    func testOnlyWindowsSerialUploadsUseSmallFrames() async throws {
        let content = Data(repeating: 42, count: 256 * 1024) + Data([1, 2, 3])
        for kind in [ComputerKind.windows, .macOS, .linux] {
            let ends = try Self.connectedSockets()
            let agent = WindowsAgent(host: ends.host, kind: kind)
            XCTAssertEqual(agent.uploadFrames.pause, kind == .windows ? .microseconds(500) : nil)
            let received = LockedFrames()
            let guest = StandInGuest(ends.guest) { frame, guest in
                if frame.type == 14 { received.append(frame) }
                if frame.type == 15 { guest.send(110, channel: frame.channel, payload: Data("true".utf8)) }
            }
            defer { withExtendedLifetime(guest) {} }
            let chunks = AsyncStream<Data> { stream in
                stream.yield(content)
                stream.finish()
            }
            let sent = try await agent.write("upload.bin", from: chunks)
            XCTAssertEqual(sent, Int64(content.count))
            let frames = received.frames
            let expected = kind == .windows ? Array(repeating: 2048, count: 128) : [256 * 1024]
            XCTAssertEqual(frames.map { $0.payload.count }, expected + [3], kind.title)
            XCTAssertEqual(frames.reduce(into: Data()) { $0.append($1.payload) }, content)
        }
    }

    func testFilesGoAndComeInTheAgentsFrames() async throws {
        let agent = WindowsAgent()
        XCTAssertEqual(agent.uploadFrames.size, 2048)
        XCTAssertEqual(agent.uploadFrames.pause, .microseconds(500))
        let received = LockedFile()
        let guest = StandInGuest(agent.guest!) { frame, guest in
            switch frame.type {
            case 11:
                let request = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: String]
                XCTAssertEqual(request?["path"], "C:\\report.txt")
                guest.send(112, channel: frame.channel, payload: Data("hello ".utf8))
                guest.send(112, channel: frame.channel, payload: Data("Windows".utf8))
                guest.send(113, channel: frame.channel)
            case 12: XCTAssertEqual(String(decoding: frame.payload, as: UTF8.self), "C:\\upload.bin")
            case 14: received.append(frame.payload)
            case 15: guest.send(110, channel: frame.channel, payload: Data("true".utf8))
            default: break
            }
        }
        guest.hello()
        _ = try await agent.waitForHello()

        var read = Data()
        try await agent.read("C:\\report.txt", version: "13:1") { read.append($0) }
        XCTAssertEqual(String(decoding: read, as: UTF8.self), "hello Windows")

        let content = Data((0..<10_000).map { UInt8($0 % 251) })
        let chunks = AsyncStream<Data> { continuation in
            continuation.yield(content.prefix(4000))
            continuation.yield(content.dropFirst(4000))
            continuation.finish()
        }
        let sent = try await agent.write("C:\\upload.bin", from: chunks)
        XCTAssertEqual(sent, 10_000)
        XCTAssertEqual(received.data, content, "In small frames, as Windows' serial driver needs")
        withExtendedLifetime(guest) {}
    }

    private nonisolated static func item(_ name: String, kind: String) -> String {
        let fields: [String: Any] = ["name": name, "kind": kind, "size": 0, "modified": 1, "version": "0:1"]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: fields)) ?? Data(), as: UTF8.self)
    }

    /// A folder made, an item removed, renamed or copied at its version, as Files asks the agent on both hosts. A
    /// folder with something in it is not removed.
    func testFilesAreChangedInTheAgentsMessages() async throws {
        let agent = WindowsAgent()
        let asked = LockedFrames()
        let guest = StandInGuest(agent.guest!) { frame, guest in
            let path = String(decoding: frame.payload, as: UTF8.self)
            let answer: String
            switch frame.type {
            case 16, 17, 19, 22: asked.append(frame); answer = "true"
            case 18: answer = Self.item(path, kind: path.hasSuffix(".txt") ? "file" : "directory")
            case 10: answer = path == "C:\\full" ? "[\(Self.item("kept.txt", kind: "file"))]" : "[]"
            default: return
            }
            guest.send(110, channel: frame.channel, payload: Data(answer.utf8))
        }
        guest.hello()
        _ = try await agent.waitForHello()
        try await agent.change("mkdir", path: "C:\\new")
        try await agent.change("remove", path: "C:\\old")
        try await agent.change("rename", path: "C:\\a.txt", destination: "C:\\new\\b.txt")
        try await agent.change("copy", path: "C:\\b.txt", destination: "C:\\c.txt", version: "13:1")
        do {
            try await agent.change("chmod", path: "C:\\a.txt")
            XCTFail("An unknown change was sent")
        } catch {}
        do {
            try await agent.change("remove", path: "C:\\full")
            XCTFail("A folder went with what was in it")
        } catch { XCTAssertTrue(error.localizedDescription.contains("empty"), error.localizedDescription) }
        try await agent.change("remove", path: "C:\\a.txt")
        let frames = asked.frames
        XCTAssertEqual(frames.map(\.type), [17, 16, 19, 22, 16])
        XCTAssertEqual(String(decoding: frames[0].payload, as: UTF8.self), "C:\\new")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: frames[2].payload) as? [String: String], ["path": "C:\\a.txt", "destination": "C:\\new\\b.txt"])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: frames[3].payload) as? [String: String],
                       ["path": "C:\\b.txt", "destination": "C:\\c.txt", "version": "13:1"])
        withExtendedLifetime(guest) {}
    }

    func testWhatIsWaitingFailsWhenWindowsRestarts() async throws {
        let agent = WindowsAgent()
        let guest = StandInGuest(agent.guest!) { _, _ in }
        guest.hello()
        _ = try await agent.waitForHello()
        async let answer = agent.item(at: "C:\\a.txt")
        try await Task.sleep(for: .milliseconds(100))
        guest.hello()
        do {
            _ = try await answer
            XCTFail("A call outlived the agent it was made to")
        } catch { XCTAssertEqual(error.localizedDescription, "Windows restarted.") }
        withExtendedLifetime(guest) {}
    }

    /// QEMU closes its socket when the computer stops. An upload then under way fails, and so does anything asked
    /// after, rather than the write to the closed socket ending the host.
    func testAnUploadFailsWhenTheComputerStopsPartway() async throws {
        let ends = try Self.connectedSockets()
        let agent = WindowsAgent(host: ends.host)
        var given = 0
        // The second chunk comes once the computer has stopped; the first is small enough to need no reader.
        let chunks = AsyncStream<Data>(unfolding: {
            given += 1
            if given == 2 { ends.guest.closeFile() }
            return given <= 2 ? Data(count: 2048) : nil
        })
        do {
            _ = try await agent.write("C:\\upload.bin", from: chunks)
            XCTFail("An upload to a stopped computer succeeded")
        } catch { XCTAssertEqual(error.localizedDescription, "Windows stopped.") }
    }

    func testDisconnectsNameTheGuestSystem() async throws {
        for kind in [ComputerKind.linux, .macOS] {
            let ends = try Self.connectedSockets()
            let agent = WindowsAgent(host: ends.host, kind: kind)
            let closed = expectation(description: kind.title)
            agent.onClose = { closed.fulfill() }
            ends.guest.closeFile()
            await fulfillment(of: [closed], timeout: 5)
            do { _ = try await agent.item(at: "/file"); XCTFail("Read a stopped guest") }
            catch { XCTAssertEqual(error.localizedDescription, "\(kind.title) stopped.") }
        }
    }

    func testAStoppedComputersAgentRefusesWhatIsAskedOfItAtOnce() async throws {
        let ends = try Self.connectedSockets()
        let agent = WindowsAgent(host: ends.host)
        let closed = expectation(description: "closed")
        agent.onClose = { closed.fulfill() }
        ends.guest.closeFile()
        await fulfillment(of: [closed], timeout: 5)
        agent.ping()
        let asked = expectation(description: "refused")
        asked.expectedFulfillmentCount = 3
        Task {
            do { _ = try await agent.item(at: "C:\\a.txt") } catch { XCTAssertEqual(error.localizedDescription, "Windows stopped."); asked.fulfill() }
            do { _ = try await agent.run("ver") } catch { XCTAssertEqual(error.localizedDescription, "Windows stopped."); asked.fulfill() }
            do { try await agent.read("C:\\a.txt", version: "1:1") { _ in } } catch { XCTAssertEqual(error.localizedDescription, "Windows stopped."); asked.fulfill() }
        }
        await fulfillment(of: [asked], timeout: 5)
    }

    /// Both ends of a connection as ncomputerd has it to QEMU, which keeps only its own.
    private static func connectedSockets() throws -> (host: FileHandle, guest: FileHandle) {
        var pair: [Int32] = [0, 0]
        #if canImport(Darwin)
        let made = socketpair(AF_UNIX, SOCK_STREAM, 0, &pair)
        #else
        let made = socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &pair)
        #endif
        guard made == 0 else { throw ComputerError("No sockets.") }
        return (FileHandle(fileDescriptor: pair[0], closeOnDealloc: true), FileHandle(fileDescriptor: pair[1], closeOnDealloc: true))
    }

    // Moved with the agent from Noodle Computer's own tests.

    func testAcceptedRestartInvalidatesTheOldGreeting() async throws {
        let agent = WindowsAgent()
        let greeting = Data(#"{"agent":"7","computer":"test","user":"test","home":"C:\\Users\\test"}"#.utf8)
        try agent.guest!.write(contentsOf: WindowsAgentFrame(type: 100, channel: 0, payload: greeting).encoded)
        _ = try await agent.waitForHello()
        XCTAssertNotNil(agent.hello)
        let guest = Task.detached {
            var decoder = WindowsAgentFrame.Decoder()
            while true {
                for frame in try decoder.append(agent.guest!.availableData) {
                    XCTAssertEqual(frame.type, 24)
                    try agent.guest!.write(contentsOf: WindowsAgentFrame(type: 110, channel: frame.channel, payload: Data()).encoded)
                    return
                }
            }
        }
        try await agent.restart()
        try await guest.value
        XCTAssertNil(agent.hello, "A successful restart request must stop advertising the previous Windows session.")
    }

    /// Uploads, terminal input and requests are sent from different threads; a frame larger than the socket's
    /// buffer is written in pieces, and the pieces of two frames must not interleave on the way to Windows.
    #if os(Linux)
    /// Asking the agent to say hello never blocks: until it runs, as while Windows installs, nothing reads the port,
    /// so an ask is sent only once the one before it was read, rather than piling up until writing blocks the host.
    func testPingingAnAgentThatReadsNothingNeverBlocks() throws {
        let agent = WindowsAgent()
        let guest = try XCTUnwrap(agent.guest)
        let done = DispatchSemaphore(value: 0)
        Thread {
            for _ in 0..<5000 { agent.ping() }
            done.signal()
        }.start()
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success, "Pinging blocked")
        var unread: Int32 = 0
        XCTAssertEqual(ioctl(guest.fileDescriptor, UInt(FIONREAD), &unread), 0)
        XCTAssertEqual(Int(unread), WindowsAgentFrame(type: 21, channel: 0).encoded.count, "One ask waits; the rest were not sent")
    }
    #endif

    func testFramesSentFromManyThreadsArriveWhole() throws {
        let agent = WindowsAgent()
        let senders = 8, each = 6, size = 150_000
        let outcome = Outcome()
        let reader = Thread {
            var decoder = WindowsAgentFrame.Decoder()
            var intact = true
            var bytes = 0
            // Keep draining after a broken frame, so the senders never block on a full socket.
            while bytes < senders * each * (size + 9) {
                let data = agent.guest!.availableData
                guard !data.isEmpty else { break }
                bytes += data.count
                guard intact else { continue }
                do {
                    for frame in try decoder.append(data) {
                        if frame.payload != Data(repeating: UInt8(frame.channel), count: size) { intact = false }
                        else { outcome.frames += 1 }
                    }
                } catch { intact = false }
            }
            outcome.finish(intact)
        }
        reader.start()
        DispatchQueue.global().async {
            DispatchQueue.concurrentPerform(iterations: senders) { sender in
                for _ in 0..<each { agent.send(14, channel: UInt32(sender + 1), payload: Data(repeating: UInt8(sender + 1), count: size)) }
            }
        }
        XCTAssertEqual(outcome.wait(seconds: 120), true, "frames from different threads interleaved")
        XCTAssertEqual(outcome.frames, senders * each)
    }

    private final class Outcome: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private var intact: Bool?
        var frames = 0
        func finish(_ intact: Bool) { self.intact = intact; done.signal() }
        func wait(seconds: Double) -> Bool? { done.wait(timeout: .now() + seconds) == .success ? intact : nil }
    }
}

private final class LockedFile: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    func append(_ data: Data) { lock.withLock { bytes.append(data) } }
    var data: Data { lock.withLock { bytes } }
}

private final class LockedFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [WindowsAgentFrame] = []
    func append(_ frame: WindowsAgentFrame) { lock.withLock { kept.append(frame) } }
    var frames: [WindowsAgentFrame] { lock.withLock { kept } }
}
