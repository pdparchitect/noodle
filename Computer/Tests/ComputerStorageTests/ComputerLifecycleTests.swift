import ComputerCore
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
        runtime.onEnd?(.stopped(ComputerError("The guest crashed.")))
        XCTAssertEqual(session.phase, .failed("The guest crashed."))
        XCTAssertNil(session.runtime)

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
