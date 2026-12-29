// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A noodlet's data folder and its secrets where it runs, as its page reaches them: on a Mac its
/// Keychain item, on a server a file only the service reads.
public struct AppletDataStore: NoodletStore {
  public let dataRoot: URL
  public let account: String
  public let secrets: AppletSecrets

  public init(dataRoot: URL, account: String, secrets: AppletSecrets) {
    self.dataRoot = dataRoot
    self.account = account
    self.secrets = secrets
  }

  public func perform(_ call: NoodletStoreCall) async throws -> NoodletValue {
    if call.operation == "secret" {
      return try secrets.perform(call.action ?? "", name: call.name, value: call.value, account: account)
    }
    if call.operation == "list" { return .entries(list(prefix: call.path ?? "")) }
    guard let path = call.path else { throw AppletError("A relative data path is required.") }
    let file = try NoodletPath.child(path, in: dataRoot)
    let limit = NoodletStoreCall.fileLimit
    if call.operation == "read" {
      guard FileManager.default.fileExists(atPath: file.path) else { return .null }
      guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= limit else {
        throw AppletError("Data file exceeds 16 MiB.")
      }
      return .text(try Data(contentsOf: file).base64EncodedString())
    }
    guard call.operation == "write" else { throw AppletError("Unknown data operation.") }
    // Base64 is a third larger than the bytes it carries.
    guard let encoded = call.data, encoded.utf8.count <= (limit / 3 + 1) * 4, let bytes = Data(base64Encoded: encoded)
    else { throw AppletError("Data must be base64 within 16 MiB.") }
    guard bytes.count <= limit else { throw AppletError("Data must fit in 16 MiB.") }
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try bytes.write(to: file, options: .atomic)
    #if canImport(Darwin)
    try Self.quarantine(file)
    #endif
    return .bool(true)
  }

  #if canImport(Darwin)
  /// Marks what a page saved as downloaded, so macOS checks it before it opens: Finder can show it to the person.
  /// The App Sandbox has already marked it, and refuses a second mark.
  private static func quarantine(_ file: URL) throws {
    let name = "com.apple.quarantine"
    guard getxattr(file.path, name, nil, 0, 0, XATTR_NOFOLLOW) <= 0 else { return }
    let mark = Array("0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));Noodle Applet;".utf8)
    guard setxattr(file.path, name, mark, mark.count, 0, XATTR_NOFOLLOW) == 0 else {
      throw AppletError("The file was saved, but macOS could not mark it as downloaded.")
    }
  }
  #endif

  /// The regular files in the data folder whose path starts with `prefix`, sorted by path.
  /// Links are skipped and never followed.
  public func list(prefix: String) -> [NoodletEntry] {
    let root = dataRoot.standardizedFileURL
    let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
    let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
    guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
    let dates = ISO8601DateFormatter()
    var entries: [NoodletEntry] = []
    while let file = walk.nextObject() as? URL {
      guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true,
        values.isRegularFile == true
      else { continue }
      let full = file.standardizedFileURL.path
      guard full.hasPrefix(base) else { continue }
      let path = String(full.dropFirst(base.count))
      guard path.hasPrefix(prefix) else { continue }
      entries.append(NoodletEntry(
        path: path, size: values.fileSize ?? 0,
        modified: dates.string(from: values.contentModificationDate ?? .distantPast)))
    }
    return entries.sorted { $0.path < $1.path }
  }
}
