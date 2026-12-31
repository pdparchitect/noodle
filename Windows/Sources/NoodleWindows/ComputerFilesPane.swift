// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import ProgressText
import HubLink
import NoodleCore
import Observation
import UWP
import WinAppSDK
import WindowsFoundation
import WinUI

/// Kept with the computer window, including when a different part of it is showing.
@MainActor final class ComputerFilesPane {
    let root: Grid
    private let window: Window
    private let model: HubFilesModel
    private var files: HubComputerFiles { model.files }
    private let list: ListView
    private var operation: Task<Void, Never>?
    private var closed = false
    private var filling = false
    private let context = MenuFlyout()

    init(window: Window, files: HubComputerFiles) {
        self.window = window
        model = HubFilesModel(files: files)
        root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Padding="16,8,16,12" RowSpacing="10"
              Background="{ThemeResource LayerFillColorDefaultBrush}" AllowDrop="True">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
          <Grid ColumnSpacing="12">
            <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <StackPanel Orientation="Horizontal" Spacing="4">
              <Button x:Name="Back" AutomationProperties.Name="Back" ToolTipService.ToolTip="Back"><FontIcon Glyph="&#xE72B;" FontSize="15"/></Button>
              <Button x:Name="Forward" AutomationProperties.Name="Forward" ToolTipService.ToolTip="Forward"><FontIcon Glyph="&#xE72A;" FontSize="15"/></Button>
              <Button x:Name="Up" AutomationProperties.Name="Up" ToolTipService.ToolTip="Up"><FontIcon Glyph="&#xE74A;" FontSize="15"/></Button>
              <Button x:Name="Home" AutomationProperties.Name="Home" ToolTipService.ToolTip="Home"><FontIcon Glyph="&#xE80F;" FontSize="15"/></Button>
              <Button x:Name="Top" AutomationProperties.Name="Filesystem" ToolTipService.ToolTip="Filesystem" Content="/"/>
            </StackPanel>
            <TextBlock Grid.Column="1" x:Name="Path" VerticalAlignment="Center" IsTextSelectionEnabled="True" TextTrimming="CharacterEllipsis"/>
            <Button Grid.Column="2" x:Name="Refresh" AutomationProperties.Name="Refresh" ToolTipService.ToolTip="Refresh (F5)"><FontIcon Glyph="&#xE72C;" FontSize="15"/></Button>
          </Grid>
          <ScrollViewer Grid.Row="1" HorizontalScrollMode="Enabled" HorizontalScrollBarVisibility="Auto" VerticalScrollMode="Disabled" VerticalScrollBarVisibility="Disabled">
            <StackPanel Orientation="Horizontal" Spacing="6">
              <Button x:Name="NewFolder" Content="New folder"/>
              <Button x:Name="Upload" Content="Upload"/>
              <Button x:Name="Download" Content="Download"/>
              <Button x:Name="OpenFolder" Content="Open folder"/>
              <Button x:Name="Rename" Content="Rename"/>
              <Button x:Name="Duplicate" Content="Duplicate"/>
              <Button x:Name="Delete" Content="Delete"/>
              <CheckBox x:Name="Hidden" Content="Show hidden files" Margin="10,0,0,0"/>
            </StackPanel>
          </ScrollViewer>
          <Grid Grid.Row="2" Padding="16,0" ColumnSpacing="12">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="180"/><ColumnDefinition Width="100"/></Grid.ColumnDefinitions>
            <TextBlock Text="Name" Style="{StaticResource BodyStrongTextBlockStyle}"/>
            <TextBlock Grid.Column="1" Text="Date modified" Style="{StaticResource BodyStrongTextBlockStyle}"/>
            <TextBlock Grid.Column="2" Text="Size" TextAlignment="Right" Style="{StaticResource BodyStrongTextBlockStyle}"/>
          </Grid>
          <ListView Grid.Row="3" x:Name="List" SelectionMode="Extended" AutomationProperties.Name="Files"/>
          <TextBlock Grid.Row="3" x:Name="Empty" IsHitTestVisible="False" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          <Grid Grid.Row="4" x:Name="Progress" ColumnSpacing="14" Visibility="Collapsed">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <StackPanel Spacing="6" VerticalAlignment="Center">
              <TextBlock x:Name="Transfer" Typography.NumeralAlignment="Tabular" TextTrimming="CharacterEllipsis"/>
              <ProgressBar x:Name="Amount" Maximum="1" AutomationProperties.Name="Transfer progress"/>
            </StackPanel>
            <Button Grid.Column="1" x:Name="Cancel" Content="Cancel"/>
          </Grid>
          <TextBlock Grid.Row="5" x:Name="Status" TextWrapping="Wrap" IsTextSelectionEnabled="True"/>
        </Grid>
        """) as! Grid
        list = Xaml.find(root, "List")
        for action in commands {
            Xaml.onClick(root, action) { [weak self] _, _ in MainActor.assumeIsolated { self?.perform(action) } }
        }
        Xaml.onClick(root, "Cancel") { [weak self] _, _ in MainActor.assumeIsolated { self?.files.cancelTransfer() } }
        let hidden: CheckBox = Xaml.find(root, "Hidden")
        hidden.click.addHandler { [weak self] sender, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.showsHidden = (sender as? CheckBox)?.isChecked == true
                self.fill()
            }
        }
        list.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.selected() } }
        context.opening.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.fillContextMenu() } }
        list.contextFlyout = context
        list.previewKeyDown.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let args else { return }
                switch args.key.rawValue {
                case 0x0D: self?.perform("OpenFolder")
                case 0x71: self?.perform("Rename")
                case 0x74: self?.perform("Refresh")
                case 0x2E: self?.perform("Delete")
                case 0x08: self?.perform("Back")
                default: return
                }
                args.handled = true
            }
        }
        root.dragOver.addHandler { [weak self] _, args in
            MainActor.assumeIsolated { if self?.enabled("Upload") == true { args?.acceptedOperation = .copy } }
        }
        root.drop.addHandler { [weak self] _, args in
            MainActor.assumeIsolated {
                guard let self, self.enabled("Upload"), let args, let view = args.dataView else { return }
                let deferral = try? args.getDeferral()
                Task { @MainActor in
                    defer { try? deferral?.complete() }
                    guard let items = try? await view.getStorageItemsAsync().get() else { return }
                    let paths = (0..<items.size).compactMap { items.getAt($0)?.path }.filter { !$0.isEmpty }
                    self.perform("Upload", dropped: paths.map { URL(fileURLWithPath: $0) })
                }
            }
        }
    }

    func start() {
        trackProgress()
        update()
        perform("Home")
    }

    func close() {
        closed = true
        operation?.cancel()
        files.cancelTransfer()
    }

    private let commands = ["Back", "Forward", "Up", "Home", "Top", "Refresh", "NewFolder", "Upload",
                            "Download", "OpenFolder", "Rename", "Duplicate", "Delete"]

    private func enabled(_ command: String) -> Bool {
        !closed && operation == nil && (Xaml.find(root, command) as Button).isEnabled
    }

    private func selected() {
        guard !filling, let selected = list.selectedItems else { return }
        model.selection = Set((0..<selected.size).compactMap { index in
            guard let row = selected.getAt(index) as? Grid else { return nil }
            return (Xaml.find(row, "Name") as TextBlock).text
        })
        update()
    }

    private func update() {
        let chosen = model.files(named: model.selection)
        let only = chosen.count == 1 ? chosen.first : nil
        for command in commands {
            let available: Bool
            switch command {
            case "Back": available = !model.history.isEmpty
            case "Forward": available = !model.forwardHistory.isEmpty
            case "Up": available = files.isLoaded && !files.isAtTop
            case "Home", "Refresh": available = true
            case "Download", "Duplicate": available = only?.isPlainFile == true
            case "OpenFolder": available = only?.isFolder == true
            case "Rename": available = only != nil
            case "Delete": available = !chosen.isEmpty
            default: available = files.isLoaded
            }
            (Xaml.find(root, command) as Button).isEnabled = available && operation == nil
        }
        (Xaml.find(root, "Path") as TextBlock).text = files.isLoaded ? files.path : ""
        (Xaml.find(root, "Empty") as TextBlock).text = !files.isLoaded || list.items.size > 0 ? "" :
            files.files.isEmpty ? "This folder is empty." : "This folder only contains hidden files."
        (Xaml.find(root, "Status") as TextBlock).text = operation != nil ? "Working…" :
            files.problem ?? (chosen.isEmpty ? ProgressText.items(Int(list.items.size)) : "\(chosen.count) selected")
    }

    private func fillContextMenu() {
        context.items.clear()
        for name in ["OpenFolder", "Download", "Rename", "Duplicate", "Delete", "NewFolder", "Upload"] {
            let item = MenuFlyoutItem()
            item.text = (Xaml.find(root, name) as Button).content as? String ?? name
            item.isEnabled = enabled(name)
            item.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.perform(name) } }
            context.items.append(item)
        }
    }

    private func fill() {
        filling = true
        list.items.clear()
        for file in model.visible {
            let row = Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                  xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ColumnSpacing="12" Padding="0,8">
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="180"/><ColumnDefinition Width="100"/></Grid.ColumnDefinitions>
              <FontIcon x:Name="Icon" FontSize="18"/>
              <TextBlock Grid.Column="1" x:Name="Name" TextTrimming="CharacterEllipsis"/>
              <TextBlock Grid.Column="2" x:Name="Modified" TextTrimming="CharacterEllipsis" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
              <TextBlock Grid.Column="3" x:Name="Size" TextAlignment="Right" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            </Grid>
            """) as! Grid
            (Xaml.find(row, "Icon") as FontIcon).glyph = file.isFolder ? "\u{E8B7}" : file.kind == "symlink" ? "\u{E71B}" : "\u{E8A5}"
            (Xaml.find(row, "Name") as TextBlock).text = file.name
            (Xaml.find(row, "Modified") as TextBlock).text = file.modified.formatted(date: .numeric, time: .shortened)
            (Xaml.find(row, "Size") as TextBlock).text = file.isFolder ? "—" : Self.bytes(file.size)
            try? ToolTipService.setToolTip(row, file.name)
            let index = Int32(list.items.size)
            row.rightTapped.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, !self.model.selection.contains(file.name) else { return }
                    self.list.selectedIndex = index
                }
            }
            if file.isFolder {
                row.doubleTapped.addHandler { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        self?.list.selectedIndex = index
                        self?.perform("OpenFolder")
                    }
                }
            }
            list.items.append(row)
            if model.selection.contains(file.name) { list.selectedItems.append(row) }
        }
        filling = false
        selected()
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private func trackProgress() {
        guard !closed else { return }
        let transfer = withObservationTracking { files.transfer } onChange: { [weak self] in
            Task { @MainActor in self?.trackProgress() }
        }
        (Xaml.find(root, "Progress") as Grid).visibility = transfer == nil ? .collapsed : .visible
        guard let transfer else { return }
        (Xaml.find(root, "Amount") as ProgressBar).isIndeterminate = transfer.copying
        if transfer.copying {
            (Xaml.find(root, "Transfer") as TextBlock).text = transfer.copyMessage
            return
        }
        (Xaml.find(root, "Amount") as ProgressBar).value = transfer.fraction
        (Xaml.find(root, "Transfer") as TextBlock).text =
            "\(transfer.isUpload ? "Uploading" : "Downloading") \(transfer.name) · \(ProgressText.transfer(transfer.done, of: transfer.total))"
    }

    private func perform(_ command: String, dropped: [URL]? = nil) {
        guard enabled(command) else { return }
        let chosen = model.files(named: model.selection)
        operation = Task {
            await run(command, chosen: chosen, dropped: dropped)
            operation = nil
            if !closed { fill() }
        }
        update()
    }

    private func run(_ command: String, chosen: [LinkComputerFile], dropped: [URL]?) async {
        guard !closed else { return }
        switch command {
        case "Back": await model.goBack()
        case "Forward": await model.goForward()
        case "Up": if let path = HubComputerFiles.parent(of: files.path) { await model.go(to: path) }
        case "Home": await model.go(to: "~")
        case "Top": await model.go(to: "/")
        case "Refresh": await files.refresh()
        case "OpenFolder": if let folder = chosen.first { await model.go(to: files.path(of: folder.name)) }
        case "NewFolder": await name(nil)
        case "Rename": if let file = chosen.first { await name(file) }
        case "Duplicate": if let file = chosen.first { await files.duplicate(file) }
        case "Delete":
            let title = chosen.count == 1 ? "Delete \(chosen[0].name)?" : "Delete \(chosen.count) items?"
            let explanation = "This permanently deletes the selected files and empty folders on the computer. Folders containing files cannot be deleted here."
            if await Dialog.ask(title, explanation, confirm: "Delete", over: root) == .primary, !closed {
                await files.delete(chosen)
            }
        case "Upload":
            let urls: [URL]
            if let dropped { urls = dropped } else { urls = await MainWindow.pickFiles(for: window) }
            if !closed { await model.upload(urls) }
        case "Download": if let file = chosen.first { await download(file) }
        default: break
        }
    }

    private func name(_ file: LinkComputerFile?) async {
        let dialog = Dialog.load("""
        <ContentDialog xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Style="{StaticResource DefaultContentDialogStyle}"
                       Title="\(file == nil ? "New folder" : "Rename")" PrimaryButtonText="Save" CloseButtonText="Cancel" DefaultButton="Primary">
          <TextBox x:Name="Name" Header="Name" Width="300"/>
        </ContentDialog>
        """, over: root)
        let field: TextBox = Xaml.find(dialog, "Name")
        field.text = file?.name ?? "Untitled Folder"
        dialog.isPrimaryButtonEnabled = files.canName(field.text, renaming: file)
        field.textChanged.addHandler { [weak dialog, weak self] sender, _ in
            MainActor.assumeIsolated {
                dialog?.isPrimaryButtonEnabled = self?.files.canName((sender as? TextBox)?.text ?? "", renaming: file) == true
            }
        }
        guard await Dialog.show(dialog) == .primary, !closed, files.canName(field.text, renaming: file) else { return }
        if let file { await files.rename(file, to: field.text) } else { await files.makeFolder(named: field.text) }
    }

    private func download(_ file: LinkComputerFile) async {
        guard let id = window.appWindow?.id, files.canName(file.name, renaming: file), !file.name.contains(":") else {
            files.problem = "This file name cannot be used on Windows."
            return
        }
        let picker = FileSavePicker(id)
        picker.suggestedFileName = (file.name as NSString).deletingPathExtension
        let suffix = (file.name as NSString).pathExtension
        if !suffix.isEmpty { picker.defaultFileExtension = "." + suffix }
        do {
            guard let chosen = try await picker.pickSaveFileAsync().get(), !chosen.path.isEmpty, !closed,
                  let copy = await files.download(file) else { return }
            defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
            if !closed {
                let destination = URL(fileURLWithPath: chosen.path)
                try await Task.detached { try Self.save(copy, to: destination) }.value
            }
        } catch { files.problem = error.localizedDescription }
    }

    /// Windows has already asked before replacing a file. Keep it in place until the new bytes are ready.
    nonisolated static func save(_ copy: URL, to destination: URL) throws {
        let data = try Data(contentsOf: copy, options: .mappedIfSafe)
        try AtomicFile.write(data, to: destination)
        try DownloadedAttachment.mark(destination, by: "Noodle")
    }
}
