// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerCore
import Darwin
import XCTest
@testable import ComputerEngine
@testable import NoodleComputer

/// A runtime that does what a test tells it and records what the store asks of it.
@MainActor final class StandInRuntime: ComputerRuntime {
    var startError: Error?
    var requestError: Error?
    var stopError: Error?
    var shutdownRequest: ComputerShutdownRequest?
    var outcome = ComputerStopOutcome.stopped
    /// What it says through `onEnd` while stopping, as Windows does.
    var endWhileStopping: ComputerRuntimeEnd?
    var stillRunningAfterFailedStart = false
    var ready = true
    var quitsGracefully = false
    /// The kind's own start work.
    var whileStarting: ((ComputerSession) -> Void)?
    private(set) var calls: [String] = []
    var onEnd: ((ComputerRuntimeEnd) -> Void)?

    func start(in session: ComputerSession, store: ComputerStore) async throws {
        calls.append("start")
        whileStarting?(session)
        if let startError { throw startError }
    }

    func requestGuestShutdown() throws -> ComputerShutdownRequest? {
        calls.append("request shutdown")
        if let requestError { throw requestError }
        return shutdownRequest
    }

    func stop(force: Bool) async throws -> ComputerStopOutcome {
        calls.append(force ? "force stop" : "stop")
        if let stopError { throw stopError }
        if let endWhileStopping { onEnd?(endWhileStopping) }
        return outcome
    }

    func cleanUpFailedStart() async -> Bool {
        calls.append("clean up")
        return !stillRunningAfterFailedStart
    }

    var servicesReady: Bool { ready }
    var shutsDownOnQuit: Bool { quitsGracefully }

    /// Shells clients opened, oldest first.
    private(set) var shells: [StandInShell] = []
    func openShell() async throws -> any ComputerShell {
        let shell = StandInShell()
        shells.append(shell)
        return shell
    }

    /// What a person watching remotely sees; a shell without it.
    var screen: ComputerLiveScreen?
    func liveScreen(in session: ComputerSession) -> ComputerLiveScreen? { screen }

    var terminalError: Error?
    func openTerminal(in session: ComputerSession, store: ComputerStore) async throws {
        calls.append("open terminal")
        if let terminalError { throw terminalError }
        session.terminal = GuestTerminal()
    }
}

/// A client's shell that echoes what it is sent.
@MainActor final class StandInShell: ReplayedShell {
    let id = UUID()
    var replay = TerminalReplay()
    var exited = false
    var running: Bool?
    private(set) var written: [Data] = []
    private(set) var size: (columns: Int, rows: Int)?
    private(set) var closed = false

    func write(_ data: Data) async throws { written.append(data); replay.append(data) }
    func resize(columns: Int, rows: Int) async throws { size = (columns, rows) }
    func runsCommand() async -> Bool? { running }
    func close() async { closed = true; exited = true }
}

@MainActor final class ComputerLifecycleTests: XCTestCase {
    private func makeStore(_ runtime: StandInRuntime) throws -> (store: ComputerStore, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try ComputerStore(root: root)
        store.makeRuntime = { _, _ in runtime }
        store.guestShutdownWait = { _ in }
        return (store, root)
    }

    private func makeSession() -> ComputerSession {
        ComputerSession(ComputerTemplate.shell.makeComputer(name: "Stand-in"))
    }

    func testStartPutsTheRuntimeInItsSessionBeforeStartingIt() async throws {
        let runtime = StandInRuntime()
        runtime.ready = false
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = makeSession()
        session.showingFiles = true
        var heldWhileStarting = false
        runtime.whileStarting = { heldWhileStarting = $0.runtime === runtime && $0.phase == .starting }

        await store.start(session)
        XCTAssertTrue(heldWhileStarting)
        XCTAssertEqual(session.phase, .running)
        XCTAssertTrue(session.runtime === runtime)
        XCTAssertTrue(session.waitingForWindows, "Its services are not there yet")
        XCTAssertFalse(session.showingFiles)
        XCTAssertFalse(session.canDelete)

        await store.start(session)
        XCTAssertEqual(runtime.calls, ["start"], "A running computer is not started again")
    }

