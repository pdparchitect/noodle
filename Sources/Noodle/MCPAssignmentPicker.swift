import SwiftUI
import HubLink
import NoodleCore
import NoodleHubClient
import NoodleRuntime
import NoodleRuntimeSettings

/// Noodle's Tools tab: the shared list of saved connections, with Calendar, Reminders and Image Generation beside them.
struct MCPAssignmentPicker: View {
    let controller: ToolConnectionsController
    @Binding var selectedIDs: Set<UUID>
    /// Noodle's own tools sit in the same list; each carries its own scope.
    let calendars: EventKitController
    let reminders: EventKitController
    @Binding var calendarIDs: Set<String>
    @Binding var reminderIDs: Set<String>
    /// A built-in tool stays in the list while it is on, even before anything is chosen,
    /// so this lives in the sheet: switching tabs rebuilds this view.
    @Binding var builtIn: Set<EventKitAssignments.Kind>
    let images: ImageGenerationController
    @Binding var imageGeneration: Bool

    /// On because it is switched on, or because it already has something chosen.
    private var shownBuiltIn: [EventKitAssignments.Kind] {
        EventKitAssignments.Kind.allCases.filter {
            builtIn.contains($0) || !($0 == .calendar ? calendarIDs : reminderIDs).isEmpty
        }
    }
    private var missingBuiltIn: [EventKitAssignments.Kind] {
        EventKitAssignments.Kind.allCases.filter { !shownBuiltIn.contains($0) }
    }

    var body: some View {
        ToolAssignmentList(controller: controller, selectedIDs: $selectedIDs, member: "bot",
                           hasExtraRows: !shownBuiltIn.isEmpty || imageGeneration) {
            ForEach(shownBuiltIn, id: \.self) { kind in
                EventKitToolRow(controller: kind == .calendar ? calendars : reminders,
                                selectedIDs: kind == .calendar ? $calendarIDs : $reminderIDs,
                                onRemove: {
                                    builtIn.remove(kind)
                                    if kind == .calendar { calendarIDs = [] } else { reminderIDs = [] }
                                })
            }
            if imageGeneration {
                ImageGenerationToolRow(controller: images, onRemove: { imageGeneration = false })
            }
        } chooserExtras: { search in
            NoodleToolChoices(search: search, builtIn: $builtIn, missingBuiltIn: missingBuiltIn, imageGeneration: $imageGeneration).available
        }
    }
}

/// The chooser on its own, with Noodle's tools that are off.
struct MCPConnectionChooser: View {
    let controller: ToolConnectionsController
    @Binding var selectedIDs: Set<UUID>
    @Binding var search: String
    var builtIn: Binding<Set<EventKitAssignments.Kind>>? = nil
    var missingBuiltIn: [EventKitAssignments.Kind] = []
    var imageGeneration: Binding<Bool>? = nil
    let onNewTool: () -> Void

    var body: some View {
        ToolConnectionChooser(controller: controller, selectedIDs: $selectedIDs, search: $search, extras: { search in
            NoodleToolChoices(search: search, builtIn: builtIn, missingBuiltIn: missingBuiltIn, imageGeneration: imageGeneration).available
        }, onNewTool: onNewTool)
    }
}

/// Calendar, Reminders and Image Generation in the chooser while they are off.
private struct NoodleToolChoices: View {
    let search: String
    let builtIn: Binding<Set<EventKitAssignments.Kind>>?
    let missingBuiltIn: [EventKitAssignments.Kind]
    let imageGeneration: Binding<Bool>?

    private var matchingBuiltIn: [EventKitAssignments.Kind] {
        missingBuiltIn.filter { search.isEmpty || $0.toolName.localizedCaseInsensitiveContains(search) }
    }

    private var offersImages: Bool {
        imageGeneration?.wrappedValue == false && (search.isEmpty || "Image Generation".localizedCaseInsensitiveContains(search))
    }

    var available: Self? {
        (builtIn != nil && !matchingBuiltIn.isEmpty) || offersImages ? self : nil
    }

