// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import NoodleCore
import TrustedFiles
import Yams

/// What `noodled.yaml` says: where the server keeps its data, which harnesses it runs, and the plans and
/// users it serves. Reading it checks every setting it knows and refuses any it does not, naming where.
public struct ServerConfiguration: Equatable, Sendable {
    public struct Plan: Equatable, Sendable {
        public var name: String
        /// The harnesses whose own login the plan lends.
        public var harnesses: [HarnessProvider]
        /// The profiles of each harness the plan lends, by name, written `claude-code/Work` in the file.
        public var profiles: [HarnessProvider: [String]]
        /// The models a bot may use on a harness, whichever of its logins; a harness missing here may use any.
        public var models: [HarnessProvider: [String]]
        public var tokens: TokenLimit?
        /// What each person on the plan may use with all their bots, within the server's own limits.
        public var limits: ResourceLimits?
        /// The computers each person on the plan may keep; nil for any, where the server lends computers.
        public var computers: ComputerAllowance?
        /// Whether the plan's people have noodlets, and run them on the server; nil leaves both to `applets`.
        public var applets: AppletAllowance?
        /// How many browsers each person on the plan may keep; nil for any, where the server lends browsers.
        public var browsers: BrowserAllowance?
        /// Where a bot continues, in order, when its own login runs out of usage: logins the plan lends, written as
        /// in `harnesses`. Empty, a bot waits for its own login's usage to come back.
        public var fallback: [Login]
        /// Whether the file says what it lends, even nothing. One that does not lends nothing either, perhaps by mistake.
        public var namesHarnesses = true
        public var lendsHarness: Bool { !harnesses.isEmpty || profiles.values.contains { !$0.isEmpty } }

        public init(name: String, harnesses: [HarnessProvider], profiles: [HarnessProvider: [String]] = [:],
                    models: [HarnessProvider: [String]], tokens: TokenLimit?, limits: ResourceLimits? = nil,
                    computers: ComputerAllowance? = nil, applets: AppletAllowance? = nil, browsers: BrowserAllowance? = nil,
                    fallback: [Login] = []) {
            self.name = name
            self.fallback = fallback
            self.harnesses = harnesses
            self.profiles = profiles
            self.models = models
            self.tokens = tokens
            self.limits = limits
            self.computers = computers
            self.applets = applets
            self.browsers = browsers
        }
    }

    /// How many computers each person on a plan keeps and which kinds they make, by the names Noodle Computer gives
    /// its kinds, such as windows or shell; nil for any.
    public struct ComputerAllowance: Equatable, Sendable {
        /// Whether the plan includes computers at all; nil leaves it to `computers`. Off, people keep their computers
        /// for when it is back but neither they nor their bots can use them.
        public var enabled: Bool?
        public var limit: Int?
        public var types: [String]?

        public init(enabled: Bool? = nil, limit: Int? = nil, types: [String]? = nil) {
            self.enabled = enabled
            self.limit = limit
            self.types = types
        }
    }

    /// Whether the people on a plan have noodlets, and run them on the server; nil leaves each to `applets`.
    public struct AppletAllowance: Equatable, Sendable {
        /// Off, their bots make no noodlets and the server runs none for them.
        public var enabled: Bool?
        public var runsOnHub: Bool?

        public init(enabled: Bool? = nil, runsOnHub: Bool? = nil) {
            self.enabled = enabled
            self.runsOnHub = runsOnHub
        }
    }

    /// Whether the people on a plan keep browsers, and how many; nil for any.
    public struct BrowserAllowance: Equatable, Sendable {
        /// Whether the plan includes browsers at all; nil leaves it to `browsers`. Off, people keep their browsers
        /// for when it is back but neither they nor their bots can use them.
        public var enabled: Bool?
        public var limit: Int?

        public init(enabled: Bool? = nil, limit: Int? = nil) {
            self.enabled = enabled
            self.limit = limit
        }
    }

