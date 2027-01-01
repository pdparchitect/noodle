// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubLink
import HubClient
import NoodleCore
import WinUI

/// A bot's picture as the Mac draws it: its own image when it has one, otherwise its symbol on one of six gradients
/// picked by its colour, and a person's initials for anyone else. Built from markup, so it needs no more projections.
enum BotAvatar {
    static func element(_ picture: Picture, name: String, size: Double) -> FrameworkElement {
        switch picture {
        case .bot(let id, let symbol, let colour, let image):
            if let image, let file = imageFile(image, for: id) {
                // PersonPicture shows initials through transparent pixels in the image.
                return Xaml.words("""
                <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                      Width="\(size)" Height="\(size)" AutomationProperties.Name="\(MessageText.escaped(name))">
                  <Ellipse>
                    <Ellipse.Fill>
                      <ImageBrush ImageSource="\(MessageText.escaped(file.absoluteString))" Stretch="UniformToFill"/>
                    </Ellipse.Fill>
                  </Ellipse>
                </Grid>
                """) ?? badge(glyph: glyph(symbol), colour: colour, size: size)
            }
            return badge(glyph: glyph(symbol), colour: colour, size: size)
        case .group(let id):
            return group(id, size: size)
        case .person(let name):
            return initials(name, size: size)
        }
    }

    /// A group: Segoe Fluent's People on a gradient that stays the same for the group from launch to launch.
    static func group(_ id: UUID, size: Double) -> FrameworkElement {
        let colour = withUnsafeBytes(of: id.uuid) { $0.reduce(0) { $0 + Int($1) } }
        return badge(glyph: "\u{E716}", colour: colour, size: size)
    }

