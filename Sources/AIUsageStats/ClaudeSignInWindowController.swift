import AppKit
import Network
import UsageCore

@MainActor
final class ClaudeSignInWindowController: NSWindowController, NSWindowDelegate {
    private let model: ApplicationModel
    private let existingProfileID: UUID?
    private let accountLabel: String
    private let customLabel: String?
    private let existingClaudeCount: Int
    var onConnected: ((UUID) -> Void)?

    private let status = InterfaceControls.label("Preparing sign-in…", size: 13)
    private let multiAccountTip = InterfaceControls.label(
        "Adding another Claude account? Copy the sign-in link and open it in a private window or another browser profile.",
        size: 12
    )
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let copyLinkButton = NSButton(title: "Copy Sign-In Link", target: nil, action: nil)
    private let openBrowserButton = NSButton(title: "Open in Browser", target: nil, action: nil)
    private let retryButton = PrimaryActionButton(title: "Try Again", target: nil, action: nil)
    private var request: ClaudeAuthorizationRequest?
    private var listener: ClaudeAuthorizationListener?
    private var signInTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var copyResetTask: Task<Void, Never>?
    private var finished = false
    private var isCompleting = false
    private var isFailed = false

    private static let contentWidth: CGFloat = 392
    private static let margin: CGFloat = 24

    init(model: ApplicationModel, existingProfileID: UUID?, label: String,
         customLabel: String? = nil, existingClaudeCount: Int = 0) {
        self.model = model
        self.existingProfileID = existingProfileID
        accountLabel = label
        self.customLabel = customLabel
        self.existingClaudeCount = existingClaudeCount
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 180),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let heading = existingProfileID == nil ? "Add Claude Account" : "Reconnect \(label)"
        window.title = heading
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = BrandPalette.windowBackground
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"

        copyLinkButton.target = self
        copyLinkButton.action = #selector(copySignInLink(_:))

        openBrowserButton.target = self
        openBrowserButton.action = #selector(openInBrowser(_:))

        retryButton.target = self
        retryButton.action = #selector(retrySignIn(_:))

        let title = InterfaceControls.label(heading, size: 15, weight: .semibold)
        title.textColor = BrandPalette.label
        title.lineBreakMode = .byTruncatingMiddle
        title.maximumNumberOfLines = 1

        status.textColor = BrandPalette.label
        status.preferredMaxLayoutWidth = Self.contentWidth
        multiAccountTip.textColor = BrandPalette.secondaryLabel
        multiAccountTip.preferredMaxLayoutWidth = Self.contentWidth

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8
        buttons.detachesHiddenViews = true
        buttons.setViews([cancelButton], in: .leading)
        buttons.setViews([copyLinkButton, openBrowserButton, retryButton], in: .trailing)

        let controls = InterfaceControls.stack([title, status, multiAccountTip, buttons], spacing: 12)
        controls.detachesHiddenViews = true
        controls.setCustomSpacing(18, after: multiAccountTip)
        controls.translatesAutoresizingMaskIntoConstraints = false

