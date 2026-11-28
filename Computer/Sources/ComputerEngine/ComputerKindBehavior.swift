import ComputerBridge
import ComputerCore
import CoreGraphics
import Darwin
import Foundation
import Virtualization

/// What a kind of computer offers, which the app and the provider ask instead of its kind.
public struct ComputerKindCapabilities: Equatable, Sendable {
    /// Its CPUs, memory and network can change while it is stopped.
    public var resourceEditing = false
    /// Its disk can grow while it is stopped.
    public var diskGrowth = false
    /// Its window offers Terminal and Files, beside its desktop if it has one.
    public var terminalAndFiles = false
    /// Stop asks its guest to shut down by itself, so stopping it at once is a Force Stop.
    public var gracefulShutdown = false
    /// It can be upgraded to a newer image.
    public var imageUpgrade = false
}

/// What a kind of computer is and does while stopped. One per kind.
protocol ComputerKindBehavior {
    var capabilities: ComputerKindCapabilities { get }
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
    /// What the provider offers its clients for a computer of this kind; nil when it is not served.
    var clientService: ComputerClientService? { get }
    /// What deleting a computer of this kind is called and does, for its confirmation.
    func deletion(of name: String) -> (title: String, action: String, message: String)
    /// What its window says while there is nothing to show, before it starts or while it connects.
    func idleMessage(for computer: Computer, phase: ComputerPhase) -> String
}

/// What the provider offers its clients for a computer of one kind.
struct ComputerClientService {
    /// Clients may delete it; other kinds are removed in the app.
    var deletion = false
    /// A person may watch it live, which starts it when it is stopped.
    var liveView = true
    /// Agents' shells and file transfers wait while a person watches it live.
    var agentsWaitWhileWatched = true
    /// Clients are offered its desktop even while it is stopped, as a Local Mac's account always has one.
    var desktop = false
    /// What a client is told while it is not running.
    var stoppedMessage: (UUID) -> String = {
        "Computer is stopped. Start it in \(ComputerAppIdentity.name) or with computer start --computer \($0.uuidString)."
    }
}

extension ComputerKindBehavior {
    func growDisk(in directory: URL, to gibibytes: Int) throws {
        throw ComputerError("This computer’s disk capacity cannot change.")
    }

    var deletionStopsComputer: Bool { false }

    @MainActor func stopWithoutRuntime(_ id: UUID) async throws {}

    var clientService: ComputerClientService? { nil }

    func deletion(of name: String) -> (title: String, action: String, message: String) {
        ("Move \(name) to Trash?", "Move to Trash", "The computer and its disks will be moved to the Trash.")
    }

    func idleMessage(for computer: Computer, phase: ComputerPhase) -> String { Self.desktopIdleMessage(phase) }

    static func desktopIdleMessage(_ phase: ComputerPhase) -> String {
        phase == .running ? "Connecting to the desktop…" : "Start this computer to open its screen."
    }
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

    public var capabilities: ComputerKindCapabilities { behavior.capabilities }
}

/// What deleting a computer is called and does, which depends on its kind.
public enum ComputerDeletion {
    public static func title(_ computer: Computer) -> String { computer.kind.behavior.deletion(of: computer.name).title }
    public static func action(_ computer: Computer) -> String { computer.kind.behavior.deletion(of: computer.name).action }
    public static func message(_ computer: Computer) -> String { computer.kind.behavior.deletion(of: computer.name).message }
}

/// What a running computer's window shows under Terminal and Files, from `ComputerRuntime.surface(in:)`. The
/// app's views switch on it in one place.
public enum ComputerSurface {
    /// A virtual machine's own screen, as macOS and Linux show.
    case machine(VZVirtualMachine)
    /// A container's desktop, drawn on the Mac.
    case display(NativeDisplay)
    /// Windows' screen.
    case windows(WindowsScreen)
    /// A Local Mac account's desktop.
    case localMac(LocalMacComputer)
    /// Nothing: Terminal and Files are all there is, as for SSH and a shell container.
    case none
}

