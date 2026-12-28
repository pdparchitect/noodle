// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// The noodlets a person made apps of, each app known by the fingerprint of its code: such an app
/// is signed on this Mac, so no certificate tells it from another program.
public enum NoodletApps {
  public struct Record: Codable, Equatable, Sendable {
    public var fingerprint: String
    /// What the app was made from, to tell when it is out of date.
    public var source: String
    public init(fingerprint: String, source: String) {
      self.fingerprint = fingerprint
      self.source = source
    }
  }

  public static func records(in root: URL) -> [UUID: Record] {
    let saved = (try? JSONDecoder().decode([String: Record].self, from: Data(contentsOf: file(in: root)))) ?? [:]
    return Dictionary(uniqueKeysWithValues: saved.compactMap { id, record in UUID(uuidString: id).map { ($0, record) } })
  }
  public static func save(_ records: [UUID: Record], in root: URL) throws {
    let named = Dictionary(uniqueKeysWithValues: records.map { ($0.key.uuidString, $0.value) })
    try JSONEncoder().encode(named).write(to: file(in: root), options: .atomic)
  }
  /// The noodlet of each app, by the app's fingerprint.
  public static func made(in root: URL) -> [String: UUID] {
    Dictionary(records(in: root).map { ($0.value.fingerprint, $0.key) }, uniquingKeysWith: { $1 })
  }
  private static func file(in root: URL) -> URL { root.appendingPathComponent("NoodletApps.json") }
}
