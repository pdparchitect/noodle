import Foundation
import HubLink
import WindowsFoundation
import WinUI

/// New Group and Edit Group: its name, what it is for, which of the Hub's bots are in it and which of them leads.
@MainActor final class GroupEditor {
    private let chats: any ConversationEditing
    private let group: LinkGroup?
    private let dialog: ContentDialog
    private let name: TextBox, about: TextBox, lead: ComboBox, problem: TextBlock
    /// The bots that can be members, each with its box.
    private var boxes: [(bot: LinkBot, box: CheckBox)] = []
    /// The lead list's bots after None, as last filled.
    private var leads: [LinkBot] = []
    private var leadID: UUID?

    /// Set while an editor is open.
    private static var isOpen = false

    /// Opens the editor; nothing while one is already open, as for New Group asked for twice.
    static func run(_ group: LinkGroup?, on chats: any ConversationEditing, over root: UIElement) async -> LinkGroup? {
        guard !isOpen else { return nil }
        isOpen = true
        defer { isOpen = false }
        return await GroupEditor(group, on: chats, over: root).run()
    }

    private init(_ group: LinkGroup?, on chats: any ConversationEditing, over root: UIElement) {
        self.chats = chats
        self.group = group
        leadID = group?.draft.leadID
        dialog = Dialog.load(Self.layout(title: group == nil ? "New Group" : "Edit Group", save: group == nil ? "Create" : "Save"), over: root)
        if let host = root as? FrameworkElement {
            let form: ScrollViewer = Xaml.find(dialog, "Form")
            form.width = min(604, max(260, host.actualWidth - 128))
            form.maxHeight = min(680, max(180, host.actualHeight - 224))
        }
        name = Xaml.find(dialog, "Name")
        about = Xaml.find(dialog, "About")
        lead = Xaml.find(dialog, "Lead")
        problem = Xaml.find(dialog, "Problem")
        name.text = group?.draft.name ?? ""
        about.text = group?.draft.publicDescription ?? ""
        let members: StackPanel = Xaml.find(dialog, "Members")
        let chosen = Set(group?.draft.botIDs ?? [])
        // Archived bots stay members but are not offered.
        for bot in chats.bots where bot.archivedAt == nil || chosen.contains(bot.id) {
            let box = CheckBox()
            box.content = bot.draft.name
            box.isChecked = chosen.contains(bot.id)
            box.checked.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.membersChanged() } }
            box.unchecked.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.membersChanged() } }
            members.children.append(box)
            boxes.append((bot, box))
        }
        if boxes.isEmpty { (Xaml.find(dialog, "NoBots") as TextBlock).visibility = .visible }
        name.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.membersChanged() } }
        lead.selectionChanged.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.lead.selectedIndex >= 0 else { return }
                let index = Int(self.lead.selectedIndex)
                self.leadID = index > 0 && index <= self.leads.count ? self.leads[index - 1].id : nil
            }
        }
        membersChanged()
    }

    private var chosenBots: [LinkBot] { boxes.filter { $0.box.isChecked == true }.map(\.bot) }

    /// The lead is one of the members, or none; a group needs a name and a bot.
    private func membersChanged() {
        let chosen = chosenBots
        (Xaml.find(dialog, "MembersTitle") as TextBlock).text = "Members (\(chosen.count))"
        lead.isEnabled = !chosen.isEmpty
        if let leadID, !chosen.contains(where: { $0.id == leadID }) { self.leadID = nil }
        let kept = leadID
        leads = chosen
        lead.items.clear()
        lead.items.append("None")
        for bot in chosen { lead.items.append(bot.draft.name) }
        lead.selectedIndex = Int32(chosen.firstIndex { $0.id == kept }.map { $0 + 1 } ?? 0)
        leadID = kept
        dialog.isPrimaryButtonEnabled = !name.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !chosen.isEmpty
    }

    private func run() async -> LinkGroup? {
        while await Dialog.show(dialog) == .primary {
            var draft = group?.draft ?? LinkGroupDraft(name: "", botIDs: [])
            draft.name = name.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.publicDescription = about.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.botIDs = chosenBots.map(\.id)
            draft.leadID = leadID
            do {
                if let group {
                    try await chats.updateGroup(group, to: draft)
                    return chats.groups.first { $0.id == group.id }
                }
                return try await chats.createGroup(draft)
            } catch {
                problem.text = error.localizedDescription
                problem.visibility = .visible
            }
        }
        return nil
    }

    private static func layout(title: String, save: String) -> String {
        """
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                       Style="{StaticResource DefaultContentDialogStyle}" Title="\(title)"
                       PrimaryButtonText="\(save)" CloseButtonText="Cancel" DefaultButton="Primary">
          <ContentDialog.Resources>
            <x:Double x:Key="ContentDialogMaxWidth">680</x:Double>
          </ContentDialog.Resources>
          <ScrollViewer x:Name="Form" HorizontalScrollMode="Disabled" HorizontalScrollBarVisibility="Disabled"
                        HorizontalContentAlignment="Stretch">
            <StackPanel Spacing="16" Padding="0,4,12,4">
              <TextBox x:Name="Name" Header="Name" PlaceholderText="Group name"/>
              <TextBox x:Name="About" Header="Description" PlaceholderText="What this group is for"/>
              <StackPanel Spacing="8" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" Padding="14" CornerRadius="8">
                <TextBlock x:Name="MembersTitle" Style="{StaticResource BodyStrongTextBlockStyle}"/>
                <StackPanel x:Name="Members" Spacing="4"/>
                <TextBlock x:Name="NoBots" Text="Create a bot before making a group." Visibility="Collapsed" TextWrapping="Wrap"
                           Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
              </StackPanel>
              <StackPanel Spacing="6">
                <ComboBox x:Name="Lead" Header="Lead" HorizontalAlignment="Stretch"/>
                <TextBlock Text="The lead hears your messages first and can add or remove bots." TextWrapping="Wrap"
                           Foreground="{ThemeResource TextFillColorSecondaryBrush}" Style="{StaticResource CaptionTextBlockStyle}"/>
              </StackPanel>
              <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed"
                         Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
            </StackPanel>
          </ScrollViewer>
        </ContentDialog>
        """
    }
}
