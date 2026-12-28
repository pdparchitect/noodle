// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import ImageIO
import SwiftUI
import NoodleCore
import ProductIdentity

/// Protocol-independent catalogue. Setup routing is kept in ToolCreationSheet.
public struct ToolCatalogView: View {
    let onSelect: (ToolDefinition) -> Void
    let onCustomMCP: () -> Void
    let onCancel: () -> Void
    var error: String? = nil
    /// Whether services set up with a form (an API key, or details such as a domain) are listed; not where
    /// those cannot be kept yet, as on a Noodle Hub.
    var includesSetUpTools = true
    @State private var search = ""

    private var tools: [ToolDefinition] {
        ToolCatalog.matching(search).filter { tool in
            includesSetUpTools || !tool.staysOnThisMac
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel", action: onCancel).buttonStyle(.sheetHeader).keyboardShortcut(.cancelAction)
                Spacer()
                Text("New Tool").font(.headline)
                Spacer()
                // Balance the title without adding another focusable control.
                Text("Cancel").hidden().accessibilityHidden(true)
            }.padding(16)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                TextField("Search tools", text: $search)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                Text("Choose a service to add it and sign in. You can customize it afterward.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(tools) { tool in
                            Button { onSelect(tool) } label: {
                                HStack(spacing: 12) {
                                    ToolCatalogIcon(tool: tool, size: 32)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(tool.name).foregroundStyle(.primary)
                                        Text(tool.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    ToolMaturityBadge(maturity: tool.maturity)
                                    Text(tool.kind.rawValue)
                                        .font(.caption2).foregroundStyle(.secondary)
                                    Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                                }.padding(9).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(tool.needsSetUp ? "Set up \(tool.name)" : "Add \(tool.name) and sign in")
                        }
                    }
                }.frame(height: 310)
                .overlay {
                    if tools.isEmpty {
                        Text("No matching tools. You can add a custom MCP below.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    }
                }
                Divider()
                HStack {
                    Button("Custom MCP…", action: onCustomMCP)
                    Spacer()
                    Text("Connect your own MCP server")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(16)
        }.frame(width: 480)
    }
}

public struct ToolMaturityBadge: View {
    let maturity: ToolMaturity
    public var body: some View {
        if let badge = maturity.badge {
            Text(badge).font(.caption2).foregroundStyle(.orange)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.orange.opacity(0.12), in: Capsule())
        }
    }
}

public struct ToolConnectionMaturityBadge: View {
    let connection: ToolConnection
    public var body: some View {
        if let tool = ToolCatalog.definition(for: connection) {
            ToolMaturityBadge(maturity: tool.maturity)
        }
    }

    public init(connection: ToolConnection) {
        self.connection = connection
    }
}

/// One dispatch boundary per supported tool type; MCP owns its form and storage.
public struct ToolCreationSheet: View {
    var onAdded: (UUID) -> Void = { _ in }
    private let onConnect: (ToolConnection) -> Void
    /// On this Mac, adding is immediate; elsewhere, as on a Noodle Hub, it waits for an answer.
    private let controller: ToolConnectionsController?
    private let addPreset: ((ToolDefinition, ToolConnectionConfiguration, UUID) async throws -> ToolConnection)?
    private let save: ((ToolConnection) async throws -> ToolConnection)?
    @Environment(\.dismiss) private var dismiss
    @State private var customMCP = false
    @State private var error: String?
    @State private var adding = false
    @State private var presetAttempts: [String: UUID] = [:]
    /// A preset whose form is open: one that takes an API key or details such as a domain.
    @State private var settingUp: ToolDefinition?

    public init(controller: ToolConnectionsController, onAdded: @escaping (UUID) -> Void = { _ in },
         onConnect: ((ToolConnection) -> Void)? = nil) {
        self.controller = controller; self.onAdded = onAdded; self.onConnect = onConnect ?? { controller.connect($0) }
        addPreset = nil; save = nil
    }

    /// For connections kept somewhere other than this Mac, as on a Noodle Hub.
    public init(onAdded: @escaping (UUID) -> Void = { _ in }, onConnect: @escaping (ToolConnection) -> Void,
                addPreset: @escaping (ToolDefinition, ToolConnectionConfiguration, UUID) async throws -> ToolConnection,
                save: @escaping (ToolConnection) async throws -> ToolConnection) {
        controller = nil; self.onAdded = onAdded; self.onConnect = onConnect; self.addPreset = addPreset; self.save = save
    }