/// Windows' screen. Windows needs macOS 27, which a case's value cannot ask for, so its view comes from here.
public struct WindowsScreen {
    let computer: AnyObject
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
    /// Opens a shell for a client of the provider.
    @MainActor func openShell() async throws -> any ComputerShell
    /// Moves a client's file between `staging` on the Mac and `path` in the guest, through the service Files uses.
    /// Returns the guest path as the kind spells it, and the bytes moved.
    @MainActor func transfer(_ direction: ComputerFileTransfer, path: String, staging: URL) async throws -> (path: String, bytes: Int64)
    /// Whether a client's preview shows the computer's screen by default, rather than a shell.
    @MainActor func hasScreen(in session: ComputerSession) -> Bool
    /// A picture of the screen for a client's preview; nil while there is nothing useful to show.
    @MainActor func previewImage(in session: ComputerSession, store: ComputerStore) async throws -> Data?
    /// The screen a person watching remotely sees and controls; nil when a live view shows a shell instead.
    @MainActor func liveScreen(in session: ComputerSession) -> ComputerLiveScreen?
    /// What the window shows under Terminal and Files.
    @MainActor func surface(in session: ComputerSession) -> ComputerSurface
    /// The window's Files; nil when it has none.
    @MainActor func makeFilesModel(computerID: UUID) -> ComputerFilesModel?
    /// Opens the window's terminal into `session`, replacing one whose shell ended. A session that has moved on
    /// to another runtime meanwhile is left alone.
    @MainActor func openTerminal(in session: ComputerSession, store: ComputerStore) async throws
}

extension ComputerRuntime {
    @MainActor public func requestGuestShutdown() throws -> ComputerShutdownRequest? { nil }
    @MainActor public var servicesReady: Bool { true }
    @MainActor public var shutsDownOnQuit: Bool { false }
    @MainActor public func openShell() async throws -> any ComputerShell {
        throw ComputerError("This computer has no terminal for agents.")
    }
    @MainActor public func transfer(_ direction: ComputerFileTransfer, path: String, staging: URL) async throws -> (path: String, bytes: Int64) {
        throw ComputerError("This computer has no files for agents.")
    }
    @MainActor public func hasScreen(in session: ComputerSession) -> Bool { false }
    @MainActor public func previewImage(in session: ComputerSession, store: ComputerStore) async throws -> Data? {
        throw ComputerError("This computer has no display.")
    }
    @MainActor public func liveScreen(in session: ComputerSession) -> ComputerLiveScreen? { nil }
    @MainActor public func surface(in session: ComputerSession) -> ComputerSurface { .none }
    @MainActor public func makeFilesModel(computerID: UUID) -> ComputerFilesModel? { nil }
    @MainActor public func openTerminal(in session: ComputerSession, store: ComputerStore) async throws {
        throw ComputerError("This computer has no terminal.")
    }
}

/// A shell a client of the provider opened in a running computer, whatever its kind.
@MainActor public protocol ComputerShell: AnyObject {
    /// Names it to its client, and to the guest where the guest keeps it.
    var id: UUID { get }
    /// Whether it exited, as far as the computer has said.
    var exited: Bool { get }
    /// Output from `offset`, with the offset the next read starts at.
    func read(from offset: Int64) async throws -> ComputerResponse
    /// The output a preview or a live view shows, about the last `bytes` of it.
    func recent(_ bytes: Int) async throws -> ComputerResponse
    func write(_ data: Data) async throws
    func resize(columns: Int, rows: Int) async throws
    /// Whether a command runs in it rather than its shell waiting at the prompt; nil where the computer cannot
    /// tell. A computer that says the shell exited marks it so.
    func runsCommand() async -> Bool?
    func close() async
}

/// A shell whose output the Mac keeps, for reading back from any offset. Neither an SSH server nor the Windows
/// agent says whether a command runs in one.
@MainActor protocol ReplayedShell: ComputerShell {
    var replay: TerminalReplay { get }
}

extension ReplayedShell {
    func read(from offset: Int64) async throws -> ComputerResponse { replay.read(from: offset) }
    func recent(_ bytes: Int) async throws -> ComputerResponse { replay.read(from: max(0, replay.end - Int64(bytes))) }
    func runsCommand() async -> Bool? { nil }
}

/// Which way a client's file goes.
public enum ComputerFileTransfer: Sendable {
    case upload, download

    /// The transfer at the normalised guest path, through a file service such as Files uses.
    @MainActor func run(path: String, staging: URL, upload: (URL, String) async throws -> Void,
                        download: (String, URL) async throws -> Int64) async throws -> (path: String, bytes: Int64) {
        let path = try GuestFile.normalize(path)
        switch self {
        case .download:
            return (path, try await download(path, staging))
        case .upload:
            let fd = try ComputerTransferFiles.openSource(staging)
            let count: Int64
            do { count = try ComputerTransferFiles.size(fd) } catch { Darwin.close(fd); throw error }
            Darwin.close(fd)
            try await upload(staging, path)
            return (path, count)
        }
    }
}

/// What a person watching a computer remotely sees and controls, from `ComputerRuntime.liveScreen`.
public struct ComputerLiveScreen {
    /// Viewers of the same screen share one stream under this key.
    let key: String
    let capture: @MainActor () async throws -> (image: CGImage, size: CGSize)?
    let apply: @MainActor (SurfaceInput) async throws -> Void
}
