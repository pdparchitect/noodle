import Foundation
import NoodleCore
import WinUI

/// A bot's picture as the Mac draws it: its own image when it has one, otherwise its symbol on one of six gradients
/// picked by its colour, and a person's initials for anyone else. Built from markup, so it needs no more projections.
enum BotAvatar {
    static func element(_ picture: Picture, name: String, size: Double) -> FrameworkElement {
        switch picture {
        case .bot(let id, let symbol, let colour, let image):
            if let image, let file = imageFile(image, for: id) {
                return Xaml.load("""
                <PersonPicture xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                               Width="\(size)" Height="\(size)" DisplayName="\(escaped(name))" ProfilePicture="\(escaped(file.absoluteString))"/>
                """) as! FrameworkElement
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
        Xaml.load("""
        <PersonPicture xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                       Width="\(size)" Height="\(size)" DisplayName="\(escaped(name))"/>
        """) as! FrameworkElement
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

    /// Text for an attribute: XML's own escapes, and a leading brace marked as text rather than a markup extension,
    /// so a bot named `{Binding}` is shown by its name.
    static func escaped(_ text: String) -> String {
        // XML has no way to write most control characters, and a name has no use for them.
        let text = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 0x20 }))
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return escaped.hasPrefix("{") ? "{}" + escaped : escaped
    }
}
