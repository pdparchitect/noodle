// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire
import NoodleCore
import NoodleDocument
import NoodlePatch
import WinUI

/// Files only Noodle shows well, each in a window of its own: a patch as a review, and a Markdown document rendered or
/// as its source, as the Mac opens them. Anything else opens in the app Windows opens it with.
@MainActor final class FileViewer {
    /// A larger Markdown file opens in its own app, as it would take too long to lay out.
    static let maximumMarkdownBytes = 2 << 20
    private static var open: [Foundation.UUID: FileViewer] = [:]

    private let window = Window()
    private let root: Grid
    /// What it shows, held here for as long as the window is open: its controls' handlers do not hold it, or it would never go.
    private let content: FrameworkElement
    private let review: PatchReview?

    /// Closes every one, as Quit does, so none keeps Noodle running.
    static func closeAll() {
        AttachmentOpening.closeAll()
        for viewer in Array(open.values) { try? viewer.window.close() }
    }

    static func isPatch(_ attachment: ShownAttachment) -> Bool {
        attachment.isFile && attachment.voice == nil && Patch.isPatchFile(name: attachment.filename, mediaType: attachment.mediaType)
    }

    /// Opens the attachment here, or brings its window forward; false when it opens in another app. `chat` is the
    /// conversation it is in.
    static func show(_ attachment: ShownAttachment, file: URL, in chat: String) -> Bool {
        if let viewer = open[attachment.id] {
            try? viewer.window.activate()
            return true
        }
        guard attachment.isFile, attachment.voice == nil else { return false }
        let content: FrameworkElement, title: String
        var review: PatchReview?
        if isPatch(attachment), let patch = PatchCache.patchNow(at: file) {
            let conversation = chat.split(separator: "/").last.flatMap { Foundation.UUID(uuidString: String($0)) } ?? attachment.id
            let made = PatchReview(patch, viewed: viewed.viewed(attachment: attachment.id, in: conversation)) { paths in
                do { try viewed.save(paths, attachment: attachment.id, in: conversation) } catch {
                    NoodleApp.log.error("Which files were viewed was not kept: \(error.localizedDescription, privacy: .public)")
                }
            }
            review = made
            content = made.root
            title = patch.title(filename: attachment.filename)
        } else if MarkdownFile.isMarkdown(name: attachment.filename, mediaType: attachment.mediaType),
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumMarkdownBytes,
                  let text = (try? Data(contentsOf: file)).flatMap({ String(data: $0, encoding: .utf8) }) {
            content = document(text)
            title = attachment.filename
        } else {
            return false
        }
        let viewer = FileViewer(content, review: review, title: title, file: file)
        open[attachment.id] = viewer
        viewer.window.closed.addHandler { _, _ in MainActor.assumeIsolated { open[attachment.id] = nil } }
        try? viewer.window.activate()
        return true
    }

    /// The files of each patch ticked off, only on this PC, as the Mac keeps them.
    private static let viewed = PatchReviewStore(fileURL: HubSource.folder.appendingPathComponent("patch-reviews.json"),
                                                 write: { try AtomicFile.write($0, to: $1) })

    private init(_ content: FrameworkElement, review: PatchReview?, title: String, file: URL) {
        self.content = content
        self.review = review
        root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Background="{ThemeResource LayerFillColorDefaultBrush}">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <Grid Padding="20,12" ColumnSpacing="12">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBlock Text="\(MessageText.escaped(title))" Style="{StaticResource SubtitleTextBlockStyle}" TextTrimming="CharacterEllipsis"
                       VerticalAlignment="Center"/>
            <Button x:Name="OpenFile" Grid.Column="1" Content="Open in Default App"/>
          </Grid>
          <Grid x:Name="Body" Grid.Row="1"/>
        </Grid>
        """) as! Grid
        (Xaml.find(root, "Body") as Grid).children.append(content)
        window.title = title
        window.systemBackdrop = MicaBackdrop()
        window.content = root
        MainWindow.setIcon(of: window)
        try? window.appWindow?.resize(.init(width: 980, height: 900))
        Xaml.onClick(root, "OpenFile") { _, _ in MainActor.assumeIsolated { AttachmentView.open(file) } }
    }

    /// A Markdown document, no wider than reads comfortably, with its source a click away.
    private static func document(_ text: String) -> FrameworkElement {
        let view = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <SelectorBar x:Name="Mode" Margin="12,0" AutomationProperties.Name="Show">
            <SelectorBarItem x:Name="PreviewItem" Text="Preview" IsSelected="True"/>
            <SelectorBarItem x:Name="SourceItem" Text="Source"/>
          </SelectorBar>
          <ScrollViewer x:Name="Preview" Grid.Row="1" Padding="24,12,24,24"><Grid x:Name="Rendered" MaxWidth="860"/></ScrollViewer>
          <ScrollViewer x:Name="Source" Grid.Row="1" Padding="24,12,24,24" Visibility="Collapsed">
            <TextBlock x:Name="Text" MaxWidth="860" TextWrapping="Wrap" IsTextSelectionEnabled="True" FontFamily="Cascadia Mono, Consolas"/>
          </ScrollViewer>
        </Grid>
        """) as! Grid
        let rendered = StackPanel()
        rendered.spacing = 8
        for segment in MessageSegment.split(text) {
            switch segment {
            case .text(let text): rendered.children.append(MessageText.element(text))
            case .table(let table): rendered.children.append(TableView.element(table) { _ in })
            }
        }
        (Xaml.find(view, "Rendered") as Grid).children.append(rendered)
        (Xaml.find(view, "Text") as TextBlock).text = text
        Xaml.with(view, "Mode") { (control: SelectorBar) in
            control.selectionChanged.addHandler { [weak view] sender, _ in
                MainActor.assumeIsolated {
                    guard let view else { return }
                    let source = ((sender as? SelectorBar)?.selectedItem as? FrameworkElement)?.name == "SourceItem"
                    (Xaml.find(view, "Preview") as ScrollViewer).visibility = source ? .collapsed : .visible
                    (Xaml.find(view, "Source") as ScrollViewer).visibility = source ? .visible : .collapsed
                }
            }
        }
        return view
    }
}

