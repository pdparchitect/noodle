import Foundation
import NoodleCore
import WinUI

/// A message's reactions under it: each emoji once with how many chose it, the person's own outlined in the accent,
/// and who reacted in its tooltip. Built from markup inside a Grid, as Border has no Swift projection.
enum ReactionView {
    static func element(_ group: ReactionGroup, names: String) -> FrameworkElement {
        let emoji = MessageText.escaped(group.emoji)
        let count = group.reactions.count > 1 ? #"<TextBlock Text="\#(group.reactions.count)" FontSize="11" VerticalAlignment="Center"/>"# : ""
        let outline = group.isMine ? #" BorderBrush="{ThemeResource AccentFillColorDefaultBrush}" BorderThickness="1""# : ""
        return Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
          <Border CornerRadius="14" Padding="8,2" MinWidth="28" MinHeight="28"
                  Background="{ThemeResource SubtleFillColorSecondaryBrush}"\(outline)
                  ToolTipService.ToolTip="\(MessageText.escaped(names))" AutomationProperties.Name="\(emoji), \(MessageText.escaped(names))">
            <StackPanel Orientation="Horizontal" Spacing="4" VerticalAlignment="Center" HorizontalAlignment="Center">
              <TextBlock Text="\(emoji)" FontSize="14"/>\(count)
            </StackPanel>
          </Border>
        </Grid>
        """) as! FrameworkElement
    }
}
