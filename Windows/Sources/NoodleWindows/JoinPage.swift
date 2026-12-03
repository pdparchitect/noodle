import Foundation
import WinUI

/// The first page, before this PC joined a Hub: setting Noodle Server up on this PC, which is the usual way, or joining a
/// Hub someone else runs with its invitation link, and why either failed, if it did.
@MainActor final class JoinPage {
    let root: Grid
    private let invitation: TextBox
    private let join: Button
    private let problem: TextBlock
    private let setUp: Button
    private let hubs: HubSource
    private let joined: () -> Void

    init(hubs: HubSource, joined: @escaping () -> Void) {
        self.hubs = hubs
        self.joined = joined
        root = Xaml.load(Self.layout) as! Grid
        invitation = Xaml.find(root, "Invitation")
        join = Xaml.find(root, "Join")
        problem = Xaml.find(root, "Problem")
        setUp = Xaml.find(root, "SetUp")
        // Only where Noodle Server came with the app.
        if LocalServer.programs == nil { (Xaml.find(root, "ThisPC") as StackPanel).visibility = .collapsed }
        setUp.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.startSettingUp() } }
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

    /// Sets Noodle Server up on this PC and joins it; the person sees no invitation.
    private func startSettingUp() {
        setUp.isEnabled = false
        join.isEnabled = false
        setUp.content = "Setting Up…"
        problem.visibility = .collapsed
        Task { @MainActor in
            do {
                try await LocalServer.setUp(joining: hubs)
                joined()
            } catch {
                setUp.isEnabled = true
                setUp.content = "Set Up Noodle on This PC"
                textChanged()
                problem.text = error.localizedDescription
                problem.visibility = .visible
            }
        }
    }

    private static let layout = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Padding="24">
      <ScrollViewer HorizontalScrollMode="Disabled" HorizontalScrollBarVisibility="Disabled"
                    VerticalContentAlignment="Center">
        <StackPanel MaxWidth="460" HorizontalAlignment="Center" Spacing="12">
          <TextBlock Text="Welcome to Noodle" Style="{StaticResource TitleTextBlockStyle}"/>
          <StackPanel x:Name="ThisPC" Spacing="12">
            <TextBlock TextWrapping="Wrap" Foreground="{ThemeResource TextFillColorSecondaryBrush}"
                       Text="Your bots run on a Noodle Hub. Noodle can run one on this PC for you, and keep it running while you're signed in."/>
            <Button x:Name="SetUp" Content="Set Up Noodle on This PC" Style="{StaticResource AccentButtonStyle}" MinWidth="96"/>
            <TextBlock Text="Join a Hub" Style="{StaticResource SubtitleTextBlockStyle}" Margin="0,12,0,0"/>
          </StackPanel>
          <TextBlock TextWrapping="Wrap" Foreground="{ThemeResource TextFillColorSecondaryBrush}"
                     Text="To use a Hub someone else runs, paste the invitation link they sent you."/>
          <TextBox x:Name="Invitation" PlaceholderText="Invitation link" TextWrapping="Wrap" MaxHeight="120"
                   AutomationProperties.Name="Invitation link"/>
          <Button x:Name="Join" Content="Join" IsEnabled="False" MinWidth="96"/>
          <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed" IsTextSelectionEnabled="True"
                     Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
        </StackPanel>
      </ScrollViewer>
    </Grid>
    """
}
