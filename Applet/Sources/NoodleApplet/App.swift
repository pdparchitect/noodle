// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import NoodleLaunchChecks
import NoodleSettingsUI
import NoodleWallpaper
import ProductIdentity
import NoodletRuntime
import QuickLook
import SwiftUI

/// Claims the app's single running copy before SwiftUI makes its delegate, which opens its data.
@main enum NoodleAppletEntry {
    static func main() {
        AppInstance.claim()
        NoodleAppletApp.main()
    }
}

struct NoodleAppletApp: App {
  @NSApplicationDelegateAdaptor(AppletDelegate.self) private var delegate
  @ObservedObject private var visibility = CompanionAppVisibility.shared

  var body: some Scene {
    Window(AppletBuildIdentity.current.appName, id: "library") {
      LibraryView(library: delegate.library, runtime: delegate.runtime, installedApps: delegate.installedApps, background: delegate.background,
                  installer: delegate.installer, publisher: delegate.publisher)
        .companionSettingsAccess()
        .handlesExternalEvents(preferring: [], allowing: [])
        .frame(minWidth: 850, minHeight: 580)
        .task {
          if LaunchChecks.current.contains(AppletLaunchCheck.updaterUI) {
            do {
              try await AppletUITest.run()
              NSApp.terminate(nil)
            } catch {
              fputs("APPLET UI TEST FAILED: \(error.localizedDescription)\n", stderr)
              exit(1)
            }
          }
        }
    }
    // AppKit distinguishes an app launch from a file/URL launch below.
    .defaultLaunchBehavior(.suppressed)
    .restorationBehavior(.disabled)
    .handlesExternalEvents(matching: [])
    .defaultSize(width: 1080, height: 720)
    .windowToolbarStyle(.unified(showsTitle: false))
    .commands {
      CommandGroup(after: .windowArrangement) {
        Button("Play") { delegate.runtime.showPlay() }
      }
      CommandGroup(replacing: .appInfo) {
        Button("About \(AppletBuildIdentity.current.appName)") {
          NSApp.orderFrontStandardAboutPanel(options: [.applicationName: AppletBuildIdentity.current.appName])
        }
        AppletCheckForUpdatesButton()
      }
      CommandGroup(replacing: .help) {
        Button("\(AppletBuildIdentity.current.appName) Help") { NSWorkspace.shared.open(AppletLinks.repository) }
        Divider()
        Button("License") { NSWorkspace.shared.open(AppletLinks.license) }
        Divider()
        IssueReportButtons(area: "Noodle Applet")
      }
      AppletFileCommands(delegate: delegate, runtime: delegate.runtime, library: delegate.library)
      AppletSpaceCommands(library: delegate.library)
    }
    Settings {
      AppletSettingsView(background: delegate.background, library: delegate.library, runtime: delegate.runtime)
    }
    .windowResizability(.contentSize)
    .handlesExternalEvents(matching: [])
    MenuBarExtra(isInserted: $visibility.showMenuBar) {
      AppletMenu(library: delegate.library, runtime: delegate.runtime, openLibrary: delegate.reopenLibrary)
    } label: {
      CompanionMenuBarLabel(AppletBuildIdentity.current.appName)
    }
    .handlesExternalEvents(matching: [])
  }
}

enum AppletLinks {
  static let repository = URL(string: "https://github.com/pdparchitect/noodle")!
  static let license = URL(string: "https://github.com/pdparchitect/noodle/blob/main/LICENSE")!
}

