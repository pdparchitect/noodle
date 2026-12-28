// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation
import NoodleCore
import ProductIdentity

public enum OpenCodeSetupProvider {
    public static let installationGuide = HarnessInstallationGuide(command: "curl -fsSL https://opencode.ai/v2/install | bash",
        instructions: "Run OpenCode’s official v2 installer in Terminal, then return here, choose Check Again and sign in. \(ProductIdentity.current.name) keeps its own sign-in, separate from the one opencode uses in Terminal.",
        documentationURL: URL(string: "https://opencode.ai/v2/docs")!)

    /// A copy Noodle installed is not on the shell's PATH, so name it in full;
    /// Terminal can run it from there. `environment` points it at a profile.
    static func command(for installation: HarnessInstallation, environment: [String: String] = [:]) -> String {
        let standard = HarnessStorage.userHome.appendingPathComponent(".opencode/bin/opencode").path
        let command = installation.executablePath.map { $0 == standard ? "opencode" : "'\($0)'" } ?? "opencode"
        return environment.sorted { $0.key < $1.key }.map { "\($0.key)='\($0.value)' " }.joined() + command
    }
}

@MainActor
public enum OpenCodeHostProbe {
    static func load() async throws -> OpenCodeInspectionResult {
        try await AgentHostRequest().load(timeout: .seconds(90), noReply: "OpenCode returned no account information.",
            timedOut: "OpenCode inspection timed out.") { $0.inspectOpenCode(reply: $1) }
    }
}

/// Signs an OpenCode login in here rather than in Terminal: the Agent Host runs OpenCode's own server for the
/// login, and this app lists its providers and signs in through it, with a key or in the browser.
@MainActor @Observable
public final class OpenCodeSignInFlow {
    public enum Phase: Equatable {
        case loading
        case choosing
        case working
        case waiting(OpenCodeSignInAttempt)
        case signedIn
        /// The server did not start, as with an OpenCode too old to have one; Terminal still signs in.
        case unavailable(String)
    }

    public private(set) var phase: Phase = .loading
    public private(set) var integrations: [OpenCodeIntegration] = []
    public private(set) var error: String?
    @ObservationIgnored private let start: @MainActor () async throws -> (OpenCodeSignInServer, stop: @MainActor () -> Void)
    @ObservationIgnored private let transport: any RemoteTransport
    @ObservationIgnored private var signIn: OpenCodeSignIn?
    @ObservationIgnored private var stop: (@MainActor () -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var attempt: (integration: String, attempt: OpenCodeSignInAttempt)?

    /// `start` runs the server and gives a way to end it; by default the Agent Host runs it for the profile.
    public init(profile: UUID, executablePath: String, transport: any RemoteTransport = URLSessionRemoteTransport(),
                start: (@MainActor () async throws -> (OpenCodeSignInServer, stop: @MainActor () -> Void))? = nil) {
        self.transport = transport
        self.start = start ?? {
            let connection = try ExtendedAgentConnection()
            do {
                let data: Data = try await withCheckedThrowingContinuation { continuation in
                    connection.startOpenCodeSignIn(profile: profile, executablePath: executablePath) { data, error in
                        if let data { continuation.resume(returning: data) }
                        else { continuation.resume(throwing: HarnessSetupError(error ?? "OpenCode could not start its sign-in.")) }
                    }
                }
                let server = try JSONDecoder().decode(OpenCodeSignInServer.self, from: data)
                return (server, { connection.stopOpenCodeSignIn(); connection.invalidate() })
            } catch {
                connection.invalidate()
                throw error
            }
        }
    }

    public func load() {
        guard phase == .loading, task == nil else { return }
        task = Task {
            defer { task = nil }
            do {
                let (server, stop) = try await start()
                guard !Task.isCancelled else { return stop() }
                self.stop = stop
                let signIn = OpenCodeSignIn(server: server, transport: transport)
                self.signIn = signIn
                integrations = try await signIn.integrations()
                phase = .choosing
            } catch is CancellationError {
            } catch { phase = .unavailable(error.localizedDescription) }
        }
    }

    /// Saves a key, or opens the provider's page in the browser and waits for the sign-in to come back.
    public func connect(_ integration: OpenCodeIntegration, method: OpenCodeSignInMethod, key: String,
                        answers: [String: OpenCodeFormValue], open: @escaping @MainActor (URL) -> Void) {
        guard let signIn, phase == .choosing else { return }
        let answer = OpenCodeFormField.answer(method.form, answers: answers)
        error = nil
        phase = .working
        task = Task {
            defer { task = nil }
            do {
                if method.type == "key" {
                    try await signIn.connect(integration.id, key: key.trimmingCharacters(in: .whitespacesAndNewlines), answers: answer)
                } else if let id = method.id {
                    let attempt = try await signIn.begin(integration.id, method: id, answers: answer)
                    self.attempt = (integration.id, attempt)
                    phase = .waiting(attempt)
                    open(attempt.url)
                    try await signIn.wait(integration.id, attempt: attempt)
                    self.attempt = nil
                }
                phase = .signedIn
            } catch is CancellationError {
            } catch {
                self.attempt = nil
                self.error = error.localizedDescription
                phase = .choosing
            }
        }
    }

    /// The code the provider's page showed, for a sign-in that does not return here by itself.
    public func submit(code: String) {
        guard let signIn, let (integration, attempt) = attempt else { return }
        error = nil
        Task {
            do { try await signIn.complete(integration, attempt: attempt, code: code.trimmingCharacters(in: .whitespacesAndNewlines)) }
            catch { self.error = error.localizedDescription }
        }
    }

    /// Back to the providers from a browser sign-in nobody finished.
    public func back() {
        guard case .waiting = phase else { return }
        cancelAttempt()
        task?.cancel()
        task = nil
        phase = .choosing
    }

    /// Ends whatever is in progress, and the server with it.
    public func close() {
        cancelAttempt()
        task?.cancel()
        task = nil
        stop?()
        stop = nil
        signIn = nil
    }

    private func cancelAttempt() {
        guard let signIn, let (integration, attempt) = attempt else { return }
        self.attempt = nil
        Task { await signIn.cancel(integration, attempt: attempt) }
    }
}