    public var body: some View {
        Group {
            if let tool = settingUp, let controller, case .connection(let configuration) = tool.configuration {
                PresetSetUpForm(tool: tool, configuration: configuration,
                                name: ToolCatalog.availableName(for: tool, existingNames: controller.registry.connections.map(\.name)),
                                onBack: { settingUp = nil; error = nil }) { name, values, secret in
                    // Each one is a new account, whatever others share with it.
                    let connection = try controller.addPreset(tool, configuration: configuration, name: name, values: values)
                    onAdded(connection.id)
                    dismiss()
                    if let secret { controller.connect(connection, secret: secret) } else { onConnect(connection) }
                }
            } else if customMCP, let controller {
                ToolConnectionEditor(controller: controller, onBack: { customMCP = false }, onSaved: { onAdded($0.id) }, onConnect: onConnect)
            } else if customMCP, let save {
                ToolConnectionEditor(onBack: { customMCP = false }, onSaved: { onAdded($0.id) }, onConnect: onConnect, save: save)
            } else {
                ToolCatalogView(onSelect: add, onCustomMCP: { customMCP = true },
                                onCancel: { dismiss() }, error: error, includesSetUpTools: controller != nil).disabled(adding)
            }
        }
    }

    private func add(_ tool: ToolDefinition) {
        guard !adding, case .connection(let configuration) = tool.configuration else { return }
        if tool.needsSetUp, controller != nil { settingUp = tool; return }
        adding = true
        // Saving the account can precede a failed workspace refresh.
        // Retrying this preset must resume that account, even after
        // the user has tried another preset in the same sheet.
        let id = presetAttempts[tool.id] ?? UUID()
        presetAttempts[tool.id] = id
        if let controller {
            do { added(try controller.addPreset(tool, configuration: configuration, connectionID: id)) }
            catch { self.error = error.localizedDescription; adding = false }
            return
        }
        Task { @MainActor in
            do { added(try await addPreset!(tool, configuration, id)) }
            catch { self.error = error.localizedDescription; adding = false }
        }
    }

    private func added(_ connection: ToolConnection) {
        onAdded(connection.id)
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            onConnect(connection)
        }
    }
}

/// What a preset needs before its account can be added: a name, its fields, such as a domain, and its API key
/// when it takes one. Every account is set up from scratch.
private struct PresetSetUpForm: View {
    let tool: ToolDefinition
    let configuration: ToolConnectionConfiguration
    let onBack: () -> Void
    let onAdd: (String, [String: String], ToolConnectionSecret?) throws -> Void
    @State private var name: String
    @State private var values: [String: String] = [:]
    @State private var token = ""
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var error: String?

    init(tool: ToolDefinition, configuration: ToolConnectionConfiguration, name: String, onBack: @escaping () -> Void,
         onAdd: @escaping (String, [String: String], ToolConnectionSecret?) throws -> Void) {
        self.tool = tool; self.configuration = configuration; self.onBack = onBack; self.onAdd = onAdd
        _name = State(initialValue: name)
        _values = State(initialValue: Dictionary(uniqueKeysWithValues: configuration.fields.compactMap { field in
            if case .choice(let options) = field.kind, let first = options.first { return (field.key, first.value) }
            return nil
        }))
    }

    private var complete: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && configuration.fields.allSatisfy {
                $0.key == configuration.optionalClientField || !(values[$0.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            && (!configuration.usesToken || configuration.composedToken != nil || !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && (configuration.composedToken == nil || ![clientID, clientSecret].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            && (configuration.clientCredentials == nil
                || ![clientID, clientSecret].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    private var secret: ToolConnectionSecret? {
        if let composed = configuration.composedToken { return (try? composed.compose(clientID, clientSecret)).map { .token($0) } }
        if configuration.usesToken { return .token(token) }
        if configuration.clientCredentials != nil { return .client(id: clientID, secret: clientSecret) }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Back", action: onBack).buttonStyle(.sheetHeader).keyboardShortcut(.cancelAction)
                Spacer()
                Text(tool.name).font(.headline)
                Spacer()
                Button("Add & Connect") {
                    do {
                        // A composed token's values are checked here, so a bad one is said before anything is added.
                        if let composed = configuration.composedToken { _ = try composed.compose(clientID, clientSecret) }
                        try onAdd(name, values, secret)
                    } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.sheetHeader)
                .disabled(!complete)
                .keyboardShortcut(.defaultAction)
            }.padding(16)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    ToolCatalogIcon(tool: tool, size: 32)
                    Text(tool.summary).font(.callout).foregroundStyle(.secondary)
                }
                field("Name") {
                    TextField("e.g. \(tool.name) — Work", text: $name, axis: .horizontal).lineLimit(1)
                }
                ForEach(configuration.fields, id: \.key) { item in
                    field(item.title) {
                        let value = Binding(get: { values[item.key] ?? "" }, set: { values[item.key] = $0 })
                        switch item.kind {
                        case .choice(let options):
                            Picker(item.title, selection: value) {
                                ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
                            }
                            .labelsHidden()
                        case .host, .text, .identifier, .address:
                            TextField(item.placeholder, text: value, axis: .horizontal).lineLimit(1).autocorrectionDisabled()
                        }
                    }
                }
                if let composed = configuration.composedToken {
                    field(composed.first) { TextField(composed.first, text: $clientID, axis: .horizontal).lineLimit(1).autocorrectionDisabled() }
                    field(composed.second) { SecureField(composed.second, text: $clientSecret) }
                } else if configuration.usesToken {
                    field("API Key") { SecureField("Paste the key", text: $token) }
                }
                if configuration.clientCredentials != nil {
                    field("Client ID") { TextField("Client ID", text: $clientID, axis: .horizontal).lineLimit(1).autocorrectionDisabled() }
                    field("Client Secret") { SecureField("Client secret", text: $clientSecret) }
                }
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
                if !tool.setup.isEmpty { ToolSetupSteps(title: tool.name, steps: tool.setup) }
            }.textFieldStyle(.roundedBorder).padding(20)
        }.frame(width: 480)
    }

    private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold))
            content()
        }
    }
}

