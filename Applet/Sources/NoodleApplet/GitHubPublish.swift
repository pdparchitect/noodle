// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AppKit
import AppletBridge
import AppletCore
import CryptoKit
import Foundation
import NoodleSettingsUI
import NoodletRuntime
import SwiftUI

/// One of a noodlet's files as it would be published.
struct PublishedFile: Sendable {
  let name: String
  let size: Int
  /// Git's own name for the content, which says whether GitHub has the same.
  let sha: String
  /// The first line that looks like a password or key.
  let keyLine: Int?

  /// The most GitHub takes for a file sent through its API: 40 MiB goes, a little more is refused.
  static let maximumSize = 40 * 1_048_576

  init(name: String, data: Data) {
    self.name = name
    size = data.count
    sha = Insecure.SHA1.hash(data: Data("blob \(data.count)\0".utf8) + data).map { String(format: "%02x", $0) }.joined()
    keyLine = Self.keyLine(in: data)
  }

  /// The files of `package` that would go: all but the hidden ones, which are not part of any package, and those it
  /// ignores. Its manifest and entry always go, as it can't run without them.
  static func names(in package: NoodletPackage) throws -> [String] {
    let names = try package.names(), ignored = try IgnoredFiles(names, in: package)
    let needed = [AppletFormat.manifestName(in: package.url), package.manifest.entry]
    return names.filter { needed.contains($0) || !ignored.contains($0) }
  }

  /// The files of `package` it ignores, all but its README and picture, which its page on GitHub may show.
  static func ignored(in package: NoodletPackage) throws -> Set<String> {
    Set(try package.names()).subtracting(try names(in: package)).subtracting([NoodletReadme.name, "preview.png"])
  }

  /// Every file of `package` that would go, each read alone.
  static func all(in package: NoodletPackage) throws -> [PublishedFile] {
    let names = try names(in: package)
    guard names.count <= GitHubNoodlet.maximumFiles else {
      throw AppletError("This \(AppletFormat.noun) has more than \(GitHubNoodlet.maximumFiles) files, the most that can be installed.")
    }
    var files: [PublishedFile] = []
    for name in names {
      try Task.checkCancellation()
      let size = try package.url.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= maximumSize else { throw AppletError("\(name) is larger than \(maximumSize / 1_048_576) MB, the most GitHub takes for one file. Ask your bot to compress or split it.") }
      files.append(PublishedFile(name: name, data: try content(of: name, in: package)))
    }
    guard files.reduce(0, { $0 + $1.size }) <= GitHubNoodlet.maximumSize else {
      throw AppletError("This \(AppletFormat.noun) is larger than \(GitHubNoodlet.maximumSize / 1_048_576) MB, the most that can be installed.")
    }
    return files
  }

  /// One digest of all of them.
  static func digest(_ files: [PublishedFile]) -> String {
    NoodletPackage.digest(Data(files.map { "\($0.sha) \($0.name)\n" }.joined().utf8))
  }

  /// A file as published: the manifest without its note of where this copy is published, which is only about this copy.
  static func content(of name: String, in package: NoodletPackage) throws -> Data {
    let data = try Data(contentsOf: NoodletPath.child(name, in: package.url))
    guard name == AppletFormat.manifestName(in: package.url),
          var manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
    manifest["source"] = nil
    return try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  }

  private static let keys = try! NSRegularExpression(pattern: [
    #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
    #"\b(?:sk|pk|rk)[-_](?:live|test|proj|ant|or)[-_][A-Za-z0-9_-]{16,}"#, #"\bsk-[A-Za-z0-9]{32,}"#,
    #"\bgh[opsur]_[A-Za-z0-9]{30,}"#, #"\bgithub_pat_[A-Za-z0-9_]{30,}"#, #"\bglpat-[A-Za-z0-9_-]{16,}"#,
    #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#, #"\bAIza[0-9A-Za-z_-]{35}"#, #"\bxox[abprs]-[A-Za-z0-9-]{10,}"#,
    #"(?i)(?:api[_-]?key|secret|token|passw(?:or)?d)["']?\s*[:=]\s*["'`][^"'`\s]{12,}["'`]"#,
  ].joined(separator: "|"))

  static func keyLine(in data: Data) -> Int? {
    guard let text = String(data: data, encoding: .utf8),
          let found = keys.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).flatMap({ Range($0.range, in: text) })
    else { return nil }
    return text[..<found.lowerBound].reduce(1) { $1.isNewline ? $0 + 1 : $0 }
  }
}

/// What a noodlet's `.gitignore` files and its manifest's `ignore` leave out, matched as Git does on a Mac. A file's
/// last matching pattern decides, a folder's own list after those above it, and the manifest's after them all.
private struct IgnoredFiles {
  private struct Rule { let folder: [String], pattern: [String], onlyFolders: Bool, keeps: Bool }
  private var rules: [Rule] = []

  init(_ names: [String], in package: NoodletPackage) throws {
    var folders: Set<String> = [""]
    for name in names {
      var folder = name
      while let slash = folder.lastIndex(of: "/") {
        folder = String(folder[..<slash])
        folders.insert(folder + "/")
      }
    }
    for folder in folders.sorted() {
      let list = try NoodletPath.child(folder + ".gitignore", in: package.url)
      guard FileManager.default.fileExists(atPath: list.path) else { continue }
      // One that can't be read stops everything: what it names must not go.
      add(String(decoding: try Data(contentsOf: list), as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init), in: folder)
    }
    add(package.manifest.ignore ?? [], in: "")
  }

