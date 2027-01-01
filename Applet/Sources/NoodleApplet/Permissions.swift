// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletCore
import NoodleSettingsUI
import NoodletRuntime

/// Asks once per noodlet for the permissions its manifest declares, then lets
/// macOS ask for Applet as a whole.
@MainActor enum AppletPermissions {
  static let titles = NoodletManifest.permissionTitles
  private static func key(_ package: NoodletPackage) -> String { "permissions.\(package.key)" }

  static let checker = AppPermissionChecker(permissions: [
    .bluetooth, .camera, .microphone, .speechRecognition, .screenRecording, .localNetwork
  ])

  /// A system grant alone never authorizes a noodlet. macOS checks the local network
  /// at connection time and does not expose that decision to Applet.
  static func status(_ package: NoodletPackage, defaults: UserDefaults,
                     read: @MainActor (AppPermission) -> AppPermissionStatus = { AppPermissionChecker.privacyStatus(of: $0) }) -> [String: String]? {
    guard let wanted = package.manifest.permissions, !wanted.isEmpty else { return nil }
    let agreed = Set(defaults.stringArray(forKey: key(package)) ?? [])
    return Dictionary(uniqueKeysWithValues: wanted.map { name in
      guard let permission = AppPermission(rawValue: name) else { return (name, "denied") }
      switch read(permission) {
      case .denied: return (name, "denied")
      case .notRequested: return (name, "not-requested")
      case .allowed, .unknown: return (name, agreed.contains(name) ? "granted" : "not-requested")
      }
    })
  }

  /// What the user has agreed to, by package key.
  static func grants(defaults: UserDefaults) -> [String: [String]] {
    var grants: [String: [String]] = [:]
    for (name, value) in defaults.dictionaryRepresentation() where name.hasPrefix("permissions.") {
      if let permissions = value as? [String], !permissions.isEmpty {
        grants[String(name.dropFirst("permissions.".count))] = permissions
      }
    }
    return grants
  }
  /// What Permissions settings say for each noodlet listed there, by package key: what the user
  /// allowed it, then the sites it embeds, which it shows without asking.
  static func rows(grants: [String: [String]], embeds: [String: [String]]) -> [String: String] {
    var rows: [String: String] = [:]
    for key in Set(grants.keys).union(embeds.keys) {
      let allowed = (grants[key] ?? []).compactMap { titles[$0] }.joined(separator: ", ")
      let sites = embeds[key] ?? []
      let lines = [allowed, sites.isEmpty ? "" : "Embeds " + sites.joined(separator: ", ")].filter { !$0.isEmpty }
      if !lines.isEmpty { rows[key] = lines.joined(separator: "\n") }
    }
    return rows
  }
  static func revoke(packageKey: String, defaults: UserDefaults) {
    defaults.removeObject(forKey: "permissions.\(packageKey)")
  }

  /// Returns why the noodlet may not start, or nil when everything it declares is allowed.
  static func authorize(_ package: NoodletPackage, defaults: UserDefaults) async -> String? {
    let wanted = Set(package.manifest.permissions ?? [])
    guard !wanted.isEmpty else { return nil }
    let key = key(package)
    if !wanted.isSubset(of: Set(defaults.stringArray(forKey: key) ?? [])) {
      let alert = NSAlert()
      alert.messageText = NoodletGrants.question(package.manifest)
      alert.addButton(withTitle: "Allow")
      alert.addButton(withTitle: "Don’t Allow")
      AppletDispatcher.onPermissionFocus { [weak window = alert.window] in
        guard let window, let parent = window.sheetParent else { return }
        NSApp.activate(ignoringOtherApps: true)
        parent.orderFront(nil)
        window.makeKeyAndOrderFront(nil)
      }
      AppletDispatcher.showPermission(alert.messageText) { [weak window = alert.window] allow in
        guard let window, let parent = window.sheetParent, parent.attachedSheet === window else { return false }
        parent.endSheet(window, returnCode: allow ? .alertFirstButtonReturn : .alertSecondButtonReturn)
        return true
      }
      defer { AppletDispatcher.hidePermission() }
      NSApp.activate(ignoringOtherApps: true)
      guard await PlayAlert.ask(alert, permission: true, cancellable: AppletDispatcher.askingForBot),
            !Task.isCancelled else {
        return NoodletGrants.refusal(package.manifest)
      }
      defaults.set(wanted.sorted(), forKey: key)
    }
    return await systemRefusal(for: wanted, checker: checker)
  }

  /// Only reached after the person has agreed to this particular noodlet.
  static func systemRefusal(for wanted: Set<String>, checker: AppPermissionChecker) async -> String? {
    for permission in checker.permissions where wanted.contains(permission.rawValue) {
      guard !Task.isCancelled else { return "Opening cancelled." }
      // Bluetooth asks on the first device request. Local Network asks on first use.
      if permission == .localNetwork { continue }
      var status = await checker.currentStatus(of: permission)
      if status == .notRequested, !Task.isCancelled {
        if permission == .bluetooth { continue }
        AppletDispatcher.showPermission("Noodle Applet needs access to " + permission.name + ".", answer: nil)
        defer { AppletDispatcher.hidePermission() }
        await checker.request(permission)
        status = await checker.currentStatus(of: permission)
      }
      guard status == .allowed else { return refusal(permission) }
    }
    return nil
  }

  static func refusal(_ permission: AppPermission) -> String {
    if permission == .screenRecording {
      return "Allow Noodle Applet in System Settings > Privacy & Security > Screen & System Audio Recording, then quit and reopen Noodle Applet."
    }
    return "\(permission.name) access is off for Noodle Applet in System Settings > Privacy & Security."
  }

  /// The dispatcher returns the failure separately from the session diagnostics.
  /// A refusal of the noodlet itself has no System Settings action.
  static func settingsURL(for failure: String?) -> URL? {
    checker.permissions.first { refusal($0) == failure }?.settingsURL
  }
}
