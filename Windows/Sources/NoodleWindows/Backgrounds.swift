// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubClient
import HubLink
import NoodleWallpaperCore
import UWP
import WindowsFoundation
import WinUI

/// A conversation's background as the pane draws it: one of Noodle's gradients, or a picture on this PC.
struct ShownBackground: Equatable {
    var preset: ConversationBackgroundPreset?
    var picture: URL?

    /// Nothing for none, nor for a background this PC cannot draw yet, such as a picture still on its Hub, a video or a
    /// shader: the conversation keeps the window's own canvas.
    init?(preset: ConversationBackgroundPreset? = nil, picture: URL? = nil) {
        guard preset != nil || picture != nil else { return nil }
        self.preset = picture == nil ? preset : nil
        self.picture = picture
    }

    init?(_ kept: LinkBackground?, picture: URL?) {
        self.init(preset: kept?.preset.flatMap(ConversationBackgroundPreset.init(rawValue:)), picture: picture)
    }
}

/// The background behind a conversation and in the choosers' previews. A gradient is drawn as the Mac draws a preset, a
/// diagonal of its three colours with a soft glow of the middle one; a picture fills the space. Over either lies a wash of
/// the window's own base colour, light or dark as Windows is set, and messages sit on acrylic cards, as Windows apps
/// put content over a picture, so words stay clear in both.
@MainActor enum BackgroundArt {
    static func element(_ background: ShownBackground) -> UIElement {
        Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" IsHitTestVisible="False">
          \(art(background))
          <Grid Background="{ThemeResource SolidBackgroundFillColorBaseBrush}" Opacity="0.4"/>
        </Grid>
        """) as! UIElement
    }

    /// A gradient in a circle, as the choosers offer each.
    static func swatch(_ preset: ConversationBackgroundPreset, size: Double) -> String {
        """
        <Grid Width="\(size)" Height="\(size)" CornerRadius="\(size / 2)" BorderThickness="1"
              BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}">\(gradient(preset))</Grid>
        """
    }

    /// The layers that draw `background`, without the wash.
    static func art(_ background: ShownBackground) -> String {
        if let picture = background.picture {
            return """
            <Grid><Grid.Background><ImageBrush Stretch="UniformToFill" ImageSource="\(MessageText.escaped(picture.absoluteString))"/></Grid.Background></Grid>
            """
        }
        return background.preset.map(gradient) ?? ""
    }

    private static func gradient(_ preset: ConversationBackgroundPreset) -> String {
        let colours = preset.stops.map { String(format: "%02X%02X%02X", Int($0.red * 255), Int($0.green * 255), Int($0.blue * 255)) }
        let stops = colours.enumerated().map { "<GradientStop Color=\"#\($0.element)\" Offset=\"\(Double($0.offset) / Double(max(1, colours.count - 1)))\"/>" }
        let glow = colours[colours.count / 2]
        return """
        <Grid>
          <Grid><Grid.Background><LinearGradientBrush StartPoint="0,0" EndPoint="1,1">\(stops.joined())</LinearGradientBrush></Grid.Background></Grid>
          <Grid><Grid.Background>
            <RadialGradientBrush Center="0.85,0.5" GradientOrigin="0.85,0.5" RadiusX="0.7" RadiusY="0.6">
              <GradientStop Color="#80\(glow)" Offset="0"/><GradientStop Color="#00\(glow)" Offset="1"/>
            </RadialGradientBrush>
          </Grid.Background></Grid>
        </Grid>
        """
    }

    /// A message, or a notice, on an acrylic card over a background.
    static func card(_ content: UIElement, notice: Bool) -> UIElement {
        let card = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Background="{ThemeResource AcrylicInAppFillColorDefaultBrush}"
              BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}" BorderThickness="1" CornerRadius="8" \(
              notice ? #"HorizontalAlignment="Center" Padding="12,0" Margin="0,4""# : #"Padding="12,0" Margin="0,3""#)/>
        """) as! Grid
        card.children.append(content)
        return card
    }
}

/// A picture as a conversation's background: a JPEG at most 2560 pixels on its longer side and turned upright, as Noodle
/// keeps every still background. Made with Windows' own imaging: without ImageIO, NoodleCore keeps a JPEG as it comes.
enum BackgroundPicture {
    /// The largest picture taken, as on the Mac.
    static let limit = 50 * 1024 * 1024