  private mutating func add(_ lines: [String], in folder: String) {
    // An accent may be written with its letter or apart from it.
    for var line in lines.map(\.precomposedStringWithCanonicalMapping) where !line.hasPrefix("#") {
      while line.hasSuffix(" "), !line.hasSuffix("\\ ") { line.removeLast() }
      let keeps = line.hasPrefix("!")
      if keeps { line.removeFirst() }
      let onlyFolders = line.hasSuffix("/")
      if onlyFolders { line.removeLast() }
      guard !line.isEmpty else { continue }
      // One without a slash matches at any depth.
      let pattern = (line.contains("/") ? [] : ["**"]) + line.split(separator: "/").map(String.init)
      rules.append(Rule(folder: folder.precomposedStringWithCanonicalMapping.split(separator: "/").map(String.init), pattern: pattern, onlyFolders: onlyFolders, keeps: keeps))
    }
  }

  /// Whether it, or a folder it is in, is ignored. Nothing in an ignored folder can be kept.
  func contains(_ name: String) -> Bool {
    let path = name.precomposedStringWithCanonicalMapping.split(separator: "/").map(String.init)
    return path.indices.contains { end in
      let rule = rules.last { rule in
        (!rule.onlyFolders || end < path.count - 1) && end >= rule.folder.count && path.starts(with: rule.folder)
          && Self.matches(rule.pattern[...], path[rule.folder.count...end])
      }
      return rule.map { !$0.keeps } ?? false
    }
  }

  private static func matches(_ pattern: ArraySlice<String>, _ path: ArraySlice<String>) -> Bool {
    guard let first = pattern.first else { return path.isEmpty }
    guard first == "**" else {
      guard let name = path.first else { return false }
      return fnmatch(first, name, FNM_CASEFOLD) == 0 && matches(pattern.dropFirst(), path.dropFirst())
    }
    let rest = pattern.dropFirst()
    // At the end it is everything inside, not the folder itself.
    return rest.isEmpty ? !path.isEmpty : (0...path.count).contains { matches(rest, path.dropFirst($0)) }
  }
}

/// Publishes a noodlet to a GitHub repo of the person's, once they have seen every file that goes. Each time is one
/// commit on top of what the repo has, so nothing there is lost.
@MainActor final class NoodletPublisher: ObservableObject {
  struct Change: Identifiable, Equatable {
    enum Kind: String { case added = "New", changed = "Changed", removed = "Removed" }
    let file: String
    let kind: Kind
    let size: Int
    let keyLine: Int?
    var id: String { file }
  }
  /// What the person is shown before anything goes.
  struct Review {
    /// Where it is published already; nil the first time.
    let target: GitHubNoodlet?
    /// Never published, though a repo may have been made for it.
    let isNew: Bool
    let head: String?
    let files: [PublishedFile]
    let changes: [Change]
    /// The noodlet's own files that don't go, as it ignores them.
    var ignored: Set<String> = []
    /// The repo has moved on since this copy last matched it.
    let movedOn: Bool
    /// Someone else's it was installed from.
    let original: GitHubNoodlet?
    /// Its window as the library shows it, for a noodlet without a picture of its own, when the repo hasn't got it yet.
    let picture: Data?
    /// The blob of a picture Applet put among the noodlet's own files, which goes where its others are.
    let misplaced: String?
    /// Its short video, when the repo hasn't got it yet.
    let clip: Data?
    /// The page the repo shows; nil when it is all the person's own.
    let readme: NoodletReadme?
  }
  enum State { case checking, ready(Review), publishing(Double), published(GitHubNoodlet), failed(String), refused(String) }
  private struct Head { let branch: String, commit: String, tree: String, files: [String: String], hidden: [String: String] }
  /// Where the install page looks for the video. Hidden, so no one installs it.
  private static let clipName = ".github/preview.mp4"
  /// Where Applet puts its picture, beside that. A noodlet's own `preview.png` is one of its files.
  static let pictureName = ".github/preview.png"

  /// What is being published; nil when nothing is.
  @Published private(set) var entry: LibraryEntry?
  @Published private(set) var state = State.checking
  /// Whether publishing can still stop with nothing of the noodlet on GitHub changed.
  @Published private(set) var canCancel = true
  /// Why the last try failed, with the review still there to change.
  @Published private(set) var problem: String?
  /// The published noodlets whose files have changed since, by their library keys.
  @Published private(set) var changed: Set<String> = []
  /// Every noodlet published to the person's account, changed since or not, by library key.
  @Published private(set) var published: Set<String> = []
  private var looked: [String: (files: [String], changed: Bool)] = [:]
  let github: GitHubAccount
  private(set) var work: Task<Void, Never>?
  private let library: AppletLibrary
  private let pause: GitHubAccount.Pause
  private let open: @MainActor (URL) -> Void

