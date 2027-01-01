// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodletFormat
import WinUI

@MainActor enum NoodletSharing {
    static func show(_ item: LinkKeptNoodlet, on chats: HubChats, hubs: HubSource, root: FrameworkElement) {
        Task {
            do {
                let manifest = try JSONDecoder().decode(NoodletManifest.self, from: item.manifest)
                if let share = item.share {
                    if let permissions = NoodletPlayer.permissions(item.id, pairing: chats.pairing) {
                        let key = chats.pairing.hub?.key, person = chats.pairing.status?.userID
                        let choice = await Dialog.ask(manifest.title,
                            "Shared by \(share.ownerName).\n\n\(permissions)\n\nResetting closes this copy on this PC and asks again the next time it needs access.",
                            confirm: "Reset permissions", other: share.isOwner ? "Manage sharing" : nil, over: root)
                        guard chats.pairing.hub?.key == key, chats.pairing.status?.userID == person else { return }
                        if choice == .primary {
                            NoodletPlayer.resetPermissions(item.id, pairing: chats.pairing)
                            return
                        }
                        guard choice == .secondary, share.isOwner else { return }
                    }
                    if !share.isOwner {
                        await Dialog.tell(manifest.title, "Shared by \(share.ownerName).", over: root)
                        return
                    }
                    guard chats.isConnected, chats.pairing.status?.userID == share.ownerID else {
                        throw LinkError("Reconnect to \(chats.hubName) as the owner to manage this copy.")
                    }
                    let action = await Dialog.ask(manifest.title, "You shared this copy on \(chats.hubName). To update it, share the original again.",
                                                  confirm: "Change people", other: "Stop sharing", over: root)
                    switch action {
                    case .secondary:
                        guard await Dialog.ask("Stop sharing?", "Everyone will lose access to this copy on \(chats.hubName). The original stays in your Library.",
                                               confirm: "Stop sharing", over: root) == .primary else { return }
                        try await commit(.withdrawNoodlet(id: item.id), on: chats, owner: share.ownerID)
                    case .primary:
                        await chats.pairing.refresh(quietly: true)
                        guard chats.pairing.status?.acceptsNoodlets != nil else { throw LinkError("Update the Hub to share noodlets.") }
                        guard chats.pairing.status?.userID == share.ownerID,
                              case .noodlets(let listed, _, _) = try await chats.pairing.request(.noodlets),
                              let latest = listed.first(where: { $0.id == item.id })?.share,
                              latest.isOwner, latest.ownerID == share.ownerID else { throw LinkError("You no longer own this copy.") }
                        guard let audience = try await choosePeople(on: chats, current: latest.people, editing: true, root: root) else { return }
                        try await commit(.setNoodletPeople(id: item.id, people: audience.ids), on: chats, owner: share.ownerID)
                    default: return
                    }
                    hubs.refreshLibrary(on: chats)
                    return
                }
                guard manifest.isPrivate != true, item.streamOnly != true else { throw LinkError("This noodlet can’t be shared.") }
                guard chats.isConnected, let sourceUser = chats.pairing.status?.userID else { throw LinkError("Reconnect to \(chats.hubName) first.") }
                let connected = hubs.hubs.chats.filter { $0.isConnected }
                guard let target = await destination(connected, title: manifest.title, root: root),
                      let owner = target.pairing.status?.userID else { return }
                try checkSupport(target.pairing.status?.acceptsNoodlets)
                guard case .noodlets(let listed, _, let disabled) = try await target.pairing.request(.noodlets), disabled != true
                else { throw LinkError("The Hub couldn’t list your shared copies.") }
                let audience: Audience
                if ownedCopy(of: item.id, in: listed, by: owner) != nil {
                    guard await Dialog.ask("Update \(manifest.title)?", "Replace the files on \(target.hubName) for everyone who has access. People and saved data stay the same.",
                                           confirm: "Update", over: root) == .primary else { return }
                    audience = .update
                } else {
                    guard let choice = try await choosePeople(on: target, current: [], editing: false, root: root) else { return }
                    audience = choice
                }
                try await upload(item, from: chats, sourceUser: sourceUser, to: target, owner: owner,
                                 audience: audience, root: root)
                hubs.refreshLibrary(on: target)
                await Dialog.tell(manifest.title, "Shared on \(target.hubName). Manage access from the shared copy in Library.", over: root)
            } catch is CancellationError {
                return
            } catch {
                await Dialog.tell("Couldn’t finish sharing", error.localizedDescription, over: root)
            }
        }
    }

    static func ownedCopy(of source: UUID, in items: [LinkKeptNoodlet], by owner: UUID) -> LinkNoodletSharing? {
        items.lazy.compactMap(\.share).first { $0.isOwner && $0.ownerID == owner && $0.sourceID == source }
    }

