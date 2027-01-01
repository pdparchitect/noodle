// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
@testable import Surface
import VideoToolbox
import WebKit
import XCTest

final class SurfaceTests: XCTestCase {
    @MainActor func testPasteRequiresLiveCapabilityAndFocusWithoutKeepingTextForReconnect() {
        let session = SurfacePasteSession()
        let text = String(repeating: "é😄\n", count: 3000)
        var focused = true, reads = 0, sent = 0
        func paste(loseFocus: Bool = false) {
            session.paste(focused: { focused }, read: {
                reads += 1
                if loseFocus { focused = false }
                return text
            }, send: { XCTAssertEqual($0, text); sent += 1 })
        }
        paste()
        XCTAssertEqual(reads, 0)
        session.receive(.available(true))
        paste(loseFocus: true)
        paste()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(sent, 0)
        focused = true
        paste()
        paste()
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(sent, 1)
        session.disconnect()
        session.receive(.accepted)
        paste()
        XCTAssertEqual(reads, 2)
        session.receive(.available(true))
        XCTAssertEqual(sent, 1)
        paste()
        session.receive(.failed("Unavailable"))
        XCTAssertNotNil(session.problem)
        XCTAssertEqual(sent, 2)
    }

    @MainActor func testPendingPasteLosesItsTargetWhenTheViewerCloses() async throws {
        let (host, viewer) = try pair()
        let finished = expectation(description: "Paste stopped when its socket closed")
        let streamer = SurfaceStreamer(capture: { nil }, canPaste: { true }, apply: { _ in
            XCTAssertTrue(SurfaceStreamer.pasteViewerConnected)
            viewer.close()
            for _ in 0..<100 where SurfaceStreamer.pasteViewerConnected {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(SurfaceStreamer.pasteViewerConnected)
            finished.fulfill()
        })
        streamer.attach(host)
        defer { streamer.stop() }
        viewer.send(SurfaceControl.input(.paste("fixture")).encoded)
        await fulfillment(of: [finished], timeout: 3)
    }

    @MainActor func testPasteAvailabilityFollowsHelperAcrossRestartWithNoPicture() async throws {
        var beat = 0
        let streamer = SurfaceStreamer(capture: { beat += 1; return nil },
                                       canPaste: { (2...4).contains(beat) || beat >= 7 },
                                       apply: { _ in XCTFail("No paste was requested") })
        let (host, viewer) = try pair()
        streamer.attach(host)
        defer { streamer.stop() }
        let timeout = Task { try await Task.sleep(for: .seconds(2)); viewer.close() }
        defer { timeout.cancel() }
        var changes = [SurfacePaste]()
        for await frame in viewer.frames {
            if let change = SurfacePaste(frame) { changes.append(change) }
            if changes.count == 3 { break }
        }
        XCTAssertEqual(changes, [.available(true), .available(false), .available(true)])
    }

    @MainActor func testStreamPasteIsBoundedAndErrorsDoNotEchoText() async throws {
        let text = String(repeating: "é", count: SurfacePaste.maximumBytes / 2)
        var calls = 0
        let streamer = SurfaceStreamer(capture: { nil }, canPaste: { true }, apply: { input in
            calls += 1
            if calls == 1 { throw NSError(domain: text, code: 5) }
            XCTAssertEqual(input, .paste(text))
        })
        defer { streamer.stop() }
        let (host, viewer) = try pair()
        streamer.attach(host)
        for value in [text + "x", text, text] { viewer.send(SurfaceControl.input(.paste(value)).encoded) }
        let task = Task {
            var replies = [SurfacePaste]()
            for await frame in viewer.frames {
                if let message = SurfacePaste(frame) { replies.append(message) }
                if replies.count == 4 { break }
            }
            return replies
        }
        let timeout = Task { try await Task.sleep(for: .seconds(5)); task.cancel() }
        defer { timeout.cancel() }
        let replies = await task.value
        XCTAssertEqual(replies.count, 4)
        XCTAssertEqual(replies.first, .available(true))
        XCTAssertEqual(replies.last, .accepted)
        XCTAssertEqual(calls, 2)
        for reply in replies.dropFirst().dropLast() {
            guard case .failed(let why) = reply else { return XCTFail() }
            XCTAssertFalse(why.contains("é"))
        }
    }

    @MainActor func testPasteMenuAndShortcutUseOnlyTheFocusedView() throws {
        final class Window: NSWindow { override var isKeyWindow: Bool { true } }
        _ = NSApplication.shared
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                            styleMask: .borderless, backing: .buffered, defer: true)
        let feed = SurfaceFeed()
        feed.receive([SurfacePacket(sequence: 1, keyFrame: true, width: 100, height: 50, parameterSets: [], sample: Data())])
        let view = SurfaceNSView(feed: feed)
        window.contentView = view
        let shortcut = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
        let value = "é🙂\nNext"
        var reads = 0, sends = 0
        view.clipboardText = { reads += 1; return value }
        view.control = { if case .input(.paste(let text)) = $0 { XCTAssertEqual(text, value); sends += 1 } }
        XCTAssertTrue(window.makeFirstResponder(view))
        XCTAssertTrue(view.performKeyEquivalent(with: shortcut))
        XCTAssertEqual(reads, 0, "An old peer cannot receive Paste")
        feed.paste.receive(.available(true))
        XCTAssertTrue(view.performKeyEquivalent(with: shortcut))
        feed.paste.receive(.accepted)
        XCTAssertTrue(view.tryToPerform(#selector(NSText.paste(_:)), with: nil))
        feed.paste.receive(.accepted)
        window.makeFirstResponder(nil)
        view.paste(nil)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(sends, 2)
    }

    @MainActor func testPasteIntoFocusedEditorOnly() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let text = String(repeating: "🌊 é' <b>", count: 600) + "\nSecond line"
        _ = try await web.evaluateJavaScript("document.body.innerHTML='<textarea></textarea><div contenteditable></div><input readonly>'")
        for selector in ["textarea", "div"] {
            _ = try await web.evaluateJavaScript("document.querySelector('\(selector)').focus()")
            try await SurfaceEditor.paste(text, in: web)
            let result = try await web.evaluateJavaScript("document.activeElement.value ?? document.activeElement.innerText")
            try checkPaste(result, expected: text, editor: selector)
        }
        for action in ["document.querySelector('input').focus()", "document.activeElement.blur()"] {
            _ = try await web.evaluateJavaScript(action)
            do { try await SurfaceEditor.paste(text, in: web); XCTFail("No editable focus") } catch {}
        }
    }

    @MainActor func testLargePastePreservesWhitespaceAndLiteralMarkup() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let text = String(repeating: "a  b\t<em>&amp;</em>\n", count: 1024)
        for editor in ["textarea", "div contenteditable"] {
            let tag = editor == "textarea" ? "textarea" : "div"
            _ = try await web.evaluateJavaScript("""
                document.body.innerHTML = '<\(editor)></\(tag)>';
                document.body.firstChild.focus();
                window.edits = 0;
                document.body.oninput = () => window.edits++;
                true
                """)
            try await SurfaceEditor.paste(text, in: web)
            let result = try await web.evaluateJavaScript("document.activeElement.value ?? document.activeElement.innerText")
            try checkPaste(result, expected: text, editor: editor)
            let edits = try await web.evaluateJavaScript("window.edits")
            XCTAssertEqual(edits as? Int, 1, editor)
        }
    }

