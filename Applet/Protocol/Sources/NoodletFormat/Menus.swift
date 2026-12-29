// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation

/// A menu a noodlet adds to the Mac's menu bar while it is in front. The page does what its items say.
public struct NoodletMenu: Codable, Sendable, Equatable {
  public var title: String
  public var items: [Entry]

  /// An item, a submenu, which is an item with items of its own, or "-" for a line between items.
  public enum Entry: Codable, Sendable, Equatable {
    case item(Item), menu(NoodletMenu), separator
    private enum Key: CodingKey { case items }
    public init(from decoder: Decoder) throws {
      if let text = try? decoder.singleValueContainer().decode(String.self) {
        guard text == "-" else { throw AppletError("Unknown menu item \(text.prefix(40)). Use an object with id and title, or \"-\" for a line.") }
        self = .separator
      } else if try decoder.container(keyedBy: Key.self).contains(.items) {
        self = .menu(try NoodletMenu(from: decoder))
      } else {
        self = .item(try Item(from: decoder))
      }
    }
    public func encode(to encoder: Encoder) throws {
      switch self {
      case .item(let item): try item.encode(to: encoder)
      case .menu(let menu): try menu.encode(to: encoder)
      case .separator:
        var value = encoder.singleValueContainer()
        try value.encode("-")
      }
    }
  }

  public struct Item: Codable, Sendable, Equatable {
    /// What the page is told when it is chosen.
    public var id: String
    public var title: String
    /// Its shortcut, such as cmd+shift+p.
    public var key: String?
    /// Whether it has a tick; none is an item that never has one.
    public var checked: Bool?
    public var enabled: Bool?
    /// Whether the Dock menu of the noodlet's own app shows it too.
    public var dock: Bool?
  }

  public struct Shortcut: Hashable, Sendable {
    public enum Modifier: String, Sendable, CaseIterable { case cmd, shift, option, control }
    public static let named = ["left", "right", "up", "down", "space", "return", "delete"]
    /// One character, or one of `named`.
    public let key: String
    public let modifiers: Set<Modifier>

    /// Nil unless `text` is modifiers with cmd among them, then one key, joined by +.
    public init?(_ text: String) {
      var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
      guard let key = parts.popLast(), Self.named.contains(key) || Self.isCharacter(key) else { return nil }
      let modifiers = parts.compactMap(Modifier.init)
      guard modifiers.count == parts.count, Set(modifiers).count == parts.count, modifiers.contains(.cmd) else { return nil }
      self.key = key
      self.modifiers = Set(modifiers)
    }
    private static func isCharacter(_ key: String) -> Bool {
      key.count == 1 && key.allSatisfy { $0.isASCII && !$0.isWhitespace && $0.asciiValue.map { $0 > 32 && $0 < 127 } == true }
    }
  }

  /// Shortcuts that keep meaning what they mean in every app, or that Applet's own menus have.
  private static let reserved = Set([
    "cmd+q", "cmd+w", "cmd+option+w", "cmd+h", "cmd+option+h", "cmd+m", "cmd+option+m", "cmd+control+m", "cmd+,",
    "cmd+c", "cmd+v", "cmd+x", "cmd+a", "cmd+z", "cmd+shift+z", "cmd+option+shift+v", "cmd+control+f", "cmd+control+q",
    "cmd+o", "cmd+1", "cmd+2", "cmd+space", "cmd+option+space", "cmd+control+space", "cmd+`", "cmd+shift+`",
    "cmd+shift+q", "cmd+shift+3", "cmd+shift+4", "cmd+shift+5", "cmd+shift+/", "cmd+shift+?", "cmd+?",
  ].compactMap(Shortcut.init))
  private static let standardTitles: Set = ["file", "edit", "view", "spaces", "window", "help"]
  public static let limit = 5
  private static let itemLimit = 30

  private static let untitled = "A menu needs a title of 1–60 characters on one line."

  private static func isTitle(_ text: String) -> Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= 60 && !text.contains(where: \.isNewline)
  }

  static func validate(_ menus: [NoodletMenu]) throws {
    guard menus.count <= limit else { throw AppletError("Use at most \(limit) menus.") }
    var titles = Set<String>(), ids = Set<String>(), shortcuts: [Shortcut: String] = [:]
    func check(_ menu: NoodletMenu, isSubmenu: Bool) throws {
      let items = menu.items.filter { $0 != .separator }
      guard !items.isEmpty, menu.items.count <= itemLimit else { throw AppletError("Menu \(menu.title) needs 1–\(itemLimit) items.") }
      for entry in items {
        if case .menu(let submenu) = entry {
          guard !isSubmenu else { throw AppletError("Menu \(menu.title) is a submenu, so \(submenu.title) cannot be one inside it.") }
          guard isTitle(submenu.title) else { throw AppletError(untitled) }
          try check(submenu, isSubmenu: true)
        }
        guard case .item(let item) = entry else { continue }
        guard !item.id.isEmpty, item.id.count <= 60, item.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) })
        else { throw AppletError("Menu item id \(item.id.prefix(40)) must be 1–60 letters, digits, -, _ or .") }
        guard ids.insert(item.id).inserted else { throw AppletError("Two menu items have the id \(item.id).") }
        guard isTitle(item.title) else { throw AppletError("Menu item \(item.id) needs a title of 1–60 characters on one line.") }
        guard let key = item.key else { continue }
        guard let shortcut = Shortcut(key) else {
          throw AppletError("Menu item \(item.id) has an unknown key \(key.prefix(40)). Use cmd, with shift, option or control, and one key, such as cmd+shift+p.")
        }
        guard !reserved.contains(shortcut) else { throw AppletError("Menu item \(item.id) cannot use \(key), which the Mac or Applet uses. Choose another.") }
        if let other = shortcuts.updateValue(item.id, forKey: shortcut) { throw AppletError("Menu items \(other) and \(item.id) share the key \(key).") }
      }
    }
    for menu in menus {
      guard isTitle(menu.title) else { throw AppletError(untitled) }
      let title = menu.title.lowercased()
      guard !standardTitles.contains(title) else { throw AppletError("The Mac already has a menu called \(menu.title). Give yours another title.") }
      guard titles.insert(title).inserted else { throw AppletError("Two menus are called \(menu.title).") }
      try check(menu, isSubmenu: false)
    }
  }

  /// Its items and those of its submenus, in the order they are shown.
  public var allItems: [Item] {
    items.flatMap { entry -> [Item] in
      switch entry {
      case .item(let item): [item]
      case .menu(let menu): menu.allItems
      case .separator: []
      }
    }
  }

  /// Whether it has the item called `id`, in a submenu or not, which `change` then changes.
  fileprivate mutating func update(_ id: String, _ change: (inout Item) -> Void) -> Bool {
    for index in items.indices {
      switch items[index] {
      case .item(var item) where item.id == id:
        change(&item)
        items[index] = .item(item)
        return true
      case .menu(var menu) where menu.update(id, change):
        items[index] = .menu(menu)
        return true
      default: continue
      }
    }
    return false
  }
}

extension [NoodletMenu] {
  /// Changes the title, tick or availability of the item called `id`, leaving what is nil.
  public mutating func set(_ id: String, title: String?, checked: Bool?, enabled: Bool?) throws {
    var changed = self
    for index in changed.indices {
      let found = changed[index].update(id) { item in
        if let title { item.title = title }
        if let checked { item.checked = checked }
        if let enabled { item.enabled = enabled }
      }
      guard found else { continue }
      try NoodletMenu.validate(changed)
      self = changed
      return
    }
    throw AppletError("No menu item has the id \(id.prefix(40)).")
  }
}
