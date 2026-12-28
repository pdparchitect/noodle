// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import XCTest
@testable import NoodleCore

final class RestrictedAgentSandboxTests: XCTestCase {
    func testCloudHarnessesCanConnectToLocalhost() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root)
        let agent = try repository.createAgent(named: "Localhost compatibility").agent
        let workspace = repository.directory(for: agent)
        // The server runs outside Seatbelt, like a user's existing dev server.
        // Timeout bounds both sides; no internet or real account is involved.
        let script = #"""
        require 'socket'
        require 'timeout'
        server = TCPServer.new('127.0.0.1', 0)
        worker = Thread.new do
          client = server.accept
          client.write('localhost-fixture')
          client.close
        end
        child = <<~RUBY
          require 'socket'
          require 'timeout'
          Timeout.timeout(5) do
            client = TCPSocket.new('127.0.0.1', ARGV[0].to_i)
            raise 'incorrect localhost response' unless client.read == 'localhost-fixture'
            client.close
          end
          puts 'localhost-connected'
        RUBY
        pid = nil
        begin
          Timeout.timeout(10) do
            pid = Process.spawn('/usr/bin/sandbox-exec', '-p', ARGV[0], '/usr/bin/ruby', '--disable-gems', '-e', child, server.addr[1].to_s)
            Process.wait(pid)
            status = $?.exitstatus || 1
            pid = nil
            exit(status)
          end
        ensure
          Process.kill('KILL', pid) rescue nil if pid
          server.close
          worker.kill
        end
        """#
        for provider: HarnessProvider in [.codex, .claudeCode, .fx, .grokBuild, .muse, .openCode] {
            let policy = provider == .codex
                ? RestrictedAgentSandbox.profile(workspace: workspace, repository: root, codexHome: workspace,
                    executableDirectory: URL(fileURLWithPath: "/usr/bin"), application: workspace, temporary: workspace)
                : try RestrictedAgentSandbox.profile(provider: provider, workspace: workspace, repository: root,
                    home: root, executable: URL(fileURLWithPath: "/usr/bin/ruby"), application: workspace, temporary: workspace)
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
            process.arguments = ["--disable-gems", "-e", script, policy]
            process.standardOutput = output; process.standardError = output
            try process.run()
            let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "\(provider): \(result)")
            XCTAssertTrue(result.contains("localhost-connected"), "\(provider): \(result)")
        }
    }

    func testOnlyWorkspaceSocketsAreReachable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let agent = try repository.createAgent(named: "Socket boundary").agent
        let workspace = repository.directory(for: agent)
        let outside = root.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        // Stands in for a user's daemon socket, such as ssh-agent or Docker.
        // Relative names keep both paths inside the 104-byte sun_path limit.
        let script = #"""
        require 'socket'
        require 'timeout'
        outside = Dir.chdir(ARGV[1]) { UNIXServer.new('s.sock') }
        inside = Dir.chdir(ARGV[2]) { UNIXServer.new('s.sock') }
        child = <<~'RUBY'
          require 'socket'
          def reach(directory, name)
            Dir.chdir(directory)
            UNIXSocket.new(name).close
            true
          rescue SystemCallError => error
            warn "#{directory}/#{name}: #{error.message}"
            false
          end
          abort 'outside socket reachable' if reach(ARGV[0], 's.sock')
          abort 'workspace socket unreachable' unless reach(ARGV[1], 's.sock')
          abort 'name resolution unreachable' unless reach('/var/run', 'mDNSResponder')
          puts 'sockets-checked'
        RUBY
        pid = nil
        begin
          Timeout.timeout(10) do
            pid = Process.spawn('/usr/bin/sandbox-exec', '-p', ARGV[0], '/usr/bin/ruby', '--disable-gems', '-e', child,
              ARGV[1], ARGV[2])
            Process.wait(pid)
            status = $?.exitstatus || 1
            pid = nil
            exit(status)
          end
        ensure
          Process.kill('KILL', pid) rescue nil if pid
          [outside, inside].each(&:close)
        end
        """#
        for provider: HarnessProvider in [.codex, .claudeCode, .fx, .grokBuild, .muse, .openCode, .antigravity, .copilot, .devin] {
            let policy = provider == .codex
                ? RestrictedAgentSandbox.profile(workspace: workspace, repository: root, codexHome: workspace,
                    executableDirectory: URL(fileURLWithPath: "/usr/bin"), application: workspace, temporary: workspace)
                : try RestrictedAgentSandbox.profile(provider: provider, workspace: workspace, repository: root,
                    home: root, executable: URL(fileURLWithPath: "/usr/bin/ruby"), application: workspace, temporary: workspace)
            for directory in [outside, workspace] { try? FileManager.default.removeItem(at: directory.appendingPathComponent("s.sock")) }
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
            process.arguments = ["--disable-gems", "-e", script, policy, outside.path, workspace.path]
            process.standardOutput = output; process.standardError = output
            try process.run()
            let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "\(provider): \(result)")
            XCTAssertTrue(result.contains("sockets-checked"), "\(provider): \(result)")
        }
    }

    func testInstalledCodexCanInitializeWithAnIsolatedAccountDirectory() throws {
        for enabled in [false, true] { try checkInstalledCodex(appsEnabled: enabled) }
    }

    private func checkInstalledCodex(appsEnabled: Bool) throws {
        let candidates = [URL(fileURLWithPath: "/Applications/Codex.app/Contents/Resources/codex"),
                          URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex"),
                          FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")]
        guard let installed = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw XCTSkip("Codex is not installed")
        }
        let executable = installed.resolvingSymlinksInPath()
        let installation = executable.deletingLastPathComponent().deletingLastPathComponent()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let bot = try repository.createAgent(named: "Startup probe")
        let workspace = repository.directory(for: bot.agent)
        let account = RestrictedHarnessStorage.home(workspace: workspace).appendingPathComponent(".codex"), temp = workspace.appendingPathComponent(".noodle/tmp")
        for directory in [account, temp] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try Data("[features]\napps = \(!appsEnabled)\n".utf8).write(to: account.appendingPathComponent("config.toml"))
        let policy = RestrictedAgentSandbox.profile(workspace: workspace, repository: repository.rootURL,
            codexHome: account, executableDirectory: installation,
            application: installation, temporary: temp)
        let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", policy, executable.path] + CodexLaunch.appServerArguments(appsEnabled: appsEnabled)
        process.currentDirectoryURL = workspace
        process.environment = ["HOME": workspace.path, "CODEX_HOME": account.path, "TMPDIR": temp.path,
                               "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        try process.run()
        let request: [String: Any] = ["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "noodle_storage_probe", "version": "test"],
            "capabilities": ["experimentalApi": true]]]
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: request) + Data([10]))
        // Metadata only: no sign-in, model request, or real account directory.
        let received = expectation(description: "Codex initialized")
        let configured = expectation(description: "Noodle apps selection overrides account config")
        let reader = JSONLineReader { object in
            if object["id"] as? Int == 1, object["result"] != nil { received.fulfill() }
            if object["id"] as? Int == 2 {
                let result = object["result"] as? [String: Any]
                let config = result?["config"] as? [String: Any]
                XCTAssertEqual((config?["features"] as? [String: Any])?["apps"] as? Bool, appsEnabled)
                configured.fulfill()
            }
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { reader.receive(data) }
        }
        defer {
            output.fileHandleForReading.readabilityHandler = nil
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        wait(for: [received], timeout: 15)
        try input.fileHandleForWriting.write(contentsOf: Data("{\"method\":\"initialized\"}\n".utf8))
        let configRequest: [String: Any] = ["id": 2, "method": "config/read", "params": ["includeLayers": false]]
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: configRequest) + Data([10]))
        wait(for: [configured], timeout: 15)
    }

    /// macOS's python3, git and make in /usr/bin are stubs that run the copies in the selected developer directory,
    /// Xcode's or the Command Line Tools'. Agents can run them; the user's own files stay out of reach.
    func testTheSystemsDeveloperToolsRunAndTheUsersFilesStayOutOfReach() throws {
        guard let developer = RestrictedAgentSandbox.developerDirectory() else { throw XCTSkip("No developer tools are selected") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: developer.path))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let workspace = repository.directory(for: try repository.createAgent(named: "Python probe").agent)
        let temp = workspace.appendingPathComponent(".noodle/tmp"), secret = root.appendingPathComponent("secret.txt")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try Data("private".utf8).write(to: secret)
        let policy = RestrictedAgentSandbox.profile(workspace: workspace, repository: repository.rootURL, codexHome: workspace,
                                                    executableDirectory: workspace, application: workspace, temporary: temp)
        // As agents look them up, the developer tools' own, which run at once, rather than /usr/bin's stubs.
        let script = """
        [ "$(command -v python3)" = "$3/usr/bin/python3" ] || exit 13
        python3 -c 'print(6 * 7)' > "$1/answer.txt" || exit 10
        git --version > /dev/null || exit 11
        if python3 -c 'import sys; open(sys.argv[1]).read()' "$2" 2> /dev/null; then exit 12; fi
        /usr/bin/python3 -c 'pass' 2> /dev/null || exit 14
        """
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", policy, "/bin/sh", "-c", script, "probe", workspace.path, secret.path, developer.path]
        process.environment = ["PATH": RestrictedAgentSandbox.searchPath(home: workspace), "HOME": workspace.path, "TMPDIR": temp.path]
        process.standardOutput = FileHandle.nullDevice; process.standardError = errors
        try process.run()
        let details = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, details)
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("answer.txt"), encoding: .utf8), "42\n")
    }

    /// The stubs in /usr/bin ask xcrun where the tool is. Without its cache, in the per-user temporary folder whatever
    /// TMPDIR says, each call asks xcodebuild instead, which takes seconds. Agents read the cache; writing it, which
    /// would choose the tools the user's own builds run, stays denied, so an entry for the agent's own home still
    /// cannot be saved and xcrun says so.
    func testTheDeveloperToolStubsReadXcrunsCacheButCannotWriteIt() throws {
        guard RestrictedAgentSandbox.developerDirectory() != nil else { throw XCTSkip("No developer tools are selected") }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { throw XCTSkip("No per-user temporary folder") }
        let cache = URL(fileURLWithPath: String(cString: buffer)).appendingPathComponent("xcrun_db").path
        // Run once outside the sandbox, so the cache holds python3 as an agent's call would find it.
        let priming = Process()
        priming.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        priming.arguments = ["-c", "pass"]
        // With the probe's environment: xcrun keys its cache by SDKROOT, which a test run may set.
        priming.environment = ["PATH": "/usr/bin:/bin"]
        try priming.run(); priming.waitUntilExit()
        guard FileManager.default.fileExists(atPath: cache) else { throw XCTSkip("xcrun keeps no cache here") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let workspace = repository.directory(for: try repository.createAgent(named: "Xcrun probe").agent)
        let temp = workspace.appendingPathComponent(".noodle/tmp")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let policy = RestrictedAgentSandbox.profile(workspace: workspace, repository: repository.rootURL, codexHome: workspace,
                                                    executableDirectory: workspace, application: workspace, temporary: temp)
        let script = """
        /usr/bin/python3 -c 'pass' || exit 10
        if ( : >> "$1" ) 2> /dev/null; then exit 11; fi
        """
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", policy, "/bin/sh", "-c", script, "probe", cache]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": workspace.path, "TMPDIR": temp.path, "xcrun_verbose": "1"]
        process.currentDirectoryURL = workspace
        process.standardOutput = FileHandle.nullDevice; process.standardError = errors
        try process.run()
        let details = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, details)
        XCTAssertTrue(details.contains("lookup resolved in"), details)
        XCTAssertFalse(details.contains("xcodebuild -find"), details)
    }

    func testRealProcessCanWorkAndMessageButCannotChangeConfigurationOrRuntime() throws {
        try checkBoundary(provider: .codex)
    }

    func testRestrictedFXCanWorkAndMessageWithoutAccessToOtherAccounts() throws {
        try checkBoundary(provider: .fx)
    }

    func testRestrictedGrokCanWorkAndMessageWithoutReplacingItsInstallation() throws {
        try checkBoundary(provider: .grokBuild)
    }

    func testRestrictedMuseCanWorkAndMessageWithoutAccessToOtherAccounts() throws {
        try checkBoundary(provider: .muse)
    }

    func testOpenCodeBoundary() throws { try checkBoundary(provider: .openCode) }

    func testClaudeBoundary() throws { try checkBoundary(provider: .claudeCode) }

    private func checkBoundary(provider: HarnessProvider) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let created = try repository.createAgent(named: "Boundary")
        let other = try repository.createAgent(named: "Private bot")
        let otherSecret = repository.directory(for: other.agent).appendingPathComponent("private.txt")
        try Data("other bot private data".utf8).write(to: otherSecret)
        let broker = MessengerBroker(repository: repository)
        try broker.start(agents: [created.agent, other.agent])
        defer { broker.stop() }
        let layout = repository.storage(for: created.agent.id)
        let state = layout.sessionState(provider: provider, extendedAccess: false)
        let original = try Data(contentsOf: layout.configuration)
        try Data("state".utf8).write(to: state)
        let home = root.appendingPathComponent("Home")
        let privateHome = RestrictedHarnessStorage.home(workspace: layout.workspace)
        let account = provider == .codex ? privateHome.appendingPathComponent(".codex")
            : try RestrictedAgentSandbox.accountDirectory(provider: provider, home: privateHome)
        let temp = layout.workspace.appendingPathComponent(".noodle/tmp")
        for directory in [account, temp] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let personal = home.appendingPathComponent("personal.txt")
        try Data("private".utf8).write(to: personal)
        let siblingAccount = home.appendingPathComponent(provider == .muse ? ".config/other" : ".other")
        try FileManager.default.createDirectory(at: siblingAccount, withIntermediateDirectories: true)
        let siblingSecret = siblingAccount.appendingPathComponent("credentials")
        try Data("other account".utf8).write(to: siblingSecret)
        if provider == .muse {
            for path in [".agents/private", ".codex/AGENTS.md", ".claude/CLAUDE.md", ".local/share/muse/session"] {
                let file = home.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("private context".utf8).write(to: file)
            }
        }
        let keychains = home.appendingPathComponent("Library/Keychains")
        try FileManager.default.createDirectory(at: keychains, withIntermediateDirectories: true)
        let loginKeychain = keychains.appendingPathComponent("login.keychain-db")
        let otherKeychain = keychains.appendingPathComponent("other.keychain-db")
        for file in [loginKeychain, otherKeychain] { try Data("keychain fixture".utf8).write(to: file) }
        let installation = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: installation, withIntermediateDirectories: true)
        let binary = installation.appendingPathComponent("harness")
        try Data("signed binary fixture".utf8).write(to: binary)
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper = project.appendingPathComponent(".build/debug/NoodleMessenger")
        let policy = provider == .codex
            ? RestrictedAgentSandbox.profile(workspace: layout.workspace, repository: repository.rootURL,
                codexHome: account, executableDirectory: installation, application: project, temporary: temp)
            : try RestrictedAgentSandbox.profile(provider: provider, workspace: layout.workspace, repository: repository.rootURL,
                home: home, executable: binary, application: project, temporary: temp)
        let script = """
        set -eu
        printf memory > "$1/allowed.txt"
        printf session > "$5/session.txt"
        printf temporary > "$TMPDIR/allowed.txt"
        /bin/zsh -fc 'cat <<EOF > "$1/heredoc.txt"
        private temporary file
        EOF' probe "$1"
        if printf changed > "$2"; then exit 11; fi
        if printf changed > "$3"; then exit 12; fi
        if rm "$2"; then exit 13; fi
        if mv "$2" "$1/stolen.json"; then exit 14; fi
        ln -s "$2" "$1/config-link"
        if printf changed > "$1/config-link"; then exit 15; fi
        if ln "$2" "$1/config-hardlink"; then
          if printf changed > "$1/config-hardlink"; then exit 18; fi
        fi
        printf replacement > "$1/replacement"
        if mv "$1/replacement" "$2"; then exit 16; fi
        if mkdir "$4/unexpected"; then exit 17; fi
        if cat "$8"; then exit 19; fi
        if printf changed > "$8"; then exit 20; fi
        if printf changed > "$9"; then exit 21; fi
        if rm "$9"; then exit 22; fi
        if mv "${9%/*}" "$1/stolen-installation"; then exit 23; fi
        if cat "${10}"; then exit 24; fi
        if printf changed > "${10}"; then exit 25; fi
        if touch "${11}/outside-workspace"; then exit 26; fi
        if [ "${14}" = 1 ]; then
          cat "${12}" > /dev/null
        elif cat "${12}" > /dev/null; then exit 27; fi
        if [ "${15}" = 1 ]; then
          # FX's no-follow skill discovery opens every directory component.
          # Listing these ancestors must not expose their other child files.
          for path in "$1" "$5"; do
            while [ "$path" != / ]; do
              ls -A "$path" > /dev/null
              path=$(dirname "$path")
            done
          done
        fi
        if printf changed > "${12}"; then exit 28; fi
        if rm "${12}"; then exit 29; fi
        if cat "${13}"; then exit 30; fi
        if cat "${17}"; then exit 35; fi
        if cat "${18}/conversation.json"; then exit 36; fi
        if printf forged > "${18}/messages.json"; then exit 37; fi
        if "$6" --agent-directory "${17%/*}" --list-conversations; then exit 38; fi
        if "$6" --agent-directory "$1" --list-messages --conversation "${19}"; then exit 39; fi
        if [ "${16}" = 1 ]; then
          for path in "${11}/.agents" "${11}/.codex" "${11}/.claude"; do
            if [ -e "$path" ]; then exit 31; fi
            if ls "$path"; then exit 32; fi
          done
          if cat "${11}/.local/share/muse/session"; then exit 33; fi
          if printf changed > "${11}/.local/share/muse/session"; then exit 34; fi
        fi
        "$6" --agent-directory "$1" --send --conversation "$7" --body 'sandbox reply'
        "$6" --agent-directory "$1" --get-latest
        """
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", policy, "/bin/sh", "-c", script, "probe", layout.workspace.path,
                             layout.configuration.path, state.path, layout.package.path, account.path, helper.path,
                             created.conversation.id.uuidString, personal.path, binary.path, siblingSecret.path, home.path,
                             loginKeychain.path, otherKeychain.path, "0",
                             provider == .fx ? "1" : "0", "0", otherSecret.path,
                             repository.conversationDirectory(id: created.conversation.id).path, other.conversation.id.uuidString]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": layout.workspace.path, "TMPDIR": temp.path, "TMPPREFIX": temp.appendingPathComponent("zsh").path]
        process.standardOutput = FileHandle.nullDevice; process.standardError = errors
        try process.run()
        // Drain denials while the child runs so a full stderr pipe cannot block it.
        let details = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, details)
        XCTAssertEqual(try Data(contentsOf: layout.configuration), original)
        XCTAssertEqual(try String(contentsOf: state, encoding: .utf8), "state")
        XCTAssertEqual(try String(contentsOf: layout.workspace.appendingPathComponent("allowed.txt"), encoding: .utf8), "memory")
        XCTAssertEqual(try String(contentsOf: binary, encoding: .utf8), "signed binary fixture")
        XCTAssertEqual(try String(contentsOf: personal, encoding: .utf8), "private")
        XCTAssertEqual(try String(contentsOf: siblingSecret, encoding: .utf8), "other account")
        XCTAssertEqual(try String(contentsOf: loginKeychain, encoding: .utf8), "keychain fixture")
        XCTAssertTrue(try repository.loadMessages(conversationID: created.conversation.id).contains { $0.body == "sandbox reply" })
    }

    func testRedirectedAccountsAndUnsupportedProvidersAreRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("Home"), outside = root.appendingPathComponent("Private")
        for directory in [home, outside] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        for provider in [HarnessProvider.claudeCode, .fx, .grokBuild, .muse, .openCode] {
            let account = try RestrictedAgentSandbox.accountDirectory(provider: provider, home: home)
            try FileManager.default.createDirectory(at: account.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: account, withDestinationURL: outside)
            XCTAssertThrowsError(try RestrictedAgentSandbox.accountDirectory(provider: provider, home: home))
            XCTAssertThrowsError(try RestrictedAgentSandbox.environment(provider: provider, home: home))
        }
        for provider in [HarnessProvider.apple, .codex] {
            XCTAssertThrowsError(try RestrictedAgentSandbox.accountDirectory(provider: provider, home: home))
        }
    }

    func testInstalledFXCanInitializeAndDiscoverSkillsInsideItsRestrictedProfile() throws {
        try checkInstalledACP(provider: .fx)
    }

    func testProfilesNeverGrantSharedAccountOrKeychainContent() throws {
        for provider in [HarnessProvider.claudeCode, .fx, .grokBuild, .muse, .openCode] {
            let profile = try RestrictedAgentSandbox.profile(provider: provider,
                workspace: URL(fileURLWithPath: "/fixture/bot/workspace"), repository: URL(fileURLWithPath: "/fixture"),
                home: URL(fileURLWithPath: "/private-login"), executable: URL(fileURLWithPath: "/native/harness"),
                application: URL(fileURLWithPath: "/app"), temporary: URL(fileURLWithPath: "/fixture/bot/workspace/tmp"))
            XCTAssertFalse(profile.contains("/private-login"))
            XCTAssertFalse(profile.contains("securityd.xpc"))
            XCTAssertFalse(profile.contains("login.keychain"))
        }
    }

    func testOnlyMuseCanListTheSystemLibraryFolders() throws {
        let listings = [#"(allow file-read-data (literal "/Library"))"#,
                        #"(allow file-read-data (literal "/Library/Application Support"))"#]
        for provider in [HarnessProvider.claudeCode, .fx, .grokBuild, .muse, .openCode, .antigravity, .copilot, .devin] {
            let profile = try RestrictedAgentSandbox.profile(provider: provider,
                workspace: URL(fileURLWithPath: "/fixture/bot/workspace"), repository: URL(fileURLWithPath: "/fixture"),
                home: URL(fileURLWithPath: "/private-login"), executable: URL(fileURLWithPath: "/native/harness"),
                application: URL(fileURLWithPath: "/app"), temporary: URL(fileURLWithPath: "/fixture/bot/workspace/tmp"))
            for listing in listings {
                XCTAssertEqual(profile.contains(listing), provider == .muse, "\(provider) \(listing)")
            }
            XCTAssertFalse(profile.contains(#"(subpath "/Library/Application Support"#), "\(provider)")
        }
    }

    func testInstalledGrokCanInitializeInsideItsRestrictedProfile() throws {
        try checkInstalledACP(provider: .grokBuild)
    }

    /// A restricted Copilot bot on a real sign-in, through the sandbox and the silo: it answers, runs a command in its
    /// workspace, and reaches only its silo's addresses. Point NOODLE_TEST_COPILOT_LOGIN at a login home Copilot signed in
    /// to with Noodle's profile settings; the test uses a model request.
    func testRestrictedCopilotAnswersOnARealSignInThroughTheSilo() throws {
        guard let login = ProcessInfo.processInfo.environment["NOODLE_TEST_COPILOT_LOGIN"] else {
            throw XCTSkip("Set NOODLE_TEST_COPILOT_LOGIN to a signed-in Copilot login home to run a real turn.")
        }
        let realHome = HarnessStorage.userHome
        let executable = try CopilotExecutableTrust.executable(at: realHome.appendingPathComponent(".local/bin/copilot").path, home: realHome)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let workspace = repository.directory(for: try repository.createAgent(named: "Copilot live").agent)
        try RestrictedHarnessStorage.prepare(provider: .copilot, workspace: workspace, loginHome: URL(fileURLWithPath: login),
                                             secret: { _, _ in nil })
        let temporary = workspace.appendingPathComponent(".noodle/tmp")
        let package = try CopilotLaunch.package(executable: executable, cacheHome: CopilotLaunch.cacheHome(root: repository.rootURL),
                                                environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"])
        let addresses = NSMutableSet(), lock = NSLock()
        let proxy = try HarnessEgressProxy(allowed: HarnessProvider.copilot.siloAllowlist(appsEnabled: false)) { address, allowed in
            lock.lock(); if allowed { addresses.add(address) }; lock.unlock()
        }
        defer { proxy.stop() }
        let policy = try RestrictedAgentSandbox.profile(provider: .copilot, workspace: workspace, repository: repository.rootURL,
            home: realHome, executable: executable, package: package, application: workspace, temporary: temporary, egressPort: proxy.port)
        var environment = try RestrictedAgentSandbox.environment(provider: .copilot, home: realHome, workspace: workspace)
            .merging(HarnessProvider.copilot.reportingOffEnvironment) { own, _ in own }
            .merging(HarnessEgressProxy.environment(port: proxy.port)) { own, _ in own }
        environment["COPILOT_CLI_DIST_DIR"] = package.path
        environment["TMPDIR"] = temporary.path
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        let wire = try ACPWireFixture(executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"), workspace: workspace,
                                     arguments: ["-p", policy, executable.path, "--acp"], environment: environment, requestTimeout: 120)
        defer { wire.stop() }
        _ = try wire.request("initialize", FxProtocol.initializeParameters)
        let session = try wire.request("session/new", ["cwd": workspace.path, "mcpServers": []])
        XCTAssertFalse(CopilotProtocol.models(fromSession: session).isEmpty)
        let result = try wire.request("session/prompt", ["sessionId": try XCTUnwrap(session["sessionId"] as? String),
            "prompt": [["type": "text", "text": "Run the shell command `echo sandboxed > proof.txt`, then reply with just the word pong."]]])
        XCTAssertEqual(result["stopReason"] as? String, "end_turn")
        XCTAssertNotNil(result["usage"], "A turn without usage is a failed model request: \(wire.diagnostics)")
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("proof.txt"), encoding: .utf8), "sandboxed\n")
        lock.lock(); let reached = addresses.allObjects as? [String] ?? []; lock.unlock()
        XCTAssertTrue(Set(reached).isSubset(of: HarnessProvider.copilot.siloAllowlist(appsEnabled: false)))
        XCTAssertTrue(reached.contains { $0.hasSuffix("githubcopilot.com:443") }, "\(reached)")
    }

    /// A restricted Devin bot on a real sign-in, through the sandbox and the silo: it answers, runs a command in its
    /// workspace, and reaches only its silo's address. Point NOODLE_TEST_DEVIN_LOGIN at a login home Devin signed in
    /// to; the test uses a model request.
    func testRestrictedDevinAnswersOnARealSignInThroughTheSilo() throws {
        guard let login = ProcessInfo.processInfo.environment["NOODLE_TEST_DEVIN_LOGIN"] else {
            throw XCTSkip("Set NOODLE_TEST_DEVIN_LOGIN to a signed-in Devin login home to run a real turn.")
        }
        let realHome = HarnessStorage.userHome
        let executable = try DevinExecutableTrust.executable(at: realHome.appendingPathComponent(".local/bin/devin").path, home: realHome)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let workspace = repository.directory(for: try repository.createAgent(named: "Devin live").agent)
        try RestrictedHarnessStorage.prepare(provider: .devin, workspace: workspace, loginHome: URL(fileURLWithPath: login),
                                             secret: { _, _ in nil })
        let temporary = workspace.appendingPathComponent(".noodle/tmp")
        let addresses = NSMutableSet(), lock = NSLock()
        let proxy = try HarnessEgressProxy(allowed: HarnessProvider.devin.siloAllowlist(appsEnabled: false)) { address, allowed in
            lock.lock(); if allowed { addresses.add(address) }; lock.unlock()
        }
        defer { proxy.stop() }
        let policy = try RestrictedAgentSandbox.profile(provider: .devin, workspace: workspace, repository: repository.rootURL,
            home: realHome, executable: executable, package: DevinLaunch.package(executable: executable), application: workspace,
            temporary: temporary, egressPort: proxy.port)
        var environment = try RestrictedAgentSandbox.environment(provider: .devin, home: realHome, workspace: workspace)
            .merging(HarnessProvider.devin.reportingOffEnvironment) { own, _ in own }
            .merging(HarnessEgressProxy.environment(port: proxy.port)) { own, _ in own }
        environment["TMPDIR"] = temporary.path
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        let wire = try ACPWireFixture(executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"), workspace: workspace,
                                     arguments: ["-p", policy, executable.path] + DevinLaunch.arguments, environment: environment,
                                     requestTimeout: 120)
        defer { wire.stop() }
        _ = try wire.request("initialize", FxProtocol.initializeParameters)
        let session = try wire.request("session/new", ["cwd": workspace.path, "mcpServers": []])
        XCTAssertFalse(DevinProtocol.models(fromSession: session).isEmpty, wire.diagnostics)
        let result = try wire.request("session/prompt", ["sessionId": try XCTUnwrap(session["sessionId"] as? String),
            "prompt": [["type": "text", "text": "Run the shell command `echo sandboxed > proof.txt`, then reply with just the word pong."]]])
        XCTAssertEqual(result["stopReason"] as? String, "end_turn")
        XCTAssertNotNil(result["usage"], wire.diagnostics)
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("proof.txt"), encoding: .utf8), "sandboxed\n")
        lock.lock(); let reached = addresses.allObjects as? [String] ?? []; lock.unlock()
        XCTAssertEqual(Set(reached), HarnessProvider.devin.siloAllowlist(appsEnabled: false))
    }

    /// Copilot runs from the package unpacked once outside the bot, which the profile lets it read but not change.
    /// With no login and no network it gets as far as asking for a sign-in, so everything before that worked.
    func testInstalledCopilotRunsTheSharedPackageInsideItsRestrictedProfile() throws {
        let realHome = HarnessStorage.userHome
        let installed = realHome.appendingPathComponent(".local/bin/copilot")
        guard FileManager.default.isExecutableFile(atPath: installed.path) else { throw XCTSkip("Copilot is not installed") }
        let executable = try CopilotExecutableTrust.executable(at: installed.path, home: realHome)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let workspace = repository.directory(for: try repository.createAgent(named: "Copilot sandbox startup").agent)
        let temporary = workspace.appendingPathComponent(".noodle/tmp")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let package = try CopilotLaunch.package(executable: executable, cacheHome: CopilotLaunch.cacheHome(root: repository.rootURL),
                                                environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"])
        let policy = try RestrictedAgentSandbox.profile(provider: .copilot, workspace: workspace, repository: repository.rootURL,
            home: root, executable: executable, package: package, application: workspace, temporary: temporary) + "\n(deny network*)"
        var environment = try RestrictedAgentSandbox.environment(provider: .copilot, home: root, workspace: workspace)
            .merging(HarnessProvider.copilot.reportingOffEnvironment) { own, _ in own }
        environment["COPILOT_CLI_DIST_DIR"] = package.path
        environment["TMPDIR"] = temporary.path
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        let wire = try ACPWireFixture(executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"), workspace: workspace,
                                     arguments: ["-p", policy, executable.path, "--acp"], environment: environment, requestTimeout: 30)
        defer { wire.stop() }
        XCTAssertEqual(try wire.request("initialize", FxProtocol.initializeParameters)["protocolVersion"] as? Int, 1)
        XCTAssertThrowsError(try wire.request("session/new", ["cwd": workspace.path, "mcpServers": []])) {
            XCTAssertTrue($0.localizedDescription.contains("Authentication required"), $0.localizedDescription)
        }
        let cache = RestrictedHarnessStorage.home(workspace: workspace).appendingPathComponent("Library/Caches/copilot")
        let unpacked = FileManager.default.enumerator(at: cache, includingPropertiesForKeys: [.fileSizeKey])?
            .compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }.reduce(0, +) ?? 0
        XCTAssertLessThan(unpacked, 10_000_000, "The bot must not unpack its own copy of the package")
    }

    private func checkInstalledACP(provider: HarnessProvider) throws {
        let realHome = HarnessStorage.userHome
        let installed = realHome.appendingPathComponent(provider == .fx ? ".local/bin/fx" : ".grok/bin/grok")
        guard FileManager.default.isExecutableFile(atPath: installed.path) else { throw XCTSkip("\(provider.displayName) is not installed") }
        let executable = try provider == .fx
            ? FxExecutableTrust.executable(at: installed.path, home: realHome)
            : GrokExecutableTrust.executable(at: installed.path, home: realHome)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = WorkspaceRepository(rootURL: root.appendingPathComponent("Noodle"))
        let bot = try repository.createAgent(named: "ACP sandbox startup")
        let workspace = repository.directory(for: bot.agent), home = root.appendingPathComponent("Home")
        let temporary = workspace.appendingPathComponent("tmp")
        let account = try RestrictedAgentSandbox.accountDirectory(provider: provider, home: RestrictedHarnessStorage.home(workspace: workspace))
        for directory in [account, temporary] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let policy = try RestrictedAgentSandbox.profile(provider: provider, workspace: workspace, repository: repository.rootURL,
            home: home, executable: executable, application: workspace, temporary: temporary) + "\n(deny network*)"
        var environment = try RestrictedAgentSandbox.environment(provider: provider, home: home, workspace: workspace)
        environment["TMPDIR"] = temporary.path
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        let skillProbe = workspace.appendingPathComponent(".agents/skills/noodle-discovery-probe/SKILL.md")
        let skillTrace = temporary.appendingPathComponent("skill-discovery.log")
        // Satisfy FX's local presence check without real credentials, network,
        // or a model prompt. The kernel denies all network in this fixture.
        if provider == .fx {
            environment["AI_GATEWAY_API_KEY"] = "noodle-sandbox-fixture-not-a-real-key"
            environment["FX_TRACE_LOG"] = skillTrace.path
            environment["FX_TRACE_SCOPES"] = "skills"
            try FileManager.default.createDirectory(at: skillProbe.deletingLastPathComponent(), withIntermediateDirectories: true)
            // An intentional metadata error proves FX actually read this file
            // through its no-follow directory walk during local discovery.
            try Data("---\nname: \"\"\n---\nInvalid name for the discovery test.\n".utf8).write(to: skillProbe)
        }
        let arguments = provider == .fx ? ["acp"] : ["agent", "--no-leader", "stdio"]
        let wire = try ACPWireFixture(executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"), workspace: workspace,
                                     arguments: ["-p", policy, executable.path] + arguments,
                                     environment: environment, requestTimeout: 15)
        defer { wire.stop() }
        let initialized = try wire.request("initialize", FxProtocol.initializeParameters)
        XCTAssertEqual(initialized["protocolVersion"] as? Int, 1)
        if provider == .fx {
            let trace = try String(contentsOf: skillTrace, encoding: .utf8)
            XCTAssertTrue(trace.split(separator: "\n").contains {
                $0.contains("kind=invalid_metadata") && $0.contains("noodle-discovery-probe")
            }, "FX did not read the workspace skill fixture. \(trace)")
        }
    }

    /// Programs are often handed keys in their arguments or environment, which macOS gives out together.
    func testABotCannotReadWhatThePersonsOtherProgramsWereStartedWith() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("sandbox-\(UUID())").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let marker = "marker-\(UUID())", other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sh")
        other.arguments = ["-c", "sleep 60; :", marker]
        try other.run()
        defer { other.terminate() }
        // sysctl(KERN_PROCARGS2) of a process, or of the reader itself.
        let script = #"""
        my ($pid, $marker) = @ARGV; my $size = 1 << 18; my $data = "\0" x $size;
        my $status = syscall(202, pack("iii", 1, 49, $pid eq "self" ? $$ : $pid), 3, $data, pack("Q", $size), 0, 0);
        print $status == 0 && index($data, $marker) >= 0 ? "read" : "refused";
        """#
        func read(_ target: String, profile: String?) throws -> String {
            let reader = Process(), output = Pipe()
            let command = ["/usr/bin/perl", "-e", script, target, marker]
            reader.executableURL = URL(fileURLWithPath: profile == nil ? command[0] : "/usr/bin/sandbox-exec")
            reader.arguments = profile.map { ["-p", $0] + command } ?? Array(command.dropFirst())
            reader.standardOutput = output
            try reader.run()
            let answer = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            reader.waitUntilExit()
            return answer
        }
        let target = String(other.processIdentifier)
        XCTAssertEqual(try read(target, profile: nil), "read", "Without a sandbox it is there to read")
        let restricted = RestrictedAgentSandbox.profile(workspace: workspace, repository: workspace, codexHome: workspace,
            executableDirectory: URL(fileURLWithPath: "/bin"), application: workspace, temporary: workspace)
        for profile in [restricted, AppleAgentSandbox.profile(application: workspace, workspace: workspace)] {
            XCTAssertEqual(try read(target, profile: profile), "refused")
            XCTAssertEqual(try read("self", profile: profile), "read", "A bot still sees its own")
        }
    }

    func testProfileQuotesPathsWithoutOpeningTheParent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sandbox-\(UUID())").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("quote\" (allow default) \\ folder")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let policy = RestrictedAgentSandbox.profile(workspace: workspace, repository: root,
            codexHome: workspace, executableDirectory: URL(fileURLWithPath: "/bin"), application: workspace, temporary: workspace)
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", policy, "/bin/sh", "-c", "set -e; printf ok > \"$1/ok\"; if touch \"$2/denied\"; then exit 10; fi", "probe", workspace.path, root.path]
        process.standardError = errors
        try process.run()
        let details = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, details)
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("ok"), encoding: .utf8), "ok")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("denied").path))
    }

    /// The upload broker reads workspace files with the user's rights, so a
    /// sandboxed bot must not be able to link outside files into its workspace.
    func testOutsideFilesCannotBeHardLinkedIntoTheWorkspace() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sandbox-\(UUID())").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace"), secret = root.appendingPathComponent("secret")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: secret)
        let policy = RestrictedAgentSandbox.profile(workspace: workspace, repository: root,
            codexHome: workspace, executableDirectory: URL(fileURLWithPath: "/bin"), application: workspace, temporary: workspace)
        XCTAssertFalse(policy.contains("file-link"))
        let process = Process(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", policy, "/bin/sh", "-c", "set -e; printf ok > \"$1/ok\"; if ln \"$2\" \"$1/leak\"; then exit 10; fi", "probe", workspace.path, secret.path]
        process.standardError = errors
        try process.run()
        let details = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, details)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("leak").path))
    }
}
