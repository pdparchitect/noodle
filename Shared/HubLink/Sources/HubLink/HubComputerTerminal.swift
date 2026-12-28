// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import Observation
import SurfaceWire

/// The person's own shell in one of their computers on a Hub, over a stream of its own. A terminal emulator in the app
/// shows what `onOutput` brings, and sends what is typed and its size. `LinkStatus.opensComputerTerminals` says whether
/// the Hub has it.
@MainActor @Observable public final class HubComputerTerminal {
    public enum State: Equatable, Sendable {
        /// Until the computer answers, which may start first.
        case opening
        case open
        /// The shell exited, or could not open or was cut off, with the reason when there is one.
        case ended(String?)
    }

    /// The stream's two ways, and its end.
    public struct Stream {
        public var frames: AsyncThrowingStream<Data, Error>
        public var send: @MainActor (Data) -> Void
        public var close: @MainActor () -> Void

        public init(frames: AsyncThrowingStream<Data, Error>, send: @escaping @MainActor (Data) -> Void, close: @escaping @MainActor () -> Void) {
            self.frames = frames
            self.send = send
            self.close = close
        }
    }
    public typealias Open = @MainActor (_ columns: Int, _ rows: Int) async throws -> Stream

    public private(set) var state = State.opening
    @ObservationIgnored public var onOutput: ((Data) -> Void)?

    @ObservationIgnored private let openStream: Open
    @ObservationIgnored private var stream: Stream?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var size: (columns: Int, rows: Int)?
    @ObservationIgnored private var sentSize: (columns: Int, rows: Int)?

    public init(open: @escaping Open) { openStream = open }

    public convenience init(computer: UUID, on pairing: HubPairing) {
        self.init { columns, rows in
            let channel = try await pairing.channel(.openComputerTerminal(LinkComputerTerminal(computerID: computer, columns: columns, rows: rows)))
            return Stream(frames: channel.frames, send: { channel.send($0) }, close: { channel.cancel() })
        }
    }

    /// Opens the shell at the emulator's size. Once only: a new shell is a new terminal.
    public func open(columns: Int, rows: Int) {
        resize(columns: columns, rows: rows)
        guard reader == nil, state == .opening, let size else { return }
        sentSize = size
        reader = Task { [weak self, openStream] in
            do {
                let stream = try await openStream(size.columns, size.rows)
                guard let self, self.state == .opening else { return stream.close() }
                self.stream = stream
                try await self.read(stream.frames)
                self.end(nil)
            } catch { self?.end(error.localizedDescription) }
        }
    }

    private func read(_ frames: AsyncThrowingStream<Data, Error>) async throws {
        var hasOutput = false
        for try await frame in frames {
            if case .ended = state { return }
            if state == .opening {
                switch LinkSurface.message(frame) {
                case .opened?:
                    state = .open
                    sendSize()
                case .failed(let reason)?: throw LinkError(reason)
                default: throw LinkError(Self.refusal(frame) ?? "The Hub could not open a terminal.")
                }
                continue
            }
            // The Hub answers before the computer has: a failure then comes where the shell's first output would. Later
            // it is only text, such as a file with those words in it.
            if !hasOutput, case .failed(let reason)? = LinkSurface.message(frame) { throw LinkError(reason) }
            hasOutput = true
            onOutput?(frame)
        }
    }

    /// Why the Hub refused the request outright, as one that keeps its computers to itself does.
    private static func refusal(_ frame: Data) -> String? {
        do {
            if case .failure(let reason) = try LinkProtocol.decodeResponse(frame) { return reason }
            return nil
        } catch let error as LinkError { return error.localizedDescription } catch { return nil }
    }

    /// Sends what the person types, a long paste in pieces.
    public func type(_ data: Data) {
        guard state == .open, let stream else { return }
        var rest = data[...]
        while !rest.isEmpty {
            stream.send(TerminalInput.keys(Data(rest.prefix(16_384))).encoded)
            rest = rest.dropFirst(16_384)
        }
    }

    /// Types what the person pasted. `bracketed` when the program asked to be told where a paste starts and ends.
    public func paste(_ text: String, bracketed: Bool) { type(Self.pasted(text, bracketed: bracketed)) }

    /// A paste as a terminal sends it, with Return for each new line. The marks around it are taken out of the text itself:
    /// one hidden in what was copied, as from a web page, would end the paste early and run the rest as typed.
    public nonisolated static func pasted(_ text: String, bracketed: Bool) -> Data {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r")
        guard bracketed else { return Data(text.utf8) }
        let marks = ["\u{1b}[200~", "\u{1b}[201~", "\u{9b}200~", "\u{9b}201~"]
        // Again until none is left, as taking one out can join another.
        while marks.contains(where: { text.range(of: $0, options: .literal) != nil }) {
            for mark in marks { text = text.replacingOccurrences(of: mark, with: "", options: .literal) }
        }
        return Data((marks[0] + text + marks[1]).utf8)
    }

    /// The emulator's new size, within what a computer takes.
    public func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        size = (min(columns, 500), min(rows, 200))
        if state == .open { sendSize() }
    }

    private func sendSize() {
        guard let size, let stream, sentSize.map({ $0 != size }) ?? true else { return }
        sentSize = size
        stream.send(TerminalInput.resize(columns: size.columns, rows: size.rows).encoded)
    }

    /// Ends the shell, as when its window closes.
    public func close() { end(nil) }

    private func end(_ reason: String?) {
        if case .ended = state { return }
        state = .ended(reason)
        stream?.close()
        stream = nil
        reader?.cancel()
    }
}