    /// The JPEG, in a folder of its own that the caller removes once it is kept; `discard(_:)` does that.
    static func prepare(_ source: URL) async throws -> URL {
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, size <= limit else { throw ConversationBackgroundError.invalidImage }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noodle-background-\(Foundation.UUID().uuidString)",
                                                                                  isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            guard let input = try await StorageFile.getFileFromPathAsync(path(of: source)).get(),
                  let reading = try await input.openAsync(.read).get() else { throw ConversationBackgroundError.invalidImage }
            defer { try? reading.close() }
            guard let decoder = try await BitmapDecoder.createAsync(reading).get() else { throw ConversationBackgroundError.invalidImage }
            let transform = BitmapTransform()
            let longer = max(decoder.pixelWidth, decoder.pixelHeight)
            if longer > 2560 {
                let scale = 2560 / Double(longer)
                transform.scaledWidth = max(1, UInt32(Double(decoder.pixelWidth) * scale))
                transform.scaledHeight = max(1, UInt32(Double(decoder.pixelHeight) * scale))
                transform.interpolationMode = .fant
            }
            guard let bitmap = try await decoder.getSoftwareBitmapAsync(.bgra8, .ignore, transform, .respectExifOrientation,
                                                                       .colorManageToSRgb).get(),
                  let place = try await StorageFolder.getFolderFromPathAsync(path(of: folder)).get(),
                  let output = try await place.createFileAsync("wallpaper.jpg", .replaceExisting).get(),
                  let writing = try await output.openAsync(.readWrite).get() else { throw ConversationBackgroundError.invalidImage }
            defer { try? writing.close() }
            guard let encoder = try await BitmapEncoder.createAsync(BitmapEncoder.jpegEncoderId, writing).get() else {
                throw ConversationBackgroundError.invalidImage
            }
            try encoder.setSoftwareBitmap(bitmap)
            try await encoder.flushAsync().get()
            return folder.appendingPathComponent("wallpaper.jpg")
        } catch {
            try? FileManager.default.removeItem(at: folder)
            NoodleApp.log.error("A picture could not become a background: \(String(describing: error), privacy: .public)")
            throw ConversationBackgroundError.invalidImage
        }
    }

    static func discard(_ picture: URL) {
        try? FileManager.default.removeItem(at: picture.deletingLastPathComponent())
    }

    private static func path(of url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }
}

/// What a background chooser holds: none, one of Noodle's gradients, the picture the conversation has, or a picture
/// chosen here, made a JPEG and the conversation's once saved.
enum BackgroundChoice: Equatable {
    case none
    case preset(ConversationBackgroundPreset)
    /// Where the conversation's picture is on this PC, once it is here; nil for one not here yet, a video or a shader.
    case kept(URL?)
    case picture(URL)

    /// The conversation's background as it is now.
    @MainActor init(_ thread: HubThread, on chats: any ConversationEditing) {
        if thread.background?.media != nil {
            self = .kept(chats.backgroundPicture(of: thread))
        } else if let preset = thread.background?.preset.flatMap(ConversationBackgroundPreset.init(rawValue:)) {
            self = .preset(preset)
        } else {
            self = .none
        }
    }

    var shown: ShownBackground? {
        switch self {
        case .none: nil
        case .preset(let preset): ShownBackground(preset: preset)
        case .kept(let picture): ShownBackground(picture: picture)
        case .picture(let picture): ShownBackground(picture: picture)
        }
    }

    var title: String {
        switch self {
        case .none: "None"
        case .preset(let preset): preset.name
        case .kept(let picture): picture == nil ? "Custom" : "Picture"
        case .picture: "Picture"
        }
    }
}

extension ConversationEditing {
    /// Makes the choice the conversation's background, for every device that shows it. The one it has is left alone.
    func apply(_ choice: BackgroundChoice, to thread: HubThread) async throws {
        switch choice {
        case .none: try await setBackground(preset: nil, for: thread)
        case .preset(let preset): try await setBackground(preset: preset.rawValue, for: thread)
        case .kept: break
        case .picture(let picture): try await setBackground(file: picture, for: thread)
        }
    }
}

