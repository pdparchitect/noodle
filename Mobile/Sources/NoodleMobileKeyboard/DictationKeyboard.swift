// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import AVFoundation
import Speech
import UIKit
import WebKit

/// A local trial. The web page owns only the visible Speak button. It never receives field text.
final class DictationKeyboard: UIInputViewController, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    private let controls = UIStackView()
    private let status = UILabel()
    private let preview = UITextView()
    private let insert = UIButton(type: .system)
    private let field = UIButton(type: .system)
    private var web: WKWebView?
    private var recognition: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var timeout: Task<Void, Never>?
    private var destination: UUID?
    private var showingField = false
    private var changes = 0
    private var appearances = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        hasDictationKey = false
        let next = UIButton(type: .system)
        next.setImage(UIImage(systemName: "globe"), for: .normal)
        next.accessibilityLabel = "Next keyboard"
        next.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let delete = UIButton(type: .system)
        delete.setImage(UIImage(systemName: "delete.left"), for: .normal)
        delete.accessibilityLabel = "Delete"
        delete.addTarget(self, action: #selector(deleteText), for: .touchUpInside)
        field.setTitle("Use This Text", for: .normal)
        field.addTarget(self, action: #selector(useText), for: .touchUpInside)
        insert.setTitle("Insert", for: .normal)
        insert.addTarget(self, action: #selector(insertText), for: .touchUpInside)
        insert.isEnabled = false
        let actions = UIStackView(arrangedSubviews: [next, field, insert, delete])
        actions.distribution = .equalSpacing
        actions.heightAnchor.constraint(equalToConstant: 44).isActive = true
        for button in [next, delete] { button.widthAnchor.constraint(equalToConstant: 44).isActive = true }

        preview.isEditable = false
        preview.isSelectable = false
        preview.font = .preferredFont(forTextStyle: .body)
        preview.layer.cornerRadius = 10
        preview.backgroundColor = .secondarySystemGroupedBackground
        status.font = .preferredFont(forTextStyle: .footnote)
        status.numberOfLines = 2
        status.textAlignment = .center
        controls.axis = .vertical
        controls.spacing = 6
        [preview, status, actions].forEach(controls.addArrangedSubview)
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)
        let height = view.heightAnchor.constraint(equalToConstant: 226)
        height.priority = .defaultHigh
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            height, controls.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            controls.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            controls.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -4)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appearances += 1
        changes = 0
        preview.text = "Speech stays on this device. Nothing goes to a bot."
        showChanges()
        guard hasFullAccess else {
            status.text = "To try Speak, allow Full Access for Noodle Dictation."
            return
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            status.text = "Check permissions in Noodle Settings → Dictation Trial."
            return
        }
        showMicrophone()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelSpeech()
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "speech")
        web?.removeFromSuperview()
        web = nil
        preview.text = ""
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        changes += 1
        if showingField || destination != nil {
            cancelSpeech()
            preview.text = ""
        }
        if web != nil && field.isEnabled && !insert.isEnabled { showChanges() }
    }

    // The proxy reports edits, but an edit is not evidence that dictation finished.
    private func showChanges() {
        status.text = "Panel shown ×\(appearances) · \(changes) field changes · Tap Use This Text to preview."
    }

    @objc private func deleteText() { textDocumentProxy.deleteBackward() }

    @objc private func useText() {
        let proxy = textDocumentProxy
        let selection = proxy.selectedText ?? ""
        let text = selection.isEmpty ? (proxy.documentContextBeforeInput ?? "") + (proxy.documentContextAfterInput ?? "") : selection
        showingField = true
        preview.text = text
        status.text = text.isEmpty ? "No text available." : "\(text.count) characters visible · May be incomplete · \(changes) changes"
        insert.isEnabled = false
        destination = nil
    }

    @objc private func insertText() {
        guard insert.isEnabled, destination == textDocumentProxy.documentIdentifier else { return }
        insert.isEnabled = false
        destination = nil
        textDocumentProxy.insertText(preview.text)
        preview.text = ""
        status.text = "Inserted."
    }

    private func showMicrophone() {
        guard web == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(self, name: "speech")
        let button = WKWebView(frame: .zero, configuration: configuration)
        button.uiDelegate = self
        button.navigationDelegate = self
        button.isOpaque = false
        button.scrollView.isScrollEnabled = false
        button.heightAnchor.constraint(equalToConstant: 50).isActive = true
        controls.insertArrangedSubview(button, at: 0)
        web = button
        button.loadHTMLString(KeyboardAudio.microphone, baseURL: URL(string: "https://localhost/"))
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard webView === web, view.window != nil, frame.isMainFrame, type == .microphone,
              hasFullAccess, origin.host == "localhost", origin.protocol == "https" else { return .deny }
        return .prompt
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard web === webView else { return }
        cancelSpeech()
        status.text = "Microphone stopped. Tap Speak to retry."
        webView.loadHTMLString(KeyboardAudio.microphone, baseURL: URL(string: "https://localhost/"))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let web, message.webView === web, view.window != nil, message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.host == "localhost", message.frameInfo.securityOrigin.protocol == "https",
              let event = message.body as? String else { return }
        guard hasFullAccess, SFSpeechRecognizer.authorizationStatus() == .authorized else {
            web.setMicrophoneCaptureState(.none, completionHandler: nil)
            fail("Access denied. Try the system microphone or Use This Text.")
            return
        }
        switch event {
        case "pending":
            // JavaScript owns the new capture. Invalidate any previous recognition
            // without sending a late cancel to the button just tapped.
            cancelSpeech(stopCapture: false)
            preview.text = ""
            status.text = "Waiting for the microphone…"
            field.isEnabled = false
            setTimeout(seconds: 12)
            destination = textDocumentProxy.documentIdentifier
        case "start":
            startSpeech()
        case "finish":
            guard let request else { return }
            self.request = nil
            request.endAudio()
            status.text = "Finishing…"
            setTimeout(seconds: 6)
        case "cancel":
            cancelSpeech(stopCapture: false)
            status.text = "Cancelled."
        case "blocked": fail("Microphone unavailable. Check access or try another app.")
        default:
            guard let request, let audio = KeyboardAudio.buffer(event) else { return }
            request.append(audio)
        }
    }

    private func startSpeech() {
        guard destination == textDocumentProxy.documentIdentifier else {
            fail("Field changed. Please try again.")
            return
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            fail("On-device speech unavailable. Try the system microphone.")
            return
        }
        let input = SFSpeechAudioBufferRecognitionRequest()
        input.requiresOnDeviceRecognition = true
        input.shouldReportPartialResults = true
        request = input
        let token = session, target = destination
        field.isEnabled = false
        status.text = "Listening on this device · 20 seconds maximum"
        recognition = recognizer.recognitionTask(with: input) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.recognition != nil, self.session == token else { return }
                if let text { self.preview.text = text }
                if final, let text, !text.isEmpty {
                    self.cancelSpeech()
                    self.destination = target
                    self.insert.isEnabled = target == self.textDocumentProxy.documentIdentifier
                    self.status.text = self.insert.isEnabled ? "Review before inserting." : "Field changed. Please try again."
                } else if failed { self.fail("Couldn’t transcribe. Try the system microphone.") }
            }
        }
        setTimeout(seconds: 25)
    }

    private var session = UUID()

    private func setTimeout(seconds: Int) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.fail("Speech timed out. Try again.")
        }
    }

    private func fail(_ reason: String) {
        cancelSpeech()
        status.text = reason
    }

    private func cancelSpeech(stopCapture: Bool = true) {
        showingField = false
        session = UUID()
        timeout?.cancel()
        if stopCapture {
            web?.evaluateJavaScript("cancel()")
            web?.setMicrophoneCaptureState(.none, completionHandler: nil)
        }
        recognition?.cancel()
        recognition = nil
        request = nil
        destination = nil
        field.isEnabled = true
        insert.isEnabled = false
    }
}
