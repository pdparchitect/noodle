// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import Foundation

/// Sessions a bot opened and then left running unused. Each is reported once per idle stretch
/// to the app the bot works through, so the bot can be asked to close it. Sessions a person
/// opens are never reported.
public struct AppletIdleWatch {
  public static let running: TimeInterval = 30 * 60, unused: TimeInterval = 15 * 60
  public struct Running {
    public var name: String
    public var watched: Bool
    public init(name: String, watched: Bool) {
      self.name = name
      self.watched = watched
    }
  }
  private struct Use { var caller: String; var agentID: UUID; var started: Date; var used: Date; var reported = false }
  private var uses: [UUID: Use] = [:]

  public init() {}

  public mutating func started(_ session: UUID, caller: String, agentID: UUID, at date: Date) {
    uses[session] = Use(caller: caller, agentID: agentID, started: date, used: date)
  }
  /// Use by anyone counts, and starts a new stretch.
  public mutating func used(_ session: UUID, at date: Date) {
    uses[session]?.used = date
    uses[session]?.reported = false
  }
  /// `running` is nil for a session that is not running; seen so, it is forgotten.
  public mutating func due(for caller: String, at now: Date, running: (UUID) -> Running?) -> [AppletIdleNotice] {
    var due: [AppletIdleNotice] = []
    for (session, use) in uses.sorted(by: { $0.value.started < $1.value.started }) {
      guard let state = running(session) else { uses[session] = nil; continue }
      if state.watched { used(session, at: now); continue }
      guard use.caller == caller, !use.reported, now.timeIntervalSince(use.started) >= Self.running,
        now.timeIntervalSince(use.used) >= Self.unused else { continue }
      uses[session]?.reported = true
      let minutes = { (since: Date) in Int(now.timeIntervalSince(since) / 60) }
      due.append(AppletIdleNotice(sessionID: session, agentID: use.agentID, note: "The \(AppletFormat.noun) \(state.name) (session \(session.uuidString)) has been running for \(minutes(use.started)) minutes and nothing has used it for \(minutes(use.used)). If you no longer need it, close it; its data stays."))
    }
    return due
  }
}
