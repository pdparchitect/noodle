// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let executable = CommandLine.arguments[2]
func git(_ arguments: String...) -> String? {
    guard !executable.isEmpty else { return nil }
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = ["--no-optional-locks", "-C", root.path] + arguments
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
}

let ciCommit = CommandLine.arguments[3]
let commit = git("rev-parse", "HEAD") ?? (ciCommit.isEmpty ? "unknown" : ciCommit)
let changes = git("status", "--porcelain").map { $0.isEmpty ? "clean" : "modified" } ?? "unknown"
let date = ISO8601DateFormatter().string(from: Date()).prefix(10)
var stamp = """
enum Stamp {
    static let ci = \(!ciCommit.isEmpty)
    static let commit = \(String(reflecting: commit))
    static let changes = \(String(reflecting: changes))
    static let date = "\(date)"
"""
for (key, directory) in [("noodle", ""), ("server", "Server"), ("terminal", "Terminal"), ("computer", "Computer"),
                         ("browser", "Browser")] {
    let file = root.appendingPathComponent(directory).appendingPathComponent("VERSION")
    let version = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
    stamp += "\n    static let \(key) = \(String(reflecting: version))"
}
stamp += "\n}\n"
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
let output = destination.appendingPathComponent("Stamp.swift")
if (try? String(contentsOf: output, encoding: .utf8)) != stamp {
    try stamp.write(to: output, atomically: true, encoding: .utf8)
}
