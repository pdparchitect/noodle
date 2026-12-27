import CTerminalCanvas
import Foundation
import SwiftTerm
import WinSDK

/// SwiftTerm owns the escape sequences, character widths, screen buffers and scrollback.
@MainActor final class TerminalScreen: @preconcurrency TerminalDelegate {
    private lazy var emulator = Terminal(delegate: self)
    private var cursor = true
    private var offset = 0
    var selection: ClosedRange<Int>?
    var reply: (Data) -> Void = { _ in }

    var columns: Int { emulator.cols }
    var rows: Int { emulator.rows }
    var applicationCursor: Bool { emulator.applicationCursor }
    var bracketedPaste: Bool { emulator.bracketedPasteMode }
    private var top: Int { max(0, emulator.getTopVisibleRow() - offset) }

    func resize(columns: Int, rows: Int) {
        guard (columns, rows) != (self.columns, self.rows) else { return }
        follow()
        emulator.resize(cols: columns, rows: rows)
    }

    func feed(_ bytes: Data) {
        let first = top + emulator.buffer.totalLinesTrimmed
        emulator.feed(byteArray: Array(bytes))
        if offset > 0 {
            offset = min(emulator.getTopVisibleRow(), max(0, emulator.getTopVisibleRow() + emulator.buffer.totalLinesTrimmed - first))
        }
    }

    func follow() { offset = 0; selection = nil }

    func scroll(by lines: Int) {
        selection = nil
        offset = min(emulator.getTopVisibleRow(), max(0, offset + lines))
    }

    /// A remote shell can answer terminal queries, but cannot access this PC's clipboard or open links.
    func isProcessTrusted(source: Terminal) -> Bool { false }
    func clipboardCopy(source: Terminal, content: Data) {}
    func clipboardRead(source: Terminal) -> Data? { nil }
    func send(source: Terminal, data: ArraySlice<UInt8>) { reply(Data(data)) }
    func showCursor(source: Terminal) { cursor = true }
    func hideCursor(source: Terminal) { cursor = false }

    func text(in range: ClosedRange<Int>) -> String {
        var text = ""
        for row in range.lowerBound / columns ... range.upperBound / columns {
            guard let line = emulator.bufferLine(atRow: top + row) else { continue }
            let start = max(0, range.lowerBound - row * columns)
            let end = min(line.count, range.upperBound - row * columns + 1)
            if row > range.lowerBound / columns && !line.isWrapped { text += "\r\n" }
            text += line.translateToString(trimRight: true, startCol: start, endCol: end,
                                           skipNullCellsFollowingWide: true) { cell in
                let character = self.emulator.getCharacter(for: cell)
                return character == "\0" || cell.attribute.style.contains(.invisible) ? " " : character
            }
        }
        return text
    }

    func draw(on canvas: OpaquePointer, focused: Bool) {
        TerminalCanvasClear(canvas)
        let location = emulator.getCursorLocation()
        let caret = focused && cursor && offset == 0 ? location.y * columns + min(columns - 1, location.x) : -1
        for row in 0..<rows {
            guard let line = emulator.bufferLine(atRow: top + row) else { continue }
            let limit = min(line.count, columns)
            var column = 0
            while column < limit {
                let cell = line[column], attr = cell.attribute
                let index = row * columns + column
                let selected = selection?.contains(index) == true
                let style = attr.style
                var fg = Self.color(attr.fg, default: 0xeeeeee)
                var bg = Self.color(attr.bg, default: 0)
                if style.contains(.dim) { fg = (fg & 0xfefefe) >> 1 }
                if style.contains(.inverse) { swap(&fg, &bg) }
                if selected { fg = 0xffffff; bg = 0xa84e15 }
                if index == caret { swap(&fg, &bg) }
                var end = column
                var text = ""
                // Keep ASCII runs together. A wide or combined character gets its own cell rectangle.
                repeat {
                    let current = line[end]
                    let glyph = emulator.getCharacter(for: current)
                    if end > column && !glyph.isASCII { break }
                    text.append(glyph == "\0" || style.contains(.invisible) ? " " : glyph)
                    end += max(1, Int(current.width))
                    if !glyph.isASCII || end >= limit || index == caret || row * columns + end == caret ||
                        (selection?.contains(row * columns + end) == true) != selected { break }
                } while line[end].attribute == attr
                if bg != 0 || style.contains(.underline) || text.contains(where: { $0 != " " }) {
                    let units = text.wide
                    TerminalCanvasDraw(canvas, Int32(column), Int32(row), Int32(end - column), units, Int32(units.count - 1),
                                       fg, bg, style.contains(.bold) ? 1 : 0, style.contains(.underline) ? 1 : 0)
                }
                column = end
            }
        }
    }

