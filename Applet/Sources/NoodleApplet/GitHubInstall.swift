// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppletBridge
import AppletCore
import Foundation
import NoodleSettingsUI
import NoodletRuntime
import SwiftUI

/// A noodlet in a public GitHub repo: at its top, or in one of its folders.
struct GitHubNoodlet: Equatable, Sendable {
  let owner: String
  let repository: String
  let folder: String?

  static let maximumSize = 200 * 1_048_576
  static let maximumFiles = 2_000

  /// A web address answered with its content and status.
  typealias Fetch = @Sendable (URL) async throws -> (Data, Int)

  /// A copy fetched and checked, not yet in the library.
  struct Download: Sendable {
    let package: NoodletPackage
    let commit: String
    let date: Date?
    /// The one Applet published it with, for a noodlet without a picture of its own.
    let picture: Data?
  }

  init(owner: String, repository: String, folder: String?) {
    self.owner = owner
    self.repository = repository
    self.folder = folder
  }

  /// The noodlet `noodlet://install?repo=owner/name&folder=path` asks to install; nil for any other link.
  init?(link: URL) {
    guard link.scheme?.lowercased() == AppletBuildIdentity.current.urlScheme,
          let parts = URLComponents(url: link, resolvingAgainstBaseURL: false),
          parts.host == "install", parts.user == nil, parts.port == nil, ["", "/"].contains(parts.path), parts.fragment == nil,
          let items = parts.queryItems, Set(items.map(\.name)).count == items.count,
          items.allSatisfy({ ["repo", "folder"].contains($0.name) }),
          let repo = items.first(where: { $0.name == "repo" })?.value
    else { return nil }
    self.init(repo: repo, folder: items.first { $0.name == "folder" }?.value)
  }

  /// The one a noodlet's manifest says it came from or is published to.
  init?(_ source: NoodletSource) {
    let site = "https://github.com/"
    guard source.repository.hasPrefix(site) else { return nil }
    self.init(repo: String(source.repository.dropFirst(site.count)), folder: source.folder)
  }

  /// Whether `package` came from it or is published to it. GitHub tells no names apart by case, but does tell folders.
  func isSource(of package: NoodletPackage) -> Bool {
    guard let source = package.manifest.source.flatMap(GitHubNoodlet.init) else { return false }
    return source.owner.caseInsensitiveCompare(owner) == .orderedSame
      && source.repository.caseInsensitiveCompare(repository) == .orderedSame && source.folder == folder
  }

  /// The one of this `name`.
  init?(name: String) {
    let parts = name.split(separator: "/", maxSplits: 2).map(String.init)
    guard parts.count > 1 else { return nil }
    self.init(repo: parts[0] + "/" + parts[1], folder: parts.count > 2 ? parts[2] : nil)
  }

  private init?(repo: String, folder: String?) {
    let names = repo.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    // GitHub's own rules for the names of accounts and repos.
    guard names.count == 2,
          names[0].range(of: "^[A-Za-z0-9][A-Za-z0-9-]{0,38}$", options: .regularExpression) != nil,
          names[1].range(of: "^[A-Za-z0-9._-]{1,100}$", options: .regularExpression) != nil, ![".", ".."].contains(names[1])
    else { return nil }
    if let folder { guard (try? NoodletPath.validate(folder)) != nil else { return nil } }
    self.init(owner: names[0], repository: names[1], folder: folder)
  }

  /// Its page on GitHub, at `commit` when given.
  func page(at commit: String? = nil) -> URL {
    let repo = URL(string: "https://github.com/\(owner)/\(repository)")!
    guard commit != nil || folder != nil else { return repo }
    let tree = repo.appendingPathComponent("tree/\(commit ?? "HEAD")")
    return folder.map { tree.appendingPathComponent($0) } ?? tree
  }
  var name: String { "\(owner)/\(repository)" + (folder.map { "/" + $0 } ?? "") }

