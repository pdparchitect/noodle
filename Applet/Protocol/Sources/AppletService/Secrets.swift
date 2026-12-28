// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// Where a host keeps each noodlet's secrets: the Mac's Keychain, or a server's own file.
public protocol AppletSecretStorage: Sendable {
  func load(_ account: String) throws -> [String: String]
  func save(_ values: [String: String], account: String) throws
  func accounts() throws -> [String]
}

/// The secrets API noodlets reach through the bridge.
public struct AppletSecrets: Sendable {
  public let storage: any AppletSecretStorage

  public init(storage: any AppletSecretStorage) { self.storage = storage }

  /// Test runs keep their own secrets, like their own data.
  public static func account(_ package: NoodletPackage, dataRoot: URL) -> String {
    "\(package.key).\(dataRoot.lastPathComponent == "Testing" ? "test" : "user")"
  }
  /// `action` is get, set, delete or names.
  public func perform(_ action: String, name: String?, value: String?, account: String) throws -> NoodletValue {
    var values = try storage.load(account)
    if action == "names" { return .names(values.keys.sorted()) }
    guard let name, !name.isEmpty, name.utf8.count <= 128 else {
      throw AppletError("A secret needs a name of 1–128 bytes.")
    }
    switch action {
    case "get": return values[name].map(NoodletValue.text) ?? .null
    case "set":
      guard let value, value.utf8.count <= 16384 else { throw AppletError("A secret must fit in 16 KiB.") }
      guard values[name] != nil || values.count < 64 else { throw AppletError("A noodlet may keep 64 secrets.") }
      values[name] = value
    case "delete": values[name] = nil
    default: throw AppletError("Unknown secrets operation.")
    }
    try storage.save(values, account: account)
    return .bool(true)
  }
  /// Every noodlet's secret names, by account, for Settings. Values are never listed.
  public func names() -> [String: [String]] {
    var names: [String: [String]] = [:]
    for account in (try? storage.accounts()) ?? [] {
      let keys = ((try? storage.load(account)) ?? [:]).keys.sorted()
      if !keys.isEmpty { names[account] = keys }
    }
    return names
  }
}