/// A preset's steps for getting the key or account it asks for, at the foot of its form below a divider: a button
/// that opens them in a popover, where they can be read, selected or copied to send to whoever sets the service up,
/// or opened in a window that stays in front while the person follows them elsewhere.
struct ToolSetupSteps: View {
    let title: String
    let steps: [String]
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            Button { shown = true } label: { Label("Setup Steps", systemImage: "list.number") }
                .buttonStyle(.accentLink)
                .popover(isPresented: $shown, arrowEdge: .top) {
                    ToolSetupStepsList(steps: steps) {
                        shown = false
                        ToolSetupStepsWindow.show(title: title, steps: steps)
                    }
                }
        }
    }

    static func markdown(_ step: String) -> AttributedString {
        (try? AttributedString(markdown: step, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(step)
    }

    /// The steps numbered as plain text, each link written out after its words, to paste into a message.
    static func plainText(_ steps: [String]) -> String {
        steps.enumerated().map { index, step in
            let text = markdown(step)
            let line = text.runs.map { run in
                let words = String(text[run.range].characters)
                guard let link = run.link?.absoluteString, link != words else { return words }
                return "\(words) (\(link))"
            }.joined()
            return "\(index + 1). \(line)"
        }.joined(separator: "\n")
    }
}

/// The numbered steps with Copy, and in the popover Open in Window. In the popover the steps take their own height up
/// to most of the screen and scroll past it, with the buttons kept in view; in the window they fill it and scroll.
private struct ToolSetupStepsList: View {
    let steps: [String]
    var openInWindow: (() -> Void)?
    var inWindow = false
    @State private var stepsHeight: CGFloat?

    /// The tallest the popover's steps grow before they scroll: most of the screen Settings is on.
    static var popoverStepsMaxHeight: CGFloat { ((ToolSetupStepsWindow.settingsScreen?.visibleFrame.height ?? 800) * 0.7).rounded() }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                ToolSetupStepsText(steps: steps)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { stepsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: inWindow ? nil : min(stepsHeight ?? Self.popoverStepsMaxHeight, Self.popoverStepsMaxHeight))
            HStack {
                if let openInWindow { Button("Open in Window", action: openInWindow) }
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ToolSetupSteps.plainText(steps), forType: .string)
                }
            }
            .padding(16)
        }
        .frame(width: inWindow ? nil : 400)
        .frame(minWidth: inWindow ? 320 : nil, maxWidth: inWindow ? .infinity : nil,
               minHeight: inWindow ? 160 : nil, maxHeight: inWindow ? .infinity : nil)
    }
}

/// The numbered steps themselves, wrapping to the width they are given.
private struct ToolSetupStepsText: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 18, alignment: .trailing)
                    Text(ToolSetupSteps.markdown(step)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding([.horizontal, .top], 16)
    }
}

/// A service's setup steps in a small window that floats in front of every app's windows until closed, so they stay
/// in view while the person works through them in the service's console. One window for each service. It can be
/// resized, the steps reflowing to its width and scrolling, and it opens no taller than most of the screen.
@MainActor
enum ToolSetupStepsWindow {
    private static var open: [String: NSPanel] = [:]

    /// The screen holding the window the Setup Steps button is in, which is key while it is clicked.
    static var settingsScreen: NSScreen? { NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen ?? NSScreen.main }