    func testStopLetsTheRuntimeGo() async throws {
        let runtime = StandInRuntime()
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = makeSession()
        await store.start(session)
        session.terminal = GuestTerminal()

        await store.stop(session)
        XCTAssertEqual(runtime.calls, ["start", "request shutdown", "stop"])
        XCTAssertEqual(session.phase, .stopped)
        XCTAssertNil(session.runtime)
        XCTAssertNil(session.terminal)
        XCTAssertTrue(session.canDelete)

        await store.start(session)
        await store.stop(session, force: true)
        XCTAssertEqual(runtime.calls.suffix(2), ["start", "force stop"], "Force Stop does not ask the guest")
        XCTAssertEqual(session.phase, .stopped)
    }

    func testAFailedStopKeepsTheRuntime() async throws {
        let runtime = StandInRuntime()
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = makeSession()
        await store.start(session)
        runtime.stopError = ComputerError("The guest did not stop.")

        await store.stop(session)
        XCTAssertEqual(session.phase, .failed("The guest did not stop."))
        XCTAssertTrue(session.runtime === runtime)
        XCTAssertFalse(session.canDelete)
    }

    func testAFailedStartIsCleanedUp() async throws {
        let runtime = StandInRuntime()
        runtime.startError = ComputerError("The guest did not start.")
        runtime.whileStarting = { $0.terminal = GuestTerminal() }
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = makeSession()

        await store.start(session)
        XCTAssertEqual(runtime.calls, ["start", "clean up"])
        XCTAssertEqual(session.phase, .failed("The guest did not start."))
        XCTAssertNil(session.runtime)
        XCTAssertNil(session.terminal)
        XCTAssertTrue(session.canDelete)
    }

    func testAFailedStartThatLeftTheComputerRunningKeepsItForForceStop() async throws {
        let runtime = StandInRuntime()
        runtime.startError = ComputerError("The guest stopped answering.")
        runtime.stillRunningAfterFailedStart = true
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = makeSession()

        await store.start(session)
        XCTAssertEqual(session.phase, .failed("The guest stopped answering."))
        XCTAssertTrue(session.runtime === runtime)
        XCTAssertFalse(session.canDelete)

        await store.stop(session, force: true)
        XCTAssertEqual(session.phase, .stopped)
        XCTAssertNil(session.runtime)
        XCTAssertTrue(session.canDelete)
    }

    func testARuntimeThatCannotBeMadeLeavesNothingBehind() async throws {
        let (store, root) = try makeStore(StandInRuntime())
        defer { try? FileManager.default.removeItem(at: root) }
        store.makeRuntime = { _, _ in throw ComputerError("The previous virtual machine has not stopped.") }
        let session = makeSession()

        await store.start(session)
        XCTAssertEqual(session.phase, .failed("The previous virtual machine has not stopped."))
        XCTAssertNil(session.runtime)
        XCTAssertTrue(session.canDelete)
    }

    func testAGuestThatIgnoresShutdownIsForceStopped() async throws {
        let runtime = StandInRuntime()
        runtime.shutdownRequest = .forceAfter(.seconds(30))
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        var waited: [Duration] = []
        store.guestShutdownWait = { waited.append($0) }
        let session = makeSession()
        await store.start(session)

        await store.stop(session)
        XCTAssertEqual(waited, [.seconds(30)])
        XCTAssertEqual(runtime.calls, ["start", "request shutdown", "force stop"])
        XCTAssertEqual(session.phase, .stopped)
        XCTAssertNil(session.runtime)
    }

    func testAGuestThatShutsDownIsNotForceStopped() async throws {
        let runtime = StandInRuntime()
        runtime.shutdownRequest = .forceAfter(.seconds(30))
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        store.guestShutdownWait = { _ in runtime.onEnd?(.stopped(nil)) }
        let session = makeSession()
        await store.start(session)

        await store.stop(session)
        XCTAssertEqual(runtime.calls, ["start", "request shutdown"])
        XCTAssertEqual(session.phase, .stopped)
        XCTAssertNil(session.runtime)
    }

