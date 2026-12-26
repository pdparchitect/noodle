import Foundation
@testable import NoodleCore
@testable import NoodleHarnessExecution
import NoodleRuntime
import Testing
@testable import NoodleWindowsApp

/// Devin, Antigravity and Muse Code on this PC, as on the Mac, and the harnesses Windows has, as the core says where each
/// runs. Nothing here reaches the network or runs a vendor's harness: Devin is a stand-in built by .NET's C# compiler.
@MainActor
struct DevinAntigravityMuseTests {
    private let folder: URL

    init() throws {
        // The runner names its temporary folder in short, as RUNNER~1, which resolving a path in it spells out.
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("dam-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    private static func native(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }

    private func runtime(_ defaults: UserDefaults) throws -> LocalRuntime {
        let messenger = folder.appendingPathComponent("NoodleWindowsMessenger.exe")
        if !FileManager.default.fileExists(atPath: messenger.path) { try Data("MZ".utf8).write(to: messenger) }
        return try LocalRuntime(root: folder.appendingPathComponent("Workspace", isDirectory: true), messenger: messenger,
                                credentialKey: { Data(repeating: 7, count: 32) }, defaults: defaults, findOwn: { [:] })
    }

    /// This PC's harnesses are those the core says Noodle runs on Windows, in the Mac's order, each found where its
    /// vendor's installer for Windows puts it and installed by Noodle too. FX and OpenCode are not among them. Devin and
    /// Antigravity are, off until turned on in Choose Harnesses, as Copilot is.
    @Test func windowsHasTheHarnessesTheCoreSaysRunOnWindows() throws {
        defer { cleanUp() }
        let windows = HarnessProvider.allCases.filter { $0.systems.contains(.windows) }
        #expect(LocalRuntime.harnesses.map(\.provider) == windows)
        #expect(windows == [.codex, .claudeCode, .muse, .grokBuild, .antigravity, .copilot, .devin])
        for provider in windows {
            #expect(provider.supportsManagedInstallation, "\(provider.displayName) is installed by Noodle")
            #expect(HarnessDistribution(provider)?.executablePath.hasSuffix(".exe") == true)
        }
        for provider in [HarnessProvider.fx, .openCode, .apple] { #expect(WindowsHarness(provider) == nil) }
        for provider in [HarnessProvider.fx, .openCode, .apple] {
            #expect(HarnessDistribution(provider) == nil, "Windows installs only the harnesses it runs.")
        }
        let rows: [(HarnessProvider, String, String, String, String, String)] = [
            (.devin, "devin.exe", "LOCALAPPDATA", "devin/cli/bin", "Cognition", "https://cli.devin.ai/install.ps1"),
            (.antigravity, "agy.exe", "LOCALAPPDATA", "agy/bin", "Google", "https://antigravity.google/cli/install.ps1"),
            (.muse, "muse.exe", "LOCALAPPDATA", "Programs/muse", "Meta", "https://dev.meta.ai/install.ps1"),
        ]
        for (provider, program, variable, path, vendor, installer) in rows {
            let row = try #require(WindowsHarness(provider))
            #expect(row.program == program)
            #expect(row.folder.variable == variable && row.folder.path == path)
            #expect(row.vendor == vendor)
            #expect(row.installer?.absoluteString == installer)
            #expect(row.guide.command == "irm \(installer) | iex")
        }
        #expect(LocalHarnessInstaller.command(.muse, installedAt: nil) == "irm https://dev.meta.ai/install.ps1 | iex")
        #expect(HarnessDistribution(.muse)?.executablePath == "muse.exe")
        #expect(HarnessDistribution.devin(for: .current).executablePath == "bin/devin.exe")
        #expect(HarnessDistribution.antigravity(for: .current).executablePath == "agy.exe")
        #expect(DevinExecutableTrust.windowsPublisher == "Exafunction, Inc.")
        #expect(LocalHarnessInstaller.command(.muse, installedAt: #"C:\Users\Ada\AppData\Local\Programs\muse\muse-bin-1.5.5-R11585.1.exe"#)
            == "irm https://dev.meta.ai/install.ps1 | iex")

        let suite = "DevinAntigravityMuseTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = try runtime(defaults)
        // On for a new install as on the Mac: Codex, Claude Code, Muse Code and Grok Build; Copilot, Devin and Antigravity
        // wait to be turned on.
        #expect(runtime.offeredHarnesses == [.codex, .claudeCode, .muse, .grokBuild])
        for provider in windows { #expect(runtime.harnessLogins[provider] != nil) }
        runtime.coordinator.setHarness(.devin, on: true)
        runtime.coordinator.setHarness(.antigravity, on: true)
        #expect(runtime.offeredHarnesses == [.codex, .claudeCode, .muse, .grokBuild, .antigravity, .devin])
    }

    /// Muse Code's installer for Windows keeps a launcher that updates itself, beside the native program its version
    /// pointer names, which is what Noodle runs, as on a Mac.
    @Test func museCodeRunsTheProgramItsLauncherNames() throws {
        defer { cleanUp() }
        try Data("1.5.5-R11585.1\r\n".utf8).write(to: folder.appendingPathComponent(".muse-version"))
        #expect(try MuseExecutableTrust.native(in: folder).lastPathComponent == "muse-bin-1.5.5-R11585.1.exe")
    }

    /// A bot's Devin, Antigravity and Muse Code run as on the Mac, in the bot's own folders as Windows names them: Devin
    /// keeps its login and Noodle's settings where APPDATA points, inside the bot's home.
    @Test func eachRunsInTheBotsOwnFolders() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Agents"), withIntermediateDirectories: true)
        let layout = AgentStorageLayout(package: folder.appendingPathComponent("Agents/bot"))
        try layout.create()
        let workspace = layout.workspace, home = HarnessSandbox.home(workspace: workspace)
        let devin = try HarnessSandbox.command(provider: .devin, workspace: workspace, sessionID: UUID(), resumeSession: false,
                                               model: nil, effort: nil)
        #expect(devin.arguments == ["acp", "--process-model", "in-process"])
        let windows = try RestrictedTokenSandbox().environment(provider: .devin, workspace: workspace)
        #expect(windows["APPDATA"] == Self.native(home.appendingPathComponent("AppData/Roaming")))
        #expect(HarnessProvider.devin.accountFolder == "AppData/Roaming/devin")

        let loginHome = folder.appendingPathComponent("login", isDirectory: true)
        let devinLogin = loginHome.appendingPathComponent("AppData/Roaming/devin")
        try FileManager.default.createDirectory(at: devinLogin, withIntermediateDirectories: true)
        try Data("token = \"stand-in\"\n".utf8).write(to: devinLogin.appendingPathComponent("credentials.toml"))
        try RestrictedHarnessStorage.prepare(provider: .devin, workspace: workspace, loginHome: loginHome, secret: { _, _ in nil })
        let botDevin = home.appendingPathComponent("AppData/Roaming/devin")
        #expect(try String(contentsOf: botDevin.appendingPathComponent("credentials.toml"), encoding: .utf8) == "token = \"stand-in\"\n")
        let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: botDevin.appendingPathComponent("config.json"))) as? [String: Any]
        #expect(settings?["auto_update"] as? Bool == false)

        let antigravity = try HarnessSandbox.command(provider: .antigravity, workspace: workspace, sessionID: nil, resumeSession: false,
                                                     model: nil, effort: nil)
        #expect(antigravity.environment["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true")
        let agyLogin = loginHome.appendingPathComponent(".gemini/antigravity-cli")
        try FileManager.default.createDirectory(at: agyLogin, withIntermediateDirectories: true)
        try Data("stand-in".utf8).write(to: agyLogin.appendingPathComponent("antigravity-oauth-token"))
        try RestrictedHarnessStorage.prepare(provider: .antigravity, workspace: workspace, loginHome: loginHome, secret: { _, _ in nil })
        #expect(try Data(contentsOf: home.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token")) == Data("stand-in".utf8))

        let muse = try HarnessSandbox.command(provider: .muse, workspace: workspace, sessionID: nil, resumeSession: false,
                                              model: nil, effort: "high")
        #expect(muse.arguments == MuseProtocol.serveArguments)
        #expect(muse.environment["TBH_CREDENTIAL_BACKEND"] == "file")
        let museLogin = loginHome.appendingPathComponent(".config/muse")
        try FileManager.default.createDirectory(at: museLogin, withIntermediateDirectories: true)
        try Data(#"{"providers":{"meta":{"mechanism":"oauth","storage":"file","access_token":"a"}}}"#.utf8)
            .write(to: museLogin.appendingPathComponent("auth.json"))
        try RestrictedHarnessStorage.prepare(provider: .muse, workspace: workspace, loginHome: loginHome, secret: { _, _ in nil })
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/muse/auth.json").path))
    }

    /// A Muse Code bot runs through this PC's own connection, as every other harness does, not the Mac's Agent Host.
    @Test func museCodeRunsThroughThisPCsConnection() throws {
        defer { cleanUp() }
        let repository = WorkspaceRepository(rootURL: folder.appendingPathComponent("Workspace", isDirectory: true))
        let connection = SandboxedHarnessConnection(workspace: folder, profiles: repository.harnessProfiles, loginEnvironment: { _ in [:] },
                                                    prepareLogin: { _, _, _ in }, missingLogin: { _ in HarnessSetupError("none") })
        #expect((connection as Any) is any MuseRuntimeConnection)
    }

    /// The logins of Devin, Antigravity and Muse Code move with their home, which Windows names apart from HOME.
    @Test func theirLoginsMoveWithTheirHome() throws {
        defer { cleanUp() }
        let profiles = HarnessProfileStore(root: folder)
        for provider in [HarnessProvider.devin, .antigravity, .muse] {
            let login = try profiles.defaultProfile(provider)
            let environment = profiles.environment(login)
            let home = profiles.loginHome(login)
            #expect(environment["USERPROFILE"] == Self.native(home))
            #expect(environment["APPDATA"] == Self.native(home.appendingPathComponent("AppData/Roaming")))
            #expect(environment["LOCALAPPDATA"] == Self.native(home.appendingPathComponent("AppData/Local")))
        }
        #expect(profiles.environment(try profiles.defaultProfile(.grokBuild))["APPDATA"] == nil)
    }

    /// Devin signs in as the Mac's Agent Host signs it in: over ACP, where it opens its page in the browser itself and
    /// answers once the person signed in, keeping the login in the login's own APPDATA. The card then says whose it is.
    /// The stand-in reads APPDATA itself; a real devin.exe that keeps its login elsewhere is said so, as below.
    @Test func devinSignsInOverACPIntoItsOwnLogin() async throws {
        defer { cleanUp() }
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let compiler = try #require([#"\Microsoft.NET\Framework64\v4.0.30319\csc.exe"#, #"\Microsoft.NET\Framework\v4.0.30319\csc.exe"#]
            .map { system + $0 }.first { FileManager.default.fileExists(atPath: $0) }, "Windows has .NET's C# compiler")
        let source = folder.appendingPathComponent("devin.cs"), program = folder.appendingPathComponent("devin.exe")
        try Data(#"""
        using System; using System.IO; using System.Text.RegularExpressions;
        class Devin { static int Main(string[] arguments) {
            string data = Path.Combine(Environment.GetEnvironmentVariable("APPDATA"), "devin");
            string credentials = Path.Combine(data, "credentials.toml");
            if (arguments.Length > 1 && arguments[0] == "auth" && arguments[1] == "status") {
                Console.WriteLine(File.Exists(credentials) ? "Logged in\nEmail: ada@example.com" : "Not logged in");
                return 0;
            }
            string line;
            while ((line = Console.ReadLine()) != null) {
                string id = Regex.Match(line, "\"id\"\\s*:\\s*(\\d+)").Groups[1].Value;
                // Foundation writes "session\/new", escaping the slash.
                string method = Regex.Match(line, "\"method\"\\s*:\\s*\"([^\"]*)\"").Groups[1].Value.Replace("\\/", "/");
                string result;
                if (method == "initialize") result = "\"result\":{\"protocolVersion\":1}";
                else if (method == "authenticate") {
                    Directory.CreateDirectory(data);
                    File.WriteAllText(credentials, "token = \"stand-in\"\n");
                    result = "\"result\":{}";
                } else if (method == "session/new" && File.Exists(credentials))
                    result = "\"result\":{\"sessionId\":\"s\",\"configOptions\":[{\"id\":\"model\",\"currentValue\":\"swe-1-5\",\"options\":[{\"value\":\"swe-1-5\",\"name\":\"SWE-1.5\"}]}]}";
                else result = "\"error\":{\"code\":-32000,\"message\":\"Please log in\"}";
                Console.WriteLine("{\"jsonrpc\":\"2.0\",\"id\":" + id + "," + result + "}");
                Console.Out.Flush();
            }
            return 0;
        } }
        """#.utf8).write(to: source)
        let csc = Process()
        csc.executableURL = URL(fileURLWithPath: compiler)
        csc.arguments = ["/nologo", "/out:" + Self.native(program), Self.native(source)]
        csc.standardOutput = FileHandle.nullDevice
        try csc.run()
        await csc.ended()
        #expect(csc.terminationStatus == 0)

        // Its login, made here as the runtime makes every harness's.
        let profiles = HarnessProfileStore(root: folder.appendingPathComponent("Workspace", isDirectory: true))
        let devin = LocalHarnessLogin(try #require(WindowsHarness(.devin)), profiles: profiles)
        var account: String?
        devin.onAccount = { account = $0 }
        let installation = HarnessInstallation(provider: .devin, executablePath: program.path)
        #expect(try await devin.status(for: installation) == .unauthenticated)
        #expect(try await devin.signIn(for: installation) { _ in } == .authenticated)
        #expect(account == "ada@example.com")
        let login = try profiles.defaultProfile(.devin)
        #expect(FileManager.default.fileExists(atPath: profiles.accountHome(login).appendingPathComponent("credentials.toml").path))
    }

    /// A stand-in harness built by .NET's C# compiler from `source`, as `name`.
    private func standIn(_ name: String, _ source: String) async throws -> URL {
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        let compiler = try #require([#"\Microsoft.NET\Framework64\v4.0.30319\csc.exe"#, #"\Microsoft.NET\Framework\v4.0.30319\csc.exe"#]
            .map { system + $0 }.first { FileManager.default.fileExists(atPath: $0) }, "Windows has .NET's C# compiler")
        let file = folder.appendingPathComponent(name + ".cs"), program = folder.appendingPathComponent(name)
        try Data(source.utf8).write(to: file)
        let csc = Process()
        csc.executableURL = URL(fileURLWithPath: compiler)
        csc.arguments = ["/nologo", "/out:" + Self.native(program), Self.native(file)]
        csc.standardOutput = FileHandle.nullDevice
        try csc.run()
        await csc.ended()
        #expect(csc.terminationStatus == 0)
        return program
    }

    /// A Devin that signs in, but keeps its login somewhere other than where APPDATA points, as a real devin.exe asking
    /// Windows for its folder would: the card says so, rather than offering Sign In again.
    @Test func devinSignedInElsewhereIsSaidPlainly() async throws {
        defer { cleanUp() }
        let program = try await standIn("devin.exe", #"""
        using System; using System.IO; using System.Text.RegularExpressions;
        class Devin { static int Main(string[] arguments) {
            string data = Path.Combine(Environment.GetEnvironmentVariable("USERPROFILE"), "elsewhere", "devin");
            string credentials = Path.Combine(data, "credentials.toml");
            if (arguments.Length > 1 && arguments[0] == "auth" && arguments[1] == "status") {
                Console.WriteLine(File.Exists(credentials) ? "Logged in\nEmail: ada@example.com" : "Not logged in");
                return 0;
            }
            string line;
            while ((line = Console.ReadLine()) != null) {
                string id = Regex.Match(line, "\"id\"\\s*:\\s*(\\d+)").Groups[1].Value;
                string method = Regex.Match(line, "\"method\"\\s*:\\s*\"([^\"]*)\"").Groups[1].Value.Replace("\\/", "/");
                string result;
                if (method == "initialize") result = "\"result\":{\"protocolVersion\":1}";
                else if (method == "authenticate") {
                    Directory.CreateDirectory(data);
                    File.WriteAllText(credentials, "token = \"stand-in\"\n");
                    result = "\"result\":{}";
                } else if (method == "session/new" && File.Exists(credentials))
                    result = "\"result\":{\"sessionId\":\"s\",\"configOptions\":[{\"id\":\"model\",\"currentValue\":\"swe-1-5\",\"options\":[{\"value\":\"swe-1-5\",\"name\":\"SWE-1.5\"}]}]}";
                else result = "\"error\":{\"code\":-32000,\"message\":\"Please log in\"}";
                Console.WriteLine("{\"jsonrpc\":\"2.0\",\"id\":" + id + "," + result + "}");
                Console.Out.Flush();
            }
            return 0;
        } }
        """#)
        let profiles = HarnessProfileStore(root: folder.appendingPathComponent("Workspace", isDirectory: true))
        let devin = LocalHarnessLogin(try #require(WindowsHarness(.devin)), profiles: profiles)
        let installation = HarnessInstallation(provider: .devin, executablePath: program.path)
        await #expect {
            _ = try await devin.signIn(for: installation) { _ in }
        } throws: { ($0 as? HarnessSetupError)?.message == "Devin signed in, but Noodle can't find its login on this PC." }
    }

    /// An Antigravity whose models answer, so it is signed in, but with no token file in the login's folder, as one keeping
    /// its login in Credential Manager would: the card says so. With the file, it is signed in.
    @Test func antigravitySignedInElsewhereIsSaidPlainly() async throws {
        defer { cleanUp() }
        let program = try await standIn("agy.exe", #"""
        using System;
        class Agy { static int Main(string[] arguments) {
            if (arguments.Length > 0 && arguments[0] == "models") { Console.WriteLine("gemini-3-pro\tGemini 3 Pro"); return 0; }
            return 1;
        } }
        """#)
        let profiles = HarnessProfileStore(root: folder.appendingPathComponent("Workspace", isDirectory: true))
        let antigravity = LocalHarnessLogin(try #require(WindowsHarness(.antigravity)), profiles: profiles)
        let installation = HarnessInstallation(provider: .antigravity, executablePath: program.path)
        await #expect {
            _ = try await antigravity.status(for: installation)
        } throws: { ($0 as? HarnessSetupError)?.message == "Antigravity signed in, but Noodle can't find its login on this PC." }
        let login = profiles.loginHome(try profiles.defaultProfile(.antigravity)).appendingPathComponent(".gemini/antigravity-cli")
        try FileManager.default.createDirectory(at: login, withIntermediateDirectories: true)
        try Data("stand-in".utf8).write(to: login.appendingPathComponent("antigravity-oauth-token"))
        #expect(try await antigravity.status(for: installation) == .authenticated)
    }
}