    /// GDI COLORREF stores red in the low byte.
    static func color(_ color: Attribute.Color, default fallback: UInt32) -> UInt32 {
        func rgb(_ r: UInt32, _ g: UInt32, _ b: UInt32) -> UInt32 { r | (g << 8) | (b << 16) }
        switch color {
        case .trueColor(let r, let g, let b): return rgb(UInt32(r), UInt32(g), UInt32(b))
        case .ansi256(let code):
            let i = UInt32(code)
            if i < 16 {
                let c = SwiftTerm.Color.paleColors[Int(i)]
                return rgb(UInt32(c.red >> 8), UInt32(c.green >> 8), UInt32(c.blue >> 8))
            }
            if i >= 232 { return (8 + (i - 232) * 10) * 0x010101 }
            let level: [UInt32] = [0, 95, 135, 175, 215, 255]
            let cube = Int(i - 16)
            return rgb(level[cube / 36], level[cube / 6 % 6], level[cube % 6])
        default: return fallback
        }
    }

    func keys(_ key: Shortcuts.Key) -> Data? {
        typealias Codes = EscapeSequences
        let app = applicationCursor
        if key.alt { return nil }
        if key.control && (65...90).contains(key.code) { return Data([UInt8(key.code - 64)]) }
        let bytes: [UInt8]
        switch key.code {
        case VK_LEFT: bytes = key.control ? Codes.controlLeft : app ? Codes.moveLeftApp : Codes.moveLeftNormal
        case VK_RIGHT: bytes = key.control ? Codes.controlRight : app ? Codes.moveRightApp : Codes.moveRightNormal
        case VK_UP: bytes = app ? Codes.moveUpApp : Codes.moveUpNormal
        case VK_DOWN: bytes = app ? Codes.moveDownApp : Codes.moveDownNormal
        case VK_HOME: bytes = app ? Codes.moveHomeApp : Codes.moveHomeNormal
        case VK_END: bytes = app ? Codes.moveEndApp : Codes.moveEndNormal
        case VK_PRIOR: bytes = Codes.cmdPageUp
        case VK_NEXT: bytes = Codes.cmdPageDown
        case VK_INSERT: bytes = Codes.cmdInsert
        case VK_DELETE: bytes = Codes.cmdDelKey
        case VK_BACK: bytes = Codes.cmdDel
        case VK_RETURN: bytes = Codes.cmdRet
        case VK_ESCAPE: bytes = Codes.cmdEsc
        case VK_TAB: bytes = key.shift ? Codes.cmdBackTab : Codes.cmdTab
        case VK_F1...VK_F12: bytes = Codes.cmdF[Int(key.code) - Int(VK_F1)]
        case VK_SPACE where key.control: bytes = [0]
        default: return nil
        }
        return Data(bytes)
    }

    func paste(_ text: String) -> Data {
        let content = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r")
        guard bracketedPaste else { return Data(content.utf8) }
        return Data(EscapeSequences.bracketedPasteStart + Array(content.utf8) + EscapeSequences.bracketedPasteEnd)
    }
}
