import Foundation
import HubLink
import WindowsFoundation
import WinUI

/// New Bot and Edit Bot: its name, what it is for and its backstory, the harness, model and effort the Hub lends it,
/// and its icon, a symbol on a colour or a picture. It saves through HubClient once the Hub takes it.
@MainActor final class BotEditor {
    private let chats: any ConversationEditing
    private let bot: LinkBot?
    private var draft: LinkBotDraft
    private let harnesses: [LinkHarness]
    private let dialog: ContentDialog
    private let name: TextBox, about: TextBox, backstory: TextBox
    private let harness: ComboBox, model: ComboBox, effort: ComboBox, symbol: ComboBox, colour: ComboBox
    private let preview: Grid, removePicture: Button, problem: TextBlock
    /// Asks the person for a picture, with the window's picker.
    private let pickPicture: () async -> URL?
    /// Set while lists are refilled, when their selection changes are the editor's own.
    private var filling = false

    /// Set while an editor is open.
    private static var isOpen = false

    /// Opens the editor for `bot`, or for a new bot on `chats`'s Hub. Returns the bot as the Hub saved it, if it did.
    /// Nothing while an editor is already open: asked for twice, as New Bot chosen through UI Automation is, it
    /// opens once.
    static func run(_ bot: LinkBot?, on chats: any ConversationEditing, over root: UIElement, pickPicture: @escaping () async -> URL?) async -> LinkBot? {
        guard !isOpen else { return nil }
        isOpen = true
        defer { isOpen = false }
        return await BotEditor(bot, on: chats, over: root, pickPicture: pickPicture).run()
    }