/// What a background chooser holds, apart from its controls: the choice, a picture chosen that is still being made a
/// JPEG, and why the last picture was refused. Saving takes `settled()`, so a picture still being made is kept.
@MainActor final class BackgroundSelection {
    private(set) var choice: BackgroundChoice {
        didSet { if case .picture(let old) = oldValue, old != choice.pictureChosen { BackgroundPicture.discard(old) } }
    }
    /// Why the last picture chosen could not be a background, until the next choice.
    private(set) var problem: String?
    /// Runs after each change of choice, problem or preparation.
    var changed: (() -> Void)?
    private let prepare: @Sendable (URL) async throws -> URL
    private var preparing: Task<Void, Never>?
    /// Counts the choices made, so a picture made after another choice, or after the chooser is done, is not taken.
    private var attempt = 0
    private var isFinished = false

    init(_ choice: BackgroundChoice, prepare: @escaping @Sendable (URL) async throws -> URL = BackgroundPicture.prepare) {
        self.choice = choice
        self.prepare = prepare
    }

    /// A picture chosen is still being made a JPEG.
    var isPreparing: Bool { preparing != nil }

    func choose(_ choice: BackgroundChoice) {
        attempt += 1
        preparing = nil
        problem = nil
        self.choice = choice
        changed?()
    }

    /// Makes the picture at `source` the choice once it is a JPEG, or says why it cannot be.
    func pick(_ source: URL) {
        attempt += 1
        let current = attempt
        problem = nil
        preparing = Task { [weak self, prepare] in
            let made: Result<URL, Swift.Error>
            do { made = .success(try await prepare(source)) } catch { made = .failure(error) }
            guard let self, current == self.attempt, !self.isFinished else {
                if case .success(let picture) = made { BackgroundPicture.discard(picture) }
                if let self, current == self.attempt { self.preparing = nil }
                return
            }
            self.preparing = nil
            switch made {
            case .success(let picture): self.choice = .picture(picture)
            case .failure(let error): self.problem = error.localizedDescription
            }
            self.changed?()
        }
        changed?()
    }

    /// The choice once a picture still being made is ready: what saving keeps.
    func settled() async -> BackgroundChoice {
        while let preparing { await preparing.value }
        return choice
    }

    /// Removes a picture chosen here that was not kept, and one still being made; call once the chooser is done with.
    func finish() {
        isFinished = true
        if case .picture(let picture) = choice { BackgroundPicture.discard(picture) }
    }
}

/// Choosing a conversation's background, as the Mac's background sheet does: a preview of a conversation over it, Noodle's
/// gradients in a grid, a row of ten for each family, and Choose Picture… and None. Hosted in a dialog or a flyout.
@MainActor final class BackgroundChooser {
    let panel: StackPanel
    let selection: BackgroundSelection
    var choice: BackgroundChoice { selection.choice }
    /// Runs after each change of choice, problem or preparation.
    var changed: (() -> Void)?
    /// Runs before the picture picker opens, such as to close the flyout the chooser is in.
    var willPick: (() -> Void)?
    private let pickPicture: () async -> URL?
    private let art: Grid
    private let presets: GridView
    private let none = Button(), choose = Button()
    private let problem: TextBlock
    private let preparing: Grid
    private var filling = false