    /// Where Noodle Computer on this machine, ncomputerd, lends its computers: the socket it answers, and the account
    /// it runs as, which alone the server trusts to answer there.
    public struct Computers: Equatable, Sendable {
        /// Whether anyone keeps computers here; off, nobody does, whatever their plan says, until it is on again.
        public var enabled: Bool
        public var socket: URL
        public var account: String

        public init(enabled: Bool = true, socket: URL = URL(fileURLWithPath: "/run/ncomputerd/ncomputerd.sock"), account: String = "ncomputerd") {
            self.enabled = enabled
            self.socket = socket
            self.account = account
        }
    }

    /// Where Noodle Applet on this machine, nappletd, runs bots' noodlets: the socket it answers, and the account it
    /// runs as, which alone the server trusts to answer there.
    public struct Applets: Equatable, Sendable {
        /// Whether anyone's bots make noodlets and the server runs them; off, nobody's do, whatever their plan says.
        public var enabled: Bool
        public var socket: URL
        public var account: String
        /// Whether people may choose Run on Hub for a noodlet, which runs it here and streams it to their device. A plan
        /// can only narrow it, and bots run their own noodlets either way.
        public var runsOnHub: Bool
        public var allowSharing = false

        public init(enabled: Bool = true, socket: URL = URL(fileURLWithPath: "/run/nappletd/nappletd.sock"), account: String = "nappletd",
                    runsOnHub: Bool = true) {
            self.enabled = enabled
            self.socket = socket
            self.account = account
            self.runsOnHub = runsOnHub
        }
    }

