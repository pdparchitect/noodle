// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import WinUI

/// A message's reactions under it: each emoji once with how many chose it, the person's own outlined in the accent.
/// Clicking one shows who reacted, as the Mac's badges do, and for the person's own, Change Reaction… and Remove My
/// Reaction where reactions can change.
@MainActor enum ReactionView {
    /// `change` swaps the person's reaction for another of `choices`; `remove` takes it back.
    static func element(_ reaction: ShownReaction, choices: [String], change: ((String) -> Void)?, remove: (() -> Void)?) -> FrameworkElement {
        let emoji = MessageText.escaped(reaction.emoji)
        let count = reaction.count > 1 ? #"<TextBlock Text="\#(reaction.count)" FontSize="11" VerticalAlignment="Center"/>"# : ""
        let outline = reaction.isMine ? #"BorderBrush="{ThemeResource AccentFillColorDefaultBrush}" BorderThickness="1""#
                                      : #"BorderThickness="0""#
        let button = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                CornerRadius="14" Padding="8,2" MinWidth="28" MinHeight="28"
                Background="{ThemeResource SubtleFillColorSecondaryBrush}" \(outline)
                ToolTipService.ToolTip="\(emoji) \(MessageText.escaped(reaction.names))"
                AutomationProperties.Name="\(emoji), \(MessageText.escaped(reaction.names))">
          <StackPanel Orientation="Horizontal" Spacing="4" VerticalAlignment="Center" HorizontalAlignment="Center">
            <TextBlock Text="\(emoji)" FontSize="14"/>\(count)
          </StackPanel>
        </Button>
        """) as! Button
        let flyout = Flyout()
        let card = Xaml.load("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Width="240" Spacing="12" Padding="4">
          <TextBlock Text="\(emoji)" FontSize="26" HorizontalAlignment="Center"/>
          <TextBlock Text="\(MessageText.escaped(reaction.names))" TextWrapping="Wrap" TextAlignment="Center" HorizontalAlignment="Center"/>
          <StackPanel x:Name="Mine" Spacing="8" Visibility="Collapsed">
            <Rectangle Height="1" Fill="{ThemeResource DividerStrokeColorDefaultBrush}"/>
            <TextBlock x:Name="ChangeTitle" Text="Change Reaction" HorizontalAlignment="Center" Visibility="Collapsed"
                       Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            <StackPanel x:Name="Choices" Spacing="2" HorizontalAlignment="Center" Visibility="Collapsed"/>
          </StackPanel>
        </StackPanel>
        """) as! StackPanel
        if reaction.isMine, let change, let remove {
            let mine: StackPanel = Xaml.find(card, "Mine")
            let title: TextBlock = Xaml.find(card, "ChangeTitle")
            let grid: StackPanel = Xaml.find(card, "Choices")
            // In rows of six, as the Mac offers them.
            var line: StackPanel?
            for (index, replacement) in choices.enumerated() {
                if index % 6 == 0 {
                    let next = StackPanel()
                    next.orientation = .horizontal
                    next.spacing = 2
                    grid.children.append(next)
                    line = next
                }
                let choice = Button()
                choice.content = replacement
                choice.fontSize = 20
                choice.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
                choice.width = 36
                choice.height = 36
                choice.background = nil
                choice.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
                try? ToolTipService.setToolTip(choice, "Change to \(replacement)")
                try? AutomationProperties.setName(choice, "Change to \(replacement)")
                choice.click.addHandler { _, _ in
                    try? flyout.hide()
                    change(replacement)
                }
                line?.children.append(choice)
            }
            let changeButton = Button()
            changeButton.content = "Change Reaction…"
            changeButton.horizontalAlignment = .stretch
            changeButton.click.addHandler { sender, _ in
                (sender as? Button)?.visibility = .collapsed
                title.visibility = .visible
                grid.visibility = .visible
            }
            let removeButton = Button()
            removeButton.content = "Remove My Reaction"
            removeButton.horizontalAlignment = .stretch
            removeButton.click.addHandler { _, _ in
                try? flyout.hide()
                remove()
            }
            mine.children.append(changeButton)
            mine.children.append(removeButton)
            mine.visibility = .visible
        }
        flyout.content = card
        button.flyout = flyout
        return button
    }
}
