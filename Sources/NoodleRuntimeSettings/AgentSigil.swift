// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import NoodleCore
import SwiftUI

/// An agent's mark: a chess piece as a flat geometric shape on a faint disc of the accent, the piece chosen from the
/// agent's identity, so a rename never changes it and the same agent shows the same piece everywhere.
public struct AgentSigil: View {
    let seed: UUID?
    let size: CGFloat

    public init(seed: UUID?, size: CGFloat) {
        self.seed = seed
        self.size = size
    }

    public var body: some View {
        let piece = Self.piece(for: seed)
        Canvas { context, canvas in
            let side = canvas.width * 0.64
            let box = CGRect(x: (canvas.width - side) / 2, y: (canvas.height - side) / 2, width: side, height: side)
            context.fill(piece.path(in: box), with: .color(.markInk))
        }
        .graphiteDisc(size: size)
    }

    public static func piece(for seed: UUID?) -> ChessPiece {
        var generator = SplitMix(seed: seed)
        return ChessPiece.allCases[Int(generator.next() % UInt64(ChessPiece.allCases.count))]
    }

    /// SplitMix64, seeded from the identity's bytes, so a mark is the same on every launch and Mac.
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64

        init(seed: UUID?) {
            let bytes = seed.map { withUnsafeBytes(of: $0.uuid) { Array($0) } } ?? []
            state = bytes.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}

/// A group's mark: its agents' own pieces together on the disc, as Noodle shows a group's members' pictures.
/// The first, the lead, stands in front; two more stand behind it, dimmer. With fewer members their pieces repeat, and
/// with none yet, as a new group starts, three pawns.
public struct GroupSigil: View {
    /// The members, the one in front first.
    let members: [UUID]
    let size: CGFloat

    public init(members: [UUID], size: CGFloat) {
        self.members = members
        self.size = size
    }

    public var body: some View {
        let pieces = members.isEmpty ? [ChessPiece.pawn] : members.prefix(3).map { AgentSigil.piece(for: $0) }
        // Small marks draw the pieces larger, so they stay clear in a list.
        let compact = size < 30
        Canvas { context, canvas in
            let width = canvas.width
            let back = width * (compact ? 0.46 : 0.4), front = width * (compact ? 0.62 : 0.52)
            // Behind, left and right, then the front piece over them.
            for (offset, side, piece) in [(-0.2, back, pieces[1 % pieces.count]), (0.2, back, pieces[2 % pieces.count]), (0, front, pieces[0])] {
                let isFront = side == front
                let box = CGRect(x: width / 2 + offset * width - side / 2, y: (canvas.height - side) / 2 + (isFront ? 0 : width * 0.02),
                                 width: side, height: side)
                let path = piece.path(in: box)
                // A dark outline parts the front piece from those behind it.
                if isFront {
                    context.stroke(path, with: .color(Color(nsColor: .windowBackgroundColor)),
                                   style: StrokeStyle(lineWidth: width * 0.05, lineCap: .round, lineJoin: .round))
                }
                context.fill(path, with: .color(.markInk.opacity(isFront ? 1 : 0.5)))
            }
        }
        .graphiteDisc(size: size)
    }
}

/// The six pieces as flat geometric shapes, one clear idea each: the pawn a sphere, the knight an L (its move), the
/// bishop a diamond (its diagonals), the rook a cube, the queen a pyramid and the king a cone.
public enum ChessPiece: CaseIterable, Sendable {
    case pawn, knight, bishop, rook, queen, king

