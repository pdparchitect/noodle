// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import ComputerBridge
import ComputerContainers
import Foundation
import SurfaceEncoding

/// A card of a computer's screen, a Desktop's, Windows' or macOS's, as Noodle Computer's `ComputerPreviewSnapshot`
/// makes it on the Mac: a picture only once the screen shows something, waiting up to eight seconds for one, as just
/// after the computer started.
enum PreviewPicture {
    static func capture(_ frame: () async throws -> DesktopSurfaceConnection.Frame?) async -> Data? {
        let deadline = ContinuousClock.now + .seconds(8)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if let frame = try? await frame(), isUseful(frame.pixels, width: frame.width, height: frame.height),
               let picture = card(frame.pixels, width: frame.width, height: frame.height) {
                return picture
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// What a card carries at most, as on the Mac, where the wire takes no more.
    static let limit = 512_000

    /// The screen as a card: the largest of 1440, 1080 and 720 pixels across its longer side, no larger than it is,
    /// that fits the limit, at the best quality that does, as the Mac makes it.
    static func card(_ pixels: [UInt8], width: Int, height: Int) -> Data? {
        for side in [1440, 1080, 720] {
            let scale = min(1, Double(side) / Double(max(width, height)))
            let (toWidth, toHeight) = (max(1, Int(Double(width) * scale)), max(1, Int(Double(height) * scale)))
            var smaller = pixels
            if (toWidth, toHeight) != (width, height) {
                smaller = [UInt8](repeating: 0, count: toWidth * toHeight * 4)
                pixels.withUnsafeBufferPointer { from in
                    smaller.withUnsafeMutableBufferPointer { to in
                        nc_bgrx_shrink(from.baseAddress, Int32(width), Int32(height), Int32(width * 4), to.baseAddress, Int32(toWidth), Int32(toHeight))
                    }
                }
            }
            for quality in [92, 85] {
                if let picture = JPEG.encode(smaller, width: toWidth, height: toHeight, stride: toWidth * 4, quality: quality),
                   picture.count <= limit { return picture }
            }
        }
        return nil
    }

    /// Whether enough of the screen, seen small and without its edges' bars and borders, stands out from its
    /// commonest colour.
    static func isUseful(_ pixels: [UInt8], width: Int, height: Int) -> Bool {
        guard width >= 100, height >= 100 else { return false }
        var red: [Int] = [], green: [Int] = [], blue: [Int] = []
        for y in 14..<90 {
            for x in 10..<118 {
                let offset = ((y * height / 96) * width + x * width / 128) * 4
                blue.append(Int(pixels[offset])); green.append(Int(pixels[offset + 1])); red.append(Int(pixels[offset + 2]))
            }
        }
        let middle = red.count / 2
        let baseline = (red.sorted()[middle], green.sorted()[middle], blue.sorted()[middle])
        let foreground = red.indices.filter {
            max(abs(red[$0] - baseline.0), abs(green[$0] - baseline.1), abs(blue[$0] - baseline.2)) >= 48
        }.count
        return foreground >= max(6, red.count / 300)
    }
}

extension SurfaceStreamer {
    /// A Desktop's, from its surface.
    convenience init(surface: DesktopSurfaceConnection) {
        // A dial may fail while the desktop starts. Only a good frame confirms the helper is ready.
        var ready = false
        self.init(capture: {
            do {
                let frame = try await surface.frame()
                ready = true
                return frame
            } catch { ready = false; throw error }
        }, canPaste: { ready }, apply: {
            do { try await surface.send($0) }
            catch { ready = false; throw error }
        })
    }
}
