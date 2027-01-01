// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A noodlet's data folder and its secrets where it runs, as its page reaches them: on a Mac its
/// Keychain item, on a server a file only the service reads.
public struct AppletDataStore: NoodletStore {
  public let dataRoot: URL
  public let account: String
  public let secrets: AppletSecrets
  private let personalRoot: URL?
  private let allowsSecrets: Bool
  public var supportsPersonalStore: Bool { personalRoot != nil }

  public init(dataRoot: URL, account: String, secrets: AppletSecrets, personalRoot: URL? = nil,
              allowsSecrets: Bool = true) {
    self.allowsSecrets = allowsSecrets
    self.personalRoot = personalRoot
    self.dataRoot = dataRoot
    self.account = account
    self.secrets = secrets
  }

  public func perform(_ call: NoodletStoreCall) async throws -> NoodletValue {
    try await MainActor.run { try answer(call).value }
  }

  /// Keep the quota check, receipt and atomic replacement in one turn of the dispatcher's actor.
  @MainActor func answer(_ call: NoodletStoreCall, context: AppletStoreContext? = nil,
                         now: Date = Date(), usage: () throws -> Int = { 0 }) throws -> (value: NoodletValue, repeated: Bool) {
    if call.operation == "secret" {
      guard allowsSecrets else { throw AppletError("Secrets are unavailable in a shared stream.") }
      return (try secrets.perform(call.action ?? "", name: call.name, value: call.value, account: account), false)
    }
    let root: URL
    if call.isPersonal {
      guard let personalRoot else { throw AppletError("Personal storage is unavailable.") }
      root = personalRoot
    } else { root = dataRoot }
    if call.operation == "list" || call.operation == "personalList" {
      return (.entries(list(in: root, prefix: call.path ?? "")), false)
    }
    guard let path = call.path else { throw AppletError("A relative data path is required.") }
    let file = try NoodletPath.child(path, in: root)
    let limit = NoodletStoreCall.fileLimit
    if call.operation == "read" || call.operation == "personalRead" {
      guard FileManager.default.fileExists(atPath: file.path) else { return (.null, false) }
      guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= limit else {
        throw AppletError("Data file exceeds 16 MiB.")
      }
      return (.text(try Data(contentsOf: file).base64EncodedString()), false)
    }
    guard call.isWrite else { throw AppletError("Unknown data operation.") }
    // Base64 is a third larger than the bytes it carries.
    guard let encoded = call.data, encoded.utf8.count <= (limit / 3 + 1) * 4, let bytes = Data(base64Encoded: encoded)
    else { throw AppletError("Data must be base64 within 16 MiB.") }
    guard bytes.count <= limit else { throw AppletError("Data must fit in 16 MiB.") }
    let files = FileManager.default
    let existed = files.fileExists(atPath: file.path)
    let old = existed ? try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) : nil
    let delta = bytes.count - (old?.fileSize ?? 0)
    let receipt: Receipt?
    if let id = call.writeID {
      guard let context else { throw AppletError("This host cannot retry writes.") }
      let receipts = dataRoot.deletingLastPathComponent()
        .appendingPathComponent("Receipts/\(context.storeID)/\(call.isPersonal ? "Personal" : "Shared")")
      let record = Receipt(root: receipts, id: id, path: path, bytes: bytes)
      if let value = try record.previous() { return (value, true) }
      receipt = record
    } else { receipt = nil }
    var edited = now
    if let age = call.writeAge {
      guard receipt != nil, age.isFinite, age >= 0 else { throw AppletError("Invalid edit age.") }
      edited = now.addingTimeInterval(-age)
      if let modified = old?.contentModificationDate, modified > edited {
        try receipt?.record(overtaken: true)
        return (.text("overtaken"), false)
      }
    }
    if call.isPersonal {
      let saved = try Self.usage(in: root)
      guard existed || saved.count < 1024 else { throw AppletError("Personal storage holds up to 1,024 entries.") }
      guard saved.bytes + delta <= 64 * 1_048_576 else { throw AppletError("Personal storage must fit in 64 MiB.") }
    }
    if let limit = context?.limit, delta > 0, try usage() + delta > limit {
      throw AppletError("The owner's storage is full. Your change wasn't saved.")
    }
    try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    // The staged file and the destination live on the same volume. A single rename both publishes
    // the value and removes the pending marker. An interrupted save is safe to try again.
    let staged = receipt?.pending ?? root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try bytes.write(to: staged, options: .atomic)
    do {
      try files.setAttributes([.modificationDate: edited], ofItemAtPath: staged.path)
      #if canImport(Darwin)
      try Self.quarantine(staged)
      #endif
      try receipt?.record(overtaken: false)
      guard rename(staged.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    } catch {
      // Never leave a success receipt without its pending marker on failure.
      if let receipt { try receipt.cancel() }
      else { try? files.removeItem(at: staged) }
      throw error
    }
    return (.bool(true), false)
  }

  /// Separate from both visible trees. Bind an ID to its path and exact bytes, excluding the changing age.
  private struct Receipt {
    let url: URL
    let digest: String
    var pending: URL { url.appendingPathExtension("pending") }

    init(root: URL, id: UUID, path: String, bytes: Data) {
      url = root.appendingPathComponent(String(id.uuidString.prefix(2))).appendingPathComponent(id.uuidString)
      digest = NoodletPackage.digest(Data(path.utf8) + [0] + bytes)
    }

    func previous() throws -> NoodletValue? {
      if FileManager.default.fileExists(atPath: pending.path) { try cancel() }
      guard FileManager.default.fileExists(atPath: url.path) else {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return nil
      }
      let saved = try String(contentsOf: url, encoding: .utf8)
      guard saved == digest || saved == "-" + digest else { throw AppletError("This edit ID was already used.") }
      return saved == digest ? .bool(true) : .text("overtaken")
    }

    func cancel() throws {
      if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
      try FileManager.default.removeItem(at: pending)
    }

    func record(overtaken: Bool) throws {
      try ((overtaken ? "-" : "") + digest).write(to: url, atomically: true, encoding: .utf8)
    }
  }

  static func usage(in root: URL) throws -> (count: Int, bytes: Int) {
    let files = FileManager.default
    guard files.fileExists(atPath: root.path) else { return (0, 0) }
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
    var failed = false
    let walk = files.enumerator(at: root, includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in failed = true; return false })
    var count = 0, bytes = 0
    while let file = walk?.nextObject() as? URL {
      let info = try file.resourceValues(forKeys: keys)
      if info.isRegularFile == true && info.isSymbolicLink != true {
        count += 1
        bytes += info.fileSize ?? 0
      }
    }
    guard walk != nil, !failed else { throw AppletError("Storage usage could not be read.") }
    return (count, bytes)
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
    list(in: dataRoot, prefix: prefix)
  }

  private func list(in dataRoot: URL, prefix: String) -> [NoodletEntry] {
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