    var body: some View {
        if let builtIn {
            ForEach(matchingBuiltIn, id: \.self) { kind in
                Button { builtIn.wrappedValue.insert(kind) } label: {
                    HStack(spacing: 10) {
                        EventKitToolIcon(symbol: kind == .calendar ? "calendar" : "checklist", size: 28)
                        VStack(alignment: .leading) {
                            Text(kind.toolName).foregroundStyle(Color.primary)
                            Text("\(kind.noun.capitalized)s on this Mac, chosen per bot")
                                .font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                    }.padding(8).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        if let imageGeneration, offersImages {
            Button { imageGeneration.wrappedValue = true } label: {
                HStack(spacing: 10) {
                    ImageGenerationIcon(size: 28)
                    VStack(alignment: .leading) {
                        Text("Image Generation").foregroundStyle(Color.primary)
                        Text("Images made on this Mac").font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                }.padding(8).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}

/// The Tools tab of a bot kept on a Noodle Hub: the person's connections on that Hub, chosen
/// per bot. They sign in on the Hub; only the browser opens here.
struct HubConnectionPicker: View {
    let mirror: HubMirror
    @Binding var selectedIDs: Set<UUID>
    /// The Hub's own image models, for this bot; they are managed on the Hub.
    @Binding var imageGeneration: Bool
    @State private var showingAdd = false
    @State private var search = ""
    @State private var wantsNewTool = false
    @State private var showingNewTool = false
    @State private var editing: ToolConnection?
    @State private var failure: String?
    private static let listHeight: CGFloat = 5 * 44

    private var connections: [(link: LinkConnection, record: ToolConnection)] {
        mirror.connections.compactMap { link in link.record.map { (link, $0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tools").font(.headline)
                Spacer()
                Button { search = ""; showingAdd = true } label: { Label("Add Tools…", systemImage: "plus") }
                    .popover(isPresented: $showingAdd, arrowEdge: .bottom) { chooser }
            }
            if selectedIDs.isEmpty && !imageGeneration {
                Button { search = ""; showingAdd = true } label: {
                    VStack(spacing: 10) {
                        Image(systemName: "puzzlepiece.extension").font(.largeTitle)
                        Text("Add tools to this bot")
                    }.foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: Self.listHeight)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Add tools to this bot")
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(connections.filter { selectedIDs.contains($0.link.id) }, id: \.link.id) { connection in
                            row(connection.link, connection.record)
                        }
                        if imageGeneration { imageRow }
                    }
                }.frame(height: Self.listHeight)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(.red) }
        }
        .sheet(isPresented: $showingNewTool) {
            ToolCreationSheet(onAdded: { selectedIDs.insert($0) }, onConnect: signIn,
                              addPreset: { tool, configuration, id in
                                  let name = ToolCatalog.availableName(for: tool, existingNames: mirror.connections.map(\.draft.name))
                                  return try await save(LinkConnectionDraft(id: id, name: name, endpoint: configuration.endpoint,
                                                                            description: tool.summary, instructions: tool.defaultInstructions))
                              },
                              save: { try await save(LinkConnectionDraft($0)) }).noodleSheetSizing()
        }
        .sheet(item: $editing) { record in
            ToolConnectionEditor(existing: record, onConnect: signIn, save: { try await save(LinkConnectionDraft($0)) }).noodleSheetSizing()
        }
    }

    private func row(_ link: LinkConnection, _ record: ToolConnection) -> some View {
        HStack(spacing: 10) {
            ToolConnectionIcon(connection: record, size: 26)
            Text(record.name).lineLimit(1)
            ToolConnectionMaturityBadge(connection: record)
            if let problem = link.problem {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(problem)
            }
            Spacer()
            if !link.signedIn { Button("Sign In") { signIn(record) }.controlSize(.small) }
            Button { editing = record } label: {
                Image(systemName: "pencil").foregroundStyle(.secondary)
            }.buttonStyle(.plain).help("Edit \(record.name)")
            Button { selectedIDs.remove(link.id) } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
            }.buttonStyle(.plain).help("Remove \(record.name) from this bot")
        }.padding(8)
    }

    private var imageRow: some View {
        HStack(spacing: 10) {
            ImageGenerationIcon(size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("Image Generation").lineLimit(1)
                HStack(spacing: 4) {
                    if mirror.imageModel == nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Text(mirror.imageModel ?? "No model on the Hub yet").foregroundStyle(.secondary).lineLimit(1)
                }.font(.caption)
            }
            Spacer()
            Button { imageGeneration = false } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
            }.buttonStyle(.plain).help("Remove Image Generation from this bot")
        }.padding(8)
    }

    private var chooser: some View {
        let offersImage = !imageGeneration && (search.isEmpty || "Image Generation".localizedCaseInsensitiveContains(search))
        let available = connections.filter {
            !selectedIDs.contains($0.link.id) && (search.isEmpty || $0.record.name.localizedCaseInsensitiveContains(search))
        }
        return VStack(spacing: 10) {
            TextField("Search connections", text: $search).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            ScrollView {
                LazyVStack(spacing: 4) {
                    if offersImage {
                        Button { imageGeneration = true } label: {
                            HStack(spacing: 10) {
                                ImageGenerationIcon(size: 28)
                                VStack(alignment: .leading) {
                                    Text("Image Generation").foregroundStyle(Color.primary)
                                    Text("Images made on the Hub").font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                            }.padding(8).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    ForEach(available, id: \.link.id) { connection in
                        Button { selectedIDs.insert(connection.link.id) } label: {
                            HStack(spacing: 10) {
                                ToolConnectionIcon(connection: connection.record, size: 28)
                                VStack(alignment: .leading) {
                                    Text(connection.record.name).foregroundStyle(Color.primary)
                                    Text(connection.record.description).font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                            }.padding(8).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            .overlay {
                if available.isEmpty && !offersImage {
                    Text(search.isEmpty ? "All tools added" : "No matching tools")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                }
            }
            HStack {
                Button { wantsNewTool = true; showingAdd = false } label: { Label("New", systemImage: "plus") }.help("New Tool").accessibilityLabel("New Tool")
                Spacer()
            }
        }.padding(16).frame(width: 330, height: 260)
            .onDisappear {
                // Wait for the popover to close before presenting a sheet on the bot editor.
                if wantsNewTool { wantsNewTool = false; showingNewTool = true }
            }
    }

    private func save(_ draft: LinkConnectionDraft) async throws -> ToolConnection {
        guard let record = try await mirror.saveConnection(draft).record else {
            throw ToolConnectionError.message("The Hub saved a connection this Mac cannot read.")
        }
        return record
    }

    private func signIn(_ record: ToolConnection) {
        failure = nil
        Task { @MainActor in
            do { try await mirror.signIn(record.id, redirect: ToolConnectionsController.redirectURI(for: record.endpoint)) }
            catch { failure = error.localizedDescription }
        }
    }
}