    /// The shape in `rect`, a square, drawn to its own size there, so the pawn is smaller than the king.
    public func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        func polygon(_ points: [CGPoint]) -> Path { var path = Path(); path.addLines(points); path.closeSubpath(); return path }
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> Path {
            Path(CGRect(origin: p(x, y), size: CGSize(width: width * rect.width, height: height * rect.height)))
        }
        switch self {
        case .pawn:
            return Path(ellipseIn: CGRect(origin: p(0.24, 0.3), size: CGSize(width: 0.52 * rect.width, height: 0.52 * rect.height)))
        case .knight:
            return box(0.2, 0.12, 0.28, 0.76).union(box(0.2, 0.6, 0.62, 0.28))
        case .bishop:
            return polygon([p(0.5, 0.06), p(0.8, 0.5), p(0.5, 0.94), p(0.2, 0.5)])
        case .rook:
            return polygon([p(0.5, 0.12), p(0.86, 0.31), p(0.86, 0.71), p(0.5, 0.9), p(0.14, 0.71), p(0.14, 0.31)])
        case .queen:
            return polygon([p(0.5, 0.1), p(0.86, 0.74), p(0.58, 0.9), p(0.14, 0.78)])
        case .king:
            var cone = Path()
            cone.move(to: p(0.5, 0.06))
            cone.addLine(to: p(0.78, 0.84))
            cone.addQuadCurve(to: p(0.22, 0.84), control: p(0.5, 0.98))
            cone.closeSubpath()
            return cone
        }
    }
}

/// A symbol on the same disc as the agents' marks, for groups and the app's own records.
public struct SymbolMark: View {
    let symbol: String
    let size: CGFloat

    public init(symbol: String, size: CGFloat) {
        self.symbol = symbol
        self.size = size
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .medium))
            .foregroundStyle(Color.markInk)
            .graphiteDisc(size: size)
    }
}

/// An agent's mark with what it is doing, as Noodle's bot pictures show it: circled while the agent works, with a red
/// dot once stopped, greyed while offline.
public struct AgentMark: View {
    let agent: AgentRecord?
    let size: CGFloat
    let phase: AgentRuntimePhase?

    public init(agent: AgentRecord?, size: CGFloat = 22, phase: AgentRuntimePhase? = nil) {
        self.agent = agent
        self.size = size
        self.phase = phase
    }

    public var body: some View {
        let ring = max(1, size * 0.07)
        AgentSigil(seed: agent?.id, size: size)
            .opacity(phase == .offline ? 0.45 : 1)
            .overlay {
                if phase == .working { WorkingRing(lineWidth: ring, color: .workingRing).padding(-(ring / 2 + max(1, size * 0.06))) }
            }
            .overlay(alignment: .bottomTrailing) {
                if phase == .failed {
                    Circle().fill(.red).frame(width: max(6, size * 0.3), height: max(6, size * 0.3))
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .offset(x: 1, y: 1)
                }
            }
            .accessibilityLabel(phase.map { "\(agent?.displayName ?? "Agent"), \($0.title)" } ?? agent?.displayName ?? "Agent")
    }
}

extension AgentRuntimePhase {
    public var color: Color {
        switch self {
        case .working: .green
        case .ready, .starting, .offline: .secondary
        case .failed: .red
        }
    }

    public var title: String {
        switch self {
        case .working: "Working"
        case .ready: "Ready"
        case .starting: "Starting"
        case .failed: "Stopped"
        case .offline: "Offline"
        }
    }
}

extension View {
    /// A faint, see-through disc of the app's accent, the mark on it in a light shade of the same accent, so marks
    /// carry the app's colour without standing out from the window or reading as buttons.
    public func graphiteDisc(size: CGFloat) -> some View {
        frame(width: size, height: size)
            .background {
                Circle().fill(Color.markDisc)
            }
            .accessibilityHidden(true)
    }
}

extension Color {
    /// The app's accent from its asset catalogue, as SwiftUI's `accentColor` is.
    private static let markAccent = NSColor(named: "AccentColor") ?? .controlAccentColor

    /// A mark's disc: the accent at 12%, so the window shows through and the mark stays quiet on it.
    public static let markDisc = Color(nsColor: markAccent.withAlphaComponent(0.12))

    /// A mark's piece or symbol, slightly see-through: the accent itself on a light window, a lighter tint of it on a
    /// dark one, where the accent alone reads too dark.
    public static let markInk = Color(nsColor: NSColor(name: nil) { appearance in
        (appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? (markAccent.blended(withFraction: 0.4, of: .white) ?? markAccent) : markAccent)
            .withAlphaComponent(0.85)
    })
}

extension NSColor {
    /// The working ring around an agent's mark: black on light, white on dark.
    public static let workingRing = NSColor(name: nil) { appearance in
        (appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.white : .black).withAlphaComponent(0.85)
    }
}
