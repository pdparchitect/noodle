// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import Surface
import SwiftUI
import Virtualization

/// One explicit paste at a time. Check the same view and computer both before reading
/// the clipboard and on the main actor just before handing the text to the running guest.
@MainActor final class DesktopPaste {
    private var busy = false

    func perform(in view: NSView, ready: @escaping () -> Bool,
                 read: () -> String? = { NSPasteboard.general.string(forType: .string) },
                 write: @escaping (String) async throws -> Void) {
        func focused() -> Bool { view.window?.isKeyWindow == true && view.window?.firstResponder === view }
        func report(_ message: String) {
            guard let window = view.window, focused() else { return }
            let alert = NSAlert()
            alert.messageText = "Can’t Paste"
            alert.informativeText = message
            alert.beginSheetModal(for: window)
        }
        guard !busy, focused() else { return }
        guard ready() else { report("Paste is unavailable. Check that the computer and its helper are up to date."); return }
        busy = true
        let text = read() ?? ""
        if let why = SurfacePaste.rejection(for: text) { busy = false; report(why); return }
        Task { @MainActor in
            defer { self.busy = false }
            guard focused(), ready() else { report("The computer is no longer available."); return }
            do { try await write(text) }
            catch { report("Couldn’t paste. Check the focused field and try again.") }
        }
    }
}

public struct VirtualMachineDisplay: NSViewRepresentable {
  let machine: VZVirtualMachine
  var resizes = true
  /// A Linux desktop: its size follows the setting at once, and ⌘C and ⌘V use the Mac clipboard.
  var native: NativeDisplay?
  /// The memberwise initializer, which Swift keeps internal unless written out.
  public init(machine: VZVirtualMachine, resizes: Bool = true, native: NativeDisplay? = nil) {
    self.machine = machine; self.resizes = resizes; self.native = native
  }
  public func makeNSView(context: Context) -> VZVirtualMachineView {
    let view = DesktopMachineView()
    view.virtualMachine = machine
    view.capturesSystemKeys = true
    view.native = native
    updateNSView(view, context: context)
    return view
  }
  public func updateNSView(_ view: VZVirtualMachineView, context: Context) {
    if view.virtualMachine !== machine { view.virtualMachine = machine }
    view.automaticallyReconfiguresDisplay = resizes
    (view as? DesktopMachineView)?.native = native
    let scale = view.window?.backingScaleFactor ?? 2
    native?.apply(resizes: resizes, viewPixels: CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale))
  }
}

/// The view that shows a Linux desktop: VZ's own, or the one for the app's 3D GPU.
@MainActor public protocol DesktopDisplayView: NSView {
  var displayedMachine: VZVirtualMachine? { get }
  var followsWindowSize: Bool { get }
  /// Where ⌘C and ⌘V copy to and paste from.
  var pasteboard: NSPasteboard { get set }
}

/// The desktop's own view, which turns ⌘C and ⌘V, and Copy and Paste in the Edit menu,
/// into copy and paste between the Mac and the guest. The guest sees the Mac clipboard
/// only when someone pastes it.
final class DesktopMachineView: VZVirtualMachineView, DesktopDisplayView {
  var native: NativeDisplay?
  var pasteboard = NSPasteboard.general
  var displayedMachine: VZVirtualMachine? { virtualMachine }
  var followsWindowSize: Bool { automaticallyReconfiguresDisplay }

  // The Edit menu, and its ⌘C and ⌘V, reach the focused view as these actions.
  @objc func copy(_ sender: Any?) { transfer(copying: true) }
  private let pasteAction = DesktopPaste()
  @objc func paste(_ sender: Any?) { transfer(copying: false) }

  // Without a menu item the keys arrive here, where the guest would otherwise get them.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard let copying = clipboardKey(event) else { return super.performKeyEquivalent(with: event) }
    transfer(copying: copying)
    return true
  }

  override func keyDown(with event: NSEvent) {
    guard let copying = clipboardKey(event) else { return super.keyDown(with: event) }
    transfer(copying: copying)
  }

  private func clipboardKey(_ event: NSEvent) -> Bool? {
    guard window?.firstResponder === self, native != nil, event.type == .keyDown,
          event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return nil }
    switch event.charactersIgnoringModifiers?.lowercased() {
    case "c": return true
    case "v": return false
    default: return nil
    }
  }

  private func transfer(copying: Bool) {
    guard let native else { return }
    let pasteboard = pasteboard
    if !copying {
      pasteAction.perform(in: self, ready: { self.native === native && native.machine != nil },
                read: { pasteboard.string(forType: .string) }, write: { try await native.surface.paste($0) })
      return
    }
    Task { @MainActor in
      if let text = try? await native.surface.copy(), !text.isEmpty {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
      }
    }
  }
}