    static func show(title: String, steps: [String]) {
        if let panel = open[title] { panel.orderFrontRegardless(); return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered,
                            defer: false)
        panel.title = "\(title) Setup Steps"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.contentViewController = NSHostingController(rootView: ToolSetupStepsList(steps: steps, inWindow: true))
        // Open at the steps' own height, with room for the buttons, but no taller than most of the screen.
        let width: CGFloat = 440
        let measure = NSHostingView(rootView: ToolSetupStepsText(steps: steps).frame(width: width))
        let screen = settingsScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        panel.setContentSize(NSSize(width: width, height: min(measure.fittingSize.height + 64, (screen.height * 0.8).rounded())))
        panel.contentMinSize = NSSize(width: 320, height: 160)
        // Centred on the screen Settings is on, not the main one.
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: (screen.midX - size.width / 2).rounded(), y: (screen.midY - size.height / 2).rounded()))
        open[title] = panel
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { _ in
            MainActor.assumeIsolated { open[title] = nil }
        }
        panel.orderFrontRegardless()
    }
}

public struct ToolCatalogIcon: View {
    @Environment(\.displayScale) private var displayScale
    let tool: ToolDefinition
    let size: CGFloat

    init(tool: ToolDefinition, size: CGFloat) {
        self.tool = tool
        self.size = size
    }

    static func image(for tool: ToolDefinition) -> NSImage? {
        guard let url = Bundle.main.url(forResource: tool.iconName, withExtension: "icon", subdirectory: "ToolIcons") else { return nil }
        return NSImage(contentsOf: url)
    }

    /// Downsample before SwiftUI composites the icon. The same point size needs a
    /// different bitmap when the window moves between standard and Retina displays.
    private static let thumbnails: NSCache<NSArray, NSImage> = {
        let cache = NSCache<NSArray, NSImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        cache.countLimit = 256
        return cache
    }()

    static func thumbnail(data: Data? = nil, tool: ToolDefinition? = nil, size: CGFloat, scale: CGFloat, trimMargins: Bool = false) -> NSImage? {
        let pixels = max(1, Int((size * scale).rounded()))
        let key: NSArray
        let source: CGImageSource?
        if let data {
            key = [data as NSData, pixels, trimMargins]
            if let cached = thumbnails.object(forKey: key) { return cached }
            source = CGImageSourceCreateWithData(data as CFData, nil)
        } else if let tool, let url = Bundle.main.url(forResource: tool.iconName, withExtension: "icon", subdirectory: "ToolIcons") {
            key = [url as NSURL, pixels, trimMargins]
            if let cached = thumbnails.object(forKey: key) { return cached }
            source = CGImageSourceCreateWithURL(url as CFURL, nil)
        } else {
            return nil
        }
        // ICO files can put a 16-pixel frame first. Decode the largest frame as
        // the source, then sample it once at the resolution the view will display.
        if let source {
            var index = 0
            if CGImageSourceGetType(source) as String? == "com.microsoft.ico" {
                var largest = 0
                for frame in 0..<CGImageSourceGetCount(source) {
                    let info = CGImageSourceCopyPropertiesAtIndex(source, frame, nil) as? [CFString: Any]
                    let width = info?[kCGImagePropertyPixelWidth] as? Int ?? 0
                    if width > largest {
                        index = frame
                        largest = width
                    }
                }
            }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceThumbnailMaxPixelSize: trimMargins ? max(256, pixels * 2) : pixels]
            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) {
                let cg = trimMargins ? visibleArtwork(thumbnail) : thumbnail
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                thumbnails.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
                return image
            }
        }
        // AppKit also accepts vector artwork supplied by a custom connection.
        return data.flatMap(NSImage.init(data:)) ?? tool.flatMap(image(for:))
    }

    /// Fit the painted artwork, ignoring transparent padding supplied by the vendor.
    /// Measuring alpha keeps opaque artwork intact and preserves the proportions of wordmarks.
    private static func visibleArtwork(_ image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        guard let mask = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = mask.data?.assumingMemoryBound(to: UInt8.self) else { return image }
        mask.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var left = w, right = -1, top = h, bottom = -1
        for y in 0..<h {
            for x in 0..<w where bytes[y * mask.bytesPerRow + x * 4 + 3] > 8 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = y
            }
        }
        guard right >= left, bottom >= top else { return image }
        return image.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)) ?? image
    }

    public var body: some View {
        Group {
            if let image = Self.thumbnail(tool: tool, size: size, scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Text(String(tool.name.prefix(1))).font(.system(size: size * 0.55, weight: .semibold))
                    .frame(width: size, height: size)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: size * 0.22))
            }
        }.frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
            .accessibilityHidden(true)
    }
}
