import AppKit
import UsageCore

@MainActor
final class AddAccountSheetController: NSWindowController {
    enum Choice: Equatable {
        case claude(customLabel: String?)
        case codexCurrentLogin(customLabel: String?)
        case codexSeparate(customLabel: String?)
        case google(directory: URL, customLabel: String?)
    }

    private let providers: [Provider]
    private let existingClaudeCount: Int
    private let existingGooglePaths: Set<String>
    private let onRefreshDiscovery: (() -> Void)?
    private var localDiscovery: LocalAccountDiscovery?
    private var useCurrentCodexLogin = true
    private var googleDirectory: URL = AntigravityCaptureInstallation.defaultConfigurationURL

    private let providerPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let nameField = NSTextField(string: "")
    private let bodyContainer = InterfaceControls.stack([], spacing: 10)
    private let explanation = InterfaceControls.label("", size: 12)
    private let secondaryTip = InterfaceControls.label("", size: 12)
    private let codexMissingRow = NSStackView()
    private let codexMissingIcon = NSImageView()
    private let codexMissingLabel = InterfaceControls.label("", size: 12)
    private let checkAgainButton = NSButton(title: "Check Again", target: nil, action: nil)
    private let codexOptionsStack = InterfaceControls.stack([], spacing: 8)
    private let codexCurrentRadio = NSButton(radioButtonWithTitle: "", target: nil, action: nil)
    private let codexCurrentNote = InterfaceControls.label("Reads this login without changing it.", size: 11)
    private let codexSeparateRadio = NSButton(radioButtonWithTitle: "Sign in with a different Codex account in Terminal",
                                              target: nil, action: nil)
    private let codexSeparateNote = InterfaceControls.label("Creates a separate profile so your default CLI login stays unchanged.", size: 11)
    private let googleDirectoryRow = NSStackView()
    private let googleDirectoryPath = NSTextField(labelWithString: "")
    private let chooseDirectoryButton = NSButton(title: "Choose…", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let proceedButton = PrimaryActionButton(title: "Continue", target: nil, action: nil)
    private var onComplete: ((Choice) -> Void)?

    private static let contentWidth: CGFloat = 420
    private static let labelWidth: CGFloat = 104
    private static let margin: CGFloat = 20

    init(provider: Provider,
         availableProviders: [Provider] = [.claude, .codex],
         existingClaudeCount: Int = 0,
         existingGooglePaths: Set<String> = [],
         localDiscovery: LocalAccountDiscovery? = nil,
         onRefreshDiscovery: (() -> Void)? = nil) {
        let choices = availableProviders.isEmpty ? [.claude, .codex] : availableProviders
        self.providers = choices
        self.existingClaudeCount = existingClaudeCount
        self.existingGooglePaths = existingGooglePaths
        self.localDiscovery = localDiscovery
        self.onRefreshDiscovery = onRefreshDiscovery
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth + Self.margin * 2, height: 220),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Add Account"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = BrandPalette.windowBackground
        window.isReleasedWhenClosed = false
        super.init(window: window)
        configureControls(initialProvider: provider)
        layoutContent()
        updateBody()
    }

    required init?(coder: NSCoder) { nil }