    @MainActor func testPasteWithTrustedTypes() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        web.loadHTMLString("""
            <!doctype html><meta http-equiv="Content-Security-Policy" content="require-trusted-types-for 'script'">
            <div contenteditable></div>
            """, baseURL: nil)
        while web.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        for text in ["Hello 👋", String(repeating: "x", count: 4_001)] {
            _ = try await web.evaluateJavaScript("""
                var editor = document.querySelector("div");
                editor.textContent = "";
                editor.focus();
                window.edits = [];
                editor.oninput = event => window.edits.push(event.inputType);
                true
                """)
            try await SurfaceEditor.paste(text, in: web)
            let result = try await web.evaluateJavaScript("editor.innerText")
            try checkPaste(result, expected: text, editor: "Trusted Types")
            let edits = try await web.evaluateJavaScript("window.edits") as? [String]
            if text.count <= 4_000 { XCTAssertEqual(edits, ["insertText"]) }
            else { XCTAssertEqual(edits?.count, 1) }
        }
    }

    @MainActor func testPasteFallsBackOnlyBeforeAnEdit() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let text = String(repeating: "x", count: 4_001)
        for (refusal, expected) in [("return false", text), ("throw new TypeError()", text),
                                    ("field.value = 'handled'; return false", "handled")] {
            _ = try await web.callAsyncJavaScript("""
                const field = document.createElement("textarea");
                document.body.replaceChildren(field);
                field.focus();
                document.execCommand = function(command, ...args) {
                    if (command === "insertHTML") { \(refusal) }
                    return Document.prototype.execCommand.call(document, command, ...args);
                };
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            try await SurfaceEditor.paste(text, in: web)
            let result = try await web.evaluateJavaScript("document.activeElement.value")
            try checkPaste(result, expected: expected, editor: refusal)
        }
    }

    @MainActor func testPasteChoosesCommandByCharacterCount() async throws {
        let web = WKWebView()
        _ = try await web.callAsyncJavaScript("""
            const field = document.createElement("textarea");
            document.body.append(field);
            field.focus();
            document.execCommand = command => { field.value = command; return true; };
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        let short = String(repeating: "🌊", count: 4_000)
        for (text, expected) in [(short, "insertText"), (short + "a", "insertHTML"),
                                 (String(repeating: "🌊 é' <b>", count: 600) + "\nSecond line", "insertHTML")] {
            try await SurfaceEditor.paste(text, in: web)
            let command = try await web.evaluateJavaScript("document.activeElement.value")
            XCTAssertEqual(command as? String, expected)
        }
    }

    private func checkPaste(_ result: Any?, expected: String, editor: String,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let actual = try XCTUnwrap(result as? String, editor, file: file, line: line)
        let offset = zip(expected.unicodeScalars, actual.unicodeScalars).prefix(while: ==).count
        let wanted = expected.unicodeScalars.dropFirst(offset).first
        let received = actual.unicodeScalars.dropFirst(offset).first
        func code(_ scalar: Unicode.Scalar?) -> String {
            scalar.map { String(format: "U+%04X", $0.value) } ?? "end of text"
        }
        if wanted != received {
            XCTFail("\(editor) at scalar \(offset): expected \(code(wanted)), got \(code(received))", file: file, line: line)
        }
    }

    private func image(width: Int, height: Int, gray: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1 - gray, alpha: 1)
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        return context.makeImage()!
    }

    /// Packets travel as bytes, starting with a byte no JSON starts with.
    func testPacketsRoundTripAsBytes() throws {
        let packets = [SurfacePacket(sequence: 1, keyFrame: true, width: 1280, height: 800, parameterSets: [Data([1, 2]), Data([3])], sample: Data([9, 8, 7])),
                       SurfacePacket(sequence: 2, keyFrame: false, width: 1280, height: 800, parameterSets: [], sample: Data(repeating: 5, count: 1000))]
        let data = SurfacePacket.encode(packets)
        XCTAssertEqual(data.first, SurfacePacket.formatByte)
        XCTAssertNotEqual(data.first, UInt8(ascii: "{"))
        XCTAssertEqual(SurfacePacket.decode(data), packets)
        XCTAssertNil(SurfacePacket.decode(data.dropLast()), "a cut-short packet read as whole")
        XCTAssertNil(SurfacePacket.decode(Data("{}".utf8)))
    }

    /// The Mac's encoder makes H.264 a viewer can decode, at the surface's shape.
    func testEncodedFramesDecode() throws {
        let encoder = SurfaceEncoder(maxPixelSize: 640, fps: 30)
        let first = try XCTUnwrap(try encoder.encode(image(width: 1280, height: 800, gray: 0.2), size: CGSize(width: 640, height: 400)))
        XCTAssertTrue(first.keyFrame)
        XCTAssertEqual(first.parameterSets.count, 2)
        let second = try XCTUnwrap(try encoder.encode(image(width: 1280, height: 800, gray: 0.3), size: CGSize(width: 640, height: 400)))
        XCTAssertFalse(second.keyFrame)
        let packet = SurfacePacket(sequence: 1, keyFrame: true, width: 640, height: 400, parameterSets: first.parameterSets, sample: first.sample)
        let format = try XCTUnwrap(SurfaceSamples.format(packet))
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        XCTAssertEqual(dimensions.width, 640)
        XCTAssertEqual(dimensions.height, 400)
        let sample = try XCTUnwrap(SurfaceSamples.sample(packet, format: format))
        var session: VTDecompressionSession?
        XCTAssertEqual(VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                                    imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session), noErr)
        var decoded: CVImageBuffer?
        let status = VTDecompressionSessionDecodeFrame(try XCTUnwrap(session), sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, buffer, _, _ in
            decoded = buffer
        }
        XCTAssertEqual(status, noErr)
        VTDecompressionSessionWaitForAsynchronousFrames(session!)
        XCTAssertEqual(decoded.map(CVPixelBufferGetWidth), 640)
    }

    /// A red square top left on white, in the layout WebKit snapshots come in or in another.
    private func marked(width: Int, height: Int, webKitLayout: Bool) -> CGImage {
        let info = webKitLayout ? CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                                : CGImageAlphaInfo.premultipliedLast.rawValue
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        // Core Graphics counts rows from the bottom.
        context.fill(CGRect(x: 0, y: height / 2, width: width / 2, height: height / 2))
        return context.makeImage()!
    }

    /// The colour at a point of a decoded frame, as the display would show it.
    private func decodedColour(_ encoded: SurfaceEncoder.Frame,
                               at point: (x: Double, y: Double)) throws -> (red: Int, green: Int, blue: Int) {
        let packet = SurfacePacket(sequence: 1, keyFrame: true, width: 1, height: 1, parameterSets: encoded.parameterSets, sample: encoded.sample)
        let format = try XCTUnwrap(SurfaceSamples.format(packet))
        let sample = try XCTUnwrap(SurfaceSamples.sample(packet, format: format))
        var session: VTDecompressionSession?
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        XCTAssertEqual(VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                                    imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &session), noErr)
        var decoded: CVImageBuffer?
        VTDecompressionSessionDecodeFrame(try XCTUnwrap(session), sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, buffer, _, _ in
            decoded = buffer
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session!)
        let buffer = try XCTUnwrap(decoded)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let x = Int(point.x * Double(CVPixelBufferGetWidth(buffer))), y = Int(point.y * Double(CVPixelBufferGetHeight(buffer)))
        let pixel = CVPixelBufferGetBaseAddress(buffer)!.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer) + x * 4)
            .assumingMemoryBound(to: UInt8.self)
        return (Int(pixel[2]), Int(pixel[1]), Int(pixel[0]))
    }

    /// Scaled down, the picture keeps its colours and which way up it is, whichever layout it came in.
    func testEncodedFramesShowThePicture() throws {
        for webKitLayout in [true, false] {
            let encoder = SurfaceEncoder(maxPixelSize: 640, fps: 30)
            let encoded = try XCTUnwrap(try encoder.encode(marked(width: 1280, height: 800, webKitLayout: webKitLayout),
                                                           size: CGSize(width: 640, height: 400)))
            let red = try decodedColour(encoded, at: (0.25, 0.25)), white = try decodedColour(encoded, at: (0.75, 0.75))
            XCTAssert(red.red > 200 && red.green < 60 && red.blue < 60, "top left \(red), WebKit layout \(webKitLayout)")
            XCTAssert(white.red > 220 && white.green > 220 && white.blue > 220, "bottom right \(white), WebKit layout \(webKitLayout)")
        }
    }

    /// Two ends of a live view's connection, as a companion and the Hub hold them.
    private func pair() throws -> (SurfaceSocket, SurfaceSocket) {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        let ends = (SurfaceSocket(fd: fds[0]), SurfaceSocket(fd: fds[1]))
        addTeardownBlock { ends.0.close(); ends.1.close() }
        return ends
    }

    private func packets(from socket: SurfaceSocket, until done: @escaping ([SurfacePacket]) -> Bool) async throws -> [SurfacePacket] {
        let task = Task {
            var received: [SurfacePacket] = []
            for await frame in socket.frames {
                received += SurfacePacket.decode(frame) ?? []
                if done(received) { break }
            }
            return received
        }
        let timeout = Task { try await Task.sleep(for: .seconds(10)); task.cancel() }
        defer { timeout.cancel() }
        return await task.value
    }

    /// Video starts at a key frame as soon as someone watches, fits the viewer's window in
    /// steps, and what the viewer does reaches the surface in the order they did it.
    @MainActor func testTheStreamerPushesVideoAndTakesInput() async throws {
        let picture = image(width: 1600, height: 1000, gray: 0.5)
        var applied: [SurfaceInput] = []
        let streamer = SurfaceStreamer(fps: 60, maxPixelSize: 1600, capture: { (picture, CGSize(width: 800, height: 500)) },
                                       apply: { applied.append($0) })
        defer { streamer.stop() }
        let (companion, hub) = try pair()
        XCTAssertFalse(streamer.isWatched)
        streamer.attach(companion)
        XCTAssertTrue(streamer.isWatched)

        let first = try await packets(from: hub) { $0.count >= 3 }
        XCTAssertEqual(first.first?.keyFrame, true, "video did not start at a key frame")
        XCTAssertEqual(first.first?.size, CGSize(width: 800, height: 500))
        XCTAssertEqual(first.first.flatMap(SurfaceSamples.format).map(CMVideoFormatDescriptionGetDimensions)?.width, 1600)

        // 400 × 400 rounds up to a 512 box; the surface keeps its shape inside it.
        hub.send(SurfaceControl.view(width: 400, height: 400).encoded)
        let fitted = try await packets(from: hub) { received in
            received.contains { $0.keyFrame && SurfaceSamples.format($0).map(CMVideoFormatDescriptionGetDimensions)?.width == 512 }
        }
        let key = CMVideoFormatDescriptionGetDimensions(try XCTUnwrap(fitted.last { $0.keyFrame }.flatMap(SurfaceSamples.format)))
        XCTAssertEqual(key.width, 512)
        XCTAssertEqual(key.height, 320)

        let click: [SurfaceInput] = [.pointer(.down, x: 5, y: 5), .pointer(.up, x: 5, y: 5), .text("go")]
        click.forEach { hub.send(SurfaceControl.input($0).encoded) }
        for _ in 0..<100 where applied.count < click.count { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(applied, click)

        hub.close()
        for _ in 0..<100 where streamer.isWatched { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(streamer.isWatched, "the view stayed watched after its viewer left")
    }

    /// The width each picture is sent at, over `seconds` at 30 a second, as `rate` says how fast the link goes. A frame
    /// that is not sent says nothing.
    private func widths(_ encoder: SurfaceEncoder, moving: Bool, from start: Double, seconds: Double,
                        fitting: CGSize? = nil, rate: (Double) -> Double) throws -> [Int] {
        let pictures = [image(width: 1920, height: 1200, gray: 0.4), image(width: 1920, height: 1200, gray: 0.6)]
        return try (0..<Int(seconds * 30)).compactMap { step in
            let time = Double(step) / 30
            encoder.bitRate = rate(time)
            let frame = try encoder.encode(pictures[moving ? step % 2 : 0], size: CGSize(width: 1920, height: 1200), fitting: fitting,
                                           at: start + time)
            guard let frame, frame.keyFrame else { return nil }
            let packet = SurfacePacket(sequence: 1, keyFrame: true, width: 1920, height: 1200, parameterSets: frame.parameterSets, sample: frame.sample)
            return SurfaceSamples.format(packet).map { Int(CMVideoFormatDescriptionGetDimensions($0).width) }
        }
    }

    /// A moving picture goes at its own size once the link has carried it for a second, and back to the smaller size
    /// once the link has been too slow for a second. A dip shorter than that, as measuring the link makes, changes nothing.
    func testAMovingPictureGoesAtItsOwnSizeWhileTheLinkCarriesIt() throws {
        let encoder = SurfaceEncoder(maxPixelSize: 1600, fps: 30, fullSize: true)
        XCTAssertEqual(try widths(encoder, moving: true, from: 0, seconds: 0.9) { _ in 6_000_000 }, [1600], "it grew before the link had shown its speed")
        XCTAssertEqual(try widths(encoder, moving: true, from: 0.9, seconds: 1) { _ in 6_000_000 }, [1920])
        XCTAssertEqual(try widths(encoder, moving: true, from: 1.9, seconds: 2) { $0 < 0.5 ? 1_000_000 : 6_000_000 }, [], "a short dip changed the size")
        XCTAssertEqual(try widths(encoder, moving: true, from: 3.9, seconds: 2) { _ in 1_000_000 }, [1600])
    }

    /// A still picture costs a slow link one frame, so it is shown sharp there too, and what changes now and then, as a
    /// blinking caret does, does not send it back and forth. A very slow link keeps the smaller size.
    func testAStillPictureIsSharpOnASlowLink() throws {
        let encoder = SurfaceEncoder(maxPixelSize: 1600, fps: 30, fullSize: true)
        XCTAssertEqual(try widths(encoder, moving: false, from: 0, seconds: 1) { _ in 1_000_000 }, [1600, 1920])
        let pictures = [image(width: 1920, height: 1200, gray: 0.4), image(width: 1920, height: 1200, gray: 0.6)]
        for step in 0..<120 {
            let frame = try encoder.encode(pictures[step / 15 % 2], size: CGSize(width: 1920, height: 1200), at: 1 + Double(step) / 30)
            XCTAssertNotEqual(frame?.keyFrame, true, "a blink started the video again at \(step)")
        }
        XCTAssertEqual(try widths(SurfaceEncoder(maxPixelSize: 1600, fps: 30, fullSize: true), moving: false, from: 0, seconds: 1) { _ in 300_000 }, [1600])
    }

    /// Sharpening a still picture sends the frames that make the new size sharp, not only its first.
    func testAStillPictureIsRefinedAtItsNewSize() throws {
        let encoder = SurfaceEncoder(maxPixelSize: 1600, fps: 30, fullSize: true)
        encoder.bitRate = 2_000_000
        let picture = noise(width: 1920, height: 1200, seed: 0.5)
        var after: Int?
        for step in 0..<40 {
            let frame = try encoder.encode(picture, size: CGSize(width: 1920, height: 1200), at: Double(step) / 30)
            if step > 0, frame?.keyFrame == true { after = 0 } else if frame != nil { after? += 1 }
        }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(after, "it never grew"), 3)
    }

    /// Never larger than the viewer shows, and only where it was asked for.
    func testAPictureNeverOutgrowsItsViewer() throws {
        let fitted = SurfaceEncoder(maxPixelSize: 1600, fps: 30, fullSize: true)
        XCTAssertEqual(try widths(fitted, moving: true, from: 0, seconds: 2, fitting: CGSize(width: 1024, height: 1024)) { _ in 20_000_000 }, [1024])
        let game = SurfaceEncoder(maxPixelSize: 1600, fps: 30)
        XCTAssertEqual(try widths(game, moving: true, from: 0, seconds: 2) { _ in 20_000_000 }, [1600])
    }

    /// The surface hears how large its viewers show it, so it can be captured that large, and that nobody does any more.
    @MainActor func testTheSurfaceHearsHowLargeItIsShown() async throws {
        let picture = image(width: 800, height: 500, gray: 0.5)
        let streamer = SurfaceStreamer(fps: 60, maxPixelSize: 800, capture: { (picture, CGSize(width: 800, height: 500)) }, apply: { _ in })
        defer { streamer.stop() }
        var heard: [CGSize?] = []
        streamer.fitChanged = { heard.append($0) }
        let (companion, hub) = try pair()
        streamer.attach(companion)
        hub.send(SurfaceControl.view(width: 3000, height: 1300).encoded)
        for _ in 0..<100 where heard.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        hub.close()
        for _ in 0..<100 where heard.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(heard, [CGSize(width: 3000, height: 1300), nil])
    }

    /// Viewers hear why the surface shows nothing new as they arrive and whenever that changes, and
    /// nothing else reads the status as one.
    @MainActor func testViewersHearWhyTheSurfaceShowsNothingNew() async throws {
        let picture = image(width: 800, height: 500, gray: 0.5)
        let streamer = SurfaceStreamer(fps: 60, maxPixelSize: 800, capture: { (picture, CGSize(width: 800, height: 500)) }, apply: { _ in })
        defer { streamer.stop() }
        streamer.notice = .starting
        let (companion, hub) = try pair()
        streamer.attach(companion)
        var heard: [SurfaceNotice?] = []
        let listening = Task {
            for await frame in hub.frames {
                if let status = SurfaceStatus(frame) { heard.append(status.notice) }
                if heard.count == 3 { break }
            }
        }
        for _ in 0..<100 where heard.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        streamer.notice = .notResponding
        streamer.notice = nil
        let timeout = Task { try await Task.sleep(for: .seconds(10)); listening.cancel() }
        await listening.value
        timeout.cancel()
        XCTAssertEqual(heard, [.starting, .notResponding, nil])

        XCTAssertEqual(SurfaceStatus(SurfaceStatus(notice: nil).encoded), SurfaceStatus(notice: nil))
        XCTAssertNil(SurfaceStatus(Data("{}".utf8)))
        XCTAssertNil(SurfaceStatus(Data(#"{"surfaceOpened":{"sessionID":"00000000-0000-0000-0000-000000000000"}}"#.utf8)))
        XCTAssertNil(SurfaceStatus(SurfaceControl.keyFrame.encoded))
    }

    /// A surface that stops changing settles in a few frames and then sends nothing, until it
    /// changes again or a viewer asks for a key frame.
    @MainActor func testAStillSurfaceStopsSendingUntilItChanges() async throws {
        let still = image(width: 800, height: 500, gray: 0.5), changed = image(width: 800, height: 500, gray: 0.8)
        var picture = still
        let streamer = SurfaceStreamer(fps: 60, maxPixelSize: 800, capture: { (picture, CGSize(width: 800, height: 500)) }, apply: { _ in })
        defer { streamer.stop() }
        let (companion, hub) = try pair()
        streamer.attach(companion)
        // One reader for the whole test: a quiet stream must stay open to show what comes later.
        var received: [SurfacePacket] = []
        let reader = Task { @MainActor in for await frame in hub.frames { received += SurfacePacket.decode(frame) ?? [] } }
        defer { reader.cancel() }
        func wait(_ label: String, until done: () -> Bool) async throws {
            for _ in 0..<250 where !done() { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(done(), label)
        }
        try await wait("the first picture never arrived") { !received.isEmpty }
        XCTAssertEqual(received.first?.keyFrame, true)
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(received.count, 15, "a still surface sent \(received.count) frames in a second")

        let quiet = received.count
        picture = changed
        try await wait("a change was not sent") { received.count > quiet }
        try await Task.sleep(for: .milliseconds(500))
        let settled = received.count
        hub.send(SurfaceControl.keyFrame.encoded)
        try await wait("a key frame asked for on a still surface never came") { received.dropFirst(settled).contains(where: \.keyFrame) }
    }

    /// A settled surface is looked at only now and then, and at full pace again as soon as the
    /// viewer does something, since that is when it is about to change.
    @MainActor func testAStillSurfaceIsCapturedLessUntilTheViewerActs() async throws {
        let picture = image(width: 800, height: 500, gray: 0.5)
        var captures = 0, acted = false
        let streamer = SurfaceStreamer(fps: 60, maxPixelSize: 800, capture: {
            captures += 1
            return (picture, CGSize(width: 800, height: 500))
        }, apply: { _ in acted = true })
        defer { streamer.stop() }
        let (companion, hub) = try pair()
        streamer.attach(companion)
        let reader = Task { for await _ in hub.frames {} }
        defer { reader.cancel() }
        func captured(over interval: Duration) async throws -> Int {
            let before = captures
            try await Task.sleep(for: interval)
            return captures - before
        }
        for _ in 0..<250 where captures == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThan(captures, 0)
        // The attach itself counts as the viewer acting.
        try await Task.sleep(for: .seconds(1.5))
        let still = try await captured(over: .seconds(1))
        XCTAssertLessThan(still, 20, "a still surface was captured \(still) times a second")

        hub.send(SurfaceControl.input(.pointer(.move, x: 1, y: 1)).encoded)
        for _ in 0..<250 where !acted { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(acted)
        // Half a second, so compare per second: a slow runner's full pace is only a few frames more.
        let acting = try await captured(over: .milliseconds(500)) * 2
        XCTAssertGreaterThan(acting, still, "input did not bring back the full pace")
    }

    /// A viewer that falls behind misses frames rather than getting old ones late, and always
    /// picks up again at a key frame, since the frames between depend on the ones before.
    @MainActor func testASlowViewerSkipsToTheNextKeyFrame() async throws {
        let pictures = (0..<8).map { noise(width: 800, height: 500, seed: CGFloat($0) / 8) }
        var next = 0
        let streamer = SurfaceStreamer(fps: 60, maxPixelSize: 800, capture: {
            next += 1
            return (pictures[next % pictures.count], CGSize(width: 800, height: 500))
        }, apply: { _ in })
        defer { streamer.stop() }
        // A small buffer and a reader that stops reading for a while, as a slow network would be.
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        var buffer: Int32 = 4096
        for fd in fds {
            setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &buffer, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &buffer, socklen_t(MemoryLayout<Int32>.size))
        }
        let companion = SurfaceSocket(fd: fds[0]), reader = fds[1]
        defer { companion.close(); close(reader) }
        streamer.attach(companion)
        // Until the viewer is behind, then long enough for frames to pass it by.
        for _ in 0..<500 where companion.pending < 3 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThanOrEqual(companion.pending, 3, "the viewer never fell behind")
        try await Task.sleep(for: .milliseconds(500))
        let received = await Task.detached { () -> [SurfacePacket] in
            func read(_ count: Int) -> Data? {
                var data = Data(count: count), offset = 0
                while offset < count {
                    let got = data.withUnsafeMutableBytes { Darwin.read(reader, $0.baseAddress!.advanced(by: offset), count - offset) }
                    guard got > 0 else { return nil }
                    offset += got
                }
                return data
            }
            var packets: [SurfacePacket] = []
            while packets.count < 40, let header = read(4), let frame = read(header.reduce(0) { ($0 << 8) | Int($1) }) {
                packets += SurfacePacket.decode(frame) ?? []
            }
            return packets
        }.value
        XCTAssertEqual(received.first?.keyFrame, true)
        var gaps = 0
        for (before, after) in zip(received, received.dropFirst()) where after.sequence != before.sequence + 1 {
            gaps += 1
            XCTAssertTrue(after.keyFrame, "after missing frames, video resumed at \(after.sequence), which is not a key frame")
        }
        XCTAssertGreaterThan(gaps, 0, "a viewer that fell behind got every frame late")
    }

    /// A viewer on a slow link asks for less, and the video it gets shrinks to fit.
    @MainActor func testTheStreamerKeepsToTheRateAViewerAsksFor() async throws {
        // Rate control is the hardware encoder's; the software one in a virtual machine keeps its own pace.
        try skipWithoutHardwareEncoder()
        let pictures = (0..<8).map { noise(width: 800, height: 500, seed: CGFloat($0) / 8) }
        var next = 0
        let streamer = SurfaceStreamer(fps: 30, maxPixelSize: 800, capture: {
            next += 1
            return (pictures[next % pictures.count], CGSize(width: 800, height: 500))
        }, apply: { _ in })
        defer { streamer.stop() }
        let (companion, hub) = try pair()
        streamer.attach(companion)
        // The encoder keeps to a rate by dropping frames as well as by shrinking them, so count bytes a second.
        func bytesPerSecond() async throws -> Double {
            let start = ContinuousClock.now
            let frames = try await packets(from: hub) { _ in ContinuousClock.now - start > .seconds(2) }.filter { !$0.keyFrame }
            return Double(frames.reduce(0) { $0 + $1.sample.count }) / ((ContinuousClock.now - start) / .seconds(1))
        }
        let full = try await bytesPerSecond()
        hub.send(SurfaceControl.rate(bitsPerSecond: 100_000).encoded)
        let slowed = try await bytesPerSecond()
        XCTAssertLessThan(slowed, full / 2, "video stayed at \(Int(slowed)) bytes a second, from \(Int(full)), after the viewer asked for less")
    }

    /// A surface captured less often than the encoder's frame rate still gets the rate it was
    /// given: rate control goes by when each picture was taken, not by how many pictures came.
    func testFramesCapturedLessOftenStillGetTheWholeRate() throws {
        try skipWithoutHardwareEncoder()
        let pictures = (0..<8).map { noise(width: 800, height: 500, seed: CGFloat($0) / 8) }
        let encoder = SurfaceEncoder(maxPixelSize: 800, fps: 60)
        encoder.bitRate = 1_000_000
        var bytes = 0
        // Four seconds at 20 frames a second, after two for rate control to find its level.
        for index in 0..<120 {
            let encoded = try encoder.encode(pictures[index % pictures.count], size: CGSize(width: 800, height: 500), at: Double(index) / 20)
            if index >= 40 { bytes += encoded?.sample.count ?? 0 }
        }
        let bitsPerSecond = Double(bytes) * 8 / 4
        XCTAssertGreaterThan(bitsPerSecond, 600_000, "video came at \(Int(bitsPerSecond)) bits a second of the 1,000,000 it may use")
    }

    /// Video that keeps moving gets key frames only when asked for. The link loses nothing, and a
    /// key frame costs as much as a hundred others, so one on a timer would only stall a slow link.
    func testKeyFramesComeOnlyWhenAskedFor() throws {
        // Plain enough that rate control drops none of them.
        let pictures = (0..<8).map { image(width: 320, height: 200, gray: CGFloat($0) / 8) }
        let encoder = SurfaceEncoder(maxPixelSize: 320, fps: 30)
        var keyFrames: [Int] = []
        for index in 0..<180 {
            let asked = index == 150
            if try encoder.encode(pictures[index % pictures.count], size: CGSize(width: 320, height: 200), keyFrame: asked,
                                  at: Double(index) / 30)?.keyFrame == true { keyFrames.append(index) }
        }
        XCTAssertEqual(keyFrames, [0, 150], "six seconds of video had key frames at \(keyFrames)")
    }

    /// A page of text-like lines, scrolled up by `offset` pixels.
    private func page(width: Int, height: Int, offset: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0.1, alpha: 1)
        var state: UInt64 = 7
        for line in 0..<(height / 12) {
            var x = 20
            while x < width - 20 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let word = Int(state >> 58) + 6
                context.fill(CGRect(x: x, y: height - (line * 24 - offset) - 16, width: word, height: 12))
                x += word + 8
            }
        }
        return context.makeImage()!
    }

    /// The last picture a decoder shows after being given `frames`, in order.
    private func decoded(_ frames: [SurfaceEncoder.Frame]) throws -> CVPixelBuffer {
        let first = try XCTUnwrap(frames.first)
        let format = try XCTUnwrap(SurfaceSamples.format(SurfacePacket(sequence: 1, keyFrame: true, width: 1, height: 1,
                                                                        parameterSets: first.parameterSets, sample: first.sample)))
        var session: VTDecompressionSession?
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        XCTAssertEqual(VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                                    imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &session), noErr)
        var last: CVImageBuffer?
        for frame in frames {
            let packet = SurfacePacket(sequence: 1, keyFrame: frame.keyFrame, width: 1, height: 1, parameterSets: [], sample: frame.sample)
            let sample = try XCTUnwrap(SurfaceSamples.sample(packet, format: format))
            VTDecompressionSessionDecodeFrame(try XCTUnwrap(session), sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, buffer, _, _ in
                if status == noErr { last = buffer }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(session!)
        }
        return try XCTUnwrap(last)
    }

    /// How far a decoded picture is from the one encoded: the mean difference of its green, 0 to 255.
    private func difference(_ decoded: CVPixelBuffer, _ image: CGImage) -> Double {
        let width = CVPixelBufferGetWidth(decoded), height = CVPixelBufferGetHeight(decoded)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let source = context.data!.assumingMemoryBound(to: UInt8.self)
        CVPixelBufferLockBaseAddress(decoded, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(decoded, .readOnly) }
        let pixels = CVPixelBufferGetBaseAddress(decoded)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(decoded)
        var total = 0
        for y in 0..<height { for x in 0..<width { total += abs(Int(pixels[y * row + x * 4 + 1]) - Int(source[y * width * 4 + x * 4 + 1])) } }
        return Double(total) / Double(width * height)
    }

    /// A viewer that missed frames goes on from a recovery frame built on one it has shown: a
    /// fraction of the size of a key frame, and the picture as it is.
    func testAViewerThatMissedFramesRecoversWithoutAKeyFrame() throws {
        // Long-term references are the hardware encoder's.
        try skipWithoutHardwareEncoder()
        let encoder = SurfaceEncoder(maxPixelSize: 800, fps: 30)
        var frames: [SurfaceEncoder.Frame] = []
        for index in 0..<60 {
            let frame = try XCTUnwrap(try encoder.encode(page(width: 800, height: 500, offset: index * 3), size: CGSize(width: 800, height: 500),
                                                         at: Double(index) / 30))
            frames.append(frame)
            // The viewer shows the first 31 frames, then falls behind and misses the rest.
            if index <= 30, let token = frame.token { encoder.acknowledge([token]) }
        }
        let now = page(width: 800, height: 500, offset: 180)
        let recovery = try XCTUnwrap(try encoder.encode(now, size: CGSize(width: 800, height: 500), at: 2, recover: true))
        XCTAssertTrue(recovery.recovery, "the frame after missed ones was not a recovery frame")
        XCTAssertFalse(recovery.keyFrame)
        let shown = try decoded(Array(frames[0...30]) + [recovery])
        XCTAssertLessThan(difference(shown, now), 2, "a viewer that missed frames did not see the picture as it is")

        let keyFrame = try XCTUnwrap(try encoder.encode(now, size: CGSize(width: 800, height: 500), keyFrame: true, at: 2.1))
        // Macs' encoders differ in how small they make each: 6.6 times here, 4.8 on a CI runner.
        XCTAssertLessThan(recovery.sample.count * 3, keyFrame.sample.count,
                          "recovering took \(recovery.sample.count) bytes, a key frame \(keyFrame.sample.count)")
    }

    /// A viewer that cannot show what comes next asks once for a key frame, and waits for it
    /// rather than showing frames that build on a picture it does not have.
    @MainActor func testAViewerWithNothingToBuildOnAsksForAKeyFrame() throws {
        let encoder = SurfaceEncoder(maxPixelSize: 320, fps: 30)
        let encoded = try (0..<3).map { index in
            try XCTUnwrap(try encoder.encode(noise(width: 320, height: 200, seed: CGFloat(index) / 3), size: CGSize(width: 320, height: 200),
                                             keyFrame: index == 2, at: Double(index) / 30))
        }
        let packets = encoded.enumerated().map { index, frame in
            SurfacePacket(sequence: UInt64(index + 1), keyFrame: frame.keyFrame, width: 320, height: 200,
                          parameterSets: frame.parameterSets, sample: frame.sample)
        }
        let display = SurfaceDisplay()
        var asked = 0
        display.needsKeyFrame = { asked += 1 }
        // Joined after the first key frame: the next frame needs a picture the viewer never had.
        display.show(packets[1])
        display.show(packets[1])
        XCTAssertEqual(asked, 1, "a viewer with nothing to build on asked \(asked) times for a key frame")
        display.show(packets[2])
        display.show(packets[1])
        XCTAssertEqual(asked, 1, "a viewer showing video asked again for a key frame")
    }

    /// Whoever the viewer's controls go to learns its size and that it says what it has shown,
    /// also when that is set after the view is laid out, as when its channel opens later.
    @MainActor func testANewChannelLearnsTheViewersSize() throws {
        let view = SurfaceNSView(feed: SurfaceFeed())
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        view.layout()
        var controls: [SurfaceControl] = []
        view.control = { controls.append($0) }
        let pixels = view.convertToBacking(view.bounds).size
        XCTAssertEqual(controls, [.view(width: pixels.width, height: pixels.height), .shown(sequence: 0)])
    }

    /// A viewer says which frame it has shown, so the Hub can tell how late video reaches it.
    @MainActor func testAViewerSaysWhatItHasShown() throws {
        let encoded = try XCTUnwrap(try SurfaceEncoder(maxPixelSize: 320, fps: 30).encode(image(width: 320, height: 200, gray: 0.5),
                                                                                        size: CGSize(width: 320, height: 200)))
        let feed = SurfaceFeed()
        let view = SurfaceNSView(feed: feed)
        var controls: [SurfaceControl] = []
        view.control = { controls.append($0) }
        feed.receive([SurfacePacket(sequence: 7, keyFrame: true, width: 320, height: 200, parameterSets: encoded.parameterSets, sample: encoded.sample)])
        XCTAssertEqual(controls, [.shown(sequence: 0), .shown(sequence: 7)])
    }

    /// A still is the next whole picture, which the viewer asks for: the right way up and in its own colours.
    @MainActor func testAStillIsTheWholePictureAskedFor() async throws {
        let size = CGSize(width: 640, height: 400), feed = SurfaceFeed(), view = SurfaceNSView(feed: feed)
        var asked = 0
        view.control = { if $0 == .keyFrame { asked += 1 } }
        let nothing = await feed.still()
        XCTAssertNil(nothing, "nothing shows yet")
        XCTAssertEqual(asked, 0)

        let encoder = SurfaceEncoder(maxPixelSize: 640, fps: 30)
        let first = try XCTUnwrap(try encoder.encode(image(width: 640, height: 400, gray: 0.2), size: size))
        let second = try XCTUnwrap(try encoder.encode(image(width: 640, height: 400, gray: 0.4), size: size))
        let whole = try XCTUnwrap(try SurfaceEncoder(maxPixelSize: 640, fps: 30).encode(marked(width: 640, height: 400, webKitLayout: true), size: size))
        func packet(_ frame: SurfaceEncoder.Frame, _ sequence: UInt64) -> SurfacePacket {
            SurfacePacket(sequence: sequence, keyFrame: frame.keyFrame, width: 640, height: 400, parameterSets: frame.parameterSets, sample: frame.sample)
        }
        feed.receive([packet(first, 1)])
        let still = Task { await feed.still() }
        for _ in 0..<200 where asked == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(asked, 1)
        // A frame that builds on others is no picture of its own.
        feed.receive([packet(second, 2)])
        feed.receive([packet(whole, 3)])
        let answer = await still.value
        let picture = try XCTUnwrap(answer)
        XCTAssertEqual([picture.width, picture.height], [640, 400])
        let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 640 * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(picture, in: CGRect(origin: .zero, size: size))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        func isRed(_ x: Int, _ y: Int) -> Bool { let at = (y * 640 + x) * 4; return pixels[at] > 200 && pixels[at + 1] < 80 && pixels[at + 2] < 80 }
        XCTAssertTrue(isRed(100, 100))
        XCTAssertFalse(isRed(500, 100))
        XCTAssertFalse(isRed(100, 300))

        let late = await feed.still(within: .milliseconds(20))
        XCTAssertNil(late, "none came in time")
    }

    /// Recovery frames say so, and so do frames from a companion that can make them. A key
    /// frame's flags stay exactly what older Hubs and viewers look for.
    func testPacketsCarryRecoveryFlags() throws {
        let packets = [SurfacePacket(sequence: 1, keyFrame: true, width: 8, height: 8, parameterSets: [Data([1]), Data([2])], sample: Data([3])),
                       SurfacePacket(sequence: 2, keyFrame: false, recovery: true, recoverable: true, width: 8, height: 8, parameterSets: [], sample: Data([4])),
                       SurfacePacket(sequence: 3, keyFrame: false, recoverable: true, width: 8, height: 8, parameterSets: [], sample: Data([5]))]
        XCTAssertEqual(packets.map { SurfacePacket.decode(SurfacePacket.encode([$0])) }, packets.map { [$0] })
        // The format byte, the packet count and the sequence come first.
        XCTAssertEqual(SurfacePacket.encode([packets[0]])[13], 1)
        XCTAssertNotEqual(SurfacePacket.encode([packets[1]])[13], 1)
        XCTAssertNotEqual(SurfacePacket.encode([packets[2]])[13], 1)
    }

    /// A viewer that says what it has shown and then falls behind goes on from a recovery frame
    /// instead of a key frame.
    @MainActor func testAViewerThatFallsBehindGoesOnFromARecoveryFrame() async throws {
        try skipWithoutHardwareEncoder()
        var offset = 0
        let streamer = SurfaceStreamer(fps: 30, maxPixelSize: 800, capture: {
            offset += 3
            return (self.page(width: 800, height: 500, offset: offset), CGSize(width: 800, height: 500))
        }, apply: { _ in })
        defer { streamer.stop() }
        let (companion, hub) = try pair()
        streamer.attach(companion)
        var received: [SurfacePacket] = []
        for await frame in hub.frames {
            for packet in SurfacePacket.decode(frame) ?? [] {
                received.append(packet)
                if received.count <= 20 { hub.send(SurfaceControl.shown(sequence: packet.sequence).encoded) }
                if received.count == 30 { hub.send(SurfaceControl.recover.encoded) }
            }
            if received.count >= 30, received.dropFirst(30).contains(where: { $0.keyFrame || $0.recovery }) { break }
            if received.count > 120 { break }
        }
        XCTAssertTrue(received.dropFirst().filter { !$0.keyFrame }.allSatisfy(\.recoverable), "frames did not say the companion can recover")
        let resumed = try XCTUnwrap(received.dropFirst(30).first { $0.keyFrame || $0.recovery }, "nothing came to go on from")
        XCTAssertTrue(resumed.recovery, "a viewer that fell behind got a key frame instead of a recovery frame")
        XCTAssertLessThan(resumed.sample.count * 5, try XCTUnwrap(received.first).sample.count)
    }

    /// Frames are captured on a steady beat: time spent capturing one does not push the next back.
    @MainActor func testTheStreamerKeepsItsBeatWhileCapturingTakesTime() async throws {
        // A virtual machine's timers are too coarse to hold a 50 ms beat.
        var virtual: Int32 = 0, size = MemoryLayout<Int32>.size
        sysctlbyname("kern.hv_vmm_present", &virtual, &size, nil, 0)
        try XCTSkipIf(virtual == 1, "this Mac is a virtual machine")
        let picture = image(width: 160, height: 100, gray: 0.5)
        var starts: [ContinuousClock.Instant] = []
        let streamer = SurfaceStreamer(fps: 20, maxPixelSize: 160, capture: {
            starts.append(.now)
            try await Task.sleep(for: .milliseconds(30))
            return (picture, CGSize(width: 160, height: 100))
        }, apply: { _ in })
        defer { streamer.stop() }
        let (companion, _) = try pair()
        streamer.attach(companion)
        for _ in 0..<250 where starts.count < 12 { try await Task.sleep(for: .milliseconds(20)) }
        let intervals = zip(starts, starts.dropFirst()).map { ($1 - $0) / .milliseconds(1) }.sorted()
        XCTAssertLessThan(intervals[intervals.count / 2], 60, "frames came every \(Int(intervals[intervals.count / 2])) ms instead of every 50")
    }

    private func skipWithoutHardwareEncoder() throws {
        var encoders: CFArray?
        VTCopyVideoEncoderList(nil, &encoders)
        try XCTSkipUnless((encoders as? [[String: Any]] ?? []).contains {
            $0[kVTVideoEncoderList_CodecType as String] as? CMVideoCodecType == kCMVideoCodecType_H264
                && $0[kVTVideoEncoderList_IsHardwareAccelerated as String] as? Bool == true
        }, "this Mac has no hardware H.264 encoder")
    }

    /// Encoding happens away from the main thread, which the surface and its app need for themselves.
    @MainActor func testEncodingLeavesTheMainThreadFree() async throws {
        let pictures = (0..<4).map { noise(width: 3200, height: 2000, seed: CGFloat($0) / 4) }
        var next = 0
        let streamer = SurfaceStreamer(fps: 30, maxPixelSize: 1600, capture: {
            next += 1
            return (pictures[next % pictures.count], CGSize(width: 1600, height: 1000))
        }, apply: { _ in })
        defer { streamer.stop() }
        let (companion, hub) = try pair()
        streamer.attach(companion)
        _ = try await packets(from: hub) { $0.count >= 3 }
        let drain = Task.detached { for await _ in hub.frames {} }
        defer { drain.cancel() }
        // Time the main thread spends working, which other processes on a busy machine cannot add to.
        func working() -> Double {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
            let thread = mach_thread_self()
            defer { mach_port_deallocate(mach_task_self_, thread) }
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
            }
            return Double(info.user_time.seconds + info.system_time.seconds) * 1000
                + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
        }
        XCTAssertEqual(pthread_main_np(), 1)
        let before = working()
        try await Task.sleep(for: .seconds(1))
        let held = working() - before
        XCTAssertLessThan(held, 100, "the main thread worked \(Int(held)) ms of one second")
    }

    private func noise(width: Int, height: Int, seed: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var generator = SystemRandomNumberGenerator()
        for y in stride(from: 0, to: height, by: 8) {
            for x in stride(from: 0, to: width, by: 8) {
                context.setFillColor(red: .random(in: 0...1, using: &generator), green: seed, blue: .random(in: 0...1, using: &generator), alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 8, height: 8))
            }
        }
        return context.makeImage()!
    }

    /// A point on the viewer lands on the same spot of the surface, letterboxing included.
    func testViewerPointsMapToSurfacePoints() {
        let surface = CGSize(width: 1280, height: 800)
        let view = CGSize(width: 640, height: 600)
        XCTAssertEqual(SurfaceGeometry.surfacePoint(CGPoint(x: 320, y: 300), in: view, surface: surface), CGPoint(x: 640, y: 400))
        XCTAssertNil(SurfaceGeometry.surfacePoint(CGPoint(x: 320, y: 10), in: view, surface: surface), "a click in the letterbox reaches nothing")
    }

    /// Touching and holding, then moving, presses the pointer, drags it and lets go.
    func testHoldingThenMovingDragsThePointer() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        XCTAssertEqual(touches.hold(.began, at: CGPoint(x: 320, y: 300), surface: surface, view: view), [.pointer(.down, x: 640, y: 400)])
        XCTAssertEqual(touches.hold(.moved, at: CGPoint(x: 330, y: 300), surface: surface, view: view), [.pointer(.drag, x: 660, y: 400)])
        XCTAssertEqual(touches.hold(.ended, at: CGPoint(x: 330, y: 300), surface: surface, view: view), [.pointer(.up, x: 660, y: 400)])
    }

    /// Two fingers tapping press and let go of the right button there, also zoomed in, and are no part of a double click.
    func testATapWithTwoFingersRightClicks() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        func rightClick(_ x: CGFloat, _ y: CGFloat) -> [SurfaceInput] {
            touches.secondaryTap(CGPoint(x: x, y: y), surface: surface, view: view)
        }
        _ = touches.tap(CGPoint(x: 320, y: 300), at: 1, surface: surface, view: view)
        XCTAssertEqual(rightClick(320, 300), [.secondary(.down, x: 640, y: 400), .secondary(.up, x: 640, y: 400)])
        XCTAssertEqual(touches.tap(CGPoint(x: 320, y: 300), at: 1.2, surface: surface, view: view).first,
                       .pointer(.down, x: 640, y: 400, clickCount: 1))
        XCTAssertEqual(rightClick(320, 10), [], "a tap in the letterbox reaches nothing")
        touches.zoom(by: 2, around: CGPoint(x: 320, y: 300), moved: .zero, surface: surface, view: view)
        XCTAssertEqual(rightClick(0, 300).first, .secondary(.down, x: 320, y: 400))
    }

    /// A drag that leaves the picture keeps to its edge and still lets go, so no button stays held.
    func testADragThatLeavesThePictureStillLetsGo() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        _ = touches.hold(.began, at: CGPoint(x: 320, y: 300), surface: surface, view: view)
        XCTAssertEqual(touches.hold(.moved, at: CGPoint(x: 320, y: 10), surface: surface, view: view), [.pointer(.drag, x: 640, y: 0)])
        XCTAssertEqual(touches.hold(.ended, at: CGPoint(x: 700, y: 700), surface: surface, view: view), [.pointer(.up, x: 1280, y: 800)])
    }

    func testHoldingInTheLetterboxDragsNothing() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        XCTAssertEqual(touches.hold(.began, at: CGPoint(x: 320, y: 10), surface: surface, view: view), [])
        XCTAssertEqual(touches.hold(.moved, at: CGPoint(x: 320, y: 300), surface: surface, view: view), [])
        XCTAssertEqual(touches.hold(.ended, at: CGPoint(x: 320, y: 300), surface: surface, view: view), [])
    }

    /// Pinching keeps what is under the fingers there, and taps land on the zoomed picture.
    func testPinchingZoomsAroundTheFingers() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        touches.zoom(by: 2, around: CGPoint(x: 320, y: 300), moved: .zero, surface: surface, view: view)
        XCTAssertEqual(touches.frame(surface, in: view), CGRect(x: -320, y: -100, width: 1280, height: 800))
        XCTAssertEqual(touches.tap(CGPoint(x: 320, y: 300), at: 1, surface: surface, view: view).first, .pointer(.down, x: 640, y: 400))
        XCTAssertEqual(touches.tap(CGPoint(x: 0, y: 300), at: 2, surface: surface, view: view).first, .pointer(.down, x: 320, y: 400))
        XCTAssertEqual(touches.scroll(CGPoint(x: 320, y: 300), by: CGPoint(x: 0, y: 10), surface: surface, view: view),
                       [.scroll(x: 640, y: 400, dx: 0, dy: -10)], "a finger scrolls as far as it moves over the zoomed picture")
    }

    /// Two quick taps are a double click, though the finger lands a little beside: both click the very same spot.
    func testTappingTwiceQuicklyDoubleClicksOneSpot() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        func tap(_ x: CGFloat, _ y: CGFloat, at time: TimeInterval) -> [SurfaceInput] {
            touches.tap(CGPoint(x: x, y: y), at: time, surface: surface, view: view)
        }
        func click(_ x: Double, _ y: Double, _ count: Int) -> [SurfaceInput] {
            [.pointer(.down, x: x, y: y, clickCount: count), .pointer(.up, x: x, y: y, clickCount: count)]
        }
        XCTAssertEqual(tap(320, 300, at: 1), click(640, 400, 1))
        XCTAssertEqual(tap(328, 306, at: 1.3), click(640, 400, 2))
        XCTAssertEqual(tap(314, 296, at: 1.6), click(640, 400, 3))
        // Too late, or too far away: a click of its own, where the finger is.
        XCTAssertEqual(tap(330, 300, at: 2.5), click(660, 400, 1))
        XCTAssertEqual(tap(360, 300, at: 2.7), click(720, 400, 1))
        // Not after scrolling, dragging or zooming in between.
        _ = touches.scroll(CGPoint(x: 360, y: 300), by: CGPoint(x: 0, y: 10), surface: surface, view: view)
        XCTAssertEqual(tap(365, 300, at: 2.8), click(730, 400, 1))
        _ = touches.hold(.began, at: CGPoint(x: 365, y: 300), surface: surface, view: view)
        _ = touches.hold(.ended, at: CGPoint(x: 365, y: 300), surface: surface, view: view)
        XCTAssertEqual(tap(370, 300, at: 2.9), click(740, 400, 1))
        touches.zoom(by: 1, around: CGPoint(x: 320, y: 300), moved: .zero, surface: surface, view: view)
        XCTAssertEqual(tap(375, 300, at: 3), click(750, 400, 1))
        // A tap beside the picture clicks nothing, and starts nothing.
        XCTAssertEqual(tap(320, 95, at: 5), [])
        XCTAssertEqual(tap(320, 105, at: 5.1), click(640, 10, 1))
    }

    /// What a still is cut to: all of the picture, or once zoomed in the part in view.
    func testZoomingInLeavesAPartInView() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        XCTAssertEqual(touches.visiblePart(surface, in: view), CGRect(x: 0, y: 0, width: 1, height: 1))
        touches.zoom(by: 2, around: CGPoint(x: 320, y: 300), moved: .zero, surface: surface, view: view)
        XCTAssertEqual(touches.visiblePart(surface, in: view), CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75))
    }

    /// Two fingers move around the zoomed picture, up to its edges.
    func testTwoFingersMoveAroundTheZoomedPicture() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        touches.zoom(by: 2, around: CGPoint(x: 320, y: 300), moved: .zero, surface: surface, view: view)
        touches.zoom(by: 1, around: CGPoint(x: 320, y: 300), moved: CGPoint(x: 100, y: 0), surface: surface, view: view)
        XCTAssertEqual(touches.frame(surface, in: view).origin, CGPoint(x: -220, y: -100))
        touches.zoom(by: 1, around: CGPoint(x: 320, y: 300), moved: CGPoint(x: 1000, y: -1000), surface: surface, view: view)
        XCTAssertEqual(touches.frame(surface, in: view).origin, CGPoint(x: 0, y: -200))
    }

    /// A zoomed-in viewer asks for as many more pixels as it zooms, so the picture stays sharp.
    func testZoomingInAsksForASharperPicture() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        XCTAssertEqual(touches.pixels(view, screen: 3), CGSize(width: 1920, height: 1800))
        touches.zoom(by: 2, around: CGPoint(x: 320, y: 300), moved: .zero, surface: surface, view: view)
        XCTAssertEqual(touches.pixels(view, screen: 3), CGSize(width: 3840, height: 3600))
        touches.zoom(by: 0.1, around: CGPoint(x: 320, y: 300), moved: .zero, surface: surface, view: view)
        XCTAssertEqual(touches.pixels(view, screen: 3), CGSize(width: 1920, height: 1800))
    }

    /// Pinching out stops at the whole picture, back in its place.
    func testPinchingOutStopsAtTheWholePicture() {
        let (surface, view) = (CGSize(width: 1280, height: 800), CGSize(width: 640, height: 600))
        var touches = SurfaceTouches()
        touches.zoom(by: 3, around: CGPoint(x: 100, y: 150), moved: .zero, surface: surface, view: view)
        touches.zoom(by: 0.1, around: CGPoint(x: 600, y: 500), moved: .zero, surface: surface, view: view)
        XCTAssertEqual(touches.frame(surface, in: view), CGRect(x: 0, y: 100, width: 640, height: 400))
    }
}