  init(library: AppletLibrary, github: GitHubAccount, pause: @escaping GitHubAccount.Pause = { try await Task.sleep(for: .seconds($0)) },
       open: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }) {
    self.library = library
    self.github = github
    self.pause = pause
    self.open = open
  }

  /// Nil for a Hub's noodlets, which belong to the people who use it.
  func items(for entry: LibraryEntry) -> NoodletPublishItems? {
    guard !library.hub.contains(entry.id) else { return nil }
    let isPrivate = entry.package.manifest.isPrivate == true
    let setPrivate = { try self.setPrivate(!isPrivate, entry) }
    guard let target = own(entry.package) else {
      return NoodletPublishItems(title: "Publish to GitHub…", publish: { self.ask(entry) }, isPrivate: isPrivate, togglePrivate: setPrivate)
    }
    // A private one that was published before keeps only its page, where the person can delete it.
    return NoodletPublishItems(title: "Publish Changes…", publish: { self.ask(entry) }, isPrivate: isPrivate, togglePrivate: setPrivate,
                               installPage: isPrivate ? nil : target.installPage,
                               share: isPublished(entry.package) && !isPrivate ? { self.share(entry, at: target.installPage) } : nil, page: target.page())
  }

  /// Marks it in its manifest, as its bot does.
  private func setPrivate(_ isPrivate: Bool, _ entry: LibraryEntry) throws {
    let file = entry.package.url.appendingPathComponent(AppletFormat.manifestName(in: entry.package.url))
    guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
      throw AppletError("\(file.lastPathComponent) can’t be read.")
    }
    manifest["private"] = isPrivate ? true : nil
    try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: file, options: .atomic)
    library.scan()
    Task { await findChanges() }
  }

  /// As its manifest is now: its bot may have marked it since the library looked.
  private static func refusal(_ package: NoodletPackage) -> String? {
    do {
      let current = try NoodletPackage(url: package.url)
      return current.manifest.isPrivate == true ? "It’s marked as private." : nil
    } catch {
      let name = AppletFormat.manifestName(in: package.url)
      return "Applet couldn’t check whether this noodlet is private in \(name). \(error.localizedDescription)"
    }
  }

  /// Whether an earlier version of it is on GitHub.
  func wasPublished(_ entry: LibraryEntry) -> Bool { isPublished(entry.package) }

  /// Drafts a post about one that is published already.
  private func share(_ entry: LibraryEntry, at link: URL) {
    let manifest = entry.package.manifest
    open(NoodletPost(title: manifest.title, about: manifest.summary ?? "", isNew: nil, original: nil, link: link).page)
  }

  /// Looks for the published noodlets, and which have changes to publish. It asks GitHub nothing, and reads only what was touched
  /// since it last looked.
  func findChanges() async {
    await github.reading?.value
    var found: [String: (files: [String], changed: Bool)] = [:]
    for entry in library.entries where own(entry.package) != nil && !library.hub.contains(entry.id) {
      let url = entry.package.url, known = looked[entry.id]
      found[entry.id] = await Task.detached {
        guard let package = try? NoodletPackage(url: url), let names = try? PublishedFile.names(in: package) else { return known }
        let files = names.map { name in
          let values = try? url.appendingPathComponent(name).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
          return "\(name) \(values?.fileSize ?? 0) \(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        if let known, known.files == files { return known }
        guard let content = package.manifest.source?.content, let now = try? PublishedFile.all(in: package) else { return (files, false) }
        return (files, package.manifest.isPrivate != true && (package.manifest.source?.page != NoodletReadme.format || PublishedFile.digest(now) != content))
      }.value
    }
    looked = found
    let changed = Set(found.filter(\.value.changed).keys)
    if self.changed != changed { self.changed = changed }
    let published = Set(library.entries.filter { !library.hub.contains($0.id) && isPublished($0.package) }.map(\.id))
    if self.published != published { self.published = published }
  }

  func ask(_ entry: LibraryEntry) {
    close()
    if let reason = Self.refusal(entry.package) {
      self.entry = entry
      state = .refused(reason)
      return
    }
    if let reading = github.reading {
      work = Task {
        await reading.value
        if !Task.isCancelled { ask(entry) }
      }
      return
    }
    self.entry = entry
    if github.login == nil { github.connect() } else { check() }
  }

  func close() {
    work?.cancel()
    work = nil
    entry = nil
    problem = nil
    if github.login == nil { github.cancel() }
  }

  /// Stops publishing, leaving what is on GitHub as it was.
  func cancel() {
    if canCancel { close() }
  }

  /// Compares the noodlet with what GitHub has, sending nothing.
  func check() {
    guard let entry else { return }
    work?.cancel()
    problem = nil
    if let reason = Self.refusal(entry.package) { state = .refused(reason); return }
    state = .checking
    work = Task {
      do {
        let review = try await review(entry)
        if !Task.isCancelled { state = .ready(review) }
      } catch { if !Task.isCancelled { state = .failed(error.localizedDescription) } }
    }
  }

  func clip(of entry: LibraryEntry) -> URL { library.clip(of: entry.id) }
  func thumbnail(of entry: LibraryEntry) -> URL { library.thumbnail(of: entry) }
  func copyPreview(_ file: URL, of entry: LibraryEntry) { library.copyPreview(file, of: entry) }

  /// `name` is for a new repo, and `note` says what is new in one that is there. `post` drafts a post on X once it is published.
  func publish(name: String, note: String, picture: Bool, clip: Bool, post: Bool) {
    guard let entry, case .ready(let review) = state else { return }
    problem = nil
    state = .publishing(0)
    canCancel = true
    work = Task {
      defer { if !Task.isCancelled { canCancel = true } }
      do {
        let target = try await publish(entry.package, review, name: name, note: note, picture: picture, clip: clip)
        guard !Task.isCancelled else { return }
        state = .published(target)
        if post {
          let manifest = entry.package.manifest
          // When only its page on GitHub changed there is no new version to speak of.
          let onlyPage = note.isEmpty && review.changes.allSatisfy { [NoodletReadme.name, Self.clipName, Self.pictureName, "preview.png"].contains($0.file) }
          let isNew = review.isNew ? true : onlyPage ? nil : false
          open(NoodletPost(title: manifest.title, about: isNew == false ? note : manifest.summary ?? "", isNew: isNew,
                           original: review.original?.name, link: target.installPage).page)
        }
      } catch {
        if !Task.isCancelled { problem = error.localizedDescription }
        library.scan()
        await findChanges()
        guard !Task.isCancelled else { return }
        if let reason = Self.refusal(entry.package) { problem = nil; state = .refused(reason); return }
        // A repo may have been made before it failed; the next try goes on with that one.
        if let made = try? await self.review(entry), !Task.isCancelled { state = .ready(made) } else if !Task.isCancelled { state = .ready(review) }
      }
    }
  }

  /// A repo made by a try that failed has nothing of the noodlet in it yet.
  private func isPublished(_ package: NoodletPackage) -> Bool { own(package) != nil && package.manifest.source?.content != "" }

  /// The person's own repo a noodlet is published to.
  private func own(_ package: NoodletPackage) -> GitHubNoodlet? {
    package.manifest.source.flatMap(GitHubNoodlet.init).flatMap { $0.owner.caseInsensitiveCompare(github.login ?? "") == .orderedSame ? $0 : nil }
  }

  private func review(_ entry: LibraryEntry) async throws -> Review {
    // Read again: its bot may have changed it since the library looked.
    let package = try NoodletPackage(url: entry.package.url)
    let (files, ignored) = try await Task.detached { (try PublishedFile.all(in: package), try PublishedFile.ignored(in: package)) }.value
    if let missing = package.manifest.assets?.first(where: { asset in !files.contains { $0.name == asset } }) {
      throw AppletError("\(missing) is listed under assets in noodlet.json, but isn’t one of the files that would be published. Ask your bot to correct the list.")
    }
    let ownPicture = files.contains { $0.name == "preview.png" }, picture = try? Data(contentsOf: library.thumbnail(of: entry))
    let words = files.contains { $0.name == NoodletReadme.name } ? String(decoding: try PublishedFile.content(of: NoodletReadme.name, in: package), as: UTF8.self) : nil
    // Its own picture is one of its files, whatever the library shows.
    let shown = ownPicture ? try PublishedFile.content(of: "preview.png", in: package) : picture
    let film = try? Data(contentsOf: library.clip(of: package.key))
    let started = package.manifest.source?.startedAs.flatMap(GitHubNoodlet.init(name:))
    guard let target = own(package), let source = package.manifest.source, let head = try await head(of: target) else {
      let original = own(package) == nil ? package.manifest.source.flatMap(GitHubNoodlet.init) : started
      let readme = NoodletReadme(package, own: words, there: nil, picture: shown, original: original)
      let place = GitHubNoodlet(owner: github.login ?? "", repository: Self.suggestedName(package.manifest.title), folder: nil)
      return Review(target: nil, isNew: true, head: nil, files: files, changes: Self.changes(Self.going(files, readme, to: place, picture: true), [:]) + Self.change(film, there: nil),
                    movedOn: false, original: original, picture: ownPicture ? nil : picture, misplaced: nil, clip: film, readme: readme)
    }
    let isNew = Self.isNew(head.files), original = isNew ? started : nil
    let there = isNew ? nil : try await text(head.files[NoodletReadme.name], of: target)
    var misplaced: String?, moved: [Change] = []
    if !ownPicture, let there, let sha = head.files["preview.png"], let data = try await blob(sha, of: target), NoodletReadme.shows(data, in: there) {
      misplaced = sha
      moved = [Change(file: "preview.png", kind: .removed, size: 0, keyLine: nil), Change(file: Self.pictureName, kind: .added, size: data.count, keyLine: nil)]
    }
    let kept = misplaced != nil || head.hidden[Self.pictureName] != nil ? Self.pictureName : head.files["preview.png"] != nil ? "preview.png" : nil
    let readme = NoodletReadme(package, own: words, there: there, picture: shown, kept: kept, original: original)
    // Without Applet's marks the page there is the person's, unless the noodlet has a whole one of its own.
    let theirs = readme == nil && there != nil && words?.contains("https://get.usenoodle.app/") != true
    let changes = Self.changes(Self.going(files, readme, to: target, picture: true, without: theirs), head.files, ignored: ignored), digest = PublishedFile.digest(files)
    if changes.isEmpty, head.commit != source.commit || digest != source.content || source.page != NoodletReadme.format {
      // It matches after all, as when the same change was made on another Mac.
      try target.record(head.commit, content: digest, in: package.url)
      await findChanges()
    }
    let filmed = Self.change(film, there: head.hidden[Self.clipName])
    return Review(target: target, isNew: isNew, head: head.commit, files: files, changes: changes + moved + filmed, ignored: ignored,
                  movedOn: head.commit != source.commit, original: original,
                  picture: !ownPicture && (readme?.hasNewPicture ?? isNew) ? picture : nil, misplaced: misplaced, clip: filmed.isEmpty ? nil : film, readme: readme)
  }

  /// Its video as one of the changes, when it has one the repo hasn't.
  private static func change(_ clip: Data?, there: String?) -> [Change] {
    guard let clip, PublishedFile(name: clipName, data: clip).sha != there else { return [] }
    return [Change(file: clipName, kind: there == nil ? .added : .changed, size: clip.count, keyLine: nil)]
  }

  /// A noodlet's files with its README as the repo will show it, or `without` one when the repo's is the person's.
  private static func going(_ files: [PublishedFile], _ readme: NoodletReadme?, to target: GitHubNoodlet, picture: Bool, without: Bool = false) -> [PublishedFile] {
    guard readme != nil || without else { return files }
    let page = readme.map { PublishedFile(name: NoodletReadme.name, data: Data($0.text(for: target, picture: picture).utf8)) }
    return (files.filter { $0.name != NoodletReadme.name } + (page.map { [$0] } ?? [])).sorted { $0.name < $1.name }
  }

  /// A text file as the repo has it.
  private func text(_ sha: String?, of target: GitHubNoodlet) async throws -> String? {
    try await blob(sha, of: target).map { String(decoding: $0, as: UTF8.self) }
  }
  private func blob(_ sha: String?, of target: GitHubNoodlet) async throws -> Data? {
    guard let sha else { return nil }
    let (blob, status) = try await github.call("GET", "/repos/\(target.owner)/\(target.repository)/git/blobs/" + sha)
    try Self.accept(status)
    guard let data = (blob["content"] as? String).flatMap({ Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }) else { throw Self.unclear }
    return data
  }

  /// A repo Applet has made but not yet filled holds only the README GitHub starts it with.
  private static func isNew(_ there: [String: String]) -> Bool { Set(there.keys) == ["README.md"] }

  private static func changes(_ files: [PublishedFile], _ there: [String: String], ignored: Set<String> = []) -> [Change] {
    let names = Set(files.map(\.name))
    // What people keep beside a noodlet's own files stays, a picture for its page among it, but not one it now ignores.
    let kept = ["readme", "license", "licence", "copying", "notice", "changelog", "contributing", "preview.png"]
    let removed = there.keys.filter { name in !names.contains(name) && (ignored.contains(name) || !kept.contains { name.lowercased().hasPrefix($0) }) }
    return files.filter { there[$0.name] != $0.sha }
      .map { Change(file: $0.name, kind: there[$0.name] == nil ? .added : .changed, size: $0.size, keyLine: $0.keyLine) }
      + removed.sorted().map { Change(file: $0, kind: .removed, size: 0, keyLine: nil) }
  }

  /// What the repo has now, its files relative to the noodlet's folder; nil when there is no such repo.
  private func head(of target: GitHubNoodlet) async throws -> Head? {
    let repo = "/repos/\(target.owner)/\(target.repository)"
    let (about, status) = try await github.call("GET", repo)
    if status == 404 { return nil }
    try Self.accept(status)
    guard let branch = about["default_branch"] as? String,
          let place = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { throw Self.unclear }
    let (ref, found) = try await github.call("GET", repo + "/git/ref/heads/" + place)
    try Self.accept(found)
    guard let commit = (ref["object"] as? [String: Any])?["sha"] as? String else { throw Self.unclear }
    let (details, _) = try await github.call("GET", repo + "/git/commits/" + commit)
    guard let tree = (details["tree"] as? [String: Any])?["sha"] as? String else { throw Self.unclear }
    let (listing, listed) = try await github.call("GET", repo + "/git/trees/" + tree + "?recursive=1")
    try Self.accept(listed)
    guard let items = listing["tree"] as? [[String: Any]], listing["truncated"] as? Bool != true else {
      throw AppletError("\(target.name) is too large for Applet to compare with.")
    }
    let prefix = target.folder.map { $0 + "/" } ?? ""
    var files: [String: String] = [:], hidden: [String: String] = [:]
    for item in items where item["type"] as? String == "blob" {
      guard let path = item["path"] as? String, path.hasPrefix(prefix) else { continue }
      let name = String(path.dropFirst(prefix.count))
      let isHidden = name.split(separator: "/").contains { $0.hasPrefix(".") }
      if isHidden { hidden[name] = item["sha"] as? String } else { files[name] = item["sha"] as? String }
    }
    return Head(branch: place, commit: commit, tree: tree, files: files, hidden: hidden)
  }

  private func publish(_ package: NoodletPackage, _ review: Review, name: String, note: String, picture: Bool, clip: Bool) async throws -> GitHubNoodlet {
    try Self.refusePrivate(package)
    let title = package.manifest.title
    let target: GitHubNoodlet, head: Head
    var files = review.files
    if let known = review.target {
      guard let now = try await self.head(of: known), now.commit == review.head else { throw Self.movedOn }
      (target, head) = (known, now)
    } else {
      // Stopped before it is noted, the repo would stand in the way of the next try.
      canCancel = false
      target = try await create(name, for: package.manifest)
      var made: Head?
      // GitHub takes a moment to fill a new repo.
      for _ in 0..<10 where made == nil {
        made = try? await self.head(of: target)
        if made == nil { try await pause(1) }
      }
      guard let made else { throw Self.unclear }
      // From here on a failed try goes on with this repo instead of making another.
      try target.record(made.commit, content: "", original: review.original, in: package.url)
      canCancel = true
      head = made
    }
    // A README it came with installs this copy, not the one it was made from.
    if let original = review.original, let index = files.firstIndex(where: { $0.name == "README.md" }) {
      let data = try PublishedFile.content(of: "README.md", in: package), text = String(decoding: data, as: UTF8.self)
      let own = text.replacingOccurrences(of: original.installPage.absoluteString + ")", with: target.installPage.absoluteString + ")")
      if own != text, PublishedFile(name: "README.md", data: data).sha == files[index].sha {
        try Data(own.utf8).write(to: NoodletPath.child("README.md", in: package.url))
        files[index] = PublishedFile(name: "README.md", data: Data(own.utf8))
      }
    }
    let repo = "/repos/\(target.owner)/\(target.repository)", prefix = target.folder.map { $0 + "/" } ?? ""
    var items: [[String: Any]] = []
    func add(_ name: String, _ data: Data) async throws {
      let (blob, status) = try await github.call("POST", repo + "/git/blobs", ["content": data.base64EncodedString(), "encoding": "base64"])
      // GitHub doesn't document what it refuses, so its own reason is the one to show.
      if status == 422 || status >= 500 {
        let size = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        if status == 422, let reason = blob["message"] as? String { throw AppletError("GitHub refused \(name) (\(size)): \(reason)") }
        throw AppletError("GitHub couldn’t take \(name) (\(size), error \(status)). Try again later.")
      }
      try Self.accept(status)
      guard let sha = blob["sha"] as? String else { throw Self.unclear }
      items.append(["path": prefix + name, "mode": "100644", "type": "blob", "sha": sha])
    }
    let theirs = review.readme == nil && !review.changes.contains { $0.file == NoodletReadme.name }
    let changes = Self.changes(Self.going(files, review.readme, to: target, picture: picture, without: theirs), head.files, ignored: review.ignored), reviewed = Dictionary(uniqueKeysWithValues: files.map { ($0.name, $0.sha) })
    for (index, change) in changes.enumerated() {
      try Task.checkCancellation()
      if change.kind == .removed {
        items.append(["path": prefix + change.file, "mode": "100644", "type": "blob", "sha": NSNull()])
      } else if change.file == NoodletReadme.name, let readme = review.readme {
        guard try reviewed[change.file] == nil || PublishedFile(name: change.file, data: PublishedFile.content(of: change.file, in: package)).sha == reviewed[change.file] else {
          throw AppletError("\(change.file) changed while you were looking. Check the files again, then publish.")
        }
        let page = readme.text(for: target, picture: picture)
        try await add(change.file, Data(page.utf8))
        // Drawn around the picture before the page showed the picture itself.
        if head.hidden[NoodletReadme.bannerName] != nil, !page.contains(NoodletReadme.bannerName) {
          items.append(["path": prefix + NoodletReadme.bannerName, "mode": "100644", "type": "blob", "sha": NSNull()])
        }
        for file in readme.pictures(picture: picture) { try await add(file.name, file.data) }
      } else {
        let data = try PublishedFile.content(of: change.file, in: package)
        // Its bot may be at work: only what the person saw may go.
        guard PublishedFile(name: change.file, data: data).sha == reviewed[change.file] else {
          throw AppletError("\(change.file) changed while you were looking. Check the files again, then publish.")
        }
        try await add(change.file, data)
      }
      try Task.checkCancellation()
      state = .publishing(Double(index + 1) / Double(changes.count + 1))
    }
    if review.misplaced != nil { items.append(["path": prefix + "preview.png", "mode": "100644", "type": "blob", "sha": NSNull()]) }
    if picture, let image = review.picture {
      try await add(Self.pictureName, image)
    } else if let sha = review.misplaced {
      items.append(["path": prefix + Self.pictureName, "mode": "100644", "type": "blob", "sha": sha])
    }
    if clip, let film = review.clip { try await add(Self.clipName, film) }
    guard !items.isEmpty else { return target }
    let (tree, made) = try await github.call("POST", repo + "/git/trees", ["base_tree": head.tree, "tree": items])
    try Self.accept(made)
    let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    let message = Self.isNew(head.files) ? "Publish \(title)" : note.isEmpty ? "Update \(title)" : note
    let (commit, committed) = try await github.call("POST", repo + "/git/commits",
                                                    ["message": message, "tree": tree["sha"] ?? "", "parents": [head.commit]])
    try Self.accept(committed)
    guard let sha = commit["sha"] as? String else { throw Self.unclear }
    try Task.checkCancellation()
    // Until here nothing of it shows on GitHub.
    try Self.refusePrivate(package)
    // Stopped from here on, no one would know whether GitHub took it.
    canCancel = false
    // Never forced: GitHub refuses it when the branch has moved since.
    let (_, moved) = try await github.call("PATCH", repo + "/git/refs/heads/" + head.branch, ["sha": sha, "force": false])
    guard moved != 422 else { throw Self.movedOn }
    try Self.accept(moved)
    try target.record(sha, content: PublishedFile.digest(files), in: package.url)
    library.scan()
    await findChanges()
    return target
  }

  private static func refusePrivate(_ package: NoodletPackage) throws {
    if let reason = refusal(package) { throw AppletError(reason) }
  }

  private func create(_ name: String, for manifest: NoodletManifest) async throws -> GitHubNoodlet {
    guard name.range(of: "^[A-Za-z0-9._-]{1,100}$", options: .regularExpression) != nil, ![".", ".."].contains(name) else {
      throw AppletError("A repo’s name can have letters, numbers, dots, dashes and underscores.")
    }
    let place = GitHubNoodlet(owner: github.login ?? "", repository: name, folder: nil)
    let (made, status) = try await github.call("POST", "/user/repos", [
      "name": name, "description": String((manifest.summary ?? "").filter { !$0.isNewline }.prefix(350)),
      "homepage": place.installPage.absoluteString, "private": false, "auto_init": true,
    ])
    guard status != 422 else { throw AppletError("You already have a repo named \(name). Choose another name.") }
    try Self.accept(status)
    guard let full = made["full_name"] as? String,
          let target = GitHubNoodlet(NoodletSource(repository: "https://github.com/" + full, commit: "")) else { throw Self.unclear }
    // How people find it on GitHub, which may not let Applet add them; it is published all the same.
    let topics = ["noodle", "noodlet", "noodle-applet", "macos"] + (manifest.category.map { [$0] } ?? [])
    _ = try? await github.call("PUT", "/repos/\(target.owner)/\(target.repository)/topics", ["names": topics])
    return target
  }

  static func suggestedName(_ title: String) -> String {
    let plain = title.applyingTransform(.toLatin, reverse: false)?.folding(options: .diacriticInsensitive, locale: nil) ?? title
    let words = plain.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
    return words.isEmpty ? AppletFormat.noun : String(words.joined(separator: "-").prefix(60))
  }

  private static let unclear = AppletError("GitHub couldn’t answer. Try again later.")
  private static let movedOn = AppletError("The repo changed on GitHub while you were looking. Check the files again, then publish.")
  private static func accept(_ status: Int) throws {
    switch status {
    case 200..<300: return
    case 403, 404: throw AppletError("GitHub doesn’t let Applet change this repo. Allow it in Noodle Applet’s settings on GitHub.")
    case 429: throw AppletError("GitHub is limiting how much this Mac can ask for. Try again later.")
    default: throw AppletError("GitHub couldn’t answer (error \(status)). Try again later.")
    }
  }
}