    private func configureControls(initialProvider: Provider) {
        providerPicker.removeAllItems()
        for provider in providers {
            let item = NSMenuItem(title: InterfaceFormatting.provider(provider), action: nil, keyEquivalent: "")
            item.image = ProviderIcons.images[provider]
            providerPicker.menu?.addItem(item)
        }
        providerPicker.selectItem(at: providers.firstIndex(of: initialProvider) ?? 0)
        providerPicker.target = self
        providerPicker.action = #selector(selectProvider(_:))
        providerPicker.setAccessibilityLabel("Provider")

        nameField.placeholderString = "Work, Personal, Studio"
        nameField.maximumNumberOfLines = 1
        nameField.lineBreakMode = .byTruncatingTail
        nameField.target = self
        nameField.action = #selector(submitFromField(_:))
        nameField.setAccessibilityLabel("Account name, optional")

        explanation.textColor = BrandPalette.secondaryLabel
        explanation.preferredMaxLayoutWidth = Self.contentWidth
        secondaryTip.textColor = BrandPalette.secondaryLabel
        secondaryTip.preferredMaxLayoutWidth = Self.contentWidth

        codexMissingIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        codexMissingIcon.contentTintColor = StateSymbolColor.warning
        codexMissingIcon.setContentHuggingPriority(.required, for: .horizontal)
        codexMissingIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        codexMissingLabel.stringValue = "Codex CLI was not found on this Mac. Install Codex CLI or the Codex app, then check again."
        codexMissingLabel.textColor = BrandPalette.label
        codexMissingLabel.preferredMaxLayoutWidth = Self.contentWidth - 24
        codexMissingRow.setViews([codexMissingIcon, codexMissingLabel], in: .leading)
        codexMissingRow.orientation = .horizontal
        codexMissingRow.alignment = .top
        codexMissingRow.spacing = 8

        checkAgainButton.target = self
        checkAgainButton.action = #selector(refreshDiscovery(_:))

        codexCurrentRadio.target = self
        codexCurrentRadio.action = #selector(selectCodexMode(_:))
        codexSeparateRadio.target = self
        codexSeparateRadio.action = #selector(selectCodexMode(_:))
        codexCurrentNote.textColor = BrandPalette.secondaryLabel
        codexSeparateNote.textColor = BrandPalette.secondaryLabel
        codexCurrentNote.preferredMaxLayoutWidth = Self.contentWidth - 20
        codexSeparateNote.preferredMaxLayoutWidth = Self.contentWidth - 20

        let currentGroup = InterfaceControls.stack([codexCurrentRadio, indented(codexCurrentNote)], spacing: 2)
        let separateGroup = InterfaceControls.stack([codexSeparateRadio, indented(codexSeparateNote)], spacing: 2)
        codexOptionsStack.addArrangedSubview(currentGroup)
        codexOptionsStack.addArrangedSubview(separateGroup)

        let directoryLabel = InterfaceControls.label("Directory:", size: 13)
        directoryLabel.textColor = BrandPalette.label
        directoryLabel.alignment = .right
        directoryLabel.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true

        googleDirectoryPath.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        googleDirectoryPath.textColor = BrandPalette.secondaryLabel
        googleDirectoryPath.lineBreakMode = .byTruncatingMiddle
        googleDirectoryPath.maximumNumberOfLines = 1
        googleDirectoryPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        googleDirectoryPath.setAccessibilityLabel("Antigravity CLI directory")

        chooseDirectoryButton.target = self
        chooseDirectoryButton.action = #selector(chooseGoogleDirectory(_:))
        chooseDirectoryButton.setContentHuggingPriority(.required, for: .horizontal)
        chooseDirectoryButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        googleDirectoryRow.setViews([directoryLabel, googleDirectoryPath, chooseDirectoryButton], in: .leading)
        googleDirectoryRow.orientation = .horizontal
        googleDirectoryRow.alignment = .firstBaseline
        googleDirectoryRow.spacing = 8

        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"

        proceedButton.target = self
        proceedButton.action = #selector(proceed(_:))
        proceedButton.keyEquivalent = "\r"
    }