    init(_ choice: BackgroundChoice, pickPicture: @escaping () async -> URL?) {
        selection = BackgroundSelection(choice)
        self.pickPicture = pickPicture
        panel = Xaml.load(Self.layout) as! StackPanel
        art = Xaml.find(panel, "Art")
        presets = Xaml.find(panel, "Presets")
        problem = Xaml.find(panel, "Problem")
        preparing = Xaml.find(panel, "Preparing")
        for preset in ConversationBackgroundPreset.allCases {
            presets.items.append(Xaml.load("""
            <GridViewItem xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" AutomationProperties.Name="\(preset.name)"
                          ToolTipService.ToolTip="\(preset.name)">\(BackgroundArt.swatch(preset, size: 28))</GridViewItem>
            """))
        }
        presets.selectionChanged.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, !self.filling else { return }
                let index = Int(self.presets.selectedIndex)
                let all = ConversationBackgroundPreset.allCases
                guard all.indices.contains(index) else { return }
                self.selection.choose(.preset(all[index]))
            }
        }
        // Made here: a click on a button found in markup does not always arrive.
        choose.content = "Choose Picture…"
        choose.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.choosePicture() } }
        none.content = "None"
        none.click.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.selection.choose(.none) } }
        let buttons: StackPanel = Xaml.find(panel, "Buttons")
        buttons.children.append(choose)
        buttons.children.append(none)
        selection.changed = { [weak self] in
            self?.show()
            self?.changed?()
        }
        show()
    }

    private func show() {
        art.children.clear()
        if let shown = choice.shown { art.children.append(BackgroundArt.element(shown)) }
        // Drawn as the conversation pane draws it: the name and each message on a card over a background, plain over none.
        (Xaml.find(panel, "HeaderCard") as Grid).visibility = choice.shown == nil ? .collapsed : .visible
        let messages: StackPanel = Xaml.find(panel, "Messages")
        messages.children.clear()
        for sample in Self.samples {
            let row = ConversationPane.messageElement(sample)
            messages.children.append(choice.shown == nil ? row : BackgroundArt.card(row, notice: false))
        }
        filling = true
        defer { filling = false }
        if case .preset(let preset) = choice {
            presets.selectedIndex = Int32(ConversationBackgroundPreset.allCases.firstIndex(of: preset) ?? -1)
        } else {
            presets.selectedIndex = -1
        }
        none.isEnabled = choice != .none
        choose.isEnabled = !selection.isPreparing
        preparing.visibility = selection.isPreparing ? .visible : .collapsed
        problem.text = selection.problem ?? ""
        problem.visibility = selection.problem == nil ? .collapsed : .visible
    }

    private func choosePicture() {
        willPick?()
        Task { @MainActor in
            guard let url = await pickPicture() else { return }
            selection.pick(url)
        }
    }

    private static var layout: String { """
    <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Spacing="12" Width="408">
      <Grid CornerRadius="8" BorderThickness="1" BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}"
            Background="{ThemeResource LayerFillColorDefaultBrush}">
        <Grid x:Name="Art"/>
        <Viewbox Stretch="Uniform" IsHitTestVisible="False" AutomationProperties.AccessibilityView="Raw">
          <Grid Width="560" Padding="0,0,0,8">
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            \(ConversationPane.headerCard(shown: true))
            <TextBlock Text="Noodle" Margin="24,16,24,12" Style="{StaticResource SubtitleTextBlockStyle}"/>
            <StackPanel x:Name="Messages" Grid.Row="1" Margin="24,0,20,0"/>
          </Grid>
        </Viewbox>
      </Grid>
      <GridView x:Name="Presets" SelectionMode="Single" AutomationProperties.Name="Backgrounds" Padding="0"
                ScrollViewer.VerticalScrollBarVisibility="Disabled">
        <GridView.ItemsPanel>
          <ItemsPanelTemplate><ItemsWrapGrid Orientation="Horizontal" MaximumRowsOrColumns="10"/></ItemsPanelTemplate>
        </GridView.ItemsPanel>
        <GridView.ItemContainerStyle>
          <Style TargetType="GridViewItem">
            <Setter Property="Margin" Value="0,0,4,4"/>
            <Setter Property="Padding" Value="0"/>
            <Setter Property="MinWidth" Value="36"/>
            <Setter Property="MinHeight" Value="36"/>
          </Style>
        </GridView.ItemContainerStyle>
      </GridView>
      <StackPanel Orientation="Horizontal" Spacing="8">
        <StackPanel x:Name="Buttons" Orientation="Horizontal" Spacing="8"/>
        <Grid x:Name="Preparing" Visibility="Collapsed">
          <ProgressRing IsActive="True" Width="16" Height="16" AutomationProperties.Name="Preparing Picture"/>
        </Grid>
      </StackPanel>
      <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed" Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
    </StackPanel>
    """ }

    /// The person and a bot, as the preview shows them.
    private static let samples = [
        ShownMessage(id: Foundation.UUID(), author: "You", picture: .person("Y"), createdAt: Date(), body: "Make this space your own.",
                     isNotice: false, isMine: true, attachments: [], reactions: [], delivery: nil, canReact: false,
                     canTryAgain: false, canDiscard: false),
        ShownMessage(id: Foundation.UUID(), author: "Noodle", picture: .bot(id: Foundation.UUID(), symbol: "sparkles", colour: 0, image: nil),
                     createdAt: Date(), body: "Looks good!", isNotice: false, isMine: false, attachments: [], reactions: [],
                     delivery: nil, canReact: false, canTryAgain: false, canDiscard: false),
    ]
}