/// A post about a noodlet just published, for the person to change and send on X, or not.
struct NoodletPost {
  /// Whether publishing suggests one, on until turned off in Settings.
  static let key = "AppletSuggestsPost"
  /// X takes 280 characters, and counts any link as 23 after a space.
  private static let limit = 256

  let title: String
  /// What is new in a new version of it, else what it does.
  let about: String
  /// Nil when the noodlet itself is the same, and it is only shared.
  let isNew: Bool?
  /// The noodlet someone else published that it started as.
  let original: String?
  let link: URL

  var page: URL {
    let about = about.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    var text = switch isNew {
    case true?: "I made \(original == nil ? "" : "my own version of ")\(title) with Noodle"
    case false?: "New version of \(title), made with Noodle"
    case nil: "\(title), made with Noodle"
    }
    text += about.isEmpty ? "." : (isNew == true ? ". " : ": ") + about
    if text.count > Self.limit {
      let start = text.prefix(Self.limit - 1)
      text = (start.lastIndex(of: " ").map { start[..<$0] } ?? start) + "…"
    }
    var page = URLComponents(string: "https://x.com/intent/post")!
    page.queryItems = [URLQueryItem(name: "text", value: text), URLQueryItem(name: "url", value: link.absoluteString)]
    page.percentEncodedQuery = page.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return page.url!
  }
}

