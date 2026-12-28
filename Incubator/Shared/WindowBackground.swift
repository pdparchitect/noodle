// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import AppKit
import NoodleWallpaper
import SwiftUI

// The window's background, as Pion and Rook both draw it. Each app names its own settings and accent in `AppLook`.

/// View › Background › Frosted or Solid: whether the desktop shows through the window.
enum WindowSurface: String {
    case frosted, solid
    static let key = AppLook.defaultsPrefix + "WindowSurface"
}

/// View › Background's tint: the faint wash over the window, the app's accent unless the person picks black, or none,
/// which leaves the system's own window. A tint keeps the window dark, the look it is made for; none follows the Mac.
enum WindowTint: String, CaseIterable, Identifiable {
    case accent, black, none
    static let key = AppLook.defaultsPrefix + "WindowTintColour"
    /// The tint was once only on or off, kept under this key; off is none.
    private static let switchKey = AppLook.defaultsPrefix + "WindowTint"
    static var standard: WindowTint { UserDefaults.standard.object(forKey: switchKey) as? Bool == false ? .none : .accent }

    var id: Self { self }
    var title: String { self == .accent ? AppLook.accentTitle : rawValue.capitalized }

    /// Faint enough to tint the window without colouring its text or controls; a touch stronger on a dark window,
    /// where the same amount reads weaker.
    var wash: Color? {
        switch self {
        case .accent: Color(nsColor: NSColor(name: nil) { appearance in
            let accent = NSColor(named: "AccentColor") ?? .controlAccentColor
            return accent.withAlphaComponent(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.16 : 0.07)
        })
        case .black: Color(nsColor: NSColor(name: nil) { appearance in
            NSColor.black.withAlphaComponent(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.35 : 0.06)
        })
        case .none: nil
        }
    }
}

/// The chosen tint's wash, if any, for a window or a sheet with a background of its own.
struct WindowWash: View {
    @AppStorage(WindowTint.key) private var tint = WindowTint.standard

    var body: some View {
        if let wash = tint.wash { wash }
    }
}

/// The window's background for the chosen surface: Solid is a normal window's own background, Frosted the system's
/// frosted glass over the desktop behind the content. Not a SwiftUI container background for the window, which
/// made every step of a resize several times slower.
struct WindowSurfaceBackground: ViewModifier {
    @AppStorage(WindowSurface.key) private var surface = WindowSurface.frosted
    @AppStorage(WindowTint.key) private var tint = WindowTint.standard

    func body(content: Content) -> some View {
        content.background {
            ZStack {
                if surface == .frosted { FrostedWindowBackground() }
                WindowWash()
            }
            .ignoresSafeArea()
        }
        // Always a scheme, never nil: a window given none after it had one kept that one.
        .preferredColorScheme(tint == .none ? (SystemAppearance.shared.isDark ? .dark : .light) : .dark)
    }
}

/// The desktop behind the window, blurred, as macOS draws translucent window backgrounds.
struct FrostedWindowBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// View › Background's first items: the surface, then the tint, each a group of checkmarks.
struct WindowBackgroundItems: View {
    @AppStorage(WindowSurface.key) private var surface = WindowSurface.frosted
    @AppStorage(WindowTint.key) private var tint = WindowTint.standard

    var body: some View {
        Picker("Surface", selection: $surface) {
            Text("Frosted").tag(WindowSurface.frosted)
            Text("Solid").tag(WindowSurface.solid)
        }
        .pickerStyle(.inline)
        .labelsHidden()
        // Checkmark items rather than an inline picker, which draws a separator of its own.
        Section {
            ForEach(WindowTint.allCases) { offered in
                Toggle(offered.title, isOn: Binding(get: { tint == offered }, set: { if $0 { tint = offered } }))
            }
        }
    }
}