    static func checkSupport(_ accepts: Bool?) throws {
        guard let accepts else { throw LinkError("Update the Hub to share noodlets.") }
        guard accepts else {
            throw LinkError("New copies and updates are off. Existing copies stay until removed. Ask the Hub admin to turn on “Allow Noodlet Sharing” under Noodlets in Hub settings, or enable applets.allow-sharing in noodled.yaml.")
        }
    }

    private static func commit(_ request: LinkRequest, on chats: HubChats, owner: UUID) async throws {
        guard chats.isConnected, chats.pairing.status?.userID == owner,
              case .done = try await chats.pairing.request(request) else { throw LinkError("The Hub didn’t confirm the change.") }
    }

    private static func destination(_ choices: [HubChats], title: String, root: FrameworkElement) async -> HubChats? {
        guard choices.count > 1 else { return choices.first }
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}"
                       Title="Share \(MessageText.escaped(title))" PrimaryButtonText="Next" CloseButtonText="Cancel">
          <ComboBox x:Name="Hub" Header="Share on" HorizontalAlignment="Stretch"/>
        </ContentDialog>
        """, over: root)
        let picker: ComboBox = Xaml.find(dialog, "Hub")
        for hub in choices { picker.items.append(hub.hubName) }
        picker.selectedIndex = 0
        guard await Dialog.show(dialog) == .primary, choices.indices.contains(Int(picker.selectedIndex)) else { return nil }
        return choices[Int(picker.selectedIndex)]
    }

    // A cancelled picker must never be interpreted as permission to send to everyone.
    struct Audience {
        let ids: [UUID]?

        // Existing copies keep their audience. An empty list rules out publishing a new
        // copy if the owner or an admin withdraws the original during preparation.
        static let update = Audience(ids: [])

        func payload(source: UUID, files: [String: Data]) throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            return try encoder.encode(LinkNoodletShare(sourceID: source, people: ids, files: files))
        }

        static func choice(everyone: Bool, selected: [UUID], removingOnly: Bool = false) -> Audience? {
            if removingOnly { return Audience(ids: selected) }
            if everyone { return Audience(ids: nil) }
            return selected.isEmpty ? nil : Audience(ids: selected)
        }
    }

    private static func choosePeople(on chats: HubChats, current: [UUID]?, editing: Bool, root: FrameworkElement) async throws -> Audience? {
        guard let owner = chats.pairing.status?.userID else { throw LinkError("Reconnect to the Hub.") }
        let removingOnly = editing && chats.pairing.status?.acceptsNoodlets == false
        let people = try await chats.people().filter { $0.id != owner && (!removingOnly || current?.contains($0.id) != false) }
        let help = removingOnly ? LinkNoodletSharing.removalAdvice :
            editing ? "Who can open this copy?" : "Only the noodlet files are sent. Personal saves, secrets and permissions stay behind."
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}"
                       Title="Share on \(MessageText.escaped(chats.hubName))" PrimaryButtonText="\(editing ? "Save" : "Share")" CloseButtonText="Cancel">
          <StackPanel Spacing="8">
            <TextBlock TextWrapping="Wrap" Text="\(MessageText.escaped(help))"/>
            <TextBlock x:Name="OwnerOnly" Text="Owner only" Visibility="Collapsed"/>
            <CheckBox x:Name="Everyone" Content="Everyone, including future members"/>
            <ScrollViewer MaxHeight="260"><StackPanel x:Name="People"/></ScrollViewer>
          </StackPanel>
        </ContentDialog>
        """, over: root)
        let everyone: CheckBox = Xaml.find(dialog, "Everyone")
        let ownerOnly: TextBlock = Xaml.find(dialog, "OwnerOnly")
        everyone.visibility = removingOnly ? .collapsed : .visible
        everyone.isChecked = !removingOnly && current == nil
        let list: StackPanel = Xaml.find(dialog, "People")
        let boxes = people.map { person in
            let box = CheckBox()
            box.content = person.name
            box.isChecked = removingOnly || current?.contains(person.id) == true
            list.children.append(box)
            return (person.id, box)
        }
        let update = { @MainActor [weak everyone, weak dialog, weak list, weak ownerOnly] in
            guard let everyone, let dialog, let list else { return }
            let all = everyone.isChecked == true
            list.visibility = all ? .collapsed : .visible
            let selected = (0..<list.children.size).compactMap { index -> UUID? in
                (list.children.getAt(index) as? CheckBox)?.isChecked == true ? people[Int(index)].id : nil
            }
            ownerOnly?.visibility = editing && !all && selected.isEmpty && (removingOnly || current == []) ? .visible : .collapsed
            dialog.isPrimaryButtonEnabled = removingOnly ? LinkNoodletSharing.narrows(selected, from: current) : all || !selected.isEmpty
        }
        for box in [everyone] + boxes.map({ $0.1 }) {
            box.click.addHandler { _, _ in MainActor.assumeIsolated { update() } }
        }
        update()
        guard await Dialog.show(dialog) == .primary else { return nil }
        let ids = boxes.filter { $0.1.isChecked == true }.map { $0.0 }
        return Audience.choice(everyone: everyone.isChecked == true, selected: ids, removingOnly: removingOnly)
    }

    private static func upload(_ item: LinkKeptNoodlet, from source: HubChats, sourceUser: UUID, to target: HubChats,
                               owner: UUID, audience: Audience, root: FrameworkElement) async throws {
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}"
                       Title="Sharing on \(MessageText.escaped(target.hubName))" CloseButtonText="Cancel">
          <StackPanel Spacing="12">
            <TextBlock x:Name="Status" Text="Preparing files…"/>
            <ProgressBar x:Name="Progress" IsIndeterminate="True" Maximum="1" AutomationProperties.Name="Upload progress"/>
          </StackPanel>
        </ContentDialog>
        """, over: root)
        let progress: ProgressBar = Xaml.find(dialog, "Progress")
        let status: TextBlock = Xaml.find(dialog, "Status")
        var finished = false
        let transfer = Task { @MainActor in
            defer {
                finished = true
                try? dialog.hide()
            }
            guard source.isConnected, source.pairing.status?.userID == sourceUser else { throw LinkError("Reconnect to the original Hub.") }
            let files = try await NoodletExport.files(item, on: source.pairing)
            try Task.checkCancellation()
            let data = try await Task.detached { try audience.payload(source: item.id, files: files) }.value
            try await LinkNoodletUpload.send(data) { request in
                guard source.pairing.status?.userID == sourceUser, target.isConnected,
                      target.pairing.status?.userID == owner else { throw LinkError("The Hub account changed. Try sharing again.") }
                try checkSupport(target.pairing.status?.acceptsNoodlets)
                return try await target.pairing.request(request)
            } progress: { fraction in
                progress.isIndeterminate = false
                progress.value = fraction
                status.text = "Uploading… \(Int(fraction * 100))%"
            }
        }
        _ = await Dialog.show(dialog, while: { !finished })
        if !finished { transfer.cancel() }
        try await transfer.value
    }

    /// Keep this list separate from Library. Admin visibility does not grant access to run a copy.
    static func administer(_ chats: HubChats, hubs: HubSource, root: FrameworkElement) async {
        do {
            guard let admin = chats.pairing.status?.userID, chats.pairing.status?.isAdmin == true,
                  case .noodlets(let copies, _, _) = try await chats.pairing.request(.adminNoodlets)
            else { throw LinkError("Reconnect to this Hub as an admin.") }
            guard !copies.isEmpty else {
                await Dialog.tell("Shared Noodlets", "No one has shared a copy on this Hub.", over: root)
                return
            }
            let dialog = Dialog.load("""
            <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                           xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}"
                           Title="Shared Noodlets" PrimaryButtonText="Remove…" IsPrimaryButtonEnabled="False" CloseButtonText="Close">
              <ListView x:Name="Copies" MaxHeight="350" SelectionMode="Single" AutomationProperties.Name="Shared copies"/>
            </ContentDialog>
            """, over: root)
            let list: ListView = Xaml.find(dialog, "Copies")
            for item in copies {
                let title = try? JSONDecoder().decode(NoodletManifest.self, from: item.manifest).title
                list.items.append("\(title ?? "Noodlet") · \(item.share?.ownerName ?? "Unknown owner")")
            }
            list.selectionChanged.addHandler { [weak dialog, weak list] _, _ in
                MainActor.assumeIsolated { dialog?.isPrimaryButtonEnabled = (list?.selectedIndex ?? -1) >= 0 }
            }
            guard await Dialog.show(dialog) == .primary, copies.indices.contains(Int(list.selectedIndex)) else { return }
            let copy = copies[Int(list.selectedIndex)]
            let title = try JSONDecoder().decode(NoodletManifest.self, from: copy.manifest).title
            guard await Dialog.ask("Remove \(title)?", "Everyone will lose access to the copy shared by \(copy.share?.ownerName ?? "this person") on \(chats.hubName).",
                                   confirm: "Remove", over: root) == .primary else { return }
            try await commit(.withdrawNoodlet(id: copy.id), on: chats, owner: admin)
            hubs.refreshLibrary(on: chats)
        } catch {
            await Dialog.tell("Couldn’t manage shared noodlets", error.localizedDescription, over: root)
        }
    }
}