/// Launch arguments that verification runs pass, matched by digest; see Shared/LaunchChecks.
enum AppletLaunchCheck {
  static let updaterUI = "33f8b12621881e80aeaf87bc1d61ef880882e6b5cf0d3a2a1fc3e7ee99b42609"  // --updater-ui-test
  static let rendering = "52ea2badcdd8b0ad5e3cb36f6052f7b70ed61e6923b77abfe07ccde40e3cb2b0"  // --rendering-test
  /// Followed by the address of the local HTTP server the run started.
  static let smoke = "e993ae0c24c07a8fbbfc7133af3285da8860a38ff54f34cfa450a0a70447da36"  // --smoke-test
  static let backgroundLaunchUI = "cf13d7cc0216ca2633f6bec3a325fd72f51397f0bfbd6639a35dcf4af8750c02"  // --background-launch-ui-test
  #if NOODLE_DEV_HOOKS
  static let launchCapture = "7de812b196feeb9c1ee78b09d6d8006ad9eea78abeef8e10377234f723754799"  // --launch-check
  #endif
  static var isVerificationRun: Bool {
    [updaterUI, rendering, smoke, backgroundLaunchUI].contains(where: LaunchChecks.current.contains)
  }
}

private struct AppletMenu: View {
  @ObservedObject var library: AppletLibrary
  @ObservedObject var runtime: AppletRuntime
  let openLibrary: () -> Void

  private func item(_ entry: LibraryEntry) -> some View {
    Button { runtime.open(entry.package) } label: {
      Label { Text(entry.title) } icon: { Image(nsImage: library.icon(of: entry) ?? NSImage()) }
    }
  }

  var body: some View {
    Button("Open Library", action: openLibrary)
    Button("Play") { runtime.showPlay() }
    Divider()
    ForEach(library.menuPinned) { entry in
      item(entry)
    }
    if !library.menuPinned.isEmpty { Divider() }
    ForEach(library.menuRecent) { entry in
      item(entry)
    }
    Divider()
    CompanionMenuSettingsButton()
    Button("Quit \(AppletBuildIdentity.current.appName)") { NSApp.terminate(nil) }.keyboardShortcut("q")
  }
}

@MainActor final class AppletDelegate: NSObject, NSApplicationDelegate {
  var openLibrary: (() -> Void)? {
    didSet {
      if needsLibrary, openLibrary != nil {
        needsLibrary = false
        DispatchQueue.main.async { [weak self] in self?.reopenLibrary() }
      }
    }
  }
  /// The one SwiftUI makes, for Shortcuts, which NSApp.delegate is not.
  private(set) static weak var current: AppletDelegate?
  private var needsLibrary = false
  let library = AppletLibrary()
  lazy var background = AppletBackgroundStore(root: library.root)
  lazy var runtime = AppletRuntime(library: library)
  private lazy var spotlight = AppletSpotlight(library: library)
  lazy var installedApps = InstalledApps(library: library)
  lazy var installer = NoodletInstaller(library: library, apps: installedApps)
  lazy var publisher = NoodletPublisher(library: library, github: .shared)
  private var openedExternalItem = false
  private let launchLog = ProductLog(.applet, .lifecycle)

