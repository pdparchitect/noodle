#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WindowsPOSIX
import WinSDK
#endif
import Foundation
#if os(Linux)
import HubCompanions
#endif
import HubCore
import HubWire
import NoodleCore
import NoodleToolConnections
import NoodleRuntime

/// A Hub's core as Noodle Server runs it: people, plans, bots and their tools, served over `listen`,
/// with none of what a Mac's Hub adds (browsers, noodlets, calls, pictures) but, on Linux, computers from ncomputerd
/// when the file asks for them.
@MainActor public final class ServerHub {
    public let access: HubAccess
    public let bots: HubBots
    public let link: HubLinkService
    let repository: WorkspaceRepository
    let runtime: AgentRuntimeCoordinator
    /// The file it started with, for what noodlectl asks of its logins.
    let configuration: ServerConfiguration
    private let usage: UsageHistory
    private let tokenLimits: HubTokenLimits
    /// Which group each bot runs in, for the file's limits.
    let placement: BotPlacement
    #if os(Linux)
    /// The computers the server lends, when the file asks for them.
    let computers: HubComputers?
    #endif

    /// `groups` are where bots are held to the file's limits, made ready before anything starts; nil without any.
    public init(configuration: ServerConfiguration, listen: @escaping LinkListen, groups: BotGroups? = nil,
                toolConnectionService: ToolConnectionService? = nil) throws {
        let root = configuration.data
        self.configuration = configuration
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        repository = WorkspaceRepository(rootURL: root, launcherExecutableURL: HarnessSandbox.messenger)
        try repository.prepare()
        // Bots run the harnesses the file names, from where it says, by the server itself: under bubblewrap on
        // Linux, under Seatbelt on a Mac, and with a restricted token on Windows.
        let placement = BotPlacement(groups: groups, configuration: configuration)
        self.placement = placement
        #if os(Linux)
        // Each bot in its owner's group, when the file sets limits.
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: configuration.harnesses), harnesses: HarnessSelection(),
                                          makeProcess: { [logins, placement] launch in
            launch.makeProcess {
                SandboxedHarnessConnection(workspace: launch.workspaceURL, logins: logins, profileOverride: launch.profileOverride,
                                           isolation: placement.isolation(forWorkspace: launch.workspaceURL))
            }
        }, connectHarness: { [logins, placement] _, workspace in
            SandboxedHarnessConnection(workspace: workspace, logins: logins, profileOverride: nil,
                                       isolation: placement.isolation(forWorkspace: workspace))
        })
        #elseif os(macOS) || os(Windows)
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: configuration.harnesses), harnesses: HarnessSelection(),
                                          makeProcess: { [logins] launch in
            launch.makeProcess { SandboxedHarnessConnection(workspace: launch.workspaceURL, logins: logins, profileOverride: launch.profileOverride) }
        }, connectHarness: { [logins] _, workspace in SandboxedHarnessConnection(workspace: workspace, logins: logins, profileOverride: nil) })
        #else
        runtime = AgentRuntimeCoordinator(discovery: HarnessDiscovery(fixed: configuration.harnesses), harnesses: HarnessSelection())
        #endif
        // The file's heartbeat, whatever the runtime kept from before.
        runtime.configureHeartbeats(enabled: configuration.heartbeat != nil, intervalMinutes: configuration.heartbeat ?? 30)
        runtime.remoteModels = RemoteModelAccountStore(repository: root)
        runtime.harnessProfiles = repository.harnessProfiles
        usage = UsageHistory(url: root.appendingPathComponent("usage.sqlite"))
        access = HubAccess(url: root.appendingPathComponent("access.json"))
        access.log = HubActivityLog(url: root.appendingPathComponent("activity.jsonl"))
        access.actLocally(as: .server)
        try ServerAccess.apply(configuration, to: access, profiles: repository.harnessProfiles)
        placement.access = access
        tokenLimits = HubTokenLimits(access: access, usage: usage)
        // Tokens count against the plan of whoever owns the bot when it uses them.
        runtime.onUsage = { [usage, access, tokenLimits] sample in
            var sample = sample
            sample.owner = access.owner(ofBot: sample.agentID)
            usage.record(sample)
            tokenLimits.check()
        }
        runtime.recordedUsage = { [usage] in usage.recorded(session: $0) }
        // A bot paused for want of a login comes back once its login works, as on the Mac: the one it runs on now,
        // its fallback's while it is on one.
        let signIns = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        runtime.checkSignIn = { [weak runtime, repository] agent in
            guard let runtime, let provider = agent.harnessIdentifier.flatMap(HarnessProvider.init(rawValue:)) else { return nil }
            guard let login = runtime.runningProfile(for: agent, repository: repository).flatMap({ try? repository.harnessProfiles.profile($0) })
                ?? (try? signIns.login(provider, profile: nil)) else { return nil }
            // As the harness says, as on the Mac: an expired login's files are still there.
            return await signIns.status(login).signedIn
        }
        access.onTokenLimitsChange = { [tokenLimits] in tokenLimits.check() }
        // One broker serves every tool a bot is given here, whichever kind it is.
        let tools = ToolProviderRegistry(), assignments = ToolAssignmentStore()
        #if os(Linux)
        let toolService = toolConnectionService ?? ToolConnectionService(namespace: "noodled", credentialDirectory: root.appendingPathComponent("Credentials"))
        #else
        let toolService = toolConnectionService ?? ToolConnectionService(namespace: "noodled")
        #endif
        let connections = HubConnections(root: root, access: access, service: toolService,
                                         tools: tools, assignments: assignments)
        #if os(Linux)
        var computers: HubComputers?
        if let lent = configuration.computers {
            computers = ServerComputers.make(lent, root: root, access: access, tools: tools, assignments: assignments)
        }
        self.computers = computers
        #else
        let computers: (any HubComputing)? = nil
        #endif
        bots = HubBots(repository: repository, runtime: self.runtime, access: access, connections: connections,
                       computers: computers, browsers: nil, applets: nil,
                       uploads: root.appendingPathComponent("Uploads", isDirectory: true), readMarks: root.appendingPathComponent("read.json"),
                       pins: root.appendingPathComponent("pins.json"), notifications: root.appendingPathComponent("notifications.json"))
        bots.tokenLimits = tokenLimits
        bots.appliesSuspensions = true
        tokenLimits.onChange = { [weak bots] in bots?.applyTokenLimits() }
        // Whoever ran out before the server last stopped stays held.
        tokenLimits.check()
        access.onSuspensionChange = { [weak bots] in bots?.synchronizeSuspensions() }
        bots.synchronizeSuspensions()
        #if os(Linux)
        access.onOwnersChange = { [weak bots, weak computers] in
            bots?.synchronizeOwners()
            bots?.synchronizeSuspensions()
            Task { await computers?.synchronizeOwners() }
        }
        #else
        access.onOwnersChange = { [weak bots] in
            bots?.synchronizeOwners()
            bots?.synchronizeSuspensions()
        }
        #endif
        link = HubLinkService(hubName: configuration.name, directory: root.appendingPathComponent("Link", isDirectory: true),
                              access: access, profiles: HarnessProfilesController(store: repository.harnessProfiles),
                              bots: bots, connections: connections, computers: computers, port: configuration.port, listen: listen, network: nil,
                              localEndpoints: { ServerAddresses.local(port: $0) })
        link.manualAddress = configuration.address ?? ""
    }

    /// Restarts at once the bots waiting for `login`, which someone just signed in to with noodlectl, as a sign-in
    /// in Noodle's Settings does.
    func signedIn(_ login: ServerConfiguration.Login) throws {
        let logins = ServerLogins(configuration: configuration, profiles: repository.harnessProfiles)
        let profile = login.profile == nil ? nil : try logins.login(login.provider, profile: login.profile).id
        runtime.retryAfterSignIn(provider: login.provider, profile: profile, agents: (try? repository.loadAgents()) ?? [],
                                 repository: repository)
    }

    /// Starts the bots, as Noodle Hub does before it listens, then serves devices.
    public func start() async throws {
        try bots.start()
        await link.start()
    }

    public func stop() {
        link.stop()
    }
}