/// Asks before publishing: where it goes, and every file that becomes public.
struct NoodletPublishSheet: View {
  @ObservedObject var publisher: NoodletPublisher
  @ObservedObject var github: GitHubAccount
  let entry: LibraryEntry
  @State private var name = ""
  @State private var note = ""
  @State private var picture = true
  @State private var clip = true
  @AppStorage(NoodletPost.key) private var suggestsPost = true
  @State private var post = true
  @State private var filesHeight: CGFloat = 34
  @State private var copied = false

  var body: some View {
    if case .refused(let reason) = publisher.state {
      VStack(alignment: .leading, spacing: 16) {
        heading("“\(entry.title)” Can’t Be Published", reason
                + (publisher.wasPublished(entry) ? " What you published before is still on GitHub." : ""))
        HStack {
          Spacer()
          Button("OK") { publisher.close() }.keyboardShortcut(.defaultAction)
        }
      }
      .padding(20)
      .frame(width: 440)
      .noodleSheetSizing()
    } else if github.login == nil {
      GitHubConnectSheet(github: github)
        .onChange(of: github.step) { if github.step == nil && github.login == nil { publisher.close() } }
        .onDisappear { if github.login != nil { publisher.check() } }
    } else {
      VStack(alignment: .leading, spacing: 16) {
        content
      }
      .padding(20)
      .frame(width: 440)
      .noodleSheetSizing()
      .interactiveDismissDisabled(publishing)
      .onAppear { name = NoodletPublisher.suggestedName(entry.title) }
    }
  }