    func testAGuestLeftToShutDownIsOnlyAsked() async throws {
        let runtime = StandInRuntime()
        runtime.shutdownRequest = .leftToGuest
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        var waited = false
        store.guestShutdownWait = { _ in waited = true }
        let session = makeSession()
        await store.start(session)

        await store.stop(session)
        XCTAssertFalse(waited)
        XCTAssertEqual(runtime.calls, ["start", "request shutdown"])
        XCTAssertEqual(session.phase, .running, "Force Stop stays available until the guest stops")
        XCTAssertTrue(session.runtime === runtime)

        runtime.requestError = ComputerError("The guest cannot be asked to stop.")
        await store.stop(session)
        XCTAssertEqual(store.error, "The guest cannot be asked to stop.")
        XCTAssertEqual(session.phase, .running)
    }

    func testOnlyLinuxGuestsAreForceStoppedAfterIgnoringShutdown() {
        XCTAssertEqual(VirtualComputer.shutdownRequest(for: .linux), .forceAfter(.seconds(30)))
        XCTAssertEqual(VirtualComputer.shutdownRequest(for: .macOS), .leftToGuest)
    }

    func testARuntimeThatReportsItsOwnStopKeepsWhatItSaid() async throws {
        let runtime = StandInRuntime()
        runtime.outcome = .reported
        runtime.endWhileStopping = .stopped(ComputerError("Windows stopped with an error."))
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = makeSession()
        await store.start(session)

        await store.stop(session)
        XCTAssertEqual(session.phase, .failed("Windows stopped with an error."))
        XCTAssertNil(session.runtime)

        runtime.endWhileStopping = nil
        await store.start(session)
        await store.stop(session)
        XCTAssertEqual(session.phase, .stopped, "One that did not report is let go by the store")
        XCTAssertNil(session.runtime)
    }

    func testARuntimeThatEndsByItselfLeavesItsSession() async throws {
        let runtime = StandInRuntime()
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = makeSession()

        await store.start(session)
        session.display = NativeDisplay { throw ComputerError("There is no guest.") }
        runtime.onEnd?(.stopped(ComputerError("The guest crashed.")))
        XCTAssertEqual(session.phase, .failed("The guest crashed."))
        XCTAssertNil(session.runtime)
        XCTAssertNil(session.display, "Its screen goes with it")

        await store.start(session)
        runtime.onEnd?(.disconnected("The connection closed."))
        XCTAssertEqual(session.phase, .failed("The connection closed."))
        XCTAssertNil(session.runtime)

        await store.start(session)
        runtime.onEnd?(.connectionLost("The desktop disconnected."))
        XCTAssertEqual(session.phase, .failed("The desktop disconnected."))
        XCTAssertTrue(session.runtime === runtime, "It may still be running, so Stop can still end it")

        let old = StandInRuntime()
        session.runtimeEnded(old, .stopped(nil))
        XCTAssertTrue(session.runtime === runtime, "An old runtime's word is ignored")
    }

    /// One that ends while it starts is not shown as running afterwards.
    func testARuntimeThatEndsWhileStartingStaysEnded() async throws {
        let runtime = StandInRuntime()
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = makeSession()
        runtime.whileStarting = { _ in runtime.onEnd?(.stopped(ComputerError("The guest crashed."))) }
        await store.start(session)
        XCTAssertEqual(session.phase, .failed("The guest crashed."))
        XCTAssertNil(session.runtime)
    }

    func testQuittingAsksThoseThatMustShutDownBeforeForceStoppingTheRest() async throws {
        let graceful = StandInRuntime(), other = StandInRuntime()
        graceful.quitsGracefully = true
        let (store, root) = try makeStore(graceful)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = makeSession(), second = makeSession()
        store.makeRuntime = { session, _ in session === first ? graceful : other }
        store.sessions = [first, second]
        await store.start(first)
        await store.start(second)

        await store.shutdown()
        XCTAssertEqual(graceful.calls, ["start", "request shutdown", "stop"])
        XCTAssertEqual(other.calls, ["start", "force stop"])
        XCTAssertEqual(first.phase, .stopped)
        XCTAssertEqual(second.phase, .stopped)
    }

