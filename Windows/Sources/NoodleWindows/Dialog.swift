// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProductIdentity
import WindowsFoundation
import WinUI

/// WinUI's ContentDialog over the window, from markup: questions such as "Delete Ada?", and the forms that edit bots
/// and groups.
@MainActor enum Dialog {
    /// A dialog from `markup`, a ContentDialog in WinUI's default dialog style, placed over `root`'s window.
    static func load(_ markup: String, over root: UIElement) -> ContentDialog {
        let dialog = Xaml.load(markup) as! ContentDialog
        dialog.xamlRoot = root.xamlRoot
        return dialog
    }

    /// Whether a dialog is open, or about to open for the next in line.
    private static var isShowing = false
    /// Dialogs asked for while another was open, first come first shown.
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    /// Shows the dialog and says which button closed it. WinUI opens one ContentDialog at a time and refuses the
    /// rest, so one asked for while another is open, such as a problem found while a form is up, waits until it closes.
    static func show(_ dialog: ContentDialog, while stillNeeded: () -> Bool = { true }) async -> ContentDialogResult {
        if isShowing { await withCheckedContinuation { waiting.append($0) } }
        isShowing = true
        defer {
            if waiting.isEmpty { isShowing = false } else { waiting.removeFirst().resume() }
        }
        guard stillNeeded() else { return .none }
        do {
            return try await dialog.showAsync().get()
        } catch {
            NoodleApp.log.error("A dialog did not show: \(String(describing: error), privacy: .public)")
            return .none
        }
    }

    /// Asks a question, with `confirm` as the button that agrees and Cancel beside it; `other` is a third choice.
    static func ask(_ title: String, _ message: String, confirm: String, other: String? = nil, over root: UIElement)
        async -> ContentDialogResult {
        let secondary = other.map { #" SecondaryButtonText="\#(MessageText.escaped($0))""# } ?? ""
        let dialog = load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="\(MessageText.escaped(title))"
                       PrimaryButtonText="\(MessageText.escaped(confirm))"\(secondary) CloseButtonText="Cancel" DefaultButton="Close">
          <TextBlock TextWrapping="Wrap" Text="\(MessageText.escaped(message))"/>
        </ContentDialog>
        """, over: root)
        return await show(dialog)
    }

    /// Says what went wrong, with OK.
    static func tell(_ title: String, _ message: String, over root: UIElement) async {
        let dialog = load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="\(MessageText.escaped(title))" CloseButtonText="OK">
          <TextBlock TextWrapping="Wrap" IsTextSelectionEnabled="True" Text="\(MessageText.escaped(message))"/>
        </ContentDialog>
        """, over: root)
        _ = await show(dialog)
    }
}