  private var publishing: Bool { if case .publishing = publisher.state { true } else { false } }

  @ViewBuilder private var content: some View {
    switch publisher.state {
    case .checking:
      heading("Publish “\(entry.title)”", "Checking its files…")
      buttons { }
    case .failed(let problem):
      heading("Couldn’t Publish “\(entry.title)”", problem)
      buttons { Button("Try Again") { publisher.check() }.keyboardShortcut(.defaultAction) }
    case .publishing(let done):
      heading("Publishing “\(entry.title)”", "Sending it to GitHub…")
      HStack(spacing: 12) {
        ProgressView(value: done)
        Button("Cancel") { publisher.cancel() }.buttonStyle(.accentLink).keyboardShortcut(.cancelAction).disabled(!publisher.canCancel)
      }
    case .published(let target):
      heading("“\(entry.title)” Is Published", target.page().absoluteString.replacingOccurrences(of: "https://", with: ""))
      preview
      HStack {
        Button("Show on GitHub") { NSWorkspace.shared.open(target.page()) }
        Spacer()
        Button("Copy Install Link") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(target.installPage.absoluteString, forType: .string)
        }
        Button("Done") { publisher.close() }.keyboardShortcut(.defaultAction)
      }
    case .ready(let review):
      ready(review)
    case .refused:
      EmptyView()
    }
  }

  /// Its video, or its picture when it has none, to copy into a post about it.
  @ViewBuilder private var preview: some View {
    let picture = publisher.thumbnail(of: entry), clip = publisher.clip(of: entry)
    let image = NSImage(contentsOf: picture), hasClip = FileManager.default.fileExists(atPath: clip.path)
    if image != nil || hasClip {
      // The shape of its window, unless that is very tall or wide.
      let shape = image.map { min(max($0.size.width / max($0.size.height, 1), 1.25), 2) } ?? 1.6
      Color.clear.aspectRatio(shape, contentMode: .fit)
        .overlay {
          if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
          if hasClip { ClipView(url: clip) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12)))
        .overlay(alignment: .bottomTrailing) {
          HStack(spacing: 0) {
            Button { copy(hasClip ? clip : picture) } label: {
              HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 14)
                Text("Copy")
              }.padding(.leading, 10).padding(.trailing, hasClip && image != nil ? 8 : 11).frame(height: 26).contentShape(Rectangle())
            }.help(hasClip ? "Copy Video" : "Copy Image")
            if hasClip, image != nil {
              Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 14)
              Menu {
                Button("Copy Video") { copy(clip) }
                Button("Copy Image") { copy(picture) }
              } label: {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).frame(width: 26, height: 26).contentShape(Rectangle())
              }.menuStyle(.button).menuIndicator(.hidden).fixedSize().accessibilityLabel("More to Copy")
            }
          }
          .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
          .background(.black.opacity(0.55), in: Capsule())
          .padding(10)
        }
    }
  }
  private func copy(_ file: URL) {
    publisher.copyPreview(file, of: entry)
    copied = true
    Task {
      try? await Task.sleep(for: .seconds(1.5))
      copied = false
    }
  }

  @ViewBuilder private func ready(_ review: NoodletPublisher.Review) -> some View {
    let keys = review.changes.filter { $0.keyLine != nil }
    if let target = review.target {
      heading("Publish Changes to “\(entry.title)”?", target.page().absoluteString.replacingOccurrences(of: "https://", with: ""))
    } else {
      heading("Publish “\(entry.title)” to GitHub?", "Anyone will be able to see and install it.")
      box {
        row("Account") { Text(github.login ?? "") }
        Divider().padding(.leading, 12)
        row("Repo Name") { TextField("Repo Name", text: $name).labelsHidden().multilineTextAlignment(.trailing).textFieldStyle(.plain) }
      }
    }
    if let readme = review.readme {
      ScrollView { NoodletReadmeView(readme: readme, picture: picture) }
        .frame(height: 230)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
      if review.picture != nil { option(review.target == nil ? "Include this picture" : "Use this new picture", $picture) }
    } else if let data = review.picture, let image = NSImage(data: data) {
      HStack(spacing: 12) {
        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: 96, height: 60)
          .clipShape(RoundedRectangle(cornerRadius: 6)).opacity(picture ? 1 : 0.35)
        option("Include this picture", $picture)
      }
    }
    if review.clip != nil {
      HStack(spacing: 12) {
        ClipView(url: publisher.clip(of: entry)).frame(width: 96, height: 60)
          .clipShape(RoundedRectangle(cornerRadius: 6)).opacity(clip ? 1 : 0.35)
        option(review.target == nil ? "Include this video" : "Use this new video", $clip)
      }
    }
    if review.changes.isEmpty {
      Text("Everything is already on GitHub.").foregroundStyle(.secondary)
    } else {
      ScrollView {
        VStack(spacing: 0) {
          ForEach(review.changes) { change in
            row(change.file) {
              if let line = change.keyLine {
                Text("Line \(line) looks like a key").foregroundStyle(.orange)
              } else {
                Text(review.target == nil ? ByteCountFormatter.string(fromByteCount: Int64(change.size), countStyle: .file) : change.kind.rawValue)
              }
            }
            if change.id != review.changes.last?.id { Divider().padding(.leading, 12) }
          }
        }.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { filesHeight = $0 }
      }
      .frame(height: min(review.readme == nil ? 204 : 136, filesHeight))
      .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
      if review.target != nil {
        TextField("What’s New", text: $note, prompt: Text("What’s new"))
      }
    }
    if review.movedOn, !review.changes.isEmpty {
      warning("The repo changed on GitHub since you last published. This replaces those files with yours; its history keeps the old ones.")
    }
    if !keys.isEmpty { warning("Anyone could copy a password or key once it’s published.") }
    if let original = review.original { warning("This came from \(original.name). Check that its licence lets you share it.") }
    if suggestsPost, !review.changes.isEmpty { option("Draft a post on X", $post) }
    if let problem = publisher.problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
    buttons {
      if !review.changes.isEmpty {
        Button(keys.isEmpty && !review.movedOn ? "Publish" : "Publish Anyway") { publisher.publish(name: name, note: note, picture: picture, clip: clip, post: suggestsPost && post) }
          .buttonStyle(.borderedProminent)
      }
    }
  }

  private func heading(_ title: String, _ detail: String) -> some View {
    HStack(spacing: 12) {
      NoodletIcon(entry.package.manifest, package: entry.package.url, size: 40)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline).lineLimit(2)
        Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
  private func buttons(@ViewBuilder _ action: () -> some View) -> some View {
    HStack {
      Spacer()
      Button("Cancel") { publisher.close() }.keyboardShortcut(.cancelAction)
      action()
    }
  }
  private func box(@ViewBuilder _ rows: () -> some View) -> some View {
    VStack(spacing: 0) { rows() }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
  }
  private func row(_ title: String, @ViewBuilder value: () -> some View) -> some View {
    HStack(spacing: 16) {
      Text(title).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 0)
      value().foregroundStyle(.secondary)
    }.padding(.horizontal, 12).frame(height: 34)
  }
  /// Its label and switch line up with the rows' names and values.
  private func option(_ title: String, _ isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
      .toggleStyle(.switch).controlSize(.small).padding(.horizontal, 12)
  }
  private func warning(_ text: String) -> some View {
    Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
  }
}
