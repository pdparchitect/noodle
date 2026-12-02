import Foundation

/// All requested addresses start together, or all close. The advertised snapshot contains only successful bindings.
public final class LinkListenerSet: LinkListening, @unchecked Sendable {
    private let requested: [LinkNetwork.Resolved]
    private let identity: LinkIdentity
    private let listen: LinkListen
    private let admits: @Sendable (LinkPublicKey) -> Bool
    private let handler: @Sendable (LinkPublicKey, Data) async -> LinkReply
    private let lock = NSLock()
    private var children: [any LinkListening] = []
    private var active: [LinkNetwork.Resolved] = []
    private var generation = 0
    public var bindings: [LinkNetwork.Resolved] { lock.withLock { active } }
    public var port: UInt16? { bindings.first?.binding.port }

    public init(identity: LinkIdentity, bindings: [LinkNetwork.Resolved], listen: @escaping LinkListen,
                admits: @escaping @Sendable (LinkPublicKey) -> Bool,
                handler: @escaping @Sendable (LinkPublicKey, Data) async -> LinkReply) {
        self.identity = identity; requested = bindings; self.listen = listen; self.admits = admits; self.handler = handler
    }
    public func start() async throws {
        let ticket = lock.withLock { generation += 1; return generation }
        var started: [any LinkListening] = [], resolved: [LinkNetwork.Resolved] = []
        do {
            for var binding in requested {
                let child = try listen(identity, binding.binding.port, admits, handler)
                started.append(child)
                try child.bind(to: binding.host)
                let kept = lock.withLock { () -> Bool in
                    guard generation == ticket else { return false }
                    children.append(child); return true
                }
                guard kept else { throw CancellationError() }
                try await child.start()
                guard lock.withLock({ generation == ticket }) else { throw CancellationError() }
                binding.binding.port = child.port ?? binding.binding.port
                binding.advertised = binding.advertised.map { LinkEndpoint(host: $0.host, port: binding.binding.port) }
                resolved.append(binding)
            }
            let published = lock.withLock { () -> Bool in
                guard generation == ticket else { return false }
                active = resolved; return true
            }
            guard published else { throw CancellationError() }
        } catch {
            started.forEach { $0.stop() }
            lock.withLock { if generation == ticket { children = []; active = [] } }
            throw error
        }
    }
    public func stop() {
        let stopped = lock.withLock { () -> [any LinkListening] in
            generation += 1; defer { children = []; active = [] }; return children
        }
        stopped.forEach { $0.stop() }
    }
    public func disconnectRefused() { lock.withLock { children }.forEach { $0.disconnectRefused() } }
}
