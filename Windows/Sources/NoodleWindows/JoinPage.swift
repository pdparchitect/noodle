import Foundation
import WinUI

/// The first page, before this PC joined a Hub: what Noodle for Windows needs, a field for the invitation link, and
/// why joining failed, if it did.
@MainActor final class JoinPage {
    let root: Grid
    private let invitation: TextBox
    private let join: Button
    private let problem: TextBlock
    private let hubs: HubSource
    private let joined: () -> Void

    init(hubs: HubSource, joined: @escaping () -> Void) {
        self.hubs = hubs
        self.joined = joined
        root = Xaml.load(Self.layout) as! Grid
        invitation = Xaml.find(root, "Invitation")
        join = Xaml.find(root, "Join")
        problem = Xaml.find(root, "Problem")
        invitation.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.textChanged() } }
        join.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.startJoining() } }
    }

    private func textChanged() {
        join.isEnabled = !invitation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        problem.visibility = .collapsed
    }

    private func startJoining() {
        let text = invitation.text
        invitation.isEnabled = false
        join.isEnabled = false
        join.content = "Joining…"
        problem.visibility = .collapsed
        Task { @MainActor in
            let error = await hubs.join(text)
            invitation.isEnabled = true
            join.content = "Join"
            if let error {
                textChanged()
                problem.text = error
                problem.visibility = .visible
            } else {
                joined()
            }
        }
    }

    private static let layout = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Padding="24">
      <StackPanel MaxWidth="460" HorizontalAlignment="Center" VerticalAlignment="Center" Spacing="12">
        <TextBlock Text="Join Your Noodle Hub" Style="{StaticResource TitleTextBlockStyle}"/>
        <TextBlock TextWrapping="Wrap" Foreground="{ThemeResource TextFillColorSecondaryBrush}"
                   Text="Your bots live on a Noodle Hub, and this app talks with them there. Ask whoever runs the Hub for an invitation link, then paste it here. On the computer running Noodle Server, noodlectl user invite followed by your name prints one."/>
        <TextBox x:Name="Invitation" PlaceholderText="Invitation link" TextWrapping="Wrap" MaxHeight="120"
                 AutomationProperties.Name="Invitation link"/>
        <Button x:Name="Join" Content="Join" Style="{StaticResource AccentButtonStyle}" IsEnabled="False" MinWidth="96"/>
        <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed" IsTextSelectionEnabled="True"
                   Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
      </StackPanel>
    </Grid>
    """
}
