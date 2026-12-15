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
        for lent in harnesses { harness.items.append(lent.profileName.map { "\(lent.providerName) (\($0))" } ?? lent.providerName) }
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
        preview.children.append(BotAvatar.element(picture, name: draft.name, size: 56))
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
          <ScrollViewer MaxHeight="560">
            <StackPanel Spacing="12" MinWidth="380">
              <StackPanel Orientation="Horizontal" Spacing="16">
                <Grid x:Name="Preview" Width="56" Height="56" VerticalAlignment="Top"/>
                <StackPanel Spacing="8">
                  <StackPanel Orientation="Horizontal" Spacing="8">
                    <ComboBox x:Name="Symbol" Header="Symbol" MinWidth="80"/>
                    <ComboBox x:Name="Colour" Header="Colour" MinWidth="80"/>
                  </StackPanel>
                  <StackPanel x:Name="PictureButtons" Orientation="Horizontal" Spacing="8"/>
                </StackPanel>
              </StackPanel>
              <TextBox x:Name="Name" Header="Name"/>
              <TextBox x:Name="About" Header="Description" PlaceholderText="What it is for"/>
              <TextBox x:Name="Backstory" Header="Backstory" AcceptsReturn="True" TextWrapping="Wrap" Height="96"/>
              <ComboBox x:Name="Harness" Header="Harness" HorizontalAlignment="Stretch"/>
              <StackPanel Orientation="Horizontal" Spacing="8">
                <ComboBox x:Name="Model" Header="Model" MinWidth="200"/>
                <ComboBox x:Name="Effort" Header="Effort" MinWidth="140"/>
              </StackPanel>
              <TextBlock x:Name="Problem" TextWrapping="Wrap" Visibility="Collapsed"
                         Foreground="{ThemeResource SystemFillColorCriticalBrush}"/>
            </StackPanel>
          </ScrollViewer>
        </ContentDialog>
        """
    }
}
