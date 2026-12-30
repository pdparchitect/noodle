// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

/// A script a noodlet's page runs while it is recorded: the recording begins with its first line and ends with its
/// last. The page starts it itself, on the first frame, so its waits follow the recording's clock.
@MainActor public struct PageTake {
  private let script: String
  private let evaluate: @MainActor (String) async throws -> String
  public init(script: String, evaluate: @escaping @MainActor (String) async throws -> String) {
    self.script = script
    self.evaluate = evaluate
  }
  public func begin() async throws {
    _ = try await evaluate("return window.__noodletAnimation.take.begin(async () => {\n\(script)\n})")
  }
  /// Whether it has ended. Throws what it threw.
  public func isOver() async throws -> Bool {
    try await evaluate("return window.__noodletAnimation.take.isOver()") == "true"
  }
}
