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

    private let existingClaudeCount: Int
    private let existingGooglePaths: Set<String>
    private let onRefreshDiscovery: (() -> Void)?
    private var localDiscovery: LocalAccountDiscovery?
    private var useCurrentCodexLogin = true
    private var googleDirectory: URL = AntigravityCaptureInstallation.defaultConfigurationURL
    private var hasCustomGoogleDirectory = false

    private let choiceButtons: [ProviderChoiceButton]
    private var selectedProvider: Provider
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
    private let codexCurrentNote = InterfaceControls.label("Nothing about your sign-in changes.", size: 11)
    private let codexSeparateRadio = NSButton(radioButtonWithTitle: "Sign in with a different account",
                                              target: nil, action: nil)
    private let codexSeparateNote = InterfaceControls.label("Opens Terminal to sign in. Your usual Codex sign-in stays the same.", size: 11)
    private let googleDirectoryRow = NSStackView()
    private let googleDirectoryPath = NSTextField(labelWithString: "")
    private let chooseDirectoryButton = NSButton(title: "Choose…", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let proceedButton = PrimaryActionButton(title: "Continue", target: nil, action: nil)
    private var onComplete: ((Choice) -> Void)?

    private static let contentWidth: CGFloat = 440
    private static let labelWidth: CGFloat = 72
    private static let margin: CGFloat = 24

    init(provider: Provider,
         availableProviders: [Provider] = Provider.allCases,
         existingClaudeCount: Int = 0,
         existingGooglePaths: Set<String> = [],
         localDiscovery: LocalAccountDiscovery? = nil,
         onRefreshDiscovery: (() -> Void)? = nil) {
        let choices = availableProviders.isEmpty ? Provider.allCases : availableProviders
        selectedProvider = choices.contains(provider) ? provider : choices[0]
        choiceButtons = choices.map {
            ProviderChoiceButton(provider: $0, description: InterfaceFormatting.providerChoiceDescription($0), purpose: .selection)
        }
        self.existingClaudeCount = existingClaudeCount
        self.existingGooglePaths = existingGooglePaths
        self.localDiscovery = localDiscovery
        self.onRefreshDiscovery = onRefreshDiscovery
        if let discovery = localDiscovery, discovery.antigravityHasLiveToken {
            googleDirectory = URL(fileURLWithPath: discovery.antigravityDefaultPath, isDirectory: true)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth + Self.margin * 2, height: 220),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Add Account"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = BrandPalette.windowBackground
        window.isReleasedWhenClosed = false
        super.init(window: window)
        configureControls()
        layoutContent()
        updateBody()
    }

    required init?(coder: NSCoder) { nil }

    private func configureControls() {
        for button in choiceButtons {
            button.target = self
            button.action = #selector(selectProvider(_:))
        }

        nameField.placeholderString = "Optional, such as Work or Personal"
        nameField.maximumNumberOfLines = 1
        nameField.lineBreakMode = .byTruncatingTail
        nameField.target = self
        nameField.action = #selector(submitFromField(_:))
        nameField.setAccessibilityLabel("Nickname, optional")

        explanation.textColor = BrandPalette.secondaryLabel
        explanation.preferredMaxLayoutWidth = Self.contentWidth
        secondaryTip.textColor = BrandPalette.secondaryLabel
        secondaryTip.preferredMaxLayoutWidth = Self.contentWidth

        codexMissingIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        codexMissingIcon.contentTintColor = StateSymbolColor.warning
        codexMissingIcon.setContentHuggingPriority(.required, for: .horizontal)
        codexMissingIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        codexMissingLabel.stringValue = "Codex is not on this Mac yet. Install it, then choose Check Again."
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

        let directoryLabel = InterfaceControls.label("Folder", size: 13)
        directoryLabel.textColor = BrandPalette.label
        directoryLabel.alignment = .left
        directoryLabel.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true

        googleDirectoryPath.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        googleDirectoryPath.textColor = BrandPalette.secondaryLabel
        googleDirectoryPath.lineBreakMode = .byTruncatingMiddle
        googleDirectoryPath.maximumNumberOfLines = 1
        googleDirectoryPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        googleDirectoryPath.setAccessibilityLabel("Antigravity folder")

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
        let title = InterfaceControls.label("Which account would you like to add?")
        title.font = BrandTypography.rounded(size: 20, weight: .bold)
        title.textColor = BrandPalette.label

        let choices = InterfaceControls.stack(choiceButtons, spacing: 8)
        choices.setAccessibilityElement(true)
        choices.setAccessibilityRole(.radioGroup)
        choices.setAccessibilityLabel("Account type")
        for button in choiceButtons { button.widthAnchor.constraint(equalTo: choices.widthAnchor).isActive = true }

        let nameLabel = formLabel("Nickname")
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

        let content = InterfaceControls.stack([title, choices, nameRow, bodyContainer, buttons], spacing: 12)
        content.setCustomSpacing(16, after: title)
        content.setCustomSpacing(18, after: choices)
        content.setCustomSpacing(18, after: bodyContainer)
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.margin),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.margin),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.margin),
            content.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            choices.widthAnchor.constraint(equalTo: content.widthAnchor),
            nameRow.widthAnchor.constraint(equalTo: content.widthAnchor),
            bodyContainer.widthAnchor.constraint(equalTo: content.widthAnchor),
            explanation.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            secondaryTip.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            codexMissingRow.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            codexOptionsStack.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            googleDirectoryRow.widthAnchor.constraint(equalTo: bodyContainer.widthAnchor),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])

        window.initialFirstResponder = nameField
        window.recalculateKeyViewLoop()
    }

    private func formLabel(_ text: String) -> NSTextField {
        let label = InterfaceControls.label(text, size: 13)
        label.textColor = BrandPalette.label
        label.alignment = .left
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
        if !hasCustomGoogleDirectory, let discovery, discovery.antigravityHasLiveToken {
            googleDirectory = URL(fileURLWithPath: discovery.antigravityDefaultPath, isDirectory: true)
        }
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
        for button in choiceButtons { button.isChosen = button.provider == selectedProvider }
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
            explanation.stringValue = "Next, your browser opens claude.ai. Sign in there and come back."
            explanation.isHidden = false
            if existingClaudeCount > 0 {
                secondaryTip.stringValue = "Adding a second Claude account? Copy the link on the next step and open it in a private window."
                secondaryTip.isHidden = false
            }
            proceedButton.title = "Continue in Browser…"

        case .codex:
            guard let discovery = localDiscovery else {
                explanation.stringValue = "Looking for Codex on this Mac…"
                explanation.isHidden = false
                proceedButton.title = "Continue in Terminal…"
                break
            }
            if !discovery.codexExecutableAvailable {
                codexMissingRow.isHidden = false
                checkAgainButton.isHidden = false
                proceedButton.title = "Continue in Terminal…"
                proceedButton.isEnabled = false
            } else if let login = discovery.codexCurrentLogin, !discovery.codexDefaultAlreadyImported {
                let identity = login.email ?? "signed in on this Mac"
                codexCurrentRadio.title = "Use the account on this Mac (\(identity))"
                codexCurrentRadio.state = useCurrentCodexLogin ? .on : .off
                codexSeparateRadio.state = useCurrentCodexLogin ? .off : .on
                codexOptionsStack.isHidden = false
                proceedButton.title = useCurrentCodexLogin ? "Add Account" : "Continue in Terminal…"
            } else {
                explanation.stringValue = "Next, Terminal opens so you can sign in. Your usual Codex sign-in stays the same."
                explanation.isHidden = false
                proceedButton.title = "Continue in Terminal…"
            }

        case .google:
            let displayPath = Self.abbreviatingHome(googleDirectory.path)
            googleDirectoryPath.stringValue = displayPath
            googleDirectoryPath.toolTip = googleDirectory.path
            googleDirectoryRow.isHidden = false
            let alreadyConnected = existingGooglePaths.contains(normalizedGoogleDirectoryPath)
            if alreadyConnected {
                explanation.stringValue = "This folder is already connected. Choose another one."
                explanation.textColor = BrandPalette.destructive
                proceedButton.isEnabled = false
            } else if AntigravityDiscovery.tokenFile(in: googleDirectory) != nil {
                if let discovery = localDiscovery, let email = discovery.antigravityLocalEmail,
                   !hasCustomGoogleDirectory || normalizedGoogleDirectoryPath == URL(fileURLWithPath: discovery.antigravityDefaultPath).standardizedFileURL.resolvingSymlinksInPath().path {
                    explanation.stringValue = "Found your Antigravity sign-in (\(email)) on this Mac. Little Limits will check your live limits without changing your sign-in."
                } else {
                    explanation.stringValue = "Found an Antigravity sign-in in this folder. Little Limits will check your live limits without changing your sign-in."
                }
            } else {
                explanation.stringValue = "Adds a read-only status-line hook in this folder's settings.json so Antigravity CLI shares usage with Little Limits."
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
        alert.informativeText = "Codex on this Mac is signed in\(identity). Little Limits can use that sign-in without changing it."
        alert.addButton(withTitle: login.email.map { "Use This Account (\($0))" } ?? "Use This Account")
        alert.addButton(withTitle: "Use a Different Account…")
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

    @objc private func selectProvider(_ sender: ProviderChoiceButton) {
        selectedProvider = sender.provider
        updateBody()
    }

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
        panel.message = "Choose the Antigravity folder for this Google account."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                self?.hasCustomGoogleDirectory = true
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