    private func layoutContent() {
        guard let window, let root = window.contentView else { return }
        let title = InterfaceControls.label("Add Account", size: 15, weight: .semibold)
        title.textColor = BrandPalette.label

        let providerLabel = formLabel("Provider:")
        let providerRow = NSStackView(views: [providerLabel, providerPicker])
        providerRow.orientation = .horizontal
        providerRow.alignment = .firstBaseline
        providerRow.spacing = 8

        let nameLabel = formLabel("Name (optional):")
        let nameRow = NSStackView(views: [nameLabel, nameField])
        nameRow.orientation = .horizontal
        nameRow.alignment = .firstBaseline
        nameRow.spacing = 8

        bodyContainer.detachesHiddenViews = true
        for view in [explanation, secondaryTip, codexMissingRow, checkAgainButton, codexOptionsStack, googleDirectoryRow] {
            bodyContainer.addArrangedSubview(view)
        }

        let buttons = NSStackView()
        buttons.setViews([cancelButton, proceedButton], in: .trailing)
        buttons.orientation = .horizontal
        buttons.spacing = 10

        let content = InterfaceControls.stack([title, providerRow, nameRow, bodyContainer, buttons], spacing: 12)
        content.setCustomSpacing(14, after: title)
        content.setCustomSpacing(18, after: bodyContainer)
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.margin),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.margin),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.margin),
            content.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            nameRow.widthAnchor.constraint(equalTo: content.widthAnchor),
            bodyContainer.widthAnchor.constraint(equalTo: content.widthAnchor),
            explanation.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            secondaryTip.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            codexMissingRow.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            codexOptionsStack.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            googleDirectoryRow.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])

        window.initialFirstResponder = providerPicker
        window.recalculateKeyViewLoop()
    }

    private func formLabel(_ text: String) -> NSTextField {
        let label = InterfaceControls.label(text, size: 13)
        label.textColor = BrandPalette.label
        label.alignment = .right
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true
        return label
    }

    private func indented(_ view: NSView) -> NSView {
        let container = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }

    func updateDiscovery(_ discovery: LocalAccountDiscovery?) {
        localDiscovery = discovery
        updateBody()
    }

    func present(in parent: NSWindow, onChoice: @escaping (Choice) -> Void) {
        guard let window, parent.attachedSheet == nil else { return }
        onComplete = onChoice
        parent.beginSheet(window) { [self] response in
            let callback = onComplete
            onComplete = nil
            guard response == .continue else { return }
            let choice = selectedChoice
            Task { @MainActor in callback?(choice) }
        }
    }

    private var selectedProvider: Provider {
        let index = providerPicker.indexOfSelectedItem
        return providers.indices.contains(index) ? providers[index] : .claude
    }

    private var normalizedCustomLabel: String? {
        let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var selectedChoice: Choice {
        let customLabel = normalizedCustomLabel
        switch selectedProvider {
        case .claude:
            return .claude(customLabel: customLabel)
        case .codex:
            if hasReusableCodexLogin && useCurrentCodexLogin {
                return .codexCurrentLogin(customLabel: customLabel)
            }
            return .codexSeparate(customLabel: customLabel)
        case .google:
            return .google(directory: googleDirectory, customLabel: customLabel)
        }
    }

    private var hasReusableCodexLogin: Bool {
        guard let discovery = localDiscovery else { return false }
        return discovery.codexExecutableAvailable
            && discovery.codexCurrentLogin != nil
            && !discovery.codexDefaultAlreadyImported
    }

    private var normalizedGoogleDirectoryPath: String {
        googleDirectory.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func updateBody() {
        explanation.isHidden = true
        secondaryTip.isHidden = true
        codexMissingRow.isHidden = true
        checkAgainButton.isHidden = true
        codexOptionsStack.isHidden = true
        googleDirectoryRow.isHidden = true
        explanation.textColor = BrandPalette.secondaryLabel
        proceedButton.isEnabled = true

        switch selectedProvider {
        case .claude:
            explanation.stringValue = "Signs in on claude.ai in your browser. Connect API Credits later on the account page."
            explanation.isHidden = false
            if existingClaudeCount > 0 {
                secondaryTip.stringValue = "Adding another Claude account? You can copy the sign-in link on the next step for a private window or another browser profile."
                secondaryTip.isHidden = false
            }
            proceedButton.title = "Sign In in Browser…"

        case .codex:
            guard let discovery = localDiscovery else {
                explanation.stringValue = "Checking Codex CLI on this Mac…"
                explanation.isHidden = false
                proceedButton.title = "Open Terminal Sign-In…"
                break
            }
            if !discovery.codexExecutableAvailable {
                codexMissingRow.isHidden = false
                checkAgainButton.isHidden = false
                proceedButton.title = "Open Terminal Sign-In…"
                proceedButton.isEnabled = false
            } else if let login = discovery.codexCurrentLogin, !discovery.codexDefaultAlreadyImported {
                let identity = login.email ?? "signed-in account"
                codexCurrentRadio.title = "Use current Codex CLI login (\(identity))"
                codexCurrentRadio.state = useCurrentCodexLogin ? .on : .off
                codexSeparateRadio.state = useCurrentCodexLogin ? .off : .on
                codexOptionsStack.isHidden = false
                proceedButton.title = useCurrentCodexLogin ? "Add Account" : "Open Terminal Sign-In…"
            } else {
                explanation.stringValue = "Signs in to a separate Codex profile in Terminal. Your default Codex CLI login is not changed."
                explanation.isHidden = false
                proceedButton.title = "Open Terminal Sign-In…"
            }

        case .google:
            let displayPath = Self.abbreviatingHome(googleDirectory.path)
            googleDirectoryPath.stringValue = displayPath
            googleDirectoryPath.toolTip = googleDirectory.path
            googleDirectoryRow.isHidden = false
            let alreadyConnected = existingGooglePaths.contains(normalizedGoogleDirectoryPath)
            if alreadyConnected {
                explanation.stringValue = "This Antigravity directory is already connected. Choose another directory."
                explanation.textColor = BrandPalette.destructive
                proceedButton.isEnabled = false
            } else {
                explanation.stringValue = "Reads quota from the Antigravity CLI status line on this Mac without touching your Google login."
            }
            explanation.isHidden = false
            proceedButton.title = "Add Account"
        }

        fitWindowToContent()
    }

    private static func abbreviatingHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path.hasPrefix(home) else { return path }
        return "~" + path.dropFirst(home.count)
    }

    private func fitWindowToContent() {
        guard let window, let root = window.contentView else { return }
        root.layoutSubtreeIfNeeded()
        let size = root.fittingSize
        guard window.contentRect(forFrameRect: window.frame).size != size else { return }
        window.setContentSize(size)
    }

    static func chooseCodexLogin(_ login: CodexCurrentLogin, in window: NSWindow) async -> CodexLoginChoice {
        let alert = NSAlert()
        alert.messageText = "Add Codex Account"
        let identity = login.email.map { " as \($0)" } ?? ""
        alert.informativeText = "The Codex CLI on this Mac is signed in\(identity). Little Limits can read that login without changing it.\n\nA ChatGPT web or desktop-app login is only reusable when the Codex CLI on this Mac is signed in."
        alert.addButton(withTitle: login.email.map { "Use Current Codex Login (\($0))" } ?? "Use Current Codex Login")
        alert.addButton(withTitle: "Sign In with a Different Account…")
        alert.addButton(withTitle: "Cancel")
        let response = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        switch response {
        case .alertFirstButtonReturn: return .useCurrentLogin
        case .alertSecondButtonReturn: return .signInSeparately
        default: return .cancel
        }
    }

    @objc private func selectProvider(_ sender: Any?) { updateBody() }

    @objc private func selectCodexMode(_ sender: NSButton) {
        useCurrentCodexLogin = sender === codexCurrentRadio
        updateBody()
    }

    @objc private func refreshDiscovery(_ sender: Any?) {
        localDiscovery = nil
        updateBody()
        onRefreshDiscovery?()
    }

    @objc private func chooseGoogleDirectory(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini", isDirectory: true)
        panel.prompt = "Choose"
        panel.message = "Choose the Antigravity CLI configuration directory for this Google account."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                self?.googleDirectory = url
                self?.updateBody()
            }
        }
    }

    @objc private func submitFromField(_ sender: Any?) {
        guard proceedButton.isEnabled else { return }
        proceed(sender)
    }

    @objc private func cancel(_ sender: Any?) { end(.cancel) }

    @objc private func proceed(_ sender: Any?) {
        guard proceedButton.isEnabled else { return }
        end(.continue)
    }

    private func end(_ response: NSApplication.ModalResponse) {
        withExtendedLifetime(self) {
            guard let window, let parent = window.sheetParent else { return }
            parent.endSheet(window, returnCode: response)
            window.orderOut(nil)
        }
    }
}
