// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if os(macOS)
import NoodletFormat
import SwiftUI

/// The menus of the noodlet in front, in the menu bar between View and Window.
@MainActor public struct NoodletMenuCommands: Commands {
  private let menus: [NoodletMenu]
  /// The menu bar keeps its items after the noodlet closes, so they must not keep it running.
  private weak var page: NoodletPage?
  public init(_ page: NoodletPage?) {
    menus = page?.menus ?? []
    self.page = page
  }

  // Commands have no ForEach: one place for each menu a noodlet may have, as NoodletMenu.limit says.
  public var body: some Commands {
    if menus.count > 0 { menu(0) }
    if menus.count > 1 { menu(1) }
    if menus.count > 2 { menu(2) }
    if menus.count > 3 { menu(3) }
    if menus.count > 4 { menu(4) }
  }

  private func menu(_ index: Int) -> some Commands {
    CommandMenu(Text(verbatim: menus[index].title)) {
      NoodletMenuEntries(entries: menus[index].items) { [weak page] in page?.choose($0) }
    }
  }
}

extension NoodletPage {
  /// The menu items marked for the Dock as the page has them now, for the noodlet's own app; nil without any.
  public func dockMenu() -> NSMenu? {
    let items = menus.flatMap(\.allItems).filter { $0.dock == true }
    guard !items.isEmpty else { return nil }
    let menu = NSMenu()
    menu.autoenablesItems = false
    for item in items {
      let entry = menu.addItem(withTitle: item.title, action: #selector(chooseInDock), keyEquivalent: "")
      entry.target = self
      entry.representedObject = item.id
      entry.state = item.checked == true ? .on : .off
      entry.isEnabled = item.enabled != false
    }
    return menu
  }
  @objc private func chooseInDock(_ sender: NSMenuItem) {
    if let id = sender.representedObject as? String { choose(id) }
  }
}

/// What is in a menu, or in a submenu of it.
struct NoodletMenuEntries: View {
  let entries: [NoodletMenu.Entry]
  let choose: (String) -> Void

  var body: some View {
    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
      switch entry {
      case .separator: Divider()
      case .item(let item): NoodletMenuItem(item: item) { choose(item.id) }
      case .menu(let menu): Menu { NoodletMenuEntries(entries: menu.items, choose: choose) } label: { Text(verbatim: menu.title) }
      }
    }
  }
}

private struct NoodletMenuItem: View {
  let item: NoodletMenu.Item
  let choose: () -> Void

  var body: some View {
    Group {
      if let checked = item.checked {
        // The page decides whether choosing it changes the tick.
        Toggle(isOn: Binding(get: { checked }, set: { _ in choose() })) { Text(verbatim: item.title) }
      } else {
        Button(action: choose) { Text(verbatim: item.title) }
      }
    }
    .keyboardShortcut(item.key.flatMap(NoodletMenu.Shortcut.init).map(KeyboardShortcut.init))
    .disabled(item.enabled == false)
  }
}

extension KeyboardShortcut {
  init(_ shortcut: NoodletMenu.Shortcut) {
    let key: KeyEquivalent = switch shortcut.key {
    case "left": .leftArrow
    case "right": .rightArrow
    case "up": .upArrow
    case "down": .downArrow
    case "space": .space
    case "return": .return
    case "delete": .delete
    default: KeyEquivalent(Character(shortcut.key))
    }
    var modifiers: EventModifiers = []
    for modifier in shortcut.modifiers {
      switch modifier {
      case .cmd: modifiers.insert(.command)
      case .shift: modifiers.insert(.shift)
      case .option: modifiers.insert(.option)
      case .control: modifiers.insert(.control)
      }
    }
    self.init(key, modifiers: modifiers)
  }
}
#endif
