// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An icon taken out of the app: copied, or saved as a file.
@MainActor public enum IconExport {
    /// How large a symbol on its colour is drawn. A picture keeps its own size.
    static let side = 1024

    /// The whole square icon as a PNG, not cut to a circle as badges show it.
    public static func png(_ icon: IconAppearance, symbol: String, initials: String? = nil) -> Data? {
        if let data = icon.iconImage {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return encode(image)
        }
        let side = CGFloat(side)
        let drawing = ZStack {
            LinearGradient(colors: IconPalette.gradients[IconPalette.index(for: icon.iconColour)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if icon.iconSymbol == nil, let initials {
                Text(initials).font(.system(size: side * 0.36, weight: .semibold, design: .rounded))
            } else {
                Image(systemName: icon.iconSymbol ?? symbol).font(.system(size: side * 0.38, weight: .semibold))
            }
        }
        .foregroundStyle(.white).frame(width: side, height: side)
        let renderer = ImageRenderer(content: drawing)
        renderer.scale = 1
        return renderer.cgImage.flatMap(encode)
    }

    private static func encode(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    static func copy(_ png: Data, to pasteboard: NSPasteboard = .general) {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        // Older apps paste nothing else.
        if let tiff = NSImage(data: png)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// The picture on the clipboard, from an app or as a file copied in Finder.
    static func picture(on pasteboard: NSPasteboard = .general) -> Data? {
        if let file = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL])?.first { return try? Data(contentsOf: file) }
        return pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
    }

    static func filename(_ name: String) -> String {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:").union(.newlines)).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return (safe.isEmpty || safe.hasPrefix(".") ? "Icon" : safe) + ".png"
    }

    static func save(_ png: Data, named name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = filename(name)
        let save = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            do { try png.write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: save) } else { panel.begin(completionHandler: save) }
    }
}

extension View {
    /// Right-click an icon to copy it or save it as `name`. `paste` takes a picture from the clipboard, where the icon
    /// can be changed.
    public func iconMenu(_ icon: IconAppearance, symbol: String, initials: String? = nil, name: String,
                         paste: ((Data) -> Void)? = nil) -> some View {
        contextMenu {
            Button("Copy Icon") { if let png = IconExport.png(icon, symbol: symbol, initials: initials) { IconExport.copy(png) } }
            Button("Save Icon As…") { if let png = IconExport.png(icon, symbol: symbol, initials: initials) { IconExport.save(png, named: name) } }
            if let paste {
                Divider()
                Button("Paste") { if let picture = IconExport.picture() { paste(picture) } else { NSSound.beep() } }
            }
        }
    }
}