    func testAComputerIsDeletedOnlyOnceItsRuntimeIsGone() async throws {
        let runtime = StandInRuntime()
        let (store, root) = try makeStore(runtime)
        defer { try? FileManager.default.removeItem(at: root) }
        let computer = ComputerTemplate.shell.makeComputer(name: "Deleted")
        try FileManager.default.createDirectory(at: store.library.stagingDirectory(for: computer.id), withIntermediateDirectories: true)
        let session = ComputerSession(try store.library.commit(computer))
        store.sessions = [session]; store.selection = session.id
        await store.start(session)

        store.remove(session)
        XCTAssertEqual(store.sessions.map(\.id), [session.id], "A running computer is not deleted")

        await store.stop(session)
        store.remove(session)
        XCTAssertNil(store.error)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.selection)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.library.directory(for: session.id).path))
    }
}

/// When a container has ended by itself, which it is watched for while it runs.
final class ContainerEndTests: XCTestCase {
    func testTheEndOfItsWorkspaceIsTheComputersEnd() async throws {
        let shutDown = await ContainerComputer.waitForEnd(workspace: { 0 }, machineEnded: { false })
        XCTAssertEqual(describe(shutDown), "stopped", "Shut down from inside")
        let killed = await ContainerComputer.waitForEnd(workspace: { 137 }, machineEnded: { false })
        XCTAssertEqual(describe(killed), "needs attention", "Killed, as when it runs out of memory")
    }

    private func describe(_ end: ComputerRuntimeEnd?) -> String {
        guard let end else { return "still running" }
        guard case .stopped(let error) = end else { return "disconnected" }
        return error == nil ? "stopped" : "needs attention"
    }

    /// Losing the connection that waits is not the computer's end: it would stop a running computer.
    func testOnlyALostConnectionIsNotTheEnd() async throws {
        var looks = 0
        let end = await ContainerComputer.waitForEnd(workspace: { throw ComputerError("The connection closed.") },
                                                     machineEnded: { looks += 1; return looks == 3 }, every: .milliseconds(1))
        XCTAssertEqual(looks, 3, "Its machine is looked at until it has gone")
        XCTAssertEqual(describe(end), "needs attention")
    }

    func testStopEndsTheWatch() async {
        let watch = Task {
            await ContainerComputer.waitForEnd(workspace: { throw ComputerError("The connection closed.") }, machineEnded: { false })
        }
        watch.cancel()
        let end = await watch.value
        XCTAssertEqual(describe(end), "still running", "One asked to stop did not end by itself")
    }
}

/// Clients' requests take one path whatever the kind: shells come from the runtime, belong to the agent that
/// opened them, and go with the runtime they ran in.
@MainActor final class ComputerProviderRequestTests: XCTestCase {
    private let peer = "com.pdparchitect.noodle.integration"
    private var root: URL!
    /// Held here: the provider holds its store weakly.
    private var store: ComputerStore!

    override func tearDown() {
        store = nil
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func make(_ runtime: StandInRuntime, template: ComputerTemplate = .shell) throws -> (store: ComputerStore, provider: ComputerProvider, session: ComputerSession) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try ComputerStore(root: root)
        store.makeRuntime = { _, _ in runtime }
        store.guestShutdownWait = { _ in }
        let session = ComputerSession(template.makeComputer(name: "Stand-in"))
        store.sessions = [session]
        self.store = store
        let provider = try ComputerProvider(store: store, socket: root.appendingPathComponent("p.sock"), listens: false)
        return (store, provider, session)
    }

    private func open(_ provider: ComputerProvider, _ session: ComputerSession, agent: UUID) async throws -> UUID {
        let reply = try await provider.handle(.init(.terminalOpen, computerID: session.id, agentID: agent), peer: peer)
        return try XCTUnwrap(reply.terminalID)
    }

    /// A computer without a screen is not shown live, nor started for it: people open a terminal of their own.
    func testAComputerWithoutAScreenHasNothingToWatch() async throws {
        let (_, provider, session) = try make(StandInRuntime())
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        let socket = SurfaceSocket(fd: fds[0])
        defer { socket.close(); _ = Darwin.close(fds[1]) }
        do {
            _ = try await provider.handle(.init(.surfaceStream, computerID: session.id), peer: peer, surface: socket)
            XCTFail("It was shown live")
        } catch { XCTAssertEqual(error.localizedDescription, "This computer has no screen to watch.") }
        XCTAssertEqual(session.phase, .stopped)
    }

