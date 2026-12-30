// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import Foundation
import NoodleSettingsUI
import SwiftUI

/// The GitHub account noodlets are published to. The person approves a code on GitHub, then installs Noodle's GitHub
/// app on their account, which decides the repos it may use. Its token stays in the Keychain: no noodlet or bot sees it.
@MainActor final class GitHubAccount: ObservableObject {
  enum Step: Equatable { case asking, code(String), install, failed(String) }
  /// A request answered with its content and status.
  typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)
  typealias Pause = @Sendable (Int) async throws -> Void

  static let shared = GitHubAccount(storage: AppletKeychain(service: AppletBuildIdentity.current.providerID + ".publishing"))
  /// Public: the sign-in by code needs no secret.
  static let clientID = "Iv23lileAdPVLXinjZFq"
  static let codePage = URL(string: "https://github.com/login/device")!
  static let installPage = URL(string: "https://github.com/apps/noodle-applet/installations/new")!

  /// The connected account; nil when none is.
  @Published private(set) var login: String?
  /// Where connecting has got to; nil when it is not under way.
  @Published private(set) var step: Step?
  /// Finding the account connected before; nil once `login` is known.
  @Published private(set) var reading: Task<Void, Never>?
  private(set) var connecting: Task<Void, Never>?
  private var renewing: Task<String, Error>?
  private let storage: AppletSecretStorage
  private let send: Send
  private let pause: Pause

  init(storage: AppletSecretStorage, send: @escaping Send = GitHubAccount.web,
       pause: @escaping Pause = { try await Task.sleep(for: .seconds($0)) }) {
    self.storage = storage
    self.send = send
    self.pause = pause
    // macOS may take its time to open the Keychain, or ask the person first, so nothing waits for it.
    reading = Task {
      login = await Task.detached { (try? storage.load("github"))?["login"] }.value
      reading = nil
    }
  }

  func connect() {
    cancel()
    step = .asking
    connecting = Task {
      do {
        let kept = try await signIn()
        try Task.checkCancellation()
        try storage.save(kept, account: "github")
        login = kept["login"]
        step = nil
      } catch {
        // Cancelled, it is closed already, and may have been started again.
        if !Task.isCancelled { step = .failed(error.localizedDescription) }
      }
    }
  }

  func cancel() {
    connecting?.cancel()
    connecting = nil
    step = nil
  }

  func disconnect() {
    do {
      try storage.save([:], account: "github")
      login = nil
    } catch { step = .failed(error.localizedDescription) }
  }

  /// Asks GitHub's API as the account, and gives its answer with the status.
  func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> ([String: Any], Int) {
    var request = api(path, token: try await token())
    request.httpMethod = method
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (data, status) = try await send(request)
    guard status != 401 else { throw Self.signedOut }
    return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:], status)
  }

  private static let signedOut = AppletError("GitHub no longer accepts this sign-in. Disconnect GitHub in Settings and connect it again.")

  /// The token, renewed first when it is about to run out. A renewal spends the old one, so there is only ever one.
  private func token() async throws -> String {
    if let renewing { return try await renewing.value }
    let kept = try storage.load("github")
    guard let token = kept["token"], let refresh = kept["refresh"] else { throw Self.signedOut }
    if Date(timeIntervalSince1970: Double(kept["expires"] ?? "") ?? 0) > Date().addingTimeInterval(300) { return token }
    let task = Task {
      let answer = try await answer(form("https://github.com/login/oauth/access_token", ["grant_type": "refresh_token", "refresh_token": refresh]))
      guard answer["error"] == nil else { throw Self.signedOut }
      guard let token = answer["access_token"] as? String, let next = answer["refresh_token"] as? String,
            let expires = answer["expires_in"] as? Double else { throw Self.unclear }
      try storage.save(["login": kept["login"] ?? "", "token": token, "refresh": next,
                        "expires": String(Date().addingTimeInterval(expires).timeIntervalSince1970)], account: "github")
      return token
    }
    renewing = task
    defer { renewing = nil }
    return try await task.value
  }

  /// What is kept of the account, once it is approved and the app is installed on it.
  private func signIn() async throws -> [String: String] {
    let start = try await answer(form("https://github.com/login/device/code", [:]))
    guard let device = start["device_code"] as? String, let code = start["user_code"] as? String,
          let lifetime = start["expires_in"] as? Double else { throw Self.unclear }
    try Task.checkCancellation()
    step = .code(code)
    let end = Date().addingTimeInterval(lifetime)
    var interval = max(1, start["interval"] as? Int ?? 5)
    var granted: [String: Any]?
    while granted == nil {
      try await pause(interval)
      guard Date() < end else { throw AppletError("The code ran out. Try again.") }
      guard let answer = try await patiently({ try await self.answer(self.form("https://github.com/login/oauth/access_token", [
        "device_code": device, "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
      ])) }) else { continue }
      switch answer["error"] as? String {
      case nil: granted = answer
      case "authorization_pending": break
      case "slow_down": interval += 5
      case "expired_token": throw AppletError("The code ran out. Try again.")
      case "access_denied": throw AppletError("You didn’t allow it on GitHub.")
      default: throw Self.unclear
      }
    }
    guard let granted, let token = granted["access_token"] as? String, let refresh = granted["refresh_token"] as? String,
          let expires = granted["expires_in"] as? Double,
          let login = try await answer(api("/user", token: token))["login"] as? String else { throw Self.unclear }
    while true {
      let found = try await patiently { try await self.answer(self.api("/user/installations?per_page=100", token: token)) }
      let accounts = (found?["installations"] as? [[String: Any]] ?? []).compactMap { ($0["account"] as? [String: Any])?["login"] as? String }
      // One on an organisation they belong to is not theirs to publish with.
      if accounts.contains(where: { $0.caseInsensitiveCompare(login) == .orderedSame }) { break }
      try Task.checkCancellation()
      if step != .install { step = .install }
      try await pause(3)
    }
    return ["login": login, "token": token, "refresh": refresh,
            "expires": String(Date().addingTimeInterval(expires).timeIntervalSince1970)]
  }

  private static let unclear = AppletError("GitHub couldn’t answer. Try again later.")

  /// nil when the connection drops, which waiting for the person outlasts.
  private func patiently(_ ask: () async throws -> [String: Any]) async throws -> [String: Any]? {
    do { return try await ask() } catch let error as URLError where error.code != .cancelled { return nil }
  }
  private func answer(_ request: URLRequest) async throws -> [String: Any] {
    let (data, status) = try await send(request)
    guard status == 200, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Self.unclear }
    return object
  }
  private func form(_ url: String, _ fields: [String: String]) throws -> URLRequest {
    var request = URLRequest(url: URL(string: url)!)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: fields.merging(["client_id": Self.clientID]) { $1 })
    return request
  }
  private func api(_ path: String, token: String) -> URLRequest {
    var request = URLRequest(url: URL(string: "https://api.github.com" + path)!)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    return request
  }

  nonisolated static let web: Send = { [session = URLSession(configuration: .ephemeral)] request in
    let (data, response) = try await session.data(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
}

/// The platforms noodlets can be published to, and the account connected to each.
struct AppletPublishingSettingsView: View {
  @ObservedObject var github: GitHubAccount
  @AppStorage(NoodletPost.key) private var suggestsPost = true

  var body: some View {
    SettingsListPanel(empty: "", isEmpty: false) {
      SettingsListRow(title: "GitHub", detail: github.login ?? (github.reading == nil ? "Not connected" : "Loading…")) {
        if github.reading != nil {
          EmptyView()
        } else if github.login == nil {
          Button("Connect…") { github.connect() }
        } else {
          Button("Disconnect") { github.disconnect() }
        }
      }
      SettingsListRow(title: "Draft a Post on X", detail: "After publishing a noodlet", divider: false) {
        Toggle("Draft a Post on X", isOn: $suggestsPost).labelsHidden().toggleStyle(.switch)
      }
    }
    .sheet(isPresented: Binding(get: { github.step != nil }, set: { if !$0 { github.cancel() } })) {
      GitHubConnectSheet(github: github)
    }
  }
}

/// Takes the person through GitHub's two pages: the code, then installing the app.
struct GitHubConnectSheet: View {
  @ObservedObject var github: GitHubAccount

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      switch github.step {
      case .code(let code):
        heading("Connect GitHub", "Enter this code on GitHub.")
        Text(code).font(.system(size: 32, weight: .semibold, design: .monospaced)).kerning(3).textSelection(.enabled)
          .frame(maxWidth: .infinity).padding(.vertical, 18).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
        waiting
      case .install:
        heading("Install Noodle Applet on GitHub",
                "Choose your own account, then Only select repositories. GitHub adds the repos Applet creates by itself.")
        waiting
      case .failed(let problem):
        heading("Couldn’t Connect GitHub", problem)
      default:
        heading("Connect GitHub", "Asking GitHub for a code…")
      }
      HStack {
        Spacer()
        Button("Cancel") { github.cancel() }.keyboardShortcut(.cancelAction)
        switch github.step {
        case .code(let code):
          Button("Copy Code and Open GitHub") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            NSWorkspace.shared.open(GitHubAccount.codePage)
          }.keyboardShortcut(.defaultAction)
        case .install:
          Button("Open GitHub") { NSWorkspace.shared.open(GitHubAccount.installPage) }.keyboardShortcut(.defaultAction)
        case .failed:
          Button("Try Again") { github.connect() }.keyboardShortcut(.defaultAction)
        default: EmptyView()
        }
      }
    }
    .padding(20)
    .frame(width: 440)
    .noodleSheetSizing()
  }

  private func heading(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.headline)
      Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
  private var waiting: some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      Text("Waiting for GitHub…").foregroundStyle(.secondary)
    }
  }
}
