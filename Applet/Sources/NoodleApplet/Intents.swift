// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppIntents
import AppletCore
import Foundation

/// A noodlet, for Shortcuts, Siri and Spotlight, under the same ID as its link.
struct NoodletEntity: AppEntity {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(
    name: "Noodlet", numericFormat: "\(placeholder: .int) noodlets")
  static let defaultQuery = NoodletQuery()

  let id: String
  let name: String
  let summary: String?
  let symbol: String

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: summary.map { "\($0)" }, image: .init(systemName: symbol))
  }

  @MainActor init(_ entry: LibraryEntry, in library: AppletLibrary) throws {
    id = try library.linkID(for: entry.package).uuidString
    name = entry.title
    summary = entry.package.manifest.summary
    symbol = entry.package.manifest.symbol ?? "globe"
  }
}

struct NoodletQuery: EntityStringQuery {
  @MainActor func entities(for identifiers: [String]) async throws -> [NoodletEntity] {
    AppletDelegate.current.map { Self.noodlets(in: $0.library, identifiers: identifiers) } ?? []
  }
  @MainActor func suggestedEntities() async throws -> [NoodletEntity] {
    AppletDelegate.current.map { Self.noodlets(in: $0.library) } ?? []
  }
  @MainActor func entities(matching string: String) async throws -> [NoodletEntity] {
    AppletDelegate.current.map { Self.noodlets(in: $0.library, matching: string) } ?? []
  }

  /// Those Spotlight lists too, or whichever have the identifiers: a shortcut keeps working for one hidden since.
  @MainActor static func noodlets(in library: AppletLibrary, identifiers: [String]? = nil, matching string: String = "") -> [NoodletEntity] {
    let term = string.trimmingCharacters(in: .whitespacesAndNewlines)
    return (identifiers == nil ? library.discoverable : library.entries)
      .filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
      .compactMap { try? NoodletEntity($0, in: library) }
      .filter { identifiers?.contains($0.id) ?? true }
  }
}

struct OpenNoodletIntent: OpenIntent {
  static let title: LocalizedStringResource = "Open Noodlet"
  static let description = IntentDescription(
    "Open a noodlet from your library.", searchKeywords: ["Applet", "Mini App", "Game", "Run Noodlet"])

  @Parameter(title: "Noodlet", requestValueDialog: "Which noodlet?")
  var target: NoodletEntity

  static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

  @MainActor func perform() async throws -> some IntentResult {
    guard let id = UUID(uuidString: target.id), let delegate = AppletDelegate.current
    else { throw AppletError("This \(AppletFormat.noun) is no longer available.") }
    try delegate.openNoodlet(id)
    return .result()
  }
}

struct AppletShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: OpenNoodletIntent(),
      phrases: ["Open \(\.$target) in \(.applicationName)", "Open a noodlet in \(.applicationName)"],
      shortTitle: "Open Noodlet", systemImageName: "square.grid.2x2")
  }
}
