import Foundation
import WinUI

/// A message's reactions under it: each emoji once with how many chose it, the person's own outlined in the accent,
/// and who reacted in its tooltip. Clicking one adds the person's own, or takes it back, where reactions can change.
enum ReactionView {
    static func element(_ reaction: ShownReaction, toggle: (() -> Void)?) -> FrameworkElement {
        let emoji = MessageText.escaped(reaction.emoji)
        let count = reaction.count > 1 ? #"<TextBlock Text="\#(reaction.count)" FontSize="11" VerticalAlignment="Center"/>"# : ""
        let outline = reaction.isMine ? #"BorderBrush="{ThemeResource AccentFillColorDefaultBrush}" BorderThickness="1""#
                                      : #"BorderThickness="0""#
        let button = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                CornerRadius="14" Padding="8,2" MinWidth="28" MinHeight="28" IsEnabled="\(toggle != nil ? "True" : "False")"
                Background="{ThemeResource SubtleFillColorSecondaryBrush}" \(outline)
                ToolTipService.ToolTip="\(MessageText.escaped(reaction.names))"
                AutomationProperties.Name="\(emoji), \(MessageText.escaped(reaction.names))">
          <StackPanel Orientation="Horizontal" Spacing="4" VerticalAlignment="Center" HorizontalAlignment="Center">
            <TextBlock Text="\(emoji)" FontSize="14"/>\(count)
          </StackPanel>
        </Button>
        """) as! Button
        if let toggle { button.click.addHandler { _, _ in toggle() } }
        return button
    }
}
