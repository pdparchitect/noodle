// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubLink
import SwiftTerm
import SwiftUI

/// A shell and the emulator that shows it, kept together so what it printed is still there after another part showed.
@MainActor final class ComputerTerminalSession {
    let shell: HubComputerTerminal
    let view = ComputerTerminalView(frame: .zero, font: .monospacedSystemFont(ofSize: 12, weight: .regular))
    private let input: ComputerTerminalInput

    init(_ shell: HubComputerTerminal) {
        self.shell = shell
        input = ComputerTerminalInput(shell)
        view.show(shell, input: input)
    }
}

/// The person's own shell in one of their computers on the Hub.
struct ComputerTerminalScreen: View {
    let open: OpenComputer

    var body: some View {
        ZStack {
            Rectangle().fill(.black).ignoresSafeArea()
            if let session = open.terminal {
                ComputerTerminalCanvas(session: session, state: session.shell.state).id(ObjectIdentifier(session))
                if session.shell.state == .opening { ProgressView().tint(.white) }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if case .ended(let reason)? = open.terminal?.shell.state { ended(reason) }
        }
        .navigationTitle(open.name)
        .onAppear { open.openTerminal() }
    }

    /// What the shell printed stays above it.
    private func ended(_ reason: String?) -> some View {
        HStack {
            Text(reason ?? "The shell ended.").font(.callout)
            Spacer()
            Button("Open Again") { open.openTerminal(again: true) }
        }
        .padding()
        .background(.bar)
    }
}

/// SwiftTerm's emulator and the keys a phone's keyboard lacks above it: Esc, Ctrl, Tab and the arrows.
private struct ComputerTerminalCanvas: UIViewRepresentable {
    final class Coordinator { var hasShownKeyboard = false }

    let session: ComputerTerminalSession
    let state: HubComputerTerminal.State

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> ComputerTerminalView { session.view }

    func updateUIView(_ view: ComputerTerminalView, context: Context) {
        switch state {
        case .opening: break
        case .open:
            guard !context.coordinator.hasShownKeyboard else { return }
            context.coordinator.hasShownKeyboard = true
            // Once the view is in its window, which it is not yet while SwiftUI updates it.
            Task { _ = view.becomeFirstResponder() }
        case .ended:
            Task { _ = view.resignFirstResponder() }
        }
    }
}

final class ComputerTerminalView: TerminalView {
    private var shell: HubComputerTerminal?

    func show(_ shell: HubComputerTerminal, input: ComputerTerminalInput) {
        self.shell = shell
        terminalDelegate = input
        nativeBackgroundColor = .black
        nativeForegroundColor = .white
        contentInsetAdjustmentBehavior = .never
        keyboardDismissMode = .interactive
        accessibilityLabel = "Terminal"
        shell.onOutput = { [weak self] in self?.feed(byteArray: Array($0)[...]) }
    }

    /// In SwiftTerm's place, which sends a paste with whatever is hidden in it.
    override func paste(_ sender: Any?) {
        guard let text = UIPasteboard.general.string else { return }
        shell?.paste(text, bracketed: getTerminal().bracketedPasteMode)
    }

    /// Opens the shell at the size that fits. The emulator tells its delegate of a new size only, not of its first when
    /// that is the one it starts with.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let screen = getTerminal()
        shell?.open(columns: screen.cols, rows: screen.rows)
    }
}

/// What the emulator sends the shell. What the shell prints can't open links, or read or set this device's clipboard:
/// Copy and Paste are the person's.
@MainActor final class ComputerTerminalInput: NSObject, @preconcurrency TerminalViewDelegate {
    private let shell: HubComputerTerminal

    init(_ shell: HubComputerTerminal) { self.shell = shell }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { shell.type(Data(data)) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { shell.resize(columns: newCols, rows: newRows) }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
}
