// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import WindowsFoundation
import WinUI

/// New Group and Edit Group: its name, what it is for, which bots are in it and which of them leads. A new group also
/// says where it is made, this PC or a joined Hub, as the Mac's New Group does, and offers that place's bots.
@MainActor final class GroupEditor {
    private let places: [CreationPlace]
    private var place: Int
    private let group: LinkGroup?
    private let dialog: ContentDialog
    private let archive: ComboBox
    private let deadline: TextBox
    private let dateFormat = GroupEditor.archiveFormat()

    static func archiveFormat() -> DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd HH:mm"
        format.isLenient = false
        return format
    }

    // Never inlined: within `run` it crashes the optimiser of Swift 6.4.1 in release builds.
    /// An untouched deadline keeps its exact seconds when editing the group.
    @inline(never)
    static func schedule(_ index: Int32, text: String, original: Date?, format: DateFormatter) throws -> LinkGroupArchiveSchedule? {
        var choice = GroupArchiveChoice(original)
        switch index {
        case 0: choice.kind = .never
        case 1: choice.kind = .day
        case 2: choice.kind = .week
        case 3:
            if let original, format.string(from: original) == text { return nil }
            guard let date = format.date(from: text), format.string(from: date) == text else {
                throw LinkError("Enter a local date and time as YYYY-MM-DD HH:mm.")
            }
            choice.kind = .date
            choice.date = date
        default: throw LinkError("Choose when to archive this group.")
        }
        guard choice.valid else { throw LinkError("Choose a future date.") }
        return choice.schedule
    }

    private let name: TextBox, about: TextBox, lead: ComboBox, problem: TextBlock
    /// The bots that can be members, each with its box.
    private var boxes: [(bot: LinkBot, box: CheckBox)] = []
    /// The lead list's bots after None, as last filled.
    private var leads: [LinkBot] = []
    private var leadID: UUID?
    /// The conversation's background, set once the group is saved.
    private let background: BackgroundRow
    private let root: UIElement

    /// Set while an editor is open.
    private static var isOpen = false

    /// Whether New Group can start: a group needs a bot, as the Mac's New Group waits for one.
    static func canStart(in places: [CreationPlace]) -> Bool { places.contains { !$0.chats.bots.isEmpty } }

    /// Opens the editor for `group` in its one place, or for a new group in any of `places`; nothing while one is
    /// already open, as for New Group asked for twice. Returns the group as it was saved and where.
    static func run(_ group: LinkGroup?, in places: [CreationPlace], over root: UIElement,
                    pickPicture: @escaping () async -> URL?,
                    created: (@MainActor (LinkGroup, CreationPlace) async -> Void)? = nil) async -> (group: LinkGroup, place: CreationPlace)? {
        guard !isOpen, !places.isEmpty else { return nil }
        isOpen = true
        defer { isOpen = false }
        return await GroupEditor(group, in: places, over: root, pickPicture: pickPicture).run(created: created)
    }

    private init(_ group: LinkGroup?, in places: [CreationPlace], over root: UIElement, pickPicture: @escaping () async -> URL?) {
        self.places = places
        self.group = group
        self.root = root
        background = BackgroundRow(group.map { BackgroundChoice(.group($0), on: places[0].chats) } ?? .none, pickPicture: pickPicture)
        // The first place with a bot to put in it, starting with the shown Hub or this PC.
        place = places.firstIndex { !$0.chats.bots.isEmpty } ?? 0
        leadID = group?.draft.leadID
        dialog = Dialog.load(Self.layout(title: group == nil ? "New Group" : "Edit Group", save: group == nil ? "Create" : "Save"), over: root)
        if let host = root as? FrameworkElement {
            let form: ScrollViewer = Xaml.find(dialog, "Form")
            form.width = min(472, max(260, host.actualWidth - 96))
            form.maxHeight = max(180, host.actualHeight - 200)
        }
        archive = Xaml.find(dialog, "Archive")
        deadline = Xaml.find(dialog, "Deadline")
        name = Xaml.find(dialog, "Name")
        about = Xaml.find(dialog, "About")
        lead = Xaml.find(dialog, "Lead")
        problem = Xaml.find(dialog, "Problem")
        (Xaml.find(dialog, "BackgroundSlot") as Grid).children.append(background.button)
        background.changed = { [weak self] in
            guard let self else { return }
            self.background.report(to: self.problem)
            self.membersChanged()
        }
        for label in ["Never", "After 1 Day", "After 1 Week", "On Date"] { archive.items.append(label) }
        archive.selectionChanged.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.deadline.visibility = self.archive.selectedIndex == 3 ? .visible : .collapsed
            }
        }
        name.text = group?.draft.name ?? ""
        about.text = group?.draft.publicDescription ?? ""
        let location: ComboBox = Xaml.find(dialog, "Location")
        if places.count > 1 {
            for shown in places { location.items.append(shown.name) }
            location.selectedIndex = Int32(place)
            location.visibility = .visible
            location.selectionChanged.addHandler { [weak self] sender, _ in
                MainActor.assumeIsolated {
                    guard let self, let index = (sender as? ComboBox)?.selectedIndex, index >= 0, Int(index) != self.place else { return }
                    self.place = Int(index)
                    self.leadID = nil
                    self.fillMembers()
                }
            }
        }
        name.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.membersChanged() } }
        lead.selectionChanged.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.lead.selectedIndex >= 0 else { return }
                let index = Int(self.lead.selectedIndex)
                self.leadID = index > 0 && index <= self.leads.count ? self.leads[index - 1].id : nil
            }
        }
        fillMembers()
    }

    /// The place's bots, each with its box; archived bots stay members but are not offered.
    private func fillMembers() {
        let available = places[place].chats.canSchedule(group)
        archive.visibility = available ? .visible : .collapsed
        archive.selectedIndex = available && group?.archiveAt != nil ? 3 : 0
        deadline.text = dateFormat.string(from: GroupArchiveChoice(group?.archiveAt).date)
        deadline.visibility = archive.selectedIndex == 3 ? .visible : .collapsed
        let members: StackPanel = Xaml.find(dialog, "Members")
        members.children.clear()
        boxes = []
        let chosen = Set(group?.draft.botIDs ?? [])
        let preferred = places[place].preferred
        let bots = places[place].chats.bots
        let ordered = preferred.isEmpty ? bots : bots.filter { preferred.contains($0.conversationID) }
            + bots.filter { !preferred.contains($0.conversationID) }
        for bot in ordered where bot.archivedAt == nil || chosen.contains(bot.id) {
            let box = CheckBox()
            box.content = bot.draft.name
            box.isChecked = chosen.contains(bot.id)
            box.checked.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.membersChanged() } }
            box.unchecked.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.membersChanged() } }
            members.children.append(box)
            boxes.append((bot, box))
        }
        (Xaml.find(dialog, "NoBots") as TextBlock).visibility = boxes.isEmpty ? .visible : .collapsed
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
            && !background.isPreparing
    }

    private func run(created: (@MainActor (LinkGroup, CreationPlace) async -> Void)?) async -> (group: LinkGroup, place: CreationPlace)? {
        defer { background.finish() }
        while await Dialog.show(dialog) == .primary {
            let chats = places[place].chats
            var draft = group?.draft ?? LinkGroupDraft(name: "", botIDs: [])
            draft.name = name.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.publicDescription = about.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.botIDs = chosenBots.map(\.id)
            draft.leadID = leadID
            do {
                draft.archiveSchedule = try Self.schedule(archive.selectedIndex, text: deadline.text,
                                                          original: group?.archiveAt, format: dateFormat)
                if archive.visibility == .collapsed { draft.archiveSchedule = nil }
                if draft.archiveSchedule != nil {
                    let current = group.flatMap { target in chats.groups.first { $0.id == target.id } }
                    guard (group == nil || current != nil), chats.canSchedule(current) else {
                        throw LinkError("This group is no longer available for automatic archiving.")
                    }
                }
                if let group {
                    try await chats.updateGroup(group, to: draft)
                    await background.apply(to: .group(group), on: chats, over: root)
                    return chats.groups.first { $0.id == group.id }.map { ($0, places[place]) }
                }
                let made = try await chats.createGroup(draft)
                await created?(made, places[place])
                await background.apply(to: .group(made), on: chats, over: root)
                return (made, places[place])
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
          <ScrollViewer x:Name="Form" HorizontalScrollMode="Disabled" HorizontalScrollBarVisibility="Disabled"
                        HorizontalContentAlignment="Stretch">
            <StackPanel Spacing="16" Padding="0,4,12,4">
              <ComboBox x:Name="Location" Header="Location" HorizontalAlignment="Stretch" Visibility="Collapsed"/>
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
              <StackPanel Spacing="6">
                <ComboBox x:Name="Archive" Header="Archive Automatically" HorizontalAlignment="Stretch"/>
                <TextBox x:Name="Deadline" Header="Local date and time (YYYY-MM-DD HH:mm)" Visibility="Collapsed"/>
              </StackPanel>
              <Grid x:Name="BackgroundSlot"/>
              <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed"
                         Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
            </StackPanel>
          </ScrollViewer>
        </ContentDialog>
        """
    }
}
