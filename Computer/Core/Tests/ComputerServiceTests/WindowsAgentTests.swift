import ComputerBridge
import ComputerCore
import Foundation
import XCTest
@testable import ComputerService

/// The Noodle agent in Windows as both hosts reach it: Noodle Computer over a virtio console on the Mac, ncomputerd
/// over QEMU's socket for the same port on Linux. A stand-in guest answers on the other end, as NoodleAgent.cs does.
final class WindowsAgentTests: XCTestCase {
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

    func testFilesGoAndComeInTheAgentsFrames() async throws {
        let agent = WindowsAgent()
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

/// The guest's end of the agent's port: says hello and answers frames as `answer` decides.
private final class StandInGuest: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private var decoder = WindowsAgentFrame.Decoder()

    init(_ handle: FileHandle, answer: @escaping (WindowsAgentFrame, StandInGuest) -> Void) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty, let frames = try? self.lock.withLock({ try self.decoder.append(data) }) else { return }
            for frame in frames { answer(frame, self) }
        }
    }

    deinit { handle.readabilityHandler = nil }

    func hello() {
        let hello = #"{"agent":"test","computer":"NOODLE","user":"agent","home":"C:\\Users\\agent"}"#
        send(100, channel: 0, payload: Data(hello.utf8))
    }

    func send(_ type: UInt8, channel: UInt32, payload: Data = Data()) {
        lock.withLock { handle.write(WindowsAgentFrame(type: type, channel: channel, payload: payload).encoded) }
    }
}

private final class LockedFile: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    func append(_ data: Data) { lock.withLock { bytes.append(data) } }
    var data: Data { lock.withLock { bytes } }
}