  override init() {
    super.init()
    Self.current = self
    library.openWindow = { [weak self] in self?.reopenLibrary() }
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    // Quiet agent launches must not display update prompts.
    AppletUpdater.shared.start()
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    WindowFocusGuard.shared.start()
    OrphanedSheetSweeper.shared.start()
    // Kept in the Dock by one noodlet alone, Applet shows that noodlet's icon there.
    CompanionAppVisibility.shared.windowIcon = { [runtime] windows in
      guard windows.count == 1, let package = runtime.package(showing: windows.first) else { return nil }
      return NoodletIcon.file(package.manifest, package: package.url).flatMap(NSImage.init(data:))
    }
    CompanionAppVisibility.shared.start(permitsDock: !AppletLaunchCheck.isVerificationRun)
    let defaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == true
    launchLog.notice("Provider launched; default app launch: \(defaultLaunch)")
    #if NOODLE_DEV_HOOKS
    // scripts/verify-launch-hooks.sh refuses a release that carries this marker.
    launchLog.notice("noodle.development-hooks.enabled")
    #endif
    if let server = LaunchChecks.current.value(after: AppletLaunchCheck.smoke) {
      Task { @MainActor in
        do {
          try await AppletSmokeTest.run(server: server)
          NSApp.terminate(nil)
        } catch {
          fputs("APPLET SMOKE TEST FAILED: \(error.localizedDescription)\n", stderr)
          exit(1)
        }
      }
    } else if LaunchChecks.current.contains(AppletLaunchCheck.rendering) {
      Task { @MainActor in
        do {
          try await AppletRenderingTest.run()
          NSApp.terminate(nil)
        } catch {
          fputs("APPLET RENDERING TEST FAILED: \(error.localizedDescription)\n", stderr)
          exit(1)
        }
      }
    } else if LaunchChecks.current.contains(AppletLaunchCheck.backgroundLaunchUI) {
      Task { @MainActor in
        do {
          try await AppletUITest.runBackgroundLaunch()
          NSApp.terminate(nil)
        } catch {
          fputs("APPLET BACKGROUND LAUNCH TEST FAILED: \(error.localizedDescription)\n", stderr)
          exit(1)
        }
      }
    } else if LaunchChecks.current.contains(AppletLaunchCheck.updaterUI) {
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(250))
        reopenLibrary()
      }
    } else {
      runtime.startServer()
      installedApps.start()
      spotlight.start()
      Task { [library, runtime] in
        await library.removeOrphanedData { Set(runtime.sessions.values.map(\.package.key)) }
        await library.removeTestData { Set(runtime.sessions.values.map(\.package.key)) }
      }
      if !CommandLine.arguments.contains("--noodle-background"),
        notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == true {
        DispatchQueue.main.async { [weak self] in
          guard let self, !self.openedExternalItem else { return }
          self.reopenLibrary()
        }
      }
    }
    if CommandLine.arguments.contains("--noodle-background") { NSApp.hide(nil) }
    #if NOODLE_DEV_HOOKS
    if LaunchChecks.current.contains(AppletLaunchCheck.launchCapture) {
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(2))
        AppletUITest.captureLaunch(isDefault: notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool,
          external: self.openedExternalItem)
      }
    }
    #endif
  }

  func reopenLibrary() {
    launchLog.notice("Opening catalogue")
    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "library" }) {
      window.makeKeyAndOrderFront(nil)
    } else if let openLibrary {
      openLibrary()
    } else {
      // A launch by URL arrives before the scene provides the window action.
      needsLibrary = true
    }
    NSApp.unhide(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    launchLog.notice("Received app reopen event")
    // With only open noodlets keeping Applet in the Dock, its icon stands for them, so a click brings them back.
    // Opening Applet itself, as from Finder, still shows the library.
    if CompanionAppVisibility.shared.isInDockForWindows, Self.isFromDock(NSAppleEventManager.shared().currentAppleEvent) { return true }
    reopenLibrary()
    return true
  }

  private static func isFromDock(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let sender = event?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value else { return false }
    return NSRunningApplication(processIdentifier: sender)?.bundleIdentifier == "com.apple.dock"
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationWillTerminate(_ notification: Notification) { runtime.shutdown() }
  func openNoodlet(_ id: UUID) throws {
    openedExternalItem = true
    runtime.open(try library.package(for: id))
  }
  /// One chosen in Spotlight.
  func application(_ application: NSApplication, continue activity: NSUserActivity,
                   restorationHandler: @escaping ([NSUserActivityRestoring]) -> Void) -> Bool {
    guard let id = AppletSpotlight.noodlet(in: activity) else { return false }
    do { try openNoodlet(id) } catch {
      runtime.error = error.localizedDescription
      NSAlert(error: error).runModal()
    }
    return true
  }

  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    Self.dockMenu(for: library, target: self, action: #selector(openFromDock))
  }
  /// The menu bar's noodlets, on the Dock icon.
  static func dockMenu(for library: AppletLibrary, target: AnyObject?, action: Selector?) -> NSMenu? {
    let groups = [library.menuPinned, library.menuRecent].filter { !$0.isEmpty }
    guard !groups.isEmpty else { return nil }
    let menu = NSMenu()
    for (index, group) in groups.enumerated() {
      if index > 0 { menu.addItem(.separator()) }
      for entry in group {
        let item = NSMenuItem(title: entry.title, action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = entry.id
        item.image = library.icon(of: entry)
        menu.addItem(item)
      }
    }
    return menu
  }
  @objc private func openFromDock(_ item: NSMenuItem) {
    guard let entry = library.entries.first(where: { $0.id == item.representedObject as? String }) else { return }
    runtime.open(entry.package)
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    openedExternalItem = true
    for url in urls {
      // A sandboxed Noodle launch arrives as a URL without --noodle-background.
      // Receiving it is enough: applicationDidFinishLaunching starts the server.
      if url == AppletLaunch.backgroundURL {
        launchLog.notice("Received background provider URL")
        continue
      }
      if url == AppletLaunch.updateCheckURL() {
        launchLog.notice("Received update check URL")
        reopenLibrary()
        AppletUpdater.shared.start()
        AppletUpdater.shared.check()
        continue
      }
      do {
        if let noodlet = GitHubNoodlet(link: url) {
          reopenLibrary()
          installer.ask(noodlet)
        } else if NoodletLink.id(in: url) != nil {
          try openNoodlet(NoodletLink.requireID(in: url))
        } else if url.isFileURL {
          try library.grant(url)
          runtime.open(try NoodletPackage(url: url))
        } else { throw AppletError("Invalid noodlet link.") }
      } catch {
        runtime.error = error.localizedDescription
        NSAlert(error: error).runModal()
      }
    }
  }
}

private enum LibrarySection: String, CaseIterable, Identifiable {
  case all = "All"
  case recent = "Recent"
  case pinned = "Pinned"
  case running = "Running"
  case hidden = "Hidden"
  /// Those with an app of their own in Applications.
  case apps = "Apps"
  /// Published to the person's GitHub account.
  case published = "Published"
  /// Published, with changes since.
  case changed = "Changed"
  /// Marked private, so they can't be published.
  case privates = "Private"
  var id: Self { self }
  var symbol: String {
    switch self {
    case .all: "square.grid.2x2"
    case .recent: "clock"
    case .pinned: "pin"
    case .running: "play.circle"
    case .hidden: "eye.slash"
    case .apps: "app"
    case .published: "globe"
    case .changed: "square.and.arrow.up"
    case .privates: "lock"
    }
  }
}

/// A library section, a category from the noodlets' manifests, or someone's noodlets from Noodle Hub.
private enum LibraryFilter: Hashable {
  case section(LibrarySection)
  case category(String)
  case hubPerson(UUID)
}

private struct LibraryView: View {
  @ObservedObject var library: AppletLibrary
  @ObservedObject var runtime: AppletRuntime
  let installedApps: InstalledApps
  @ObservedObject var background: AppletBackgroundStore
  @ObservedObject var installer: NoodletInstaller
  @ObservedObject var publisher: NoodletPublisher
  @State private var search = ""
  @FocusState private var searching: Bool
  @Environment(\.colorScheme) private var colorScheme
  @State private var selection: LibraryFilter? = .section(.all)
  @State private var columnVisibility = NavigationSplitViewVisibility.all
  @State private var trashing: LibraryEntry?
  @State private var removing: LibraryEntry?
  /// What Quick Look shows, and what else it can.
  @State private var previewed: URL?
  @State private var previews: [URL] = []
  @AppStorage("AppletSidebarVisible") private var sidebarVisible = true
  @AppStorage("AppletCategoriesExpanded") private var categoriesExpanded = true
  @AppStorage("AppletPeopleExpanded") private var peopleExpanded = true
  @AppStorage(CompanionSpace.key) private var chosenSpace = CompanionSpace.personal
  private var space: CompanionSpace { chosenSpace.shown(hasHub: library.hasHub) }
  private var categories: [String] { library.categories(in: space) }

  private var section: LibrarySection? {
    switch selection {
    case .section(let section): section
    case .hubPerson: .all
    default: nil
    }
  }
  private var person: HubPerson? {
    guard case .hubPerson(let id) = selection else { return nil }
    return library.hubPeople.first { $0.id == id }
  }
  private var category: String? {
    if case .category(let category) = selection { category } else { nil }
  }

  private var hasApps: Bool {
    library.entries.contains {
      library.installed.contains($0.id) && !library.hidden.contains($0.id) && library.hub.contains($0.id) == (space == .hub)
    }
  }
  private var hasPublished: Bool { space != .hub && !publisher.published.isSubset(of: library.hidden) }
  private var hasPrivate: Bool {
    library.entries.contains {
      $0.package.manifest.isPrivate == true && !library.hidden.contains($0.id) && library.hub.contains($0.id) == (space == .hub)
    }
  }
  /// How many published noodlets have changes to publish; a Hub's noodlets are never published here.
  private var changes: Int { space == .hub ? 0 : publisher.changed.subtracting(library.hidden).count }

  private var movePin: ((String, String) -> Void)? {
    section == .pinned ? { library.movePin($0, to: $1) } : nil
  }
  private var emptyTitle: String {
    switch section {
    case .pinned: "No pinned noodlets"
    case .recent: "No recent noodlets"
    case .hidden: "No hidden noodlets"
    case .running: "No running noodlets"
    default: "No noodlets"
    }
  }
  /// Apps, Published, Changed and Private are there only while they have something in them.
  private var sections: [LibrarySection] {
    LibrarySection.allCases.filter {
      switch $0 {
      case .apps: hasApps
      case .published: hasPublished
      case .changed: changes > 0
      case .privates: hasPrivate
      default: true
      }
    }
  }

  private var entries: [LibraryEntry] {
    // Pinned ones are in the person's own order.
    let matches = (section == .pinned ? library.menuPinned : library.newest).filter {
      library.hub.contains($0.id) == (space == .hub)
        && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
        // Running lists every noodlet that is up, even hidden, so each can be stopped.
        && (section == .running || (section == .hidden) == library.hidden.contains($0.id))
        && (section != .pinned || library.pinned.contains($0.id))
        && (section != .running || runtime.isRunning($0.id))
        && (section != .apps || library.installed.contains($0.id))
        && (section != .published || publisher.published.contains($0.id))
        && (section != .changed || publisher.changed.contains($0.id))
        && (section != .privates || $0.package.manifest.isPrivate == true)
        && (section != .recent || library.recent.contains($0.id))
        && (category == nil || $0.package.manifest.category == category)
        && (person == nil || library.hubOwners[$0.id] == person)
    }
    if section == .recent {
      return matches.sorted {
        (library.recent.firstIndex(of: $0.id) ?? 999)
          < (library.recent.firstIndex(of: $1.id) ?? 999)
      }
    }
    return matches
  }
  var body: some View {
    NavigationSplitView(columnVisibility: $columnVisibility) {
      List(selection: $selection) {
        Section("Library") {
          ForEach(sections) { section in
            Label(section.rawValue, systemImage: section.symbol).badge(section == .changed ? changes : 0)
              .tag(LibraryFilter.section(section))
          }
        }
        if !categories.isEmpty {
          Section("Categories", isExpanded: $categoriesExpanded) {
            ForEach(categories, id: \.self) { category in
              Label(category.capitalized, systemImage: NoodletManifest.symbol(forCategory: category))
                .tag(LibraryFilter.category(category))
            }
          }
        }
        if space == .hub && !library.hubPeople.isEmpty {
          Section("People", isExpanded: $peopleExpanded) {
            ForEach(library.hubPeople) { person in
              Label(person.name, systemImage: "person").tag(LibraryFilter.hubPerson(person.id))
            }
          }
        }
      }
      .listStyle(.sidebar)
      .scrollContentBackground(.hidden)
      .background(Color.black.opacity(colorScheme == .dark ? 0.24 : 0.04).ignoresSafeArea())
      .controlSize(.large)
      .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
      .toolbar(removing: sidebarOwnsToolbar ? .sidebarToggle : nil)
      .toolbar { sidebarToolbar }
    } detail: {
      ScrollView {
        NoodletGrid(entries: entries, move: movePin, card: card).padding(20)
      }
      .overlay {
        if entries.isEmpty {
          if !search.isEmpty {
            ContentUnavailableView.search(text: search)
          } else {
            ContentUnavailableView(
              emptyTitle,
              systemImage: section?.symbol ?? "square.grid.2x2")
          }
        }
      }
      .conversationTopFade()
      .searchable(text: $search, placement: .toolbar, prompt: "Search")
      .searchFocused($searching)
      .foldsToolbarSearch()
      .background { Button("Search") { searching = true }.keyboardShortcut("f").hidden() }
      .navigationTitle(person?.name ?? category?.capitalized ?? section?.rawValue ?? "All")
      .toolbar { libraryToolbar }
    }
    .navigationSplitViewStyle(.balanced)
    .background {
      ConversationWallpaper(background: background.background, imageURL: background.imageURL)
        .ignoresSafeArea()
    }
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .onChange(of: categories) { _, categories in
      if let category, !categories.contains(category) { selection = .section(.all) }
    }
    .onChange(of: library.hubPeople) { _, people in
      if case .hubPerson(let id) = selection, !people.contains(where: { $0.id == id }) {
        selection = .section(.all)
      }
    }
    .onChange(of: sections) { if let section, !sections.contains(section) { selection = .section(.all) } }
    .task {
      while !Task.isCancelled {
        await publisher.findChanges()
        try? await Task.sleep(for: .seconds(5))
      }
    }
    .onChange(of: library.showing, initial: true) { find(library.showing) }
    .onChange(of: space) { if person != nil { selection = .section(.all) } }
    .onAppear { columnVisibility = sidebarVisible ? .all : .detailOnly }
    .onChange(of: columnVisibility) { _, value in sidebarVisible = value != .detailOnly }
    .sheet(isPresented: Binding(get: { installer.source != nil }, set: { if !$0 { installer.cancel() } })) {
      if let source = installer.source { NoodletInstallSheet(installer: installer, library: library, source: source, open: runtime.open) }
    }
    .sheet(isPresented: Binding(get: { publisher.entry != nil }, set: { if !$0 { publisher.close() } })) {
      if let entry = publisher.entry { NoodletPublishSheet(publisher: publisher, github: publisher.github, entry: entry) }
    }
    .alert(
      AppletBuildIdentity.current.appName,
      isPresented: Binding(
        get: { runtime.error != nil || library.error != nil },
        set: {
          if !$0 {
            runtime.error = nil
            library.error = nil
          }
        }
      )
    ) {
      if let url = runtime.errorSettingsURL {
        Button("Open System Settings") { NSWorkspace.shared.open(url) }
      }
      Button("OK") {
        runtime.error = nil
        library.error = nil
      }
    } message: {
      Text(runtime.error ?? library.error ?? "")
    }
    .quickLookPreview($previewed, in: previews)
    .confirmationDialog(
      "Move to Trash?", isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }),
      titleVisibility: .visible
    ) {
      Button("Move to Trash", role: .destructive) {
        guard let package = trashing?.package else { return }
        Task {
          do { try await library.trash(package) } catch { library.error = error.localizedDescription }
        }
      }
    } message: {
      Text("“\(trashing?.title ?? "")” will be moved to the Trash. Its saved data, secrets and permissions will be deleted.")
    }
    .confirmationDialog(
      "Remove from Library?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible
    ) {
      Button("Remove from Library", role: .destructive) {
        guard let package = removing?.package else { return }
        Task {
          do { try await library.remove(package) } catch { library.error = error.localizedDescription }
        }
      }
    } message: {
      Text("“\(removing?.title ?? "")” stays where it is. Its saved data, secrets and permissions will be deleted. Opening it again adds it back.")
    }
  }
  private func card(_ entry: LibraryEntry) -> NoodletCard {
    var card = NoodletCard(library: library, runtime: runtime, entry: entry,
                           remove: { removing = $0 }, trash: { trashing = $0 }, install: install)
    card.publishing = publisher.items
    card.quickLook = {
      previews = library.previews(of: $0)
      previewed = previews.first
    }
    return card
  }
  /// Leaves only the noodlet's card, as searching for it where it is listed does.
  private func find(_ id: String?) {
    guard let entry = library.entries.first(where: { $0.id == id }) else { return }
    chosenSpace = library.hub.contains(entry.id) ? .hub : .personal
    selection = .section(library.hidden.contains(entry.id) ? .hidden : .all)
    search = entry.title
    // Folded, the search would hide why only one is listed.
    searching = true
    library.showing = nil
  }
  private func install(_ entry: LibraryEntry) {
    Task { do { try await installedApps.toggle(entry) } catch { library.error = error.localizedDescription } }
  }
  /// SwiftUI places its own sidebar toggle last in the sidebar's toolbar section, so
  /// while the sidebar is open it declares the toggle itself to let Open Noodlet
  /// follow it. Column items are hidden with the sidebar; the system toggle and the
  /// detail toolbar's Open Noodlet return then. Toolbar spacers need macOS 26.
  private var sidebarOwnsToolbar: Bool {
    if #available(macOS 26.0, *) { return columnVisibility != .detailOnly }
    return false
  }
  private var openNoodletButton: some View {
    Button { library.choosePackage(open: runtime.open) } label: {
      Label("Open Noodlet", systemImage: "plus")
    }.help("Open Noodlet")
  }
  @ToolbarContentBuilder private var sidebarToolbar: some ToolbarContent {
    if #available(macOS 26.0, *), sidebarOwnsToolbar {
      ToolbarSpacer(.flexible)
      ToolbarItem {
        Button { withAnimation { columnVisibility = .detailOnly } } label: {
          Label("Hide Sidebar", systemImage: "sidebar.leading")
        }.help("Hide Sidebar")
      }
      ToolbarSpacer(.fixed)
      ToolbarItem { openNoodletButton }
    }
  }
  @ToolbarContentBuilder private var libraryToolbar: some ToolbarContent {
    if !sidebarOwnsToolbar {
      ToolbarItem(id: "applet-open", placement: .automatic) { openNoodletButton }
    }
    if #available(macOS 26.0, *) {
      // The system's search field, on the right: without the spacer it follows the sidebar.
      ToolbarSpacer(.flexible, placement: .automatic)
      DefaultToolbarItem(kind: .search, placement: .automatic)
    }
  }
}

