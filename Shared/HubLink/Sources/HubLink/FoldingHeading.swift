// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if canImport(SwiftUI)
import SwiftUI

/// The heading of a list's section that folds, in the look of the headings around it, with an arrow that says so.
public struct FoldingHeading: View {
    private let title: String
    @Binding private var isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ title: String, isOpen: Binding<Bool>) {
        self.title = title
        _isOpen = isOpen
    }

    public var body: some View {
        Button { withAnimation(reduceMotion ? nil : .snappy) { isOpen.toggle() } } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.right").imageScale(.small).rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    }
}
#endif
