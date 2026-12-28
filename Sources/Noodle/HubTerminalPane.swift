// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import HubLink
import SwiftTerm
import SwiftUI

/// A Hub computer's shell in a terminal emulator, and a new one once it ended.
@MainActor @Observable final class HubTerminalSession: NSObject, @preconcurrency TerminalViewDelegate {
    @ObservationIgnored let view = HubTerminalView(frame: .zero, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
    private(set) var shell: HubComputerTerminal
    @ObservationIgnored private let makeShell: () -> HubComputerTerminal
    @ObservationIgnored private var isClosed = false

    init(_ makeShell: @escaping () -> HubComputerTerminal) {
        self.makeShell = makeShell
        shell = makeShell()
        super.init()
        view.terminalDelegate = self
        view.onPaste = { [weak self] text, bracketed in self?.shell.paste(text, bracketed: bracketed) }
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = .white
        view.setAccessibilityLabel("Computer terminal")
    }

    func begin() {
        guard !isClosed else { return }
        shell.onOutput = { [weak self] in self?.show($0) }
        let screen = view.getTerminal()
        shell.open(columns: screen.cols, rows: screen.rows)
    }

    func show(_ output: Data) { view.feed(byteArray: Array(output)[...]) }

    /// A new shell under what the last one printed, out of any full-screen program it was in.
    func openAgain() {
        guard case .ended = shell.state else { return }
        view.feed(text: "\u{1b}[?1049l\u{1b}[0m\u{1b}[?25h\r\n")
        shell = makeShell()
        begin()
    }

    func close() {
        isClosed = true
        shell.close()
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { shell.type(Data(data)) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { shell.resize(columns: newCols, rows: newRows) }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    // What the computer prints cannot open this Mac's links or files, or read or change its clipboard.
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
}

final class HubTerminalView: TerminalView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    /// Takes a paste in SwiftTerm's place, which sends it with whatever is hidden in it.
    var onPaste: ((_ text: String, _ bracketed: Bool) -> Void)?

    override func paste(_ sender: Any) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        onPaste?(text, getTerminal().bracketedPasteMode)
    }

    /// The selection as plain text.
    override func copy(_ sender: Any) {
        guard let text = getSelection(), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func mouseDown(with event: NSEvent) {
        // A click does not focus this view inside its SwiftUI host, so Copy and Paste would go elsewhere.
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if window?.firstResponder === self, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if modifiers == .command, selectionActive {
                // Copy here: in keyDown SwiftTerm would clear the selection first.
                copy(self)
                return true
            }
            if modifiers == .control {
                // Claimed before the hosting view can take it: it interrupts what the shell runs.
                keyDown(with: event)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [("Copy", #selector(copy(_:))), ("Paste", #selector(paste(_:)))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }
}

private struct HubTerminalSurface: NSViewRepresentable {
    let view: HubTerminalView
    func makeNSView(context: Context) -> HubTerminalView { view }
    func updateNSView(_ view: HubTerminalView, context: Context) {}
}

/// A Hub computer's terminal, in its panel, which keeps the session and ends it.
struct HubTerminalPane: View {
    let session: HubTerminalSession

    var body: some View {
        VStack(spacing: 0) {
            HubTerminalSurface(view: session.view).padding(12)
                .overlay { if session.shell.state == .opening { ProgressView() } }
            if case .ended(let reason) = session.shell.state {
                Divider()
                HStack(spacing: 12) {
                    Text(reason ?? "The shell ended.").foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Open Again") { session.openAgain() }
                }
                .padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .task { session.begin() }
    }
}