/// A patch to review, as the Mac shows one: what it changes and its commits, then its files by folder, each unfolding to
/// its hunks, to tick off as viewed.
@MainActor final class PatchReview {
    let root: Grid
    private let patch: Patch
    private var viewed: Set<String>
    private var expanded: Set<String>
    /// Files whose every hunk shows rather than the first few.
    private var whole: Set<String> = []
    private var filter = ""
    private var hidesViewed = false
    private let save: (Set<String>) -> Void
    private let files: StackPanel
    /// How many hunks of a file, and lines of a hunk, show before the rest are asked for.
    private static let hunksShown = 3, linesShown = 400

    init(_ patch: Patch, viewed: Set<String>, save: @escaping (Set<String>) -> Void) {
        self.patch = patch
        self.viewed = viewed
        self.save = save
        // A patch of one file opens on it.
        expanded = patch.files.count == 1 ? Set(patch.files.map(\.path)).subtracting(viewed) : []
        let commits = patch.commits.enumerated().map { index, commit in
            let sha = commit.shortSHA.map { "   " + $0 } ?? ""
            let note = commit.flowingNote.map {
                #"<TextBlock Text="\#(Self.attribute($0))" TextWrapping="Wrap" IsTextSelectionEnabled="True" Style="{StaticResource CaptionTextBlockStyle}" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>"#
            } ?? ""
            return """
            <StackPanel Spacing="2">
              <TextBlock TextWrapping="Wrap"><Run Text="\(index + 1).  \(Self.attribute(commit.subject))" FontWeight="SemiBold"/><Run Text="\(sha)" FontFamily="Cascadia Mono, Consolas" FontSize="12"/></TextBlock>
              \(note)
            </StackPanel>
            """
        }
        root = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" RowSpacing="12">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <StackPanel Padding="20,0" Spacing="8">
            <TextBlock Text="\(Self.attribute(patch.summary))" TextWrapping="Wrap" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
            \(commits.isEmpty ? "" : """
            <Expander Header="Walkthrough · \(commits.count) \(commits.count == 1 ? "step" : "steps")" IsExpanded="True" HorizontalAlignment="Stretch"
                      HorizontalContentAlignment="Stretch">
              <ScrollViewer MaxHeight="220"><StackPanel Spacing="10">\(commits.joined())</StackPanel></ScrollViewer>
            </Expander>
            """)
          </StackPanel>
          <Grid Grid.Row="1" Padding="20,0" ColumnSpacing="12">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="220"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBlock x:Name="Progress" Style="{StaticResource BodyStrongTextBlockStyle}" VerticalAlignment="Center"/>
            <TextBox x:Name="Filter" Grid.Column="1" PlaceholderText="Filter files" AutomationProperties.Name="Filter files"/>
            <CheckBox x:Name="Hide" Grid.Column="2" Content="Hide viewed" MinWidth="0"/>
          </Grid>
          <ScrollViewer Grid.Row="2" Padding="20,0,20,20"><StackPanel x:Name="Files" Spacing="4"/></ScrollViewer>
        </Grid>
        """) as! Grid
        files = Xaml.find(root, "Files")
        Xaml.with(root, "Filter") { (control: TextBox) in
            control.textChanged.addHandler { [weak self] sender, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.filter = (sender as? TextBox)?.text ?? ""
                    self.draw()
                }
            }
        }
        Xaml.with(root, "Hide") { (control: CheckBox) in
            control.click.addHandler { [weak self] sender, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.hidesViewed = (sender as? CheckBox)?.isChecked == true
                    self.draw()
                }
            }
        }
        draw()
    }

    private func draw() {
        (Xaml.find(root, "Progress") as TextBlock).text = "\(patch.files.filter { viewed.contains($0.path) }.count) of \(patch.files.count) viewed"
        files.children.clear()
        let folders = shownFolders
        for (folder, shown) in folders {
            let all = patch.files.filter { $0.folder == folder }
            files.children.append(Self.note("\(folder.isEmpty ? "Top level" : folder)   \(all.filter { viewed.contains($0.path) }.count)/\(all.count)"))
            for file in shown { files.children.append(row(file)) }
        }
        if folders.isEmpty { files.children.append(Self.note(filter.isEmpty ? "Every file is viewed." : "No file matches “\(filter)”.")) }
    }

    private func row(_ file: Patch.File) -> FrameworkElement {
        let isViewed = viewed.contains(file.path), isOpen = expanded.contains(file.path)
        var badges = file.status == .modified ? [] : [file.status.rawValue]
        if file.isBinary { badges.append("binary") }
        if let mode = file.modeChange { badges.append(mode) }
        let row = Xaml.load("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                    CornerRadius="6" BorderThickness="1" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}"
                    BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}">
          <Grid Opacity="\(isViewed ? 0.62 : 1)">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <Button x:Name="Fold" HorizontalAlignment="Stretch" HorizontalContentAlignment="Stretch" Background="Transparent" BorderThickness="0"
                    Padding="12,8" ToolTipService.ToolTip="\(Self.attribute(file.oldPath.map { $0 == file.path ? $0 : "\($0) → \(file.path)" } ?? file.path))"
                    AutomationProperties.Name="\(Self.attribute(file.name)), \(isOpen ? "expanded" : "collapsed")">
              <Grid ColumnSpacing="10">
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <FontIcon Glyph="\(isOpen ? "&#xE70D;" : "&#xE76C;")" FontSize="10"/>
                <TextBlock Grid.Column="1" Text="\(Self.attribute(file.name))" FontFamily="Cascadia Mono, Consolas"/>
                <TextBlock Grid.Column="2" Text="\(Self.attribute(badges.joined(separator: " · ")))" Style="{StaticResource CaptionTextBlockStyle}"
                           VerticalAlignment="Center" Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
                <TextBlock Grid.Column="3" Style="{StaticResource CaptionTextBlockStyle}" VerticalAlignment="Center"><Run Text="+\(file.added)" Foreground="{ThemeResource SystemFillColorSuccessBrush}"/><Run Text="  −\(file.removed)" Foreground="{ThemeResource SystemFillColorCriticalBrush}"/></TextBlock>
              </Grid>
            </Button>
            <CheckBox x:Name="Viewed" Grid.Column="1" Content="Viewed" IsChecked="\(isViewed ? "True" : "False")" MinWidth="0" Margin="0,0,12,0"
                      AutomationProperties.Name="Viewed \(Self.attribute(file.name))"/>
          </Grid>
        </StackPanel>
        """) as! StackPanel
        Xaml.onClick(row, "Fold") { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.expanded.remove(file.path) == nil { self.expanded.insert(file.path) }
                self.redraw(file)
            }
        }
        Xaml.with(row, "Viewed") { (control: CheckBox) in
            control.click.addHandler { [weak self] sender, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Ticked files fold away.
                    if (sender as? CheckBox)?.isChecked == true { self.viewed.insert(file.path); self.expanded.remove(file.path) } else { self.viewed.remove(file.path) }
                    self.save(self.viewed)
                    self.draw()
                }
            }
        }
        if isOpen { for element in content(of: file) { row.children.append(element) } }
        return row
    }

    /// The files shown, by folder.
    private var shownFolders: [(folder: String, files: [Patch.File])] {
        let shown = patch.files.filter {
            (filter.isEmpty || $0.path.localizedCaseInsensitiveContains(filter)) && !(hidesViewed && viewed.contains($0.path))
        }
        return Dictionary(grouping: shown, by: \.folder).sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { ($0.key, $0.value) }
    }

    /// Only the file's own row, so the others keep their place.
    private func redraw(_ file: Patch.File) {
        // The rows in the list, each folder's name before its files.
        let rows = shownFolders.flatMap { [nil] + $0.files.map(Optional.some) }
        guard let index = rows.firstIndex(where: { $0?.path == file.path }) else { return draw() }
        files.children.setAt(UInt32(index), row(file))
    }

    private func content(of file: Patch.File) -> [FrameworkElement] {
        if file.isTooLarge { return [Self.note("Too large to show here: +\(file.added) −\(file.removed)")] }
        if file.hunks.isEmpty { return [Self.note(file.isBinary ? "Binary file" : file.modeChange.map { "Mode changed: \($0)" } ?? "No lines changed")] }
        let isWhole = whole.contains(file.path)
        let hunks = isWhole ? file.hunks[...] : file.hunks.prefix(Self.hunksShown)
        var elements = hunks.map { hunk in Self.hunk(hunk, commit: commit(of: hunk), lines: isWhole ? .max : Self.linesShown) }
        let more = file.hunks.count - hunks.count
        if more > 0 || (!isWhole && hunks.contains { $0.lines.count > Self.linesShown }) {
            let show = HarnessCards.button(more > 0 ? "Show \(more) More \(more == 1 ? "Hunk" : "Hunks")" : "Show Every Line")
            show.margin = Thickness(left: 12, top: 8, right: 12, bottom: 8)
            show.click.addHandler { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.whole.insert(file.path)
                    self.redraw(file)
                }
            }
            elements.append(show)
        }
        return elements
    }

    /// In a series, which commit made the change.
    private func commit(of hunk: Patch.Hunk) -> String {
        guard patch.commits.count > 1, let index = hunk.commit, patch.commits.indices.contains(index) else { return "" }
        return [patch.commits[index].shortSHA, patch.commits[index].subject].compactMap { $0 }.joined(separator: " ")
    }

    private static func hunk(_ hunk: Patch.Hunk, commit: String, lines limit: Int) -> FrameworkElement {
        let rows = hunk.lines.prefix(limit).map { line -> String in
            let (marker, back, fore): (String, String, String) = switch line.kind {
            case .added: ("+", ##"Background="{ThemeResource SystemFillColorSuccessBackgroundBrush}""##, "SystemFillColorSuccessBrush")
            case .removed: ("−", ##"Background="{ThemeResource SystemFillColorCriticalBackgroundBrush}""##, "SystemFillColorCriticalBrush")
            case .context: ("", "", "TextFillColorSecondaryBrush")
            }
            let words = line.text.replacingOccurrences(of: "\t", with: "    ") + (line.noNewlineAtEnd ? "  ⊘ no newline at end of file" : "")
            return """
            <Grid \(back)><Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="44"/><ColumnDefinition Width="24"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>\
            <TextBlock Text="\(line.oldNumber.map(String.init) ?? "")" Style="{StaticResource N}"/><TextBlock Grid.Column="1" Text="\(line.newNumber.map(String.init) ?? "")" Style="{StaticResource N}"/>\
            <TextBlock Grid.Column="2" Text="\(marker)" HorizontalAlignment="Center" FontFamily="Cascadia Mono, Consolas" FontSize="12" Foreground="{ThemeResource \(fore)}"/>\
            <TextBlock Grid.Column="3" Text="\(attribute(words))" TextWrapping="Wrap" IsTextSelectionEnabled="True" FontFamily="Cascadia Mono, Consolas" FontSize="12"/></Grid>
            """
        }
        return Xaml.words("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <StackPanel.Resources><Style x:Key="N" TargetType="TextBlock">
            <Setter Property="HorizontalAlignment" Value="Right"/><Setter Property="FontFamily" Value="Cascadia Mono, Consolas"/>
            <Setter Property="FontSize" Value="12"/><Setter Property="Opacity" Value="0.55"/></Style></StackPanel.Resources>
          <Grid Padding="12,4" ColumnSpacing="12" Background="{ThemeResource SubtleFillColorSecondaryBrush}">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBlock Text="\(attribute(hunk.header))" FontFamily="Cascadia Mono, Consolas" FontSize="12" TextTrimming="CharacterEllipsis"
                       Foreground="{ThemeResource AccentTextFillColorPrimaryBrush}"/>
            <TextBlock Grid.Column="1" Text="\(attribute(commit))" Style="{StaticResource CaptionTextBlockStyle}" MaxWidth="320" TextTrimming="CharacterEllipsis"
                       Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
          </Grid>
          \(rows.joined())
        </StackPanel>
        """) ?? MessageText.plain(([hunk.header] + hunk.lines.prefix(limit).map(\.patchText)).joined(separator: "\n"))
    }

    private static func note(_ words: String) -> TextBlock {
        let block = Xaml.load("""
        <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Margin="4,10,4,4" Style="{StaticResource CaptionTextBlockStyle}"
                   Foreground="{ThemeResource TextFillColorSecondaryBrush}"/>
        """) as! TextBlock
        block.text = words
        return block
    }

    private static func attribute(_ text: String) -> String { MessageText.escaped(text) }
}