    /// A live view goes with the run it showed, as soon as that ends and without a request to notice it. One kept showed
    /// the stopped run's screen when the computer started again, and held bots off.
    func testALiveViewEndsWithTheRunItShowed() async throws {
        let runtime = StandInRuntime()
        let (store, provider, session) = try make(runtime, template: .desktop)
        var viewers: [Int32] = []
        defer { viewers.forEach { _ = Darwin.close($0) } }
        func watch(showing shown: XCTestExpectation) async throws -> SurfaceSocket {
            runtime.screen = ComputerLiveScreen(key: "display", capture: { shown.fulfill(); return nil }, apply: { _ in })
            var fds: [Int32] = [0, 0]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
            viewers.append(fds[1])
            let socket = SurfaceSocket(fd: fds[0])
            _ = try await provider.handle(.init(.surfaceStream, computerID: session.id), peer: peer, surface: socket)
            return socket
        }
        func shown(_ run: String) -> XCTestExpectation {
            let seen = expectation(description: "the \(run) run's screen was shown")
            seen.assertForOverFulfill = false
            return seen
        }

        await store.start(session)
        let first = shown("first")
        let crashed = try await watch(showing: first)
        await fulfillment(of: [first], timeout: 10)
        XCTAssertFalse(crashed.isClosed)
        runtime.onEnd?(.stopped(ComputerError("The guest crashed.")))
        XCTAssertTrue(crashed.isClosed)

        // Started and stopped in Noodle Computer's window, where the provider is not asked.
        await store.start(session)
        let second = shown("second")
        let stopped = try await watch(showing: second)
        await fulfillment(of: [second], timeout: 10)
        await store.stop(session)
        XCTAssertTrue(stopped.isClosed)

        await store.start(session)
        _ = try await open(provider, session, agent: UUID())
        let third = shown("third")
        let running = try await watch(showing: third)
        await fulfillment(of: [third], timeout: 10)
        XCTAssertFalse(running.isClosed)
        running.close()
    }

    func testAShellIsItsAgentsFromOpenToClose() async throws {
        let runtime = StandInRuntime()
        let (_, provider, session) = try make(runtime)
        let agent = UUID(), other = UUID()
        _ = try await provider.handle(.init(.start, computerID: session.id, agentID: agent), peer: peer)
        XCTAssertEqual(session.phase, .running)
        let id = try await open(provider, session, agent: agent)
        let shell = try XCTUnwrap(runtime.shells.first)
        XCTAssertEqual(id, shell.id)

        _ = try await provider.handle(.init(.terminalWrite, computerID: session.id, agentID: agent, terminalID: id, data: Data("ls\r".utf8)), peer: peer)
        XCTAssertEqual(shell.written, [Data("ls\r".utf8)])
        let read = ComputerRequest(.terminalRead, computerID: session.id, agentID: agent, terminalID: id, offset: 0)
        let output = try await provider.handle(read, peer: peer)
        XCTAssertEqual(output.data, Data("ls\r".utf8))
        XCTAssertEqual(output.offset, 3)
        XCTAssertEqual(output.exited, false)
        _ = try await provider.handle(.init(.terminalResize, computerID: session.id, agentID: agent, terminalID: id, columns: 80, rows: 24), peer: peer)
        XCTAssertEqual(shell.size?.columns, 80)
        XCTAssertEqual(shell.size?.rows, 24)

        var theirs = read; theirs.agentID = other
        do { _ = try await provider.handle(theirs, peer: peer); XCTFail("Another agent read the shell") } catch {}
        shell.running = true
        let mine = try await provider.handle(.init(.terminalList, computerID: session.id, agentID: agent), peer: peer).terminals ?? []
        XCTAssertEqual(mine.map(\.id), [id])
        XCTAssertEqual(mine.first?.running, true)
        let listed = try await provider.handle(.init(.terminalList, computerID: session.id, agentID: other), peer: peer).terminals
        XCTAssertEqual(listed, [], "each agent lists its own")

        let preview = try await provider.handle(.init(.preview, computerID: session.id, agentID: agent), peer: peer)
        XCTAssertEqual(preview.view, "terminal", "a computer without a screen shows its shell")
        XCTAssertEqual(preview.terminalID, id)
        XCTAssertEqual(preview.computerID, session.id)
        XCTAssertEqual(preview.data, Data("ls\r".utf8))

        _ = try await provider.handle(.init(.terminalClose, computerID: session.id, agentID: agent, terminalID: id), peer: peer)
        XCTAssertTrue(shell.closed)
        do { _ = try await provider.handle(read, peer: peer); XCTFail("A closed shell was read") } catch {}
    }