        if let root = window.contentView {
            root.addSubview(controls)
            NSLayoutConstraint.activate([
                controls.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin),
                controls.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.margin),
                controls.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.margin),
                controls.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.margin),
                controls.widthAnchor.constraint(equalToConstant: Self.contentWidth),
                title.widthAnchor.constraint(equalTo: controls.widthAnchor),
                status.widthAnchor.constraint(equalTo: controls.widthAnchor),
                multiAccountTip.widthAnchor.constraint(equalTo: controls.widthAnchor),
                buttons.widthAnchor.constraint(equalTo: controls.widthAnchor)
            ])
        }
        updateControls()
        window.initialFirstResponder = cancelButton
        window.recalculateKeyViewLoop()
    }

    required init?(coder: NSCoder) { nil }

    func presentSheet(in parent: NSWindow) {
        guard let window, parent.attachedSheet == nil else { return }
        parent.beginSheet(window) { [weak self] _ in self?.stop() }
        start()
    }

    func start() {
        guard signInTask == nil, !finished else { return }
        isFailed = false
        isCompleting = false
        status.stringValue = "Preparing sign-in…"
        updateControls()
        signInTask = Task { [weak self] in
            guard let self else { return }
            do {
                let request = try await model.prepareClaudeSignIn(existingProfileID: existingProfileID,
                                                                  label: accountLabel,
                                                                  customLabel: customLabel)
                self.request = request
                guard !Task.isCancelled, !finished else {
                    await model.cancelClaudeSignIn(id: request.id)
                    return
                }
                let listener = try ClaudeAuthorizationListener(request: request)
                self.listener = listener
                listener.onCallback = { [weak self] url in self?.complete(url) }
                listener.onFailure = { [weak self] message in self?.fail(message) }
                try await listener.start()
                guard !Task.isCancelled, !finished else { return }
                let duration = max(0, request.expiresAt.timeIntervalSinceNow)
                expiryTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(duration))
                    guard !Task.isCancelled else { return }
                    self?.fail("Sign-in expired. Choose Try Again to start a new sign-in.")
                }
                guard NSWorkspace.shared.open(request.authorizationURL) else {
                    fail("The browser could not be opened. Check your default browser, then choose Try Again.")
                    return
                }
                status.stringValue = "Complete sign-in on Claude’s page in your browser. Waiting for confirmation…"
                updateControls()
            } catch {
                guard !finished else { return }
                fail(error.localizedDescription)
            }
        }
    }

    private func restart() {
        signInTask?.cancel()
        signInTask = nil
        expiryTask?.cancel()
        expiryTask = nil
        copyResetTask?.cancel()
        copyResetTask = nil
        listener?.stop()
        listener = nil
        if let request {
            self.request = nil
            Task { [model] in await model.cancelClaudeSignIn(id: request.id) }
        }
        finished = false
        isFailed = false
        isCompleting = false
        copyLinkButton.title = "Copy Sign-In Link"
        start()
    }

    private func complete(_ callbackURL: URL) {
        guard let request, !finished else { return }
        listener?.stop()
        listener = nil
        expiryTask?.cancel()
        isCompleting = true
        status.stringValue = "Confirming the account and reading usage…"
        updateControls()
        signInTask = Task { [weak self] in
            guard let self else { return }
            do {
                let profile = try await model.completeClaudeSignIn(requestID: request.id, callbackURL: callbackURL)
                guard !finished else { return }
                finished = true
                self.request = nil
                let parent = window?.sheetParent
                if let window, let parent { parent.endSheet(window); window.orderOut(nil) }
                NSApp.activate(ignoringOtherApps: true)
                parent?.makeKeyAndOrderFront(nil)
                onConnected?(profile.id)
            } catch {
                guard !finished else { return }
                fail(error.localizedDescription)
            }
        }
    }

    private func fail(_ message: String) {
        guard !finished else { return }
        finished = true
        isFailed = true
        isCompleting = false
        signInTask = nil
        listener?.stop()
        listener = nil
        expiryTask?.cancel()
        expiryTask = nil
        if let request {
            self.request = nil
            Task { [model] in await model.cancelClaudeSignIn(id: request.id) }
        }
        status.stringValue = message
        updateControls()
        window?.makeFirstResponder(retryButton)
    }

    private func updateControls() {
        let showsMultiAccountTip = existingProfileID == nil && existingClaudeCount > 0 && !isFailed
        multiAccountTip.isHidden = !showsMultiAccountTip

        if isFailed {
            cancelButton.title = "Close"
            cancelButton.keyEquivalent = "\u{1b}"
            cancelButton.isEnabled = true
            copyLinkButton.isHidden = true
            openBrowserButton.isHidden = true
            retryButton.isHidden = false
            retryButton.keyEquivalent = "\r"
            retryButton.isEnabled = true
        } else {
            cancelButton.title = "Cancel"
            cancelButton.keyEquivalent = "\u{1b}"
            cancelButton.isEnabled = !isCompleting
            let hasLink = request != nil && !isCompleting
            copyLinkButton.isHidden = !hasLink
            openBrowserButton.isHidden = !hasLink
            copyLinkButton.isEnabled = hasLink
            openBrowserButton.isEnabled = hasLink
            retryButton.isHidden = true
            retryButton.keyEquivalent = ""
        }
        fitWindowToContent()
    }

    private func fitWindowToContent() {
        guard let window, let root = window.contentView else { return }
        root.layoutSubtreeIfNeeded()
        let size = root.fittingSize
        guard window.contentRect(forFrameRect: window.frame).size != size else { return }
        window.setContentSize(size)
    }

    func stop() {
        finished = true
        signInTask?.cancel()
        signInTask = nil
        expiryTask?.cancel()
        expiryTask = nil
        copyResetTask?.cancel()
        copyResetTask = nil
        listener?.stop()
        listener = nil
        if let request {
            self.request = nil
            Task { [model] in await model.cancelClaudeSignIn(id: request.id) }
        }
    }

    @objc private func copySignInLink(_ sender: Any?) {
        guard let url = request?.authorizationURL else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
        copyLinkButton.title = "Copied"
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.copyLinkButton.title = "Copy Sign-In Link"
        }
    }

    @objc private func openInBrowser(_ sender: Any?) {
        guard let url = request?.authorizationURL else { return }
        _ = NSWorkspace.shared.open(url)
    }

    @objc private func retrySignIn(_ sender: Any?) {
        restart()
    }

    @objc private func cancel(_ sender: Any?) {
        stop()
        if let window, let parent = window.sheetParent {
            parent.endSheet(window)
            window.orderOut(sender)
        }
    }

    func windowWillClose(_ notification: Notification) { stop() }
}