  /// Fetches the newest version into a package in `stage`, checked as any other. Everything comes from one commit,
  /// and its size is known before any file is fetched. Nothing in it runs.
  func download(into stage: URL, fetch: @escaping Fetch, progress: @escaping @MainActor (Double) -> Void = { _ in }) async throws -> Download {
    struct Commit: Decodable {
      struct Details: Decodable { struct Person: Decodable { let date: String? }; let committer: Person? }
      let sha: String
      let commit: Details
    }
    struct Tree: Decodable {
      struct Item: Decodable { let path: String, mode: String, type: String; let size: Int? }
      let tree: [Item]
      let truncated: Bool
    }
    let api = "https://api.github.com/repos/\(owner)/\(repository)"
    let head = try JSONDecoder().decode(Commit.self, from: try await Self.get(URL(string: api + "/commits/HEAD")!, fetch))
    guard head.sha.count >= 40, head.sha.allSatisfy(\.isHexDigit) else { throw AppletError("GitHub sent an answer Applet can’t read.") }
    let tree = try JSONDecoder().decode(Tree.self, from: try await Self.get(URL(string: api + "/git/trees/\(head.sha)?recursive=1")!, fetch))
    guard !tree.truncated else { throw AppletError("\(name) is too large to install from.") }

    let prefix = folder.map { $0 + "/" } ?? ""
    // As in any package, hidden files and folders are not part of it.
    let files = tree.tree.filter { $0.type == "blob" && $0.path.hasPrefix(prefix) }
      .map { (name: String($0.path.dropFirst(prefix.count)), item: $0) }
      .filter { !$0.name.split(separator: "/").contains { $0.hasPrefix(".") } }
    guard files.contains(where: { $0.name == AppletFormat.manifest }) else {
      throw AppletError("There is no \(AppletFormat.noun) in \(name).")
    }
    let total = files.reduce(0) { $0 + ($1.item.size ?? 0) }
    guard files.count <= Self.maximumFiles, total <= Self.maximumSize else {
      throw AppletError("This \(AppletFormat.noun) is too large to install: at most \(Self.maximumFiles) files and \(Self.maximumSize / 1_048_576) MB.")
    }
    let url = stage.appendingPathComponent("\(AppletFormat.title).\(AppletBuildIdentity.current.fileExtension)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let raw = URL(string: "https://raw.githubusercontent.com/\(owner)/\(repository)/\(head.sha)")!
    func save(_ file: (name: String, item: Tree.Item)) async throws -> Int {
      guard file.item.mode != "120000" else { throw AppletError("\(file.name) is a link, which a \(AppletFormat.noun) can’t have.") }
      let target = try NoodletPath.child(file.name, in: url)
      let data = try await Self.get(raw.appendingPathComponent(file.item.path), fetch)
      guard !data.starts(with: Data("version https://git-lfs.github.com/spec/".utf8)) else {
        throw AppletError("\(file.name) is kept in Git LFS, which Applet can’t install from.")
      }
      guard file.item.size == nil || file.item.size == data.count else { throw AppletError("\(file.name) didn’t arrive whole. Try again.") }
      try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: target)
      return data.count
    }
    try await withThrowingTaskGroup(of: Int.self) { group in
      var left = files[...], arrived = 0
      for _ in 0..<6 { if let file = left.popFirst() { group.addTask { try await save(file) } } }
      while let count = try await group.next() {
        arrived += count
        await progress(total == 0 ? 1 : Double(arrived) / Double(total))
        if let file = left.popFirst() { group.addTask { try await save(file) } }
      }
    }
    try record(head.sha, content: (try? NoodletPackage(url: url)).flatMap { try? PublishedFile.digest(PublishedFile.all(in: $0)) }, in: url)
    // Nice to have: it installs as well without.
    var picture: Data?
    if !files.contains(where: { $0.name == "preview.png" }),
       let item = tree.tree.first(where: { $0.path == prefix + NoodletPublisher.pictureName }), item.size ?? .max <= 20 * 1_048_576,
       let data = try? await Self.get(raw.appendingPathComponent(item.path), fetch), NSBitmapImageRep(data: data) != nil {
      picture = data
    }
    return Download(package: try NoodletPackage(url: url), commit: head.sha,
                    date: head.commit.committer?.date.flatMap { try? Date($0, strategy: .iso8601) }, picture: picture)
  }

  /// The page others install it from.
  var installPage: URL {
    let page = URL(string: "https://get.usenoodle.app/github/\(owner)/\(repository)")!
    return folder.map { page.appendingPathComponent($0) } ?? page
  }

