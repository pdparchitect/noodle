// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import Foundation
import Security

/// One login Keychain item per noodlet. A noodlet reaches only its own, through the bridge.
struct AppletKeychain: AppletSecretStorage {
  var service = AppletBuildIdentity.current.providerID + ".secrets"
  // The data protection Keychain refuses Applet (-34018) without a provisioning
  // profile, which these builds do not have.
  private var base: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
  }
  private func query(_ account: String) -> [String: Any] {
    base.merging([kSecAttrAccount as String: account]) { _, new in new }
  }
  func load(_ account: String) throws -> [String: String] {
    var query = query(account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound { return [:] }
    guard status == errSecSuccess, let data = item as? Data else { throw Self.failure(status) }
    return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
  }
  func save(_ values: [String: String], account: String) throws {
    if values.isEmpty {
      let status = SecItemDelete(query(account) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failure(status) }
      return
    }
    let data = try JSONEncoder().encode(values)
    var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
      var addition = query(account)
      addition[kSecValueData as String] = data
      addition[kSecAttrLabel as String] = "Noodle Applet secrets"
      status = SecItemAdd(addition as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Self.failure(status) }
  }
  func accounts() throws -> [String] {
    let query = base.merging([
      kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll,
    ]) { _, new in new }
    var items: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &items)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess else { throw Self.failure(status) }
    return (items as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
  }
  private static func failure(_ status: OSStatus) -> AppletError {
    AppletError("Keychain could not save or read this secret (OSStatus \(status)).")
  }
}

extension AppletSecrets {
  static let shared = AppletSecrets(storage: AppletKeychain())
}
