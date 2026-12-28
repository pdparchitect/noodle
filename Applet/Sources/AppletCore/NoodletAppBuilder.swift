// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Security

/// What a noodlet's own app is made from.
public struct NoodletAppRequest: Codable, Sendable, Equatable {
  public var noodlet: UUID
  public var title: String
  public var game: Bool
  /// What its manifest declares, the only devices the app may ask for.
  public var permissions: [String]
  /// An icns file.
  public var icon: Data
  public init(noodlet: UUID, title: String, game: Bool, permissions: [String], icon: Data) {
    self.noodlet = noodlet
    self.title = title
    self.game = game
    self.permissions = permissions
    self.icon = icon
  }
}

/// The helper that makes and removes noodlets' own apps. What a sandboxed app writes, macOS will not
/// open, so this runs outside Applet's sandbox and does nothing else.
@objc public protocol NoodletAppMaking {
  /// `request` is an encoded `NoodletAppRequest`. Answers with the app's path and fingerprint, or why not.
  func make(_ request: Data, reply: @escaping @Sendable (_ path: String?, _ fingerprint: String?, _ failure: String?) -> Void)
  func has(_ noodlet: String, reply: @escaping @Sendable (_ made: Bool) -> Void)
  func remove(_ noodlet: String, reply: @escaping @Sendable (_ failure: String?) -> Void)
}

extension Bundle {
  /// Read from the file each time; Bundle keeps the first answer for a path.
  public static func infoIdentifier(at app: URL) -> String? {
    NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"] as? String
  }
}

/// Makes a noodlet's own app from the blank one Applet carries: its name, its icon and a sandbox
/// that allows what the noodlet declares, signed on this Mac.
public struct NoodletAppBuilder: Sendable {
  private let blank: URL
  private let applications: URL
  private let home: String
  private let locate: @Sendable (_ identifier: String) -> URL?
  private let discard: @Sendable (URL) throws -> Void

  /// `locate` finds an app the person moved out of `applications`, and `discard` puts one in the Trash.
  public init(blank: URL, applications: URL, home: String, locate: @escaping @Sendable (String) -> URL?,
              discard: @escaping @Sendable (URL) throws -> Void) {
    self.blank = blank
    self.applications = applications
    self.home = home
    self.locate = locate
    self.discard = discard
  }

  public func make(_ request: NoodletAppRequest) throws -> (app: URL, fingerprint: String) {
    let fm = FileManager.default
    var info = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: blank.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any] ?? [:]
    let (identifier, group) = (try identifier(request.noodlet), info["NoodleAppletGroup"] as? String ?? "")
    let name = Self.name(request.title)
    info["CFBundleIdentifier"] = identifier
    info["CFBundleName"] = name
    info["CFBundleDisplayName"] = name
    info["CFBundleIconFile"] = "AppIcon"
    // macOS runs games in Game Mode in full screen.
    info["LSApplicationCategoryType"] = request.game ? "public.app-category.games" : "public.app-category.utilities"
    var entitlements: [String: Any] = [
      "com.apple.security.app-sandbox": true, "com.apple.security.network.client": true,
      "com.apple.security.files.user-selected.read-write": true,
      // Draws the floating window of a video in picture in picture.
      "com.apple.security.temporary-exception.mach-lookup.global-name": ["com.apple.PIPAgent"],
      // The one way out: Applet's own connection, which gives the app its noodlet and nothing else.
      "com.apple.security.temporary-exception.sbpl": ["(allow network-outbound (literal \(Self.quoted("\(home)/Library/Group Containers/\(group)/a.sock"))))"],
    ]
    for (permission, entitlement, usages) in Self.devices where request.permissions.contains(permission) {
      if let entitlement { entitlements[entitlement] = true }
      for (key, text) in usages { info[key] = "\(name) \(text)" }
    }