  /// Notes in the manifest which version the copy matches, for its bot or Applet to compare with later.
  /// `original` is someone else's it started as, kept until it is published so the credit outlasts a failed try.
  func record(_ commit: String, content: String?, original: GitHubNoodlet? = nil, in package: URL) throws {
    let file = package.appendingPathComponent(AppletFormat.manifest)
    guard var manifest = try? JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
      throw AppletError("\(AppletFormat.manifest) in \(name) can’t be read.")
    }
    var source: [String: Any] = ["repository": "https://github.com/\(owner)/\(repository)", "commit": commit, "page": NoodletReadme.format]
    source["folder"] = folder
    source["content"] = content
    source["startedAs"] = original?.name
    manifest["source"] = source
    try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: file)
  }

  private static func get(_ url: URL, _ fetch: Fetch) async throws -> Data {
    let (data, status) = try await fetch(url)
    switch status {
    case 200: return data
    case 404, 409: throw AppletError("GitHub has nothing to install there. The repo may be private, empty or gone.")
    case 403, 429: throw AppletError("GitHub is limiting how much this Mac can ask for. Try again later.")
    default: throw AppletError("GitHub couldn’t answer (\(status)). Try again later.")
    }
  }

  /// Asks GitHub itself, as nobody: no account, cookies or cache.
  static let web: Fetch = { [session = URLSession(configuration: .ephemeral)] url in
    let (data, response) = try await session.data(from: url)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
}

/// Installs a noodlet a link asked for, once the person agrees: until then it is a checked download outside the library.
@MainActor final class NoodletInstaller: ObservableObject {
  enum State {
    case loading(Double)
    case ready(GitHubNoodlet.Download)
    /// It is in the library already, so there is nothing to install.
    case installed(LibraryEntry)
    case failed(String)
  }
  /// What the person is being asked about; nil when nothing is.
  @Published private(set) var source: GitHubNoodlet?
  @Published private(set) var state = State.loading(0)
  private(set) var loading: Task<Void, Never>?
  /// Whether it also gets an app of its own. Off again for each noodlet.
  @Published var addsApp = false
  private let library: AppletLibrary
  private let apps: InstalledApps?
  private let fetch: GitHubNoodlet.Fetch
  private var stage: URL?

  init(library: AppletLibrary, apps: InstalledApps? = nil, fetch: @escaping GitHubNoodlet.Fetch = GitHubNoodlet.web) {
    self.library = library
    self.apps = apps
    self.fetch = fetch
  }

  func ask(_ source: GitHubNoodlet) {
    cancel()
    addsApp = false
    if let entry = library.entries.first(where: { source.isSource(of: $0.package) }) {
      state = .installed(entry)
      self.source = source
      return
    }
    let stage = FileManager.default.temporaryDirectory.appendingPathComponent("Install-\(UUID().uuidString)", isDirectory: true)
    self.stage = stage
    self.source = source
    state = .loading(0)
    loading = Task { [weak self, fetch] in
      let result: State
      do {
        result = .ready(try await source.download(into: stage, fetch: fetch) { done in
          if self?.stage == stage { self?.state = .loading(done) }
        })
      } catch { result = .failed(error.localizedDescription) }
      // Cancelled, or another link took its place.
      guard let self, self.stage == stage else {
        try? FileManager.default.removeItem(at: stage)
        return
      }
      self.state = result
    }
  }

  func cancel() {
    loading?.cancel()
    loading = nil
    if let stage { try? FileManager.default.removeItem(at: stage) }
    stage = nil
    source = nil
  }

  /// Returns the noodlet for Applet to open, or nil when it opened in an app of its own.
  @discardableResult func install() async throws -> NoodletPackage? {
    guard case .ready(let download) = state, source != nil else { return nil }
    let apps = addsApp ? apps : nil
    let package = try await library.add(download.package, picture: download.picture)
    cancel()
    guard let apps, let entry = library.entries.first(where: { $0.id == package.key }) else { return package }
    do {
      return apps.launch(try await apps.add(entry)) ? nil : package
    } catch {
      library.error = "“\(entry.title)” is installed, but couldn’t be added to Applications. \(error.localizedDescription)"
      return package
    }
  }
}

/// Asks before installing a noodlet from GitHub: what it is, where it comes from and what it may use. One the library has
/// already it only offers to open.
struct NoodletInstallSheet: View {
  @ObservedObject var installer: NoodletInstaller
  @ObservedObject var library: AppletLibrary
  @ObservedObject var github = GitHubAccount.shared
  let source: GitHubNoodlet
  let open: (NoodletPackage) -> Void
  @State private var installing = false
  @State private var failure: String?

