import Foundation
import HubLink
import NoodleCore
import UWP
import WinAppSDK
import WindowsFoundation
import WinUI

/// A conversation: its name, its messages in a ListView with earlier ones a click away, and a composer that keeps
/// each conversation's unsent words. Drawn again whenever its source says something changed.
@MainActor final class ConversationPane {
    let root: Grid
    private let source: ChatSource
    private let title: TextBlock
    private let detail: TextBlock
    /// What the bot says it is doing.
    private let status: TextBlock
    private let messages: ListView
    /// The composer and Send, hidden while no conversation is shown.
    private let composerBar: Grid
    private let composer: TextBox
    private let send: Button
    private var shown: ShownChat?
    private var drafts: [String: ConversationDrafts.Draft] = [:]
    /// Why the last send or reaction failed, until the next conversation is shown.
    private var problem: String?

    init(source: ChatSource) {
        self.source = source
        root = Xaml.load(Self.layout) as! Grid
        title = Xaml.find(root, "Title")
        detail = Xaml.find(root, "Detail")
        status = Xaml.find(root, "Status")
        messages = Xaml.find(root, "Messages")
        composerBar = Xaml.find(root, "ComposerBar")
        composer = Xaml.find(root, "Composer")
        send = Xaml.find(root, "Send")
        composer.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.draftChanged() } }
        send.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.sendDraft() } }
    }

    /// Shows the conversation, or draws it again after a change: only what changed, and down to the newest message
    /// when one arrived or the conversation is new here.
    func show(_ chat: ShownChat) {
        let before = shown
        if before?.id != chat.id { problem = nil }
        shown = chat
        title.text = chat.title
        detail.text = problem ?? chat.detail
        composerBar.visibility = .visible
        if let line = chat.status {
            status.text = line.line
            status.opacity = line.isStale ? 0.6 : 1
            status.visibility = .visible
        } else {
            status.visibility = .collapsed
        }
        composer.isEnabled = chat.unavailable == nil
        composer.placeholderText = chat.unavailable ?? "Message \(chat.title)"
        let draft = drafts[chat.id]?.text ?? ""
        if before?.id != chat.id, composer.text != draft { composer.text = draft }
        draftChanged()
        guard before?.id != chat.id || before?.messages != chat.messages || before?.hasEarlier != chat.hasEarlier else { return }
        showMessages(scrollingToEnd: before?.id != chat.id || before?.messages.last?.id != chat.messages.last?.id)
    }

    func showProblem(_ problem: String, detail: String) {
        shown = nil
        title.text = problem
        self.detail.text = detail
        status.visibility = .collapsed
        messages.items.clear()
        composer.isEnabled = false
        send.isEnabled = false
        composerBar.visibility = .collapsed
    }

    private func showMessages(scrollingToEnd: Bool) {
        guard let chat = shown else { return }
        let items = messages.items!
        items.clear()
        if chat.hasEarlier { items.append(earlierMessages(in: chat.id)) }
        for (index, message) in chat.messages.enumerated() {
            if let caption = TranscriptTimestamp.caption(for: message.createdAt, after: index > 0 ? chat.messages[index - 1].createdAt : nil) {
                items.append(notice(caption))
            }
            items.append(message.isNotice ? notice(message.body) : row(for: message, in: chat.id))
        }
        if scrollingToEnd, items.size > 0 { try? messages.scrollIntoView(items.getAt(items.size - 1)) }
    }

    private func earlierMessages(in id: String) -> UIElement {
        let button = Xaml.load(Self.earlierRow) as! Button
        button.click.addHandler { [weak self, weak button] _, _ in
            MainActor.assumeIsolated {
                button?.isEnabled = false
                self?.perform { [source = self?.source] in try await source?.loadEarlier(id) }
            }
        }
        return button
    }

    private func draftChanged() {
        guard let chat = shown else { return }
        drafts[chat.id, default: .init()].text = composer.text
        send.isEnabled = composer.isEnabled && drafts[chat.id]?.canSend == true
    }

    /// The message shows at once; the Hub's answer, or a failure to deliver it, shows under it.
    private func sendDraft() {
        guard let chat = shown, let draft = drafts[chat.id], draft.canSend else { return }
        drafts[chat.id] = nil
        composer.text = ""
        perform { [source] in try await source.send(draft.text, to: chat.id) }
    }

    /// Runs what the person asked for, saying under the conversation's name why it failed, if it did.
    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do {
                try await work()
            } catch {
                problem = error.localizedDescription
                detail.text = error.localizedDescription
            }
        }
    }

    private func row(for message: ShownMessage, in id: String) -> UIElement {
        let row = Xaml.load(Self.messageRow) as! Grid
        let picture: Grid = Xaml.find(row, "Picture")
        picture.children.append(BotAvatar.element(message.picture, name: message.author, size: 32))
        (Xaml.find(row, "Author") as TextBlock).text = message.author
        (Xaml.find(row, "Time") as TextBlock).text = message.createdAt.formatted(date: .omitted, time: .shortened)
        let body: Grid = Xaml.find(row, "Body")
        body.children.append(MessageText.element(message.body))
        if !message.attachments.isEmpty {
            let list: StackPanel = Xaml.find(row, "Attachments")
            for attachment in message.attachments {
                list.children.append(AttachmentView.element(attachment) { [source] in try await source.file(of: attachment, in: id) })
            }
            list.visibility = .visible
        }
        let canReact = message.canReact && !source.reactions.isEmpty
        if !message.reactions.isEmpty {
            let list: StackPanel = Xaml.find(row, "Reactions")
            for reaction in message.reactions {
                let toggle: (() -> Void)? = canReact ? { [weak self] in self?.react(reaction.emoji, on: message.id, in: id) } : nil
                list.children.append(ReactionView.element(reaction, toggle: toggle))
            }
            list.visibility = .visible
        }
        // Right-click, or Shift+F10, offers the reactions.
        if canReact {
            let menu = MenuFlyout()
            for emoji in source.reactions {
                let item = MenuFlyoutItem()
                let mine = message.reactions.contains { $0.emoji == emoji && $0.isMine }
                item.text = mine ? "\(emoji)  Take Back" : "\(emoji)  React"
                item.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.react(emoji, on: message.id, in: id) } }
                menu.items.append(item)
            }
            row.contextFlyout = menu
        }
        if let delivery = message.delivery {
            let label: TextBlock = Xaml.find(row, "Delivery")
            label.text = delivery
            label.visibility = .visible
        }
        return row
    }

    private func react(_ emoji: String, on message: UUID, in id: String) {
        perform { [source] in try await source.toggleReaction(emoji, on: message, in: id) }
    }

    private func notice(_ text: String) -> UIElement {
        let notice = Xaml.load(Self.noticeRow) as! TextBlock
        notice.text = text
        return notice
    }

    private static let layout = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <StackPanel Padding="24,16,24,8" Spacing="2">
        <TextBlock x:Name="Title" Style="{StaticResource SubtitleTextBlockStyle}" TextTrimming="CharacterEllipsis"/>
        <TextBlock x:Name="Detail" Style="{StaticResource CaptionTextBlockStyle}"
                   Foreground="{ThemeResource TextFillColorSecondaryBrush}" TextTrimming="CharacterEllipsis"/>
        <TextBlock x:Name="Status" Style="{StaticResource CaptionTextBlockStyle}" Visibility="Collapsed"
                   Foreground="{ThemeResource TextFillColorSecondaryBrush}" TextTrimming="CharacterEllipsis"/>
      </StackPanel>
      <ListView x:Name="Messages" Grid.Row="1" SelectionMode="None" Padding="8,0,8,8"/>
      <Grid x:Name="ComposerBar" Grid.Row="2" Padding="24,8,24,20" ColumnSpacing="8" Visibility="Collapsed">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <TextBox x:Name="Composer" AcceptsReturn="True" TextWrapping="Wrap" MaxHeight="160"/>
        <Button x:Name="Send" Grid.Column="1" Style="{StaticResource AccentButtonStyle}" VerticalAlignment="Bottom" IsEnabled="False"
                ToolTipService.ToolTip="Send" AutomationProperties.Name="Send">
          <FontIcon Glyph="&#xE724;" FontSize="16"/>
        </Button>
      </Grid>
    </Grid>
    """

    private static let messageRow = """
    <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="12" Padding="0,8">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="Auto"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>
      <Grid x:Name="Picture" Width="32" Height="32" VerticalAlignment="Top"/>
      <StackPanel Grid.Column="1" Spacing="2">
        <StackPanel Orientation="Horizontal" Spacing="8">
          <TextBlock x:Name="Author" Style="{StaticResource BodyStrongTextBlockStyle}"/>
          <TextBlock x:Name="Time" Style="{StaticResource CaptionTextBlockStyle}" VerticalAlignment="Center"
                     Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        </StackPanel>
        <Grid x:Name="Body"/>
        <StackPanel x:Name="Attachments" Spacing="6" Margin="0,6,0,0" Visibility="Collapsed"/>
        <StackPanel x:Name="Reactions" Orientation="Horizontal" Spacing="4" Margin="0,6,0,0" Visibility="Collapsed"/>
        <TextBlock x:Name="Delivery" Style="{StaticResource CaptionTextBlockStyle}" Visibility="Collapsed"
                   Foreground="{ThemeResource TextFillColorTertiaryBrush}"/>
      </StackPanel>
    </Grid>
    """

    private static let earlierRow = """
    <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            Content="Show Earlier Messages" HorizontalAlignment="Center" Margin="0,8"/>
    """

    private static let noticeRow = """
    <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
               Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"
               HorizontalAlignment="Center" TextAlignment="Center" TextWrapping="Wrap" Margin="0,8"/>
    """
}
