#if canImport(Darwin) || canImport(Glibc)
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

/// What `ncomputer`, the client people and agents use, does with a computer provider, the same on every system:
/// only how it reaches the provider differs (`call`, given the request and the folder its transfers wait in).
public struct ComputerClient: Sendable {
    public typealias Call = @Sendable (ComputerRequest, URL?) async throws -> ComputerResponse
    private let call: Call
    /// A folder of the person's own, which only they can open, where files wait on their way.
    private let staging: @Sendable () throws -> URL

    public init(staging: @escaping @Sendable () throws -> URL, call: @escaping Call) {
        self.staging = staging
        self.call = call
    }

    public func computers() async throws -> [RemoteComputer] { try await call(ComputerRequest(.list), nil).checked().computers ?? [] }

    /// A computer by its ID, or by its name when no other has it.
    public func computer(_ name: String) async throws -> RemoteComputer {
        let all = try await computers()
        if let id = UUID(uuidString: name), let found = all.first(where: { $0.id == id }) { return found }
        let named = all.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard named.count < 2 else { throw ComputerBridgeError("More than one computer is named \(name); name it by its ID, from ncomputer list.") }
        guard let found = named.first else { throw ComputerBridgeError("There is no computer named \(name). See ncomputer list.") }
        return found
    }

    public func start(_ computer: RemoteComputer) async throws { _ = try await call(ComputerRequest(.start, computerID: computer.id), nil).checked() }
    public func stop(_ computer: RemoteComputer) async throws { _ = try await call(ComputerRequest(.stop, computerID: computer.id), nil).checked() }

    /// Moves a file between this machine and a computer, starting it if it is stopped; never replaces a file on
    /// either side. Returns the computer, the bytes moved and the local file.
    public func copy(_ copy: ComputerCopy) async throws -> (computer: RemoteComputer, bytes: Int64, local: URL) {
        let target = try await computer(copy.computer)
        if target.state != "Running" { try await start(target) }
        let root = try staging(), transfer = UUID()
        let payload = try ComputerTransferFiles.staging(root: root, id: transfer, create: true)
        defer { try? FileManager.default.removeItem(at: payload.deletingLastPathComponent()) }
        var request = ComputerRequest(copy.direction == .up ? .fileUpload : .fileDownload, computerID: target.id)
        request.transferID = transfer
        request.path = copy.path
        if copy.direction == .up {
            let local = URL(fileURLWithPath: copy.local)
            let source = open(local.path, O_RDONLY | O_CLOEXEC)
            guard source >= 0 else { throw ComputerBridgeError("Cannot read \(local.path).") }
            defer { close(source) }
            let staged = open(payload.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard staged >= 0 else { throw ComputerBridgeError("Cannot stage \(local.path).") }
            defer { close(staged) }
            try ComputerTransferFiles.copy(source: source, destination: staged)
            let sent = try await call(request, root).checked()
            return (target, sent.byteCount ?? 0, local)
        }
        var destination = URL(fileURLWithPath: copy.local)
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: destination.path, isDirectory: &isFolder), isFolder.boolValue {
            destination.appendPathComponent((copy.path as NSString).lastPathComponent)
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw ComputerBridgeError("\(destination.path) is there already; ncomputer never replaces a file.")
        }
        let received = try await call(request, root).checked()
        let staged = open(payload.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard staged >= 0 else { throw ComputerBridgeError("The downloaded file is missing.") }
        defer { close(staged) }
        let out = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard out >= 0 else {
            throw ComputerBridgeError(errno == EEXIST ? "\(destination.path) is there already; ncomputer never replaces a file." : "Cannot write \(destination.path).")
        }
        defer { close(out) }
        try ComputerTransferFiles.copy(source: staged, destination: out)
        return (target, received.byteCount ?? 0, destination)
    }
}
#endif