  private var download: GitHubNoodlet.Download? {
    if case .ready(let download) = installer.state { return download }
    return nil
  }
  private var installed: LibraryEntry? {
    if case .installed(let entry) = installer.state { return entry }
    return nil
  }
  private var package: NoodletPackage? { download?.package ?? installed?.package }
  /// The one Applet took or published it with, else the noodlet's own.
  private var picture: NSImage? {
    if let installed { return NSImage(contentsOf: library.thumbnail(of: installed)) }
    return download.flatMap { download in
      download.picture.flatMap(NSImage.init(data:))
        ?? (try? NoodletPath.child("preview.png", in: download.package.url)).flatMap(NSImage.init(contentsOf:))
    }
  }
  /// Published from the account connected here.
  private var isOwn: Bool { github.login.map { $0.caseInsensitiveCompare(source.owner) == .orderedSame } ?? false }
  private var problem: String? {
    if case .failed(let message) = installer.state { return message }
    return failure
  }
  private var version: String {
    guard let download else { return "" }
    return ([String(download.commit.prefix(7))] + [download.date?.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 })
      .joined(separator: ", ")
  }
  private var asks: String {
    guard let download else { return "" }
    let titles = (download.package.manifest.permissions ?? []).compactMap { NoodletManifest.permissionTitles[$0] }
    return titles.isEmpty ? "Nothing else" : titles.formatted(.list(type: .and, width: .narrow))
  }

  var body: some View {
    let title = package?.manifest.title ?? source.repository
    VStack(spacing: 0) {
      ZStack {
        LinearGradient(colors: [Color(red: 0.2, green: 0.3, blue: 0.28), Color(red: 0.53, green: 0.61, blue: 0.39)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
        if let picture {
          Color.clear.overlay { Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill) }
        } else if let package {
          NoodletIcon(package.manifest, package: package.url, size: 88).shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        }
      }.frame(height: 220).clipped()
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 12) {
          Group {
            if let package {
              NoodletIcon(package.manifest, package: package.url, size: 46)
            } else {
              RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary)
            }
          }.frame(width: 46, height: 46)
          VStack(alignment: .leading, spacing: 2) {
            Text(installed == nil ? "Install “\(title)”?" : "You already have “\(title)”").font(.headline).lineLimit(1).truncationMode(.middle)
            Text(package?.manifest.summary ?? " ").foregroundStyle(.secondary).lineLimit(1)
          }
        }
        if let installed {
          HStack {
            if isOwn { Text("You published this \(AppletFormat.noun).").font(.callout).foregroundStyle(.secondary) }
            Spacer()
            Button("Cancel") { installer.cancel() }.keyboardShortcut(.cancelAction)
            // Not the default button: a link that opens this must not be one Return away from running it.
            Button("Open") {
              installer.cancel()
              open(installed.package)
            }.buttonStyle(.borderedProminent)
          }
        } else {
          offer
        }
      }.padding(20)
    }
    .frame(width: 440)
    .noodleSheetSizing()
    .interactiveDismissDisabled(installing)
  }

  /// Where it comes from, what it may use, and Install.
  @ViewBuilder private var offer: some View {
    VStack(spacing: 0) {
      row("From") {
        Link(destination: source.page(at: download?.commit)) {
          Text("github.com/\(source.owner)/\(source.repository)").lineLimit(1).truncationMode(.tail)
        }.help(source.page(at: download?.commit).absoluteString)
      }
      row("Version") { Text(version) }
      row("Can use") { Text(download == nil ? "" : "Internet") }
      row("Will ask for", last: true) { Text(asks).lineLimit(1) }
    }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    Group {
      if let problem {
        Text(problem).foregroundStyle(.red)
      } else if case .loading(let done) = installer.state {
        ProgressView(value: done)
      } else if isOwn {
        Text("You published this \(AppletFormat.noun).").foregroundStyle(.secondary)
      } else {
        Text("Noodle hasn’t checked this \(AppletFormat.noun). Install it only if you trust who made it.").foregroundStyle(.secondary)
      }
    }.font(.callout).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
    HStack {
      Toggle("Add to Applications", isOn: $installer.addsApp).toggleStyle(.switch).controlSize(.small).disabled(download == nil || installing)
        .help("Gives it an app of its own, with its own icon and place in the Dock")
      Spacer()
      Button("Cancel") { installer.cancel() }.keyboardShortcut(.cancelAction).disabled(installing)
      // Not the default button: a link that opens this must not be one Return away from installing.
      Button("Install") {
        installing = true
        Task {
          defer { installing = false }
          do { if let package = try await installer.install() { open(package) } } catch { failure = error.localizedDescription }
        }
      }.buttonStyle(.borderedProminent).disabled(download == nil || installing)
    }
  }

  private func row(_ title: String, last: Bool = false, @ViewBuilder value: () -> some View) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 16) {
        Text(title)
        Spacer(minLength: 0)
        value().foregroundStyle(.secondary)
      }.padding(.horizontal, 12).frame(height: 34)
      if !last { Divider().padding(.leading, 12) }
    }
  }
}