    func testShellsGoWithTheRuntimeTheyRanIn() async throws {
        let first = StandInRuntime(), second = StandInRuntime()
        let (store, provider, session) = try make(first)
        let agent = UUID()
        await store.start(session)
        let id = try await open(provider, session, agent: agent)
        let resolve = ComputerRequest(.terminalResolve, agentID: agent, terminalID: id)
        let resolved = try await provider.handle(resolve, peer: peer)
        XCTAssertEqual(resolved.computerID, session.id)

        await store.stop(session)
        store.makeRuntime = { _, _ in second }
        await store.start(session)
        XCTAssertTrue(session.runtime === second)
        do {
            _ = try await provider.handle(.init(.terminalRead, computerID: session.id, agentID: agent, terminalID: id), peer: peer)
            XCTFail("A shell outlived its runtime")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Terminal session is unavailable or belongs to another agent.")
        }
        do { _ = try await provider.handle(resolve, peer: peer); XCTFail("A shell outlived its runtime") } catch {}
        let listed = try await provider.handle(.init(.terminalList, computerID: session.id, agentID: agent), peer: peer).terminals
        XCTAssertEqual(listed, [])
    }

    func testRevokingClosesOnlyThatAgentsShells() async throws {
        let runtime = StandInRuntime()
        let (store, provider, session) = try make(runtime)
        await store.start(session)
        let agent = UUID(), other = UUID()
        _ = try await open(provider, session, agent: agent)
        let kept = try await open(provider, session, agent: other)

        _ = try await provider.handle(.init(.revoke, computerID: session.id, agentID: agent), peer: peer)
        XCTAssertEqual(runtime.shells.map(\.closed), [true, false])
        let listed = try await provider.handle(.init(.terminalList, computerID: session.id, agentID: other), peer: peer).terminals ?? []
        XCTAssertEqual(listed.map(\.id), [kept])
    }

    func testEachComputerHoldsSixteenRunningAgentShells() async throws {
        let runtime = StandInRuntime()
        let (store, provider, session) = try make(runtime)
        await store.start(session)
        for _ in 0..<16 { _ = try await open(provider, session, agent: UUID()) }
        do { _ = try await open(provider, session, agent: UUID()); XCTFail("A 17th shell opened") } catch {}
        runtime.shells[0].exited = true
        _ = try await open(provider, session, agent: UUID())
        XCTAssertEqual(runtime.shells.count, 17)
    }

    // An operation it does not handle, such as an update without its changes or an image update, says so, whether the computer runs or not.
    func testAnUnhandledOperationIsUnsupported() async throws {
        let runtime = StandInRuntime()
        let (store, provider, session) = try make(runtime)
        for running in [false, true] {
            if running { await store.start(session) }
            for operation in [ComputerOperation.update, .borrow, .updateImage] {
                do {
                    _ = try await provider.handle(.init(operation, computerID: session.id, agentID: UUID()), peer: peer)
                    XCTFail("\(operation) was answered")
                } catch {
                    XCTAssertEqual(error.localizedDescription, "Unsupported computer operation.", "\(operation), running: \(running)")
                }
            }
        }
        XCTAssertEqual(session.computer.name, "Stand-in")
    }

    func testAStoppedOrStartingComputerSaysSo() async throws {
        let runtime = StandInRuntime()
        runtime.ready = false
        let (store, provider, session) = try make(runtime)
        let request = ComputerRequest(.terminalOpen, computerID: session.id, agentID: UUID())
        do { _ = try await provider.handle(request, peer: peer); XCTFail("A stopped computer opened a shell") } catch {
            XCTAssertEqual(error.localizedDescription,
                           "Computer is stopped. Start it in \(ComputerAppIdentity.name) or with computer start --computer \(session.id.uuidString).")
        }
        await store.start(session)
        do { _ = try await provider.handle(request, peer: peer); XCTFail("A computer still starting opened a shell") } catch {
            XCTAssertEqual(error.localizedDescription, "Linux Container is still starting. Try again in a minute.")
        }
        XCTAssertTrue(runtime.shells.isEmpty)
    }