private extension BackgroundChoice {
    var pictureChosen: URL? { if case .picture(let picture) = self { picture } else { nil } }
}

/// The Conversation Background row of the bot and group editors, as the Mac's: what the background is, and the chooser
/// in a flyout below it.
@MainActor final class BackgroundRow {
    let button: Button
    let chooser: BackgroundChooser
    private let initial: BackgroundChoice

    init(_ choice: BackgroundChoice, pickPicture: @escaping () async -> URL?) {
        initial = choice
        chooser = BackgroundChooser(choice, pickPicture: pickPicture)
        button = Xaml.load("""
        <Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                HorizontalAlignment="Stretch" HorizontalContentAlignment="Stretch" Padding="12,8"
                AutomationProperties.Name="Conversation Background">
          <Grid ColumnSpacing="12">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <FontIcon Glyph="&#xE91B;" FontSize="16" VerticalAlignment="Center"/>
            <TextBlock Grid.Column="1" Text="Conversation Background" VerticalAlignment="Center"/>
            <StackPanel Grid.Column="2" Orientation="Horizontal" Spacing="8" VerticalAlignment="Center">
              <Grid x:Name="Swatch" Width="20" Height="20" CornerRadius="10" BorderThickness="1"
                    BorderBrush="{ThemeResource CardStrokeColorDefaultBrush}"/>
              <TextBlock x:Name="Value" Foreground="{ThemeResource TextFillColorSecondaryBrush}" VerticalAlignment="Center"/>
            </StackPanel>
            <FontIcon Grid.Column="3" Glyph="&#xE70D;" FontSize="12" VerticalAlignment="Center"/>
          </Grid>
        </Button>
        """) as! Button
        let flyout = Flyout()
        flyout.content = chooser.panel
        button.flyout = flyout
        chooser.willPick = { [weak flyout] in try? flyout?.hide() }
        chooser.changed = { [weak self] in
            self?.show()
            self?.changed?()
        }
        show()
    }

    /// Runs after each change, for the editor to call `report(to:)` and to keep Create or Save off while a picture is
    /// being made.
    var changed: (() -> Void)?
    var isPreparing: Bool { chooser.selection.isPreparing }
    /// The refusal last shown in the editor's Problem line.
    private var reported: String?

    /// Shows why a picture was refused in the editor's own Problem line, as the flyout is closed by then, and takes it
    /// away once another choice is made.
    func report(to line: TextBlock) {
        if let problem = chooser.selection.problem {
            line.text = problem
            line.visibility = .visible
            reported = problem
        } else if let reported, line.text == reported {
            line.visibility = .collapsed
            self.reported = nil
        }
    }

    /// Sets the background chosen, once the bot or group it is for is saved; one that cannot be set says why, as the
    /// rest is saved already.
    func apply(to thread: HubThread, on chats: any ConversationEditing, over root: UIElement) async {
        let choice = await chooser.selection.settled()
        guard choice != initial else { return }
        do { try await chats.apply(choice, to: thread) } catch {
            await Dialog.tell("The background didn't change", error.localizedDescription, over: root)
        }
    }

    func finish() { chooser.selection.finish() }

    private func show() {
        let swatch: Grid = Xaml.find(button, "Swatch")
        swatch.children.clear()
        if let shown = chooser.choice.shown { swatch.children.append(Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">\(BackgroundArt.art(shown))</Grid>
            """) as! UIElement) }
        swatch.visibility = chooser.choice.shown == nil ? .collapsed : .visible
        let value: TextBlock = Xaml.find(button, "Value")
        let title = isPreparing ? "Preparing…" : chooser.choice.title
        value.text = title
        try? AutomationProperties.setName(button, "Conversation Background: \(title)")
    }
}
