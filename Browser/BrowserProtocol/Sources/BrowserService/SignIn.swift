// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import BrowserBridge
import Foundation

/// Signing in for someone watching live: finding a page's sign-in form, filling it, and emptying it afterwards.
extension BrowserEngineTab {
    public var hasSignInToClear: Bool { !page.signInFilled.isEmpty }
    public nonisolated static var signInChanged: String { "The page changed. Try again." }
    nonisolated static var signInDialog: String { "The page is showing a dialog. Answer it, then try again." }
    nonisolated static var signInBotScripted: String { "A bot ran scripts on this page. Reload it, then try again." }
    /// How long one frame may take to say what sign-in fields it has.
    nonisolated static var signInFrameLimit: Duration { .seconds(2) }

    private func signInScript(_ mode: String, in frame: BrowserFrame?, token: UUID = UUID(), origin: String = "",
                              entered: [String: String] = [:], submit: Bool = false,
                              limit: Duration = .seconds(20)) async throws -> Any? {
        if dialog != nil { throw BrowserError(Self.signInDialog) }
        return try await run(try BrowserResources.script("SignIn"),
                             arguments: ["mode": mode, "token": token.uuidString, "expectedOrigin": origin, "entered": entered, "submit": submit],
                             in: frame, world: .control, limit: limit)
    }

    /// Looks once, in the page and each of its frames at the same time, for the form a person would sign in
    /// with: the one holding the focused field, or else the likeliest. Nothing keeps watching the page afterwards.
    func findSignIn() async throws -> BrowserSignInForm {
        if page.botScripted { throw BrowserError(Self.signInBotScripted) }
        if dialog != nil { throw BrowserError(Self.signInDialog) }
        let token = UUID()
        // A frame registers again each time its document starts, so the same one can be listed more than once.
        var seen = Set<ObjectIdentifier>()
        let others = pageFrames.filter { $0.key != "main" }.sorted { $0.key < $1.key }.map(\.value)
            .filter { seen.insert(ObjectIdentifier($0.handle)).inserted }
        let candidates: [BrowserFrame?] = [nil] + others.map { Optional($0) }
        var answers = [[String: Any]?](repeating: nil, count: candidates.count)
        await withTaskGroup(of: (Int, [String: Any]?).self) { group in
            for (index, frame) in candidates.enumerated() {
                group.addTask { @MainActor in
                    // A frame that has gone or does not answer in time has no form to offer.
                    (index, try? await self.signInScript("find", in: frame, token: token, limit: Self.signInFrameLimit) as? [String: Any])
                }
            }
            for await (index, answer) in group { answers[index] = answer }
        }
        var best: (frame: BrowserFrame?, origin: String, score: Double, fields: [BrowserSignInField])?
        var pageOrigin: String?
        var documents = Set<String>()
        for (index, found) in answers.enumerated() {
            guard let found else { continue }
            let origin = found["origin"] as? String ?? "null"
            if index == 0 { pageOrigin = origin }
            // Two registrations of one document answer alike; the first stands for both.
            if let document = found["document"] as? String, !documents.insert(document).inserted { continue }
            let score = jsonNumber(found["score"]) ?? 0
            let fields = (found["fields"] as? [[String: Any]] ?? []).compactMap { field -> BrowserSignInField? in
                guard let kind = (field["kind"] as? String).flatMap(BrowserSignInField.Kind.init(rawValue:)) else { return nil }
                let label = (field["label"] as? String).map { String($0.prefix(60)) }
                return BrowserSignInField(kind: kind, label: label?.isEmpty == false ? label : nil, length: jsonNumber(field["length"]).map { Int($0) })
            }
            guard score > 0, !fields.isEmpty, score > best?.score ?? 0 else { continue }
            best = (candidates[index], origin, score, fields)
        }
        guard let best else { throw BrowserError("No sign-in fields were found on this page.") }
        page.signIn = (token, best.frame, best.origin)
        let site = URL(string: best.origin), shown = URL(string: pageOrigin ?? "") ?? URL(string: info.url)
        return BrowserSignInForm(token: token, host: site?.host ?? "", pageHost: shown?.host ?? "", secure: site?.scheme == "https",
                                 crossOrigin: best.origin != pageOrigin || best.origin == "null", fields: best.fields)
    }

    /// Fills the form `findSignIn` found with what a person typed or picked, then submits it if they asked.
    /// The values go straight into the page and are kept nowhere. Returns whether the form was submitted.
    func fillSignIn(_ values: BrowserSignInValues) async throws -> Bool {
        guard let found = page.signIn, found.token == values.token else { throw BrowserError(Self.signInChanged) }
        if page.botScripted { page.signIn = nil; throw BrowserError(Self.signInBotScripted) }
        var entered: [String: String] = [:]
        for (key, value) in [("username", values.username), ("password", values.password), ("newPassword", values.newPassword),
                             ("oneTimeCode", values.oneTimeCode)] {
            if let value, !value.isEmpty { entered[key] = value }
        }
        // Noted before filling, so a password that went in before something failed is still emptied later.
        if entered["password"] != nil || entered["newPassword"] != nil {
            page.signInFilled[found.frame.map { "\(ObjectIdentifier($0.handle))" } ?? "main"] = .some(found.frame)
        }
        do {
            let result = try await signInScript("fill", in: found.frame, token: found.token, origin: found.origin, entered: entered,
                                                submit: values.submit) as? [String: Any]
            return result?["submitted"] as? Bool ?? false
        } catch let error as BrowserError where error.message == Self.signInDialog {
            throw error
        } catch {
            page.signIn = nil
            throw BrowserError(Self.signInChanged)
        }
    }

    /// Empties the password fields a person filled, so whoever uses the page next, a bot included, cannot read
    /// them. A dialog the page shows is dismissed first, since the page runs nothing while it waits on one.
    /// Returns false while a filled field may still hold its password; those frames stay listed.
    func clearSignIn() async -> Bool {
        page.signIn = nil
        for (key, frame) in page.signInFilled {
            if dialog != nil { answerDialog(accept: false, text: nil) }
            do {
                _ = try await signInScript("clear", in: frame)
                page.signInFilled.removeValue(forKey: key)
            } catch {}
        }
        return page.signInFilled.isEmpty
    }
}