    #if os(macOS)
    /// On a Mac the server keeps its file and its data with the account that runs it.
    public static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Noodle Server", isDirectory: true)
    public static let defaultFile = folder.appendingPathComponent("noodled.yaml")
    public static let defaultData = folder.appendingPathComponent("Data", isDirectory: true)
    #elseif os(Windows)
    /// On Windows too the server keeps its file and its data with the account that runs it.
    public static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LOCALAPPDATA"]
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("AppData/Local").path)
        .appendingPathComponent("Noodle Server", isDirectory: true)
    public static let defaultFile = folder.appendingPathComponent("noodled.yaml")
    public static let defaultData = folder.appendingPathComponent("Data", isDirectory: true)
    #else
    /// Where ncomputerd's would be for the same account: a person's own folders for their user service, the
    /// system's for noodled's own account and root.
    public static let defaultFile = ServicePlaces.current("noodled").configuration
    public static let defaultData = ServicePlaces.current("noodled").data
    #endif

    /// Where noodlectl reaches the server unless the file says: on Linux where ncomputerd's socket would be for the
    /// same account, elsewhere in the data folder.
    static func defaultSocket(data: URL) -> URL {
        #if os(Linux)
        ServicePlaces.current("noodled").socket
        #else
        data.appendingPathComponent("noodled.sock")
        #endif
    }
    public static let defaultPlan = "Default"

    /// One of a harness's logins: its own, or one of its profiles by name, written `codex` or `codex/Work`.
    public struct Login: Equatable, Sendable {
        public var provider: HarnessProvider
        public var profile: String?
        public init(provider: HarnessProvider, profile: String?) { self.provider = provider; self.profile = profile }
        init(_ written: String, at path: String, allowClaudeAlias: Bool = false) throws {
            let parts = written.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, !first.isEmpty, parts.last?.isEmpty == false else {
                throw ServerConfigurationError("\(path): expected a harness or a harness/profile login.")
            }
            let name = allowClaudeAlias && first == "claude" ? "claude-code" : String(first)
            provider = try ServerConfiguration.harness(name, at: path)
            profile = parts.count == 2 ? String(parts[1]) : nil
        }
        public var written: String { profile.map { "\(provider.rawValue)/\($0)" } ?? provider.rawValue }
    }
    /// The harnesses the server knows how to run in its sandbox: those Noodle runs on Linux, wherever noodled runs.
    public static let supported = HarnessProvider.allCases.filter { $0.systems.contains(.linux) }

    public var name: String
    public var data: URL
    /// Where noodlectl reaches the running server, which answers only its own account and root.
    public var socket: URL
    public var network: LinkNetwork
    public var callPush = false
    /// The first listener's port, also useful for development fixtures using ephemeral ports.
    public var port: UInt16 {
        get { network.bindings.first?.port ?? LinkEndpoint.defaultPort }
        set { for index in network.bindings.indices { network.bindings[index].port = newValue } }
    }
    /// Each harness the admin installed, by where its program is.
    public var harnesses: [HarnessProvider: String]
    /// Each harness's profiles, by name: logins besides its own.
    public var profiles: [HarnessProvider: [String]]
    public var plans: [Plan]
    /// How many minutes a bot doing nothing waits before it is woken to check on its work; nil when bots are never woken so.
    public var heartbeat: Int?
    /// How many days apart an idle bot looks through its old tasks; nil when it never does.
    public var taskReview: Int?
    /// What all the server's bots together may use of the machine.
    public var limits: ResourceLimits?
    /// Where the server's bots get computers; nil when it lends none.
    public var computers: Computers?
    public var applets: Applets?
    /// Where the server's people and bots get browsers; nil when it lends none.
    public var browsers: Browsers?
    /// Whether any limit is set, so the server keeps its bots in groups the kernel holds to them.
    public var limitsBots: Bool { limits != nil || plans.contains { $0.limits != nil } }

    /// Only a file nobody but noodled's own account and root can change: any other could let itself in or move the
    /// server's data.
    public init(contentsOf url: URL, find: (HarnessProvider) -> String? = { ServerConfiguration.find($0) }) throws {
        try TrustedFile.check(url, service: "noodled")
        try self.init(yaml: String(decoding: try Data(contentsOf: url), as: UTF8.self), find: find)
    }

    /// `find` says where a harness is when the file leaves its path out; the file is read at every start, so one
    /// installed again elsewhere is found there.
    public init(yaml: String, find: (HarnessProvider) -> String? = { ServerConfiguration.find($0) }) throws {
        let root: Node
        do {
            root = try Yams.compose(yaml: yaml) ?? Node("")
        } catch {
            throw ServerConfigurationError("noodled.yaml is not valid YAML: \(error)")
        }
        if root.mapping?.contains(where: { ["port", "address"].contains($0.key.string ?? "") }) == true {
            throw ServerConfigurationError("Move top-level port and address settings into network.bindings and network.addresses; network is now explicit.")
        }
        let settings = try Self.settings(root, at: "", known: ["name", "data", "socket", "network", "calls", "heartbeat", "task-review", "limits", "computers", "applets", "browsers", "harnesses", "plans"])
        name = try settings["name"].map { try Self.text($0, at: "name") } ?? Self.hostName
        data = try settings["data"].map { URL(fileURLWithPath: try Self.text($0, at: "data")) } ?? Self.defaultData
        socket = try settings["socket"].map { URL(fileURLWithPath: try Self.text($0, at: "socket")) } ?? Self.defaultSocket(data: data)
        network = try settings["network"].map(Self.network) ?? .localOnly
        if let calls = settings["calls"] {
            let values = try Self.settings(calls, at: "calls", known: ["push"])
            if let push = values["push"] { callPush = try Self.flag(push, at: "calls.push") }
            #if !os(Linux)
            if callPush { throw ServerConfigurationError("calls.push requires Linux.") }
            #endif
        }
        heartbeat = try settings["heartbeat"].map { try Self.heartbeat($0) } ?? 30
        taskReview = try settings["task-review"].map { try Self.taskReview($0) } ?? 1
        limits = try settings["limits"].map { try Self.limits($0, at: "limits") }
        computers = try settings["computers"].map { node in
            let settings = try Self.settings(node, at: "computers", known: ["enabled", "socket", "account"])
            var computers = Computers()
            if let enabled = settings["enabled"] { computers.enabled = try Self.flag(enabled, at: "computers.enabled") }
            if let socket = settings["socket"] { computers.socket = URL(fileURLWithPath: try Self.text(socket, at: "computers.socket")) }
            if let account = settings["account"] { computers.account = try Self.text(account, at: "computers.account") }
            return computers
        }
        applets = try settings["applets"].map { node in
            let settings = try Self.settings(node, at: "applets", known: ["enabled", "socket", "account", "run-on-hub", "allow-sharing"])
            var applets = Applets()
            if let enabled = settings["enabled"] { applets.enabled = try Self.flag(enabled, at: "applets.enabled") }
            if let socket = settings["socket"] { applets.socket = URL(fileURLWithPath: try Self.text(socket, at: "applets.socket")) }
            if let account = settings["account"] { applets.account = try Self.text(account, at: "applets.account") }
            if let allowed = settings["run-on-hub"] { applets.runsOnHub = try Self.flag(allowed, at: "applets.run-on-hub") }
            if let value = settings["allow-sharing"] { applets.allowSharing = try Self.flag(value, at: "applets.allow-sharing") }
            return applets
        }
        browsers = try settings["browsers"].map { node in
            let settings = try Self.settings(node, at: "browsers", known: ["enabled", "socket", "account"])
            var browsers = Browsers()
            if let enabled = settings["enabled"] { browsers.enabled = try Self.flag(enabled, at: "browsers.enabled") }
            if let socket = settings["socket"] { browsers.socket = URL(fileURLWithPath: try Self.text(socket, at: "browsers.socket")) }
            if let account = settings["account"] { browsers.account = try Self.text(account, at: "browsers.account") }
            return browsers
        }

        var harnesses: [HarnessProvider: String] = [:], profiles: [HarnessProvider: [String]] = [:]
        for (key, value) in try Self.named(settings["harnesses"], at: "harnesses", expected: "expected each harness by name, with the path to it.") {
            let path = "harnesses.\(key)"
            let provider = try Self.harness(key, at: path)
            // Nothing, the path, or settings: the path and the harness's profiles. Without a path it is found, or is
            // empty, a problem to fix.
            var program: String?
            if case .mapping = value {
                let harness = try Self.settings(value, at: path, known: ["path", "profiles"])
                program = try harness["path"].map { try Self.text($0, at: "\(path).path", expected: "expected the path to the harness.") }
                if let names = harness["profiles"] { profiles[provider] = try Self.list(names, at: "\(path).profiles") }
            } else if case .scalar(let scalar) = value, scalar.string.isEmpty {
                program = nil
            } else {
                program = try Self.text(value, at: path, expected: "expected the path to the harness.")
            }
            harnesses[provider] = program ?? find(provider) ?? ""
        }
        self.harnesses = harnesses
        self.profiles = profiles

        plans = try Self.named(settings["plans"], at: "plans", expected: "expected each plan by name, with its settings.").map { name, node in
            let path = "plans.\(name)"
            let plan = try Self.settings(node, at: path, known: ["harnesses", "models", "tokens", "limits", "computers", "applets", "browsers", "fallback"])
            var models: [HarnessProvider: [String]] = [:]
            for (key, value) in try Self.named(plan["models"], at: "\(path).models", expected: "expected the models of each harness by its name.") {
                models[try Self.harness(key, at: "\(path).models.\(key)")] = try Self.list(value, at: "\(path).models.\(key)")
            }
            var own: [HarnessProvider] = [], lent: [HarnessProvider: [String]] = [:]
            for entry in try plan["harnesses"].map({ try Self.list($0, at: "\(path).harnesses") }) ?? [] {
                let login = try Login(entry, at: "\(path).harnesses")
                if let profile = login.profile { lent[login.provider, default: []].append(profile) } else { own.append(login.provider) }
            }
            var made = Plan(name: name, harnesses: own, profiles: lent, models: models,
                        tokens: try plan["tokens"].map { try Self.tokens($0, at: "\(path).tokens") },
                        limits: try plan["limits"].map { try Self.limits($0, at: "\(path).limits") },
                        computers: try plan["computers"].map { try Self.computerAllowance($0, at: "\(path).computers") },
                        applets: try plan["applets"].map { node in
                            let applets = try Self.settings(node, at: "\(path).applets", known: ["enabled", "run-on-hub"])
                            return AppletAllowance(enabled: try applets["enabled"].map { try Self.flag($0, at: "\(path).applets.enabled") },
                                                   runsOnHub: try applets["run-on-hub"].map { try Self.flag($0, at: "\(path).applets.run-on-hub") })
                        },
                        browsers: try plan["browsers"].map { node in
                            let browsers = try Self.settings(node, at: "\(path).browsers", known: ["enabled", "limit"])
                            return BrowserAllowance(enabled: try browsers["enabled"].map { try Self.flag($0, at: "\(path).browsers.enabled") },
                                                    limit: try browsers["limit"].map { limit in
                                guard let count = limit.int, count > 0 else { throw ServerConfigurationError("\(path).browsers.limit: expected a number above 0.") }
                                return count
                            })
                        },
                        fallback: try (plan["fallback"].map { try Self.list($0, at: "\(path).fallback") } ?? []).map { entry in
                            try Login(entry, at: "\(path).fallback")
                        })
            made.namesHarnesses = plan["harnesses"] != nil
            return made
        }
    }

    /// Where Noodle Browser on this machine, nbrowserd, runs the browsers the server lends: the socket it answers, and the
    /// account it runs as, which alone the server trusts to answer there.
    public struct Browsers: Equatable, Sendable {
        /// Whether anyone keeps browsers here; off, nobody does, whatever their plan says, until it is on again.
        public var enabled: Bool
        public var socket: URL
        public var account: String

        public init(enabled: Bool = true, socket: URL = URL(fileURLWithPath: "/run/nbrowserd/nbrowserd.sock"), account: String = "nbrowserd") {
            self.enabled = enabled
            self.socket = socket
            self.account = account
        }
    }

    /// What reads fine but cannot work on this machine, each with where it is in the file.
    public func problems(isProgram: (String) -> Bool = Self.isProgram, interfaces: [LinkInterfaceAddress]? = nil) -> [String] {
        var problems: [String] = []
        do { _ = try network.resolve(interfaces: interfaces ?? LinkInterfaceAddress.system()) }
        catch { problems.append("network: \(error.localizedDescription)") }
        #if !os(Linux)
        if computers != nil { problems.append("computers: only Noodle Server on Linux lends computers, from ncomputerd.") }
        if applets != nil { problems.append("applets: only Noodle Server on Linux runs bots' noodlets, in nappletd.") }
        if browsers != nil { problems.append("browsers: only Noodle Server on Linux lends browsers, from nbrowserd.") }
        #endif
        // A socket's path, with the zero ending it, fits in 108 bytes.
        if socket.path.utf8.count > 107 {
            problems.append("socket: \(socket.path) is too long for a socket; a socket's path has at most 107 characters.")
        }
        for (provider, path) in harnesses.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            if !Self.supported.contains(provider) {
                problems.append("harnesses.\(provider.rawValue): noodled runs only \(Self.supported.map(\.rawValue).joined(separator: " and ")) for now.")
            } else if path.isEmpty {
                problems.append("harnesses.\(provider.rawValue): noodled finds no \(provider.displayName) where it looks; install it for the whole system, or give its path.")
            } else if !isProgram(path) {
                problems.append("harnesses.\(provider.rawValue): \(path) is not a program noodled can run.")
            }
        }
        for plan in plans {
            for provider in Set(plan.harnesses + plan.profiles.keys).sorted(by: { $0.rawValue < $1.rawValue }) {
                guard harnesses[provider] != nil else {
                    problems.append("plans.\(plan.name).harnesses: \(provider.rawValue) is not one of the harnesses this server has.")
                    continue
                }
                for name in plan.profiles[provider] ?? [] where !(profiles[provider] ?? []).contains(name) {
                    problems.append("plans.\(plan.name).harnesses: \(provider.rawValue)/\(name) is not one of the profiles in harnesses.\(provider.rawValue).")
                }
            }
        }
        if computers?.enabled == false {
            for plan in plans where plan.computers?.enabled == true {
                problems.append("plans.\(plan.name).computers.enabled: the server turns computers off for everyone in computers.enabled, which a plan can only narrow.")
            }
        }
        if browsers?.enabled == false {
            for plan in plans where plan.browsers?.enabled == true {
                problems.append("plans.\(plan.name).browsers.enabled: the server turns browsers off for everyone in browsers.enabled, which a plan can only narrow.")
            }
        }
        if applets?.enabled == false {
            for plan in plans where plan.applets?.enabled == true {
                problems.append("plans.\(plan.name).applets.enabled: the server turns noodlets off for everyone in applets.enabled, which a plan can only narrow.")
            }
        }
        if applets?.runsOnHub == false {
            for plan in plans where plan.applets?.runsOnHub == true {
                problems.append("plans.\(plan.name).applets.run-on-hub: the server refuses it for everyone in applets.run-on-hub, which a plan can only narrow.")
            }
        }
        for plan in plans {
            for login in plan.fallback {
                let lent = login.profile.map { (plan.profiles[login.provider] ?? []).contains($0) } ?? plan.harnesses.contains(login.provider)
                if !lent {
                    problems.append("plans.\(plan.name).fallback: \(login.written) is not one the plan lends; add it to plans.\(plan.name).harnesses first.")
                }
            }
        }
        return problems
    }

    /// What is worth a look though nothing is wrong: plans that lend no harness without saying so, and settings such a plan
    /// has no use for.
    public func notices() -> [String] {
        plans.filter { !$0.lendsHarness }.flatMap { plan -> [String] in
            var notices: [String] = []
            if !plan.namesHarnesses {
                notices.append("plans.\(plan.name) names no harnesses, so bots can't run here for the people on it. If that is what you want, write harnesses: [].")
            }
            let idle = [("models", !plan.models.isEmpty), ("tokens", plan.tokens != nil), ("fallback", !plan.fallback.isEmpty)].filter(\.1).map(\.0)
            if !idle.isEmpty {
                notices.append("plans.\(plan.name): \(idle.joined(separator: " and ")) \(idle.count == 1 ? "does" : "do") nothing on a plan that lends no harness.")
            }
            return notices
        }
    }

    /// Where Noodle looks for a harness on this system, in `home` and then the system's folders and `path`, as for a
    /// harness the file names without its path.
    public static func find(_ provider: HarnessProvider, home: URL = HarnessStorage.userHome,
                            path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> String? {
        HarnessDiscovery(homeDirectory: home, environment: ["PATH": path]).ownExecutable(provider)?.path
    }

    public static func isProgram(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    private static var hostName: String {
        let name = ProcessInfo.processInfo.hostName
        return name.isEmpty ? "Noodle Server" : name
    }

    // MARK: Reading values

    private static func network(_ node: Node) throws -> LinkNetwork {
        let values = try settings(node, at: "network", known: ["bindings", "addresses"])
        guard let bindingsNode = values["bindings"], case .sequence(let bindings) = bindingsNode, !bindings.isEmpty else {
            throw ServerConfigurationError("network.bindings: specify at least one interface and port; omit network for localhost only.")
        }
        let parsed = try bindings.enumerated().map { index, node -> LinkNetwork.Binding in
            let path = "network.bindings[\(index)]"
            let values = try settings(node, at: path, known: ["interface", "port", "open-router-port"])
            guard let interface = values["interface"], let port = values["port"] else {
                throw ServerConfigurationError("\(path): specify both interface and port.")
            }
            let target = try text(interface, at: path + ".interface")
            guard target == target.trimmingCharacters(in: .whitespacesAndNewlines), !target.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw ServerConfigurationError("\(path).interface: expected an interface name, IP address or all.")
            }
            return .init(interface: target, port: try Self.port(port, at: path + ".port"),
                         openRouterPort: try values["open-router-port"].map { try flag($0, at: path + ".open-router-port") } ?? false)
        }
        var addresses: [LinkEndpoint] = []
        if let node = values["addresses"] {
            guard case .sequence(let nodes) = node else { throw ServerConfigurationError("network.addresses: expected a list of host and port settings.") }
            for (index, node) in nodes.enumerated() {
                let path = "network.addresses[\(index)]"
                let fields = try settings(node, at: path, known: ["host", "port"])
                guard let hostNode = fields["host"], let portNode = fields["port"] else {
                    throw ServerConfigurationError("\(path): specify both host and port.")
                }
                let host = try text(hostNode, at: path + ".host")
                guard LinkNetwork.isHost(host) else { throw ServerConfigurationError("\(path).host: expected a hostname or IP address, without a scheme, path or port.") }
                addresses.append(.init(host: host, port: try port(portNode, at: path + ".port")))
            }
        }
        return LinkNetwork(bindings: parsed, addresses: addresses)
    }

    private static func settings(_ node: Node, at path: String, known: Set<String>) throws -> [String: Node] {
        guard case .mapping(let mapping) = node else {
            if case .scalar(let scalar) = node, scalar.string.isEmpty { return [:] }
            throw ServerConfigurationError("\(path.isEmpty ? "noodled.yaml" : path): expected settings, one per line.")
        }
        var settings: [String: Node] = [:]
        for (key, value) in mapping {
            let name = key.string ?? ""
            guard known.contains(name) else {
                throw ServerConfigurationError("\(path.isEmpty ? name : "\(path).\(name)"): noodled has no such setting.")
            }
            settings[name] = value
        }
        return settings
    }

    /// A mapping whose keys are names, in the order written.
    private static func named(_ node: Node?, at path: String, expected: String) throws -> [(String, Node)] {
        guard let node else { return [] }
        if case .scalar(let scalar) = node, scalar.string.isEmpty { return [] }
        guard case .mapping(let mapping) = node else { throw ServerConfigurationError("\(path): \(expected)") }
        return try mapping.map { key, value in
            guard let name = key.string, !name.isEmpty else { throw ServerConfigurationError("\(path): \(expected)") }
            return (name, value)
        }
    }

    private static func text(_ node: Node, at path: String, expected: String = "expected text.") throws -> String {
        guard case .scalar(let scalar) = node, !scalar.string.isEmpty else { throw ServerConfigurationError("\(path): \(expected)") }
        return scalar.string
    }

    private static func list(_ node: Node, at path: String) throws -> [String] {
        guard case .sequence(let sequence) = node else { throw ServerConfigurationError("\(path): expected a list, such as [a, b].") }
        return try sequence.map { try text($0, at: path) }
    }

    private static func flag(_ node: Node, at path: String) throws -> Bool {
        guard let value = node.bool else { throw ServerConfigurationError("\(path): expected true or false.") }
        return value
    }

    private static func port(_ node: Node, at path: String = "port") throws -> UInt16 {
        guard let value = node.int, (1...65_535).contains(value) else {
            throw ServerConfigurationError("\(path): expected a number from 1 to 65535.")
        }
        return UInt16(value)
    }

    /// Minutes, as far apart as Noodle allows on a Mac, or off; YAML also reads off as false.
    private static func heartbeat(_ node: Node) throws -> Int? {
        if let minutes = node.int, (1...1_440).contains(minutes) { return minutes }
        if node.int == nil, node.bool == false { return nil }
        throw ServerConfigurationError("heartbeat: expected a number of minutes from 1 to 1440, or off.")
    }

    private static func taskReview(_ node: Node) throws -> Int? {
        if let days = node.int, (1...30).contains(days) { return days }
        if node.int == nil, node.bool == false { return nil }
        throw ServerConfigurationError("task-review: expected a number of days from 1 to 30, or off.")
    }

    private static func harness(_ name: String, at path: String) throws -> HarnessProvider {
        guard let provider = HarnessProvider(rawValue: name) else {
            throw ServerConfigurationError("\(path): there is no harness called \(name).")
        }
        return provider
    }

    /// A plan's `limit` on computers each person keeps, and the `types` of computer they make.
    private static func computerAllowance(_ node: Node, at path: String) throws -> ComputerAllowance {
        let settings = try settings(node, at: path, known: ["enabled", "limit", "types"])
        var allowance = ComputerAllowance()
        if let enabled = settings["enabled"] { allowance.enabled = try flag(enabled, at: "\(path).enabled") }
        if let limit = settings["limit"] {
            guard let count = limit.int, count > 0 else { throw ServerConfigurationError("\(path).limit: expected a number above 0.") }
            allowance.limit = count
        }
        if let types = settings["types"] { allowance.types = try list(types, at: "\(path).types") }
        return allowance
    }

    /// Memory as a size, `8G` or `512M`, or a share of the machine, `50%`; and a number of processes.
    private static func limits(_ node: Node, at path: String) throws -> ResourceLimits {
        let settings = try settings(node, at: path, known: ["memory", "processes"])
        var limits = ResourceLimits()
        if let memory = settings["memory"] {
            let text = (memory.string ?? "").trimmingCharacters(in: .whitespaces).uppercased()
            let units: [Character: UInt64] = ["K": 1 << 10, "M": 1 << 20, "G": 1 << 30, "T": 1 << 40]
            if text.hasSuffix("%"), let percent = Int(text.dropLast()), (1...100).contains(percent) {
                limits.memory = .share(percent)
            } else if let unit = text.last.flatMap({ units[$0] }), let size = UInt64(text.dropLast()), size > 0 {
                limits.memory = .bytes(size * unit)
            } else {
                throw ServerConfigurationError("\(path).memory: expected a size such as 8G or 512M, or a share of the machine such as 50%.")
            }
        }
        if let processes = settings["processes"] {
            guard let count = processes.int, count > 0 else { throw ServerConfigurationError("\(path).processes: expected a number above 0.") }
            limits.processes = count
        }
        return limits
    }

    private static func tokens(_ node: Node, at path: String) throws -> TokenLimit {
        let settings = try settings(node, at: path, known: ["limit", "per"])
        guard let limit = settings["limit"]?.int, limit > 0 else {
            throw ServerConfigurationError("\(path).limit: expected a number above 0.")
        }
        let period = try settings["per"].map { try text($0, at: "\(path).per") } ?? "week"
        let words = period.lowercased().split(separator: " ")
        let length = words.count == 2 ? Int(words[0]) : 1
        let unitName = words.last.map { $0.hasSuffix("s") ? String($0.dropLast()) : String($0) }
        guard (1...2).contains(words.count), let length, length > 0,
              let unit = TokenLimit.Unit.allCases.first(where: { $0.name(count: 1) == unitName }) else {
            throw ServerConfigurationError("\(path).per: expected a period such as week, 2 days or month.")
        }
        return TokenLimit(tokens: limit, length: length, unit: unit)
    }
}

public struct ServerConfigurationError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