    try fm.createDirectory(at: applications, withIntermediateDirectories: true)
    let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: applications, create: true)
    defer { try? fm.removeItem(at: work) }
    let app = work.appendingPathComponent("Noodlet.app")
    try fm.copyItem(at: blank, to: app)
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
    let resources = app.appendingPathComponent("Contents/Resources")
    try fm.createDirectory(at: resources, withIntermediateDirectories: true)
    try request.icon.write(to: resources.appendingPathComponent("AppIcon.icns"))
    // Copied from an Applet that was downloaded, the files are marked so too, and macOS opens no
    // marked app that was signed on this Mac.
    for path in [app.path] + (fm.subpaths(atPath: app.path) ?? []).map({ app.path + "/" + $0 }) {
      removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW)
    }
    let policy = work.appendingPathComponent("app.entitlements")
    try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0).write(to: policy)
    try Self.sign(app, entitlements: policy)
    let fingerprint = try Self.fingerprint(of: app)

    let current = find(identifier)
    let destination = place(for: name, replacing: current)
    if let current, current.standardizedFileURL == destination.standardizedFileURL {
      _ = try fm.replaceItemAt(destination, withItemAt: app)
    } else {
      try fm.moveItem(at: app, to: destination)
      if let current { try fm.removeItem(at: current) }
    }
    return (destination, fingerprint)
  }

  public func has(_ noodlet: UUID) -> Bool { (try? identifier(noodlet)).flatMap(find) != nil }

  public func remove(_ noodlet: UUID) throws {
    if let app = find(try identifier(noodlet)) { try discard(app) }
  }

  private func find(_ identifier: String) -> URL? {
    let here = (try? FileManager.default.contentsOfDirectory(at: applications, includingPropertiesForKeys: nil)) ?? []
    return here.first { Bundle.infoIdentifier(at: $0) == identifier } ?? locate(identifier)
  }

  private func identifier(_ noodlet: UUID) throws -> String {
    guard let blank = Bundle.infoIdentifier(at: blank) else { throw AppletError("Noodle Applet is damaged. Install it again.") }
    return blank + "." + noodlet.uuidString.lowercased()
  }

  /// Where the app goes: where it is when its name is still right, or the first free name.
  private func place(for name: String, replacing current: URL?) -> URL {
    let folder = current?.deletingLastPathComponent() ?? applications
    for number in 1... {
      let url = folder.appendingPathComponent(number == 1 ? "\(name).app" : "\(name) \(number).app")
      if url.standardizedFileURL == current?.standardizedFileURL || !FileManager.default.fileExists(atPath: url.path) { return url }
    }
    return folder
  }

  /// A title as a file name inside one folder, which Finder shows as it is.
  static func name(_ title: String) -> String {
    let safe = String(title.map { "/:".contains($0) || $0.isNewline ? "-" : $0 }.prefix(80))
      .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")).union(.controlCharacters))
    return safe.isEmpty ? "Noodlet" : safe
  }

  /// What each permission a manifest declares needs of the app, and what macOS says when it asks.
  private static let devices: [(permission: String, entitlement: String?, usages: [(String, String)])] = [
    ("camera", "com.apple.security.device.camera", [("NSCameraUsageDescription", "can see through the camera when you allow it.")]),
    ("microphone", "com.apple.security.device.audio-input", [("NSMicrophoneUsageDescription", "can listen and record through the microphone when you allow it.")]),
    ("speech-recognition", nil, [("NSSpeechRecognitionUsageDescription", "can turn speech into text when you allow it.")]),
    ("bluetooth", "com.apple.security.device.bluetooth", [("NSBluetoothAlwaysUsageDescription", "can connect to the Bluetooth devices you choose.")]),
    ("local-network", nil, [("NSLocalNetworkUsageDescription", "can reach devices on your network when you allow it.")]),
  ]

  /// A string in the sandbox's own language.
  private static func quoted(_ text: String) -> String {
    "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }

  private static func sign(_ app: URL, entitlements: URL) throws {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    process.arguments = ["--force", "--options", "runtime", "--entitlements", entitlements.path, "--sign", "-", app.path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = output
    try process.run()
    let said = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw AppletError("Could not sign the app. \(String(decoding: said, as: UTF8.self))") }
  }

  /// What macOS and Applet know an app's code by.
  public static func fingerprint(of app: URL) throws -> String {
    var code: SecStaticCode?, details: CFDictionary?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
      SecCodeCopySigningInformation(code, [], &details) == errSecSuccess,
      let unique = (details as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    else { throw AppletError("Could not sign the app.") }
    return unique.map { String(format: "%02x", $0) }.joined()
  }
}