@MainActor
private final class ClaudeAuthorizationListener {
    private let listener: NWListener
    private let expectedState: String
    private let redirectURL: URL
    private let networkQueue = DispatchQueue(label: "com.parkerrex.ai-usage-stats.claude-authorization")
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var startupTimeout: Task<Void, Never>?
    private var connections: [UUID: NWConnection] = [:]
    private var connectionTimeouts: [UUID: Task<Void, Never>] = [:]
    private var stopped = false
    private var accepted = false
    var onCallback: ((URL) -> Void)?
    var onFailure: ((String) -> Void)?

    init(request: ClaudeAuthorizationRequest) throws {
        guard request.redirectURL.absoluteString == "http://localhost:54545/callback",
              let state = URLComponents(url: request.authorizationURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "state" })?.value, !state.isEmpty else {
            throw UsageError.invalidConfiguration("Claude sign-in could not be prepared. Choose Try Again.")
        }
        expectedState = state
        redirectURL = request.redirectURL
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 54545)
        parameters.allowLocalEndpointReuse = false
        listener = try NWListener(using: parameters)
    }

    func start() async throws {
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.stateChanged(state) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                self.receive(connection)
            }
        }
        try await withCheckedThrowingContinuation { continuation in
            readyContinuation = continuation
            listener.start(queue: networkQueue)
            startupTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.readyContinuation != nil else { return }
                self.readyContinuation?.resume(throwing: UsageError.providerFailure("The sign-in connection could not start. Finish or cancel the other sign-in, then try again."))
                self.readyContinuation = nil
                self.stop()
            }
        }
    }

    private func stateChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            startupTimeout?.cancel()
            readyContinuation?.resume()
            readyContinuation = nil
        case .failed:
            let message = "Claude sign-in could not receive the browser response. Port 54545 may be in use. Finish or cancel the other sign-in, then try again."
            if let continuation = readyContinuation {
                readyContinuation = nil
                continuation.resume(throwing: UsageError.providerFailure(message))
            } else if !stopped { onFailure?(message) }
            stop()
        default: break
        }
    }

    private func receive(_ connection: NWConnection) {
        guard !stopped, !accepted, connections.count < 8 else { connection.cancel(); return }
        let id = UUID()
        connections[id] = connection
        connection.start(queue: networkQueue)
        connectionTimeouts[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.closeConnection(id)
        }
        readHeaders(id, data: Data())
    }

    private func readHeaders(_ id: UUID, data: Data) {
        guard let connection = connections[id] else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192 - data.count) { [weak self] next, _, complete, error in
            Task { @MainActor in
                guard let self, self.connections[id] != nil else { return }
                var received = data
                if let next { received.append(next) }
                if received.range(of: Data("\r\n\r\n".utf8)) != nil {
                    self.processHeaders(id, data: received)
                } else if received.count >= 8_192 || complete || error != nil {
                    self.closeConnection(id)
                } else { self.readHeaders(id, data: received) }
            }
        }
    }

    private func processHeaders(_ id: UUID, data: Data) {
        guard let header = String(data: data, encoding: .utf8),
              let firstLine = header.components(separatedBy: "\r\n").first else {
            respond(id, status: "400 Bad Request", title: "Invalid Request", message: "Invalid request.")
            return
        }
        let fields = firstLine.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "GET", fields[2] == "HTTP/1.1" || fields[2] == "HTTP/1.0",
              fields[1].hasPrefix("/"), !fields[1].hasPrefix("//"),
              let url = URL(string: "http://localhost:54545\(fields[1])"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path == redirectURL.path, components.fragment == nil,
              matchingState(in: components) else {
            respond(id, status: "400 Bad Request", title: "Sign-In Not Matched",
                    message: "This response does not match the current sign-in. Return to Little Limits and try again.")
            return
        }
        guard !accepted else { closeConnection(id); return }
        accepted = true
        respond(id, status: "200 OK", title: "Little Limits",
                message: "Sign-in received. You can close this tab and return to Little Limits.")
        onCallback?(url)
    }

    private func matchingState(in components: URLComponents) -> Bool {
        let items = components.queryItems ?? []
        let states = items.filter { $0.name == "state" }
        guard states.count <= 1 else { return false }
        if let state = states.first?.value { return state == expectedState }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value else { return false }
        let parts = code.split(separator: "#", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[1] == expectedState
    }

    private func respond(_ id: UUID, status: String, title: String, message: String) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        connectionTimeouts.removeValue(forKey: id)?.cancel()
        let html = Self.callbackHTML(title: title, message: message)
        let body = Data(html.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n\r\n"
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        networkQueue.asyncAfter(deadline: .now() + 10) { connection.cancel() }
    }

    private static func callbackHTML(title: String, message: String) -> String {
        let escapedTitle = escapeHTML(title)
        let escapedMessage = escapeHTML(message)
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <title>\(escapedTitle)</title>
        <style>
        :root { color-scheme: light dark; }
        body {
          margin: 0;
          min-height: 100vh;
          display: flex;
          align-items: center;
          justify-content: center;
          padding: 24px;
          background: #fbfaf7;
          color: #0f0f02;
          font-family: -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
        }
        main {
          max-width: 420px;
          text-align: center;
        }
        h1 {
          margin: 0 0 8px;
          font-size: 18px;
          font-weight: 600;
        }
        p {
          margin: 0;
          font-size: 14px;
          line-height: 1.5;
          color: #5d5c58;
        }
        @media (prefers-color-scheme: dark) {
          body { background: #1a1917; color: #fbfaf7; }
          p { color: rgba(251, 250, 247, 0.7); }
        }
        </style>
        </head>
        <body>
        <main>
        <h1>\(escapedTitle)</h1>
        <p>\(escapedMessage)</p>
        </main>
        </body>
        </html>
        """
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func closeConnection(_ id: UUID) {
        connectionTimeouts.removeValue(forKey: id)?.cancel()
        connections.removeValue(forKey: id)?.cancel()
    }

    func stop() {
        stopped = true
        startupTimeout?.cancel()
        listener.cancel()
        readyContinuation?.resume(throwing: UsageError.providerFailure("Claude sign-in was cancelled."))
        readyContinuation = nil
        for id in Array(connections.keys) { closeConnection(id) }
    }
}