    // As ncomputerd does: a computer that finishes installing, as Windows does on its first start, is announced once to
    // each of Noodle's apps, for every bot it is assigned to, once its services are there; never to an app outside Noodle.
    func testEachNoodleAppIsToldOnceAComputerFinishedInstalling() async throws {
        let runtime = StandInRuntime()
        runtime.ready = false
        let (store, provider, session) = try make(runtime)
        XCTAssertFalse(session.computer.installationComplete)
        XCTAssertEqual(provider.idleNotices(for: peer), [])
        await store.start(session)
        session.computer.installationComplete = true
        XCTAssertEqual(provider.idleNotices(for: peer), [], "Not before its services are there")
        runtime.ready = true
        let installed = ComputerIdleNotice(computerID: session.id, agentID: nil,
                                           note: "Stand-in finished installing Linux Container and is running. You can use it now.", assigned: true)
        XCTAssertEqual(provider.idleNotices(for: peer), [installed])
        XCTAssertEqual(provider.idleNotices(for: peer), [], "Told once")
        XCTAssertEqual(provider.idleNotices(for: "com.pdparchitect.noodle.integration.tools.computer"), [], "Noodle's tool extension is Noodle")
        XCTAssertEqual(provider.idleNotices(for: ComputerExternalPeer.peer(UUID())), [])
        XCTAssertEqual(provider.idleNotices(for: "com.pdparchitect.noodle.hub.tests"), [installed], "The Hub is told too")
        await store.stop(session)
        await store.start(session)
        XCTAssertEqual(provider.idleNotices(for: peer), [], "Starting an installed computer again is not announced")
    }

    func testAComputerThatCouldNotFinishInstallingIsAnnouncedOnce() async throws {
        let runtime = StandInRuntime()
        runtime.startError = ComputerError("Windows graphics stopped. Start this computer again.")
        let (store, provider, session) = try make(runtime)
        await store.start(session)
        let failed = ComputerIdleNotice(computerID: session.id, agentID: nil,
                                        note: "Stand-in could not finish installing Linux Container: Windows graphics stopped. Start this computer again.",
                                        assigned: true)
        XCTAssertEqual(provider.idleNotices(for: peer), [failed])
        await store.start(session)
        XCTAssertEqual(provider.idleNotices(for: peer), [], "A start that fails again is not announced again")
    }
}

/// The window asks the runtime and the kind's capabilities, never the kind, what it shows and offers.
@MainActor final class ComputerWindowTests: XCTestCase {
    private var root: URL!