    private init(_ bot: LinkBot?, on chats: any ConversationEditing, over root: UIElement, pickPicture: @escaping () async -> URL?) {
        self.chats = chats
        self.bot = bot
        self.pickPicture = pickPicture
        harnesses = chats.harnesses(keeping: bot?.draft)
        let first = harnesses.first
        draft = bot?.draft ?? LinkBotDraft(name: "", provider: first?.provider ?? "", profile: first?.profile,
                                           avatarSymbolName: LinkBotDraft.symbols.randomElement(),
                                           avatarColorIndex: Int.random(in: 0..<BotAvatar.gradients.count))
        dialog = Dialog.load(Self.layout(title: bot == nil ? "New Bot" : "Edit Bot", save: bot == nil ? "Create" : "Save"), over: root)
        if let host = root as? FrameworkElement {
            let form: Grid = Xaml.find(dialog, "Form")
            form.width = min(604, max(260, host.actualWidth - 128))
            form.maxHeight = min(680, max(180, host.actualHeight - 224))
        }
        name = Xaml.find(dialog, "Name")
        about = Xaml.find(dialog, "About")
        backstory = Xaml.find(dialog, "Backstory")
        harness = Xaml.find(dialog, "Harness")
        model = Xaml.find(dialog, "Model")
        effort = Xaml.find(dialog, "Effort")
        symbol = Xaml.find(dialog, "Symbol")
        colour = Xaml.find(dialog, "Colour")
        preview = Xaml.find(dialog, "Preview")
        // Made here: a click on a button found in a dialog's markup does not always arrive.
        let choosePicture = Button()
        choosePicture.content = "Choose Picture…"
        removePicture = Button()
        removePicture.content = "Remove Picture"
        let pictureButtons: StackPanel = Xaml.find(dialog, "PictureButtons")
        if ((root as? FrameworkElement)?.actualWidth ?? 720) < 480 { pictureButtons.orientation = .vertical }
        pictureButtons.children.append(choosePicture)
        pictureButtons.children.append(removePicture)
        problem = Xaml.find(dialog, "Problem")
        name.text = draft.name
        about.text = draft.publicDescription
        backstory.text = draft.backstory
        fillLists()
        name.textChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.textChanged() } }
        harness.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.harnessChosen() } }
        model.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.modelChosen() } }
        effort.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.effortChosen() } }
        symbol.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.iconChosen() } }
        colour.selectionChanged.addHandler { [weak self] _, _ in MainActor.assumeIsolated { self?.iconChosen() } }
        choosePicture.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated { self?.choosePicture() }
        }
        removePicture.click.addHandler { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.draft.removePicture()
                self?.showIcon()
            }
        }
        textChanged()
        updateSignInHint()
        showIcon()
    }

    /// Shows the form until it is saved or cancelled; a save the Hub refuses says why and keeps the form open.
    private func run() async -> LinkBot? {
        while await Dialog.show(dialog) == .primary {
            draft.name = name.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.publicDescription = about.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.backstory = backstory.text.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                if let bot {
                    try await chats.update(bot, to: draft)
                    return chats.bots.first { $0.id == bot.id }
                }
                return try await chats.create(draft)
            } catch {
                problem.text = error.localizedDescription
                problem.visibility = .visible
            }
        }
        return nil
    }

    private func updateSignInHint(announce: Bool = false) {
        guard bot == nil, let runtime = chats as? LocalRuntime else { return }
        let hint: TextBlock = Xaml.find(dialog, "SignInHint")
        let message = runtime.creationHint(for: draft.provider)
        let changed = hint.text != (message ?? "")
        try? AutomationProperties.setHelpText(harness, message ?? "")
        hint.text = message ?? ""
        hint.visibility = message == nil ? .collapsed : .visible
        if announce, changed, let peer = try? FrameworkElementAutomationPeer.createPeerForElement(harness) {
            try? peer.raiseNotificationEvent(.other, .mostRecent, message ?? "Sign-in warning cleared.", "NewBot.Harness")
        }
    }

    private func textChanged() {
        dialog.isPrimaryButtonEnabled = !name.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !draft.provider.isEmpty
    }

    // MARK: Harness, model and effort

    private var chosenHarness: LinkHarness? {
        harnesses.first { $0.provider == draft.provider && $0.profile == draft.profile }
    }

    private func fillLists() {
        filling = true
        defer { filling = false }
        harness.items.clear()
        for (lent, profile) in zip(harnesses, LinkHarness.profileLabels(harnesses)) {
            harness.items.append(profile.map { "\(lent.providerName) (\($0))" } ?? lent.providerName)
        }
        harness.selectedIndex = Int32(harnesses.firstIndex { $0.provider == draft.provider && $0.profile == draft.profile } ?? -1)
        if harnesses.isEmpty { harness.placeholderText = "This Hub lends you no harness" }
        fillModels()
        symbol.items.clear()
        for name in LinkBotDraft.symbols {
            symbol.items.append(Xaml.load("""
            <FontIcon xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Glyph="\(BotAvatar.glyph(name))" FontSize="18"
                      AutomationProperties.Name="\(MessageText.escaped(name))"/>
            """))
        }
        symbol.selectedIndex = Int32(LinkBotDraft.symbols.firstIndex { $0 == draft.avatarSymbolName } ?? 0)
        colour.items.clear()
        for (index, (from, to)) in BotAvatar.gradients.enumerated() {
            colour.items.append(Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="20" Height="20"
                  AutomationProperties.Name="Colour \(index + 1)">
              <Ellipse>
                <Ellipse.Fill>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="\(from)" Offset="0"/>
                    <GradientStop Color="\(to)" Offset="1"/>
                  </LinearGradientBrush>
                </Ellipse.Fill>
              </Ellipse>
            </Grid>
            """))
        }
        colour.selectedIndex = Int32(BotAvatar.paletteIndex(draft.avatarColorIndex))
    }

    /// The chosen harness's models, Default first, and the chosen model's efforts.
    private func fillModels() {
        let wasFilling = filling
        filling = true
        defer { filling = wasFilling }
        let models = chosenHarness?.models ?? []
        model.items.clear()
        model.items.append("Default")
        for offered in models { model.items.append(offered.name) }
        model.selectedIndex = Int32(models.firstIndex { $0.id == draft.model }.map { $0 + 1 } ?? 0)
        model.isEnabled = !models.isEmpty
        let efforts = models.first { $0.id == draft.model }?.efforts ?? []
        effort.items.clear()
        effort.items.append("Default")
        for offered in efforts { effort.items.append(offered.name) }
        effort.selectedIndex = Int32(efforts.firstIndex { $0.id == draft.reasoningEffort }.map { $0 + 1 } ?? 0)
        effort.isEnabled = !efforts.isEmpty
    }

    private func harnessChosen() {
        guard !filling, harness.selectedIndex >= 0, Int(harness.selectedIndex) < harnesses.count else { return }
        let lent = harnesses[Int(harness.selectedIndex)]
        draft.provider = lent.provider
        updateSignInHint(announce: true)
        draft.profile = lent.profile
        draft.setModel(nil, on: lent)
        draft.reasoningEffort = nil
        fillModels()
        textChanged()
    }

    private func modelChosen() {
        guard !filling, let lent = chosenHarness else { return }
        let index = Int(model.selectedIndex)
        draft.setModel(index > 0 && index <= lent.models.count ? lent.models[index - 1].id : nil, on: lent)
        fillModels()
    }

    private func effortChosen() {
        guard !filling else { return }
        let efforts = chosenHarness?.models.first { $0.id == draft.model }?.efforts ?? []
        let index = Int(effort.selectedIndex)
        draft.reasoningEffort = index > 0 && index <= efforts.count ? efforts[index - 1].id : nil
    }

    // MARK: Icon

    private func iconChosen() {
        guard !filling else { return }
        if symbol.selectedIndex >= 0 { draft.avatarSymbolName = LinkBotDraft.symbols[Int(symbol.selectedIndex)] }
        if colour.selectedIndex >= 0 { draft.avatarColorIndex = Int(colour.selectedIndex) }
        showIcon()
    }

    private func showIcon() {
        preview.children.clear()
        let picture = Picture.bot(id: bot?.id ?? UUID(), symbol: draft.avatarSymbolName, colour: draft.avatarColorIndex,
                                  image: draft.avatarImageData)
        preview.children.append(BotAvatar.element(picture, name: draft.name, size: 64))
        removePicture.visibility = draft.hasPicture ? .visible : .collapsed
        symbol.isEnabled = !draft.hasPicture
        colour.isEnabled = !draft.hasPicture
    }

    /// The largest picture taken, as the Hub keeps pictures small.
    static let pictureLimit = 1_000_000

    private func choosePicture() {
        Task { @MainActor in
            guard let url = await pickPicture() else { return }
            guard let data = try? Data(contentsOf: url), data.count <= Self.pictureLimit else {
                problem.text = "Choose a picture under 1 MB."
                problem.visibility = .visible
                return
            }
            problem.visibility = .collapsed
            draft.avatarImageData = data
            draft.avatarImageDigest = nil
            showIcon()
        }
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
          <Grid x:Name="Form" RowSpacing="12">
            <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <ScrollViewer HorizontalScrollMode="Disabled" HorizontalScrollBarVisibility="Disabled"
                          HorizontalContentAlignment="Stretch">
              <StackPanel Spacing="16" Padding="0,4,12,4">
                <Grid ColumnSpacing="16" RowSpacing="12">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                  <Grid x:Name="Preview" Width="64" Height="64" VerticalAlignment="Center"/>
                  <TextBox x:Name="Name" Grid.Column="1" Header="Name" PlaceholderText="Bot name" VerticalAlignment="Center"/>
                  <StackPanel Grid.Row="1" Grid.ColumnSpan="2" Spacing="12" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}"
                              Padding="14" CornerRadius="8">
                    <Grid ColumnSpacing="12">
                      <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
                      <ComboBox x:Name="Symbol" Header="Symbol" HorizontalAlignment="Stretch"/>
                      <ComboBox x:Name="Colour" Grid.Column="1" Header="Colour" HorizontalAlignment="Stretch"/>
                    </Grid>
                    <StackPanel x:Name="PictureButtons" Orientation="Horizontal" Spacing="8"/>
                  </StackPanel>
                </Grid>
                <TextBox x:Name="About" Header="Description" PlaceholderText="What this bot does"/>
                <TextBox x:Name="Backstory" Header="Backstory" AcceptsReturn="True" TextWrapping="Wrap" MinHeight="120" MaxHeight="220"
                         PlaceholderText="How this bot should work and what it should know"/>
              </StackPanel>
            </ScrollViewer>
            <StackPanel Grid.Row="1" Spacing="8" Padding="0,0,12,0">
              <ComboBox x:Name="Harness" Header="Harness" HorizontalAlignment="Stretch"/>
              <TextBlock x:Name="SignInHint" TextWrapping="Wrap" Visibility="Collapsed"/>
              <Grid ColumnSpacing="12">
                <Grid.ColumnDefinitions><ColumnDefinition Width="3*"/><ColumnDefinition Width="2*"/></Grid.ColumnDefinitions>
                <ComboBox x:Name="Model" Header="Model" HorizontalAlignment="Stretch"/>
                <ComboBox x:Name="Effort" Grid.Column="1" Header="Effort" HorizontalAlignment="Stretch"/>
              </Grid>
              <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed"
                         Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
            </StackPanel>
          </Grid>
        </ContentDialog>
        """
    }
}
