// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Combine
import SwiftUI
import WebKit

extension EnvironmentValues {
    @Entry var noodletStripBackground: Color = .clear
    @Entry var noodletStripScheme: ColorScheme? = nil
}

extension View {
    func noodletStripColor(web: WKWebView?, fallback: Color) -> some View {
        modifier(NoodletStripColor(web: web, fallback: fallback))
    }
}

struct NoodletStripPalette {
    let background: Color
    let scheme: ColorScheme

    init(theme: Color?, page: Color?, fallback: Color, environment: EnvironmentValues) {
        // Flatten transparency before choosing ink, including a translucent manifest colour.
        var result = (environment.colorScheme == .dark ? Color.black : .white).resolve(in: environment)
        for color in [fallback, page, theme].compactMap({ $0 }) {
            let layer = color.resolve(in: environment)
            let alpha = layer.opacity
            guard alpha > 0 else { continue }
            if alpha >= 1 { result = layer; continue }
            result = Color.Resolved(red: layer.red * alpha + result.red * (1 - alpha),
                                    green: layer.green * alpha + result.green * (1 - alpha),
                                    blue: layer.blue * alpha + result.blue * (1 - alpha))
        }
        background = Color(result)
        // Choose whichever of black or white has greater contrast against this background.
        let luminance = 0.2126 * result.linearRed + 0.7152 * result.linearGreen + 0.0722 * result.linearBlue
        scheme = (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05) ? .light : .dark
    }
}

private struct NoodletStripColor: ViewModifier {
    let web: WKWebView?
    let fallback: Color
    @Environment(\.self) private var environment
    @State private var colors: Colors?

    private struct Colors {
        let id: ObjectIdentifier
        let theme: Color?
        let page: Color?
    }

    func body(content: Content) -> some View {
        let id = web.map(ObjectIdentifier.init)
        let current = colors?.id == id ? colors : nil
        let palette = NoodletStripPalette(theme: current?.theme, page: current?.page,
                                          fallback: fallback, environment: environment)
        content
            .environment(\.noodletStripBackground, palette.background)
            .environment(\.noodletStripScheme, palette.scheme)
            .task(id: id) {
                colors = nil
                guard let web, let id else { return }
                // WebKit tracks the document's theme and blended HTML/body background, including live changes.
                let changes = web.publisher(for: \.themeColor)
                    .combineLatest(web.publisher(for: \.underPageBackgroundColor), web.publisher(for: \.isLoading))
                for await _ in changes.values {
                    guard !Task.isCancelled else { return }
                    guard !web.isLoading, web.url != nil else { colors = nil; continue }
                    colors = Colors(id: id, theme: web.themeColor.map(Color.init),
                                    page: web.underPageBackgroundColor.map(Color.init))
                }
            }
    }
}