    override func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func start(_ runtime: StandInRuntime, kind: ComputerKind? = nil) async throws -> (ComputerStore, ComputerSession) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try ComputerStore(root: root)
        store.makeRuntime = { _, _ in runtime }
        let session = ComputerSession(kind.map { Computer(name: "Stand-in", kind: $0) } ?? ComputerTemplate.shell.makeComputer(name: "Stand-in"))
        await store.start(session)
        return (store, session)
    }

    func testTerminalOpensThroughTheRuntimeOnce() async throws {
        let runtime = StandInRuntime()
        let (store, session) = try await start(runtime)
        XCTAssertNil(session.terminal)
        if case .none = session.surface {} else { XCTFail("A shell has no surface") }

        await store.selectDisplay(.files, in: session)
        XCTAssertEqual(session.displayMode, .files)
        await store.selectDisplay(.terminal, in: session)
        XCTAssertEqual(session.displayMode, .terminal)
        let terminal = try XCTUnwrap(session.terminal)
        await store.selectDisplay(.files, in: session)
        await store.selectDisplay(.terminal, in: session)
        XCTAssertTrue(session.terminal === terminal, "An open terminal stays open")
        XCTAssertEqual(runtime.calls, ["start", "open terminal"])
        XCTAssertNil(store.error)
    }

    func testATerminalThatCannotOpenSaysSoAndKeepsTheView() async throws {
        let runtime = StandInRuntime()
        runtime.terminalError = ComputerError("The guest is busy.")
        let (store, session) = try await start(runtime)
        await store.selectDisplay(.files, in: session)
        await store.selectDisplay(.terminal, in: session)
        XCTAssertEqual(session.displayMode, .files)
        XCTAssertFalse(session.openingTerminal)
        XCTAssertEqual(store.error, "Could not open the terminal: The guest is busy.")
    }

    func testTerminalAndFilesWaitForTheComputersServices() async throws {
        let runtime = StandInRuntime()
        runtime.ready = false
        let (store, session) = try await start(runtime)
        await store.selectDisplay(.files, in: session)
        await store.selectDisplay(.terminal, in: session)
        XCTAssertFalse(session.showingFiles)
        XCTAssertEqual(runtime.calls, ["start"])
    }

    func testAVirtualMachineOffersOnlyItsScreen() async throws {
        let runtime = StandInRuntime()
        let (store, session) = try await start(runtime, kind: .linux)
        await store.selectDisplay(.files, in: session)
        await store.selectDisplay(.terminal, in: session)
        XCTAssertFalse(session.showingFiles)
        XCTAssertFalse(session.showingTerminal)
        XCTAssertEqual(runtime.calls, ["start"])
    }

    func testKindsSayWhatTheyOffer() {
        let kinds: [ComputerKind] = [.macOS, .linux, .container, .localMac, .ssh, .windows]
        XCTAssertEqual(kinds.filter { $0.capabilities.gracefulShutdown }, [.macOS, .linux, .windows])
        XCTAssertEqual(kinds.filter { $0.capabilities.terminalAndFiles }, [.container, .localMac, .ssh, .windows])
        XCTAssertEqual(kinds.filter { $0.capabilities.imageUpgrade }, [.container])
        XCTAssertEqual(kinds.filter { $0.capabilities.resourceEditing }, [.macOS, .linux, .container, .windows])
    }

    func testDeletingSaysWhatGoes() {
        let local = Computer(name: "Ada", kind: .localMac), ssh = Computer(name: "Box", kind: .ssh)
        let shell = ComputerTemplate.shell.makeComputer(name: "Shell")
        XCTAssertEqual(ComputerDeletion.title(local), "Delete Ada and its account?")
        XCTAssertEqual(ComputerDeletion.action(local), "Delete Account")
        var existing = local; existing.localMacAccount = "client"
        XCTAssertEqual(ComputerDeletion.title(existing), "Remove Ada?")
        XCTAssertEqual(ComputerDeletion.action(existing), "Remove")
        XCTAssertEqual(ComputerDeletion.message(existing),
            "Noodle Computer forgets the account client and its password. The account and its files stay on this Mac.")
        XCTAssertEqual(ComputerDeletion.title(ssh), "Delete Box?")
        XCTAssertEqual(ComputerDeletion.action(ssh), "Delete")
        XCTAssertEqual(ComputerDeletion.message(ssh), "Its key or password is removed from this Mac. Nothing changes on the server.")
        XCTAssertEqual(ComputerDeletion.title(shell), "Move Shell to Trash?")
        XCTAssertEqual(ComputerDeletion.action(shell), "Move to Trash")
    }

    func testAnEmptyWindowSaysWhatStartingOpens() {
        let shell = ComputerSession(ComputerTemplate.shell.makeComputer(name: "Shell"))
        XCTAssertEqual(shell.idleMessage, "Start this computer to open its terminal.")
        shell.phase = .starting
        XCTAssertEqual(shell.idleMessage, "Opening the terminal…")
        let ssh = ComputerSession(Computer(name: "Box", kind: .ssh))
        XCTAssertEqual(ssh.idleMessage, "Start this computer to connect.")
        ssh.phase = .starting
        XCTAssertEqual(ssh.idleMessage, "Connecting…")
        let windows = ComputerSession(Computer(name: "Windows", kind: .windows))
        XCTAssertEqual(windows.idleMessage, "Start this computer to open its screen.")
        windows.phase = .running
        XCTAssertEqual(windows.idleMessage, "Connecting to the desktop…")
    }
}
