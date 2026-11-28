import ComputerCore
import Foundation

public struct ComputerResourceCapabilities: Equatable, Sendable {
    public let resourceEditing: Bool
    public let diskGrowth: Bool
}

/// What a kind of computer is and does while stopped. One per kind.
protocol ComputerKindBehavior {
    var capabilities: ComputerResourceCapabilities { get }
    func growDisk(in directory: URL, to gibibytes: Int) throws
    /// Whether deleting stops the computer first, as a Local Mac's account is stopped and verified before it is
    /// removed, so it can be deleted whenever it is not busy, with or without a runtime.
    var deletionStopsComputer: Bool { get }
    /// Builds the runtime the session starts with, after the kind's own checks, such as a previous machine that
    /// has not stopped yet.
    @MainActor func makeRuntime(for session: ComputerSession, in store: ComputerStore) async throws -> any ComputerRuntime
    /// Stops what the kind keeps running outside a runtime, as a Local Mac account still signed in after its
    /// desktop connection closed.
    @MainActor func stopWithoutRuntime(_ id: UUID) async throws
}

extension ComputerKindBehavior {
    func growDisk(in directory: URL, to gibibytes: Int) throws {
        throw ComputerError("This computer’s disk capacity cannot change.")
    }

    var deletionStopsComputer: Bool { false }

    @MainActor func stopWithoutRuntime(_ id: UUID) async throws {}
}

extension ComputerKind {
    var behavior: any ComputerKindBehavior {
        switch self {
        case .macOS, .linux: VirtualKindBehavior()
        case .container: ContainerKindBehavior()
        case .localMac: LocalMacKindBehavior()
        case .ssh: SSHKindBehavior()
        case .windows: WindowsKindBehavior()
        }
    }

    public var capabilities: ComputerResourceCapabilities { behavior.capabilities }
}

/// How a runtime ended by itself. It says so once, through `onEnd`.
public enum ComputerRuntimeEnd {
    /// The computer stopped, with the error it stopped with. Its session lets it go, whatever it was doing.
    case stopped(Error?)
    /// The connection closed while the computer was running. Its session lets it go and needs attention.
    case disconnected(String)
    /// The connection closed, but the computer may still be running, as a Local Mac account still signed in.
    /// Its session keeps the runtime, so that Stop can still end it.
    case connectionLost(String)
}

/// What a guest asked to shut down by itself is given.
public enum ComputerShutdownRequest: Equatable, Sendable {
    /// It shuts down when it decides to, as macOS may first be asking the person in the guest.
    case leftToGuest
    /// It is stopped at once if it is still running after this long, as Linux installers may ignore the request.
    case forceAfter(Duration)
}

/// How a runtime's stop finished.
public enum ComputerStopOutcome: Equatable, Sendable {
    /// It stopped, and its session lets it go.
    case stopped
    /// It said it stopped through `onEnd`, which already let it go from its session unless the session holds it still.
    case reported
}

/// A running computer of any kind. Every requirement is main-actor isolated, but the protocol is not: a
/// container's runtime is an actor, and an actor cannot conform to a main-actor protocol.
public protocol ComputerRuntime: AnyObject {
    /// Starts the computer, with the kind's own start work, once its session holds this runtime.
    @MainActor func start(in session: ComputerSession, store: ComputerStore) async throws
    /// Asks the guest to shut down by itself, as Stop first does for a virtual machine. Nil when the kind's Stop
    /// stops it instead.
    @MainActor func requestGuestShutdown() throws -> ComputerShutdownRequest?
    /// Stops the computer with the kind's own shutdown policy; `force` stops it at once.
    @MainActor func stop(force: Bool) async throws -> ComputerStopOutcome
    /// Undoes a start that failed. False when the computer is still running, so it stays in its session and can
    /// be force-stopped.
    @MainActor func cleanUpFailedStart() async -> Bool
    /// Whether services such as Terminal and Files are there yet. Windows' come with its agent, after it starts.
    @MainActor var servicesReady: Bool { get }
    /// Whether quitting asks it to shut down, all at once with the others like it, before anything is
    /// force-stopped. Windows cut off may boot into a repair it cannot show.
    @MainActor var shutsDownOnQuit: Bool { get }
    /// Says, once, that the computer stopped or disconnected by itself.
    @MainActor var onEnd: ((ComputerRuntimeEnd) -> Void)? { get set }
}

extension ComputerRuntime {
    @MainActor public func requestGuestShutdown() throws -> ComputerShutdownRequest? { nil }
    @MainActor public var servicesReady: Bool { true }
    @MainActor public var shutsDownOnQuit: Bool { false }
}