/// Where devices on the server's networks reach it: every IPv4 address and routable IPv6 address on an
/// active interface. Loopback and link-local addresses are left out.
public enum ServerAddresses {
    public static func local(port: UInt16) -> [LinkEndpoint] {
        var ipv4: [String] = [], ipv6: [String] = []
        forEachActiveAddress { address in
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                var value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &value, &buffer, numericCast(buffer.count)) != nil else { return }
                let text = String(cString: buffer)
                if !text.hasPrefix("169.254.") { ipv4.append(text) }
            case AF_INET6:
                var value = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                let bytes = withUnsafeBytes(of: value) { Array($0) }
                guard !(bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) else { return }
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard inet_ntop(AF_INET6, &value, &buffer, numericCast(buffer.count)) != nil else { return }
                ipv6.append(String(cString: buffer))
            default:
                return
            }
        }
        var seen = Set<String>()
        return (ipv4 + ipv6).filter { seen.insert($0).inserted }.map { LinkEndpoint(host: $0, port: port) }
    }

    /// Each address of each interface that is up and not loopback.
    private static func forEachActiveAddress(_ body: (UnsafeMutablePointer<sockaddr>) -> Void) {
        #if os(Windows)
        var size: ULONG = 16 * 1024
        var buffer = [UInt8]()
        var result = DWORD(ERROR_BUFFER_OVERFLOW)
        let flags = ULONG(GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER)
        for _ in 0..<3 where result == DWORD(ERROR_BUFFER_OVERFLOW) {
            buffer = [UInt8](repeating: 0, count: Int(size))
            result = buffer.withUnsafeMutableBytes {
                GetAdaptersAddresses(ULONG(AF_UNSPEC), flags, nil, $0.baseAddress?.assumingMemoryBound(to: IP_ADAPTER_ADDRESSES.self), &size)
            }
        }
        guard result == DWORD(ERROR_SUCCESS) else { return }
        buffer.withUnsafeMutableBytes { raw in
            var adapter = raw.baseAddress?.assumingMemoryBound(to: IP_ADAPTER_ADDRESSES.self)
            while let current = adapter {
                if current.pointee.OperStatus == IfOperStatusUp, current.pointee.IfType != DWORD(IF_TYPE_SOFTWARE_LOOPBACK) {
                    var unicast = current.pointee.FirstUnicastAddress
                    while let entry = unicast {
                        if let address = entry.pointee.Address.lpSockaddr { body(address) }
                        unicast = entry.pointee.Next
                    }
                }
                adapter = current.pointee.Next
            }
        }
        #else
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard flags & Int32(IFF_UP) != 0, flags & Int32(IFF_RUNNING) != 0, flags & Int32(IFF_LOOPBACK) == 0,
                  let address = entry.ifa_addr else { continue }
            body(address)
        }
        #endif
    }
}