@MainActor private struct AppletSpaceCommands: Commands {
  @ObservedObject var library: AppletLibrary
  var body: some Commands { CompanionSpaceCommands(hasHub: library.hasHub) }
}

@MainActor private struct AppletFileCommands: Commands {
  let delegate: AppletDelegate
  @ObservedObject var runtime: AppletRuntime
  @ObservedObject var library: AppletLibrary
  @Environment(\.openWindow) private var openWindow
  var body: some Commands {
    let action = openWindow
    let _ = delegate.openLibrary = { action(id: "library") }
    CommandGroup(replacing: .newItem) {
      Button("Open Library") { delegate.reopenLibrary() }
      Button("Open Noodlet…") {
        delegate.library.choosePackage(open: delegate.runtime.open)
      }.keyboardShortcut("o")
      if let package = runtime.frontPackage {
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([package.url]) }
        if let target = runtime.castTarget(for: package.key) { NoodletCastMenu(target: target) }
        if let entry = library.entries.first(where: { $0.id == package.key }) {
          Divider()
          Button(library.appCommand(for: entry)) {
            // The library's window, which shows its errors, may be closed.
            Task { do { try await delegate.installedApps.toggle(entry) } catch { NSAlert(error: error).runModal() } }
          }
          if let items = delegate.publisher.items(for: entry) {
            Divider()
            NoodletPublishMenu(items: NoodletPublishItems(title: items.title, publish: {
              // The library's window asks what to publish.
              delegate.reopenLibrary()
              items.publish()
            }, isPrivate: items.isPrivate, togglePrivate: items.togglePrivate, installPage: items.installPage, share: items.share, page: items.page))
          }
        }
      }
    }
    NoodletMenuCommands(runtime.frontRunner?.page)
    CommandGroup(after: .windowSize) { NoodletMiniToggle(runtime.frontRunner?.mini, enabled: runtime.frontRunner?.isCasting != true) }
  }
}