    private static func badge(glyph: String, colour: Int, size: Double) -> FrameworkElement {
        let (from, to) = gradients[paletteIndex(colour)]
        return Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="\(size)" Height="\(size)">
          <Ellipse>
            <Ellipse.Fill>
              <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                <GradientStop Color="\(from)" Offset="0"/>
                <GradientStop Color="\(to)" Offset="1"/>
              </LinearGradientBrush>
            </Ellipse.Fill>
          </Ellipse>
          <FontIcon Glyph="\(glyph)" FontSize="\(size * 0.5)" Foreground="White"
                    HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Grid>
        """) as! FrameworkElement
    }

    private static func initials(_ name: String, size: Double) -> FrameworkElement {
        Xaml.words("""
        <PersonPicture xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       Width="\(size)" Height="\(size)" DisplayName="\(MessageText.escaped(name))"/>
        """) ?? PersonPicture()
    }

    /// The Mac's IconPalette: SwiftUI's blue and cyan, purple and pink, orange and yellow, mint and teal, indigo and
    /// blue, pink and orange. A bot's colour is any integer, wrapped onto the six as IconPalette.index(for:) does.
    static let gradients = [
        ("#007AFF", "#32ADE6"), ("#AF52DE", "#FF2D55"), ("#FF9500", "#FFCC00"),
        ("#00C7BE", "#30B0C7"), ("#5856D6", "#007AFF"), ("#FF2D55", "#FF9500"),
    ]

    static func paletteIndex(_ colour: Int) -> Int { Int(colour.magnitude % UInt(gradients.count)) }

    /// The Segoe Fluent Icons glyph nearest each symbol the Mac's bot icon editor offers; a star for any other.
    static func glyph(_ symbol: String?) -> String {
        switch symbol {
        case "sparkles": "\u{E794}"
        case "bolt.fill": "\u{E945}"
        case "brain.head.profile": "\u{EA80}"
        case "hammer.fill": "\u{E90F}"
        case "terminal.fill": "\u{E756}"
        case "magnifyingglass": "\u{E721}"
        case "shippingbox.fill": "\u{E7B8}"
        case "paintbrush.fill": "\u{E790}"
        case "checkmark.seal.fill": "\u{E930}"
        case "ladybug.fill": "\u{EBE8}"
        case "gearshape.2.fill": "\u{E713}"
        // A magic hat with sparkles: Segoe Fluent Icons has no wand.
        case "wand.and.stars": "\u{F133}"
        default: "\u{E735}"
        }
    }

    /// XAML loads a picture from a file, so each bot's image is written once to a cache named after its contents.
    private static func imageFile(_ data: Data, for id: UUID) -> URL? {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NoodleAvatars", isDirectory: true)
        let file = folder.appendingPathComponent("\(id.uuidString)-\(String(hash, radix: 16)).jpg")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try AtomicFile.write(data, to: file)
            return file
        } catch {
            return nil
        }
    }
}

extension HubChats {
    func assignments(_ kind: Tool, editing: UUID? = nil) -> [UUID: AssignedBots] {
        guard kind != .connection else { return [:] }
        let indexed = Dictionary(bots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [UUID: AssignedBots] = [:]
        if kind == .computer {
            for pc in computers { result[pc.id] = AssignedBots(ids: pc.botIDs, bots: indexed, editing: editing) }
        } else {
            for browser in browsers { result[browser.id] = AssignedBots(ids: browser.botIDs, bots: indexed, editing: editing) }
        }
        return result
    }
}

/// Only the faces and names that the row draws. Changes to a bot's work or unread count leave the row alone.
struct AssignedBots: Equatable {
    let users: CompanionUsers
    let pictures: [Picture]

    init?(ids: [UUID], bots: [UUID: LinkBot], editing: UUID? = nil) {
        guard !ids.isEmpty else { return nil }
        users = CompanionUsers(botIDs: ids, editing: editing) { bots[$0]?.draft.name }
        pictures = users.pictureIDs.compactMap { bots[$0].map(Picture.init) }
    }

    func label(_ text: String) -> String {
        [text, users.usage].compactMap { $0 }.joined(separator: ", ")
    }

    @MainActor func faces() -> StackPanel {
        let panel = Xaml.load("""
        <StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    Orientation="Horizontal" VerticalAlignment="Center" AutomationProperties.AccessibilityView="Raw"/>
        """) as! StackPanel
        for (index, picture) in pictures.enumerated() {
            let frame = Xaml.load("""
            <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" CornerRadius="14"
                  Background="{ThemeResource SolidBackgroundFillColorBaseBrush}" Padding="2" Margin="\(index == 0 ? 0 : -7),0,0,0"/>
            """) as! Grid
            frame.children.append(BotAvatar.element(picture, name: users.names[index], size: 24))
            panel.children.append(frame)
        }
        if users.otherCount > 0 {
            let count = Xaml.load("""
            <TextBlock xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Margin="5,0,0,0"
                       VerticalAlignment="Center" Style="{StaticResource CaptionTextBlockStyle}"/>
            """) as! TextBlock
            count.text = "+\(users.otherCount)"
            panel.children.append(count)
        }
        if let usage = users.usage { try? ToolTipService.setToolTip(panel, usage) }
        return panel
    }

    /// Keep the text column usable in the editor and when the sidebar leaves little room.
    @MainActor func row(_ content: FrameworkElement) -> Grid {
        let row = Xaml.load("""
        <Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" ColumnSpacing="10">
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        </Grid>
        """) as! Grid
        let panel = faces()
        try? Grid.setColumn(panel, 1)
        row.children.append(content)
        row.children.append(panel)
        row.sizeChanged.addHandler { sender, _ in
            MainActor.assumeIsolated {
                guard let row = sender as? Grid, let panel = row.children.getAt(1) as? StackPanel else { return }
                let body = row.children.getAt(0)
                let title = (body as? StackPanel)?.children.getAt(0) ?? body
                let compact = row.actualWidth < 260 || ((title as? TextBlock)?.actualHeight ?? 0) > 26
                try? Grid.setColumn(panel, compact ? 0 : 1)
                try? Grid.setRow(panel, compact ? 1 : 0)
            }
        }
        return row
    }
}
