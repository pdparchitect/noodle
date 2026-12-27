import HubLink
import SwiftTerm
import SwiftUI

/// The person's own shell in one of their computers on the Hub, over the whole screen so a swipe can't end it.
struct ComputerTerminalScreen: View {
    let name: String
    let computer: UUID
    let pairing: HubPairing
    @Environment(\.dismiss) private var dismiss
    @State private var shell: HubComputerTerminal

    init(name: String, computer: UUID, on pairing: HubPairing) {
        self.name = name
        self.computer = computer
        self.pairing = pairing
        _shell = State(initialValue: HubComputerTerminal(computer: computer, on: pairing))
    }

    var body: some View {
        NavigationStack {
            ComputerTerminalCanvas(shell: shell, state: shell.state)
                .id(ObjectIdentifier(shell))
                .overlay {
                    if shell.state == .opening { ProgressView().tint(.white) }
                }
                .background(.black)
                .safeAreaInset(edge: .bottom) {
                    if case .ended(let reason) = shell.state { ended(reason) }
                }
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    // No shortcut: Escape is the shell's.
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                }
        }
        .onDisappear { shell.close() }
    }

    /// What the shell printed stays above it.
    private func ended(_ reason: String?) -> some View {
        HStack {
            Text(reason ?? "The shell ended").font(.callout)
            Spacer()
            Button("Open Again") { shell = HubComputerTerminal(computer: computer, on: pairing) }
        }
        .padding()
        .background(.bar)
    }
}

/// SwiftTerm's emulator and the keys a phone's keyboard lacks above it: Esc, Ctrl, Tab and the arrows.
private struct ComputerTerminalCanvas: UIViewRepresentable {
    let shell: HubComputerTerminal
    let state: HubComputerTerminal.State

    func makeCoordinator() -> ComputerTerminalInput { ComputerTerminalInput(shell) }

    func makeUIView(context: Context) -> ComputerTerminalView {
        let view = ComputerTerminalView(frame: .zero, font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        view.show(shell, input: context.coordinator)
        return view
    }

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
    var hasShownKeyboard = false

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
