import AppKit
import UsageCore

@MainActor
final class AddAccountSheetController: NSWindowController {
    private let providers: [Provider]
    private let providerPicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let explanation = InterfaceControls.label("", size: 12)
    private static let contentWidth: CGFloat = 380
    private static let margin: CGFloat = 20

    init(provider: Provider, availableProviders: [Provider] = [.claude, .codex]) {
        let choices = availableProviders.isEmpty ? [.claude, .codex] : availableProviders
        self.providers = choices
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth + Self.margin * 2, height: 180),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Add Account"
        window.backgroundColor = BrandPalette.windowBackground
        window.isReleasedWhenClosed = false
        super.init(window: window)
        providerPicker.addItems(withTitles: choices.map(InterfaceFormatting.provider))
        providerPicker.selectItem(at: choices.firstIndex(of: provider) ?? 0)
        providerPicker.target = self
        providerPicker.action = #selector(selectProvider(_:))
        providerPicker.setAccessibilityLabel("Provider")
        let title = InterfaceControls.label("Add Account", size: 15, weight: .semibold)
        title.textColor = BrandPalette.label
        let providerLabel = InterfaceControls.label("Provider:", size: 13)
        providerLabel.textColor = BrandPalette.label
        explanation.textColor = BrandPalette.secondaryLabel
        let providerRow = NSStackView(views: [providerLabel, providerPicker])
        providerRow.orientation = .horizontal
        providerRow.alignment = .firstBaseline
        providerRow.spacing = 8
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let proceed = NSButton(title: "Continue", target: self, action: #selector(proceed(_:)))
        proceed.keyEquivalent = "\r"
        proceed.bezelColor = BrandPalette.accentFill
        let buttons = NSStackView()
        buttons.setViews([cancel, proceed], in: .trailing)
        buttons.orientation = .horizontal
        buttons.spacing = 12
        let content = InterfaceControls.stack([title, providerRow, explanation, buttons], spacing: 14)
        content.setCustomSpacing(20, after: explanation)
        content.translatesAutoresizingMaskIntoConstraints = false
        if let root = window.contentView {
            root.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin),
                content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.margin),
                content.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.margin),
                content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.margin),
                content.widthAnchor.constraint(equalToConstant: Self.contentWidth),
                explanation.widthAnchor.constraint(equalTo: content.widthAnchor),
                buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor)
            ])
        }
        explanation.preferredMaxLayoutWidth = Self.contentWidth
        window.initialFirstResponder = providerPicker
        updateExplanation()
    }

    required init?(coder: NSCoder) { nil }

    func present(in parent: NSWindow, onContinue: @escaping (Provider) -> Void) {
        guard let window, parent.attachedSheet == nil else { return }
        parent.beginSheet(window) { [self] response in
            guard response == .continue else { return }
            let provider = selectedProvider
            Task { @MainActor in onContinue(provider) }
        }
    }

    private var selectedProvider: Provider {
        let index = providerPicker.indexOfSelectedItem
        return providers.indices.contains(index) ? providers[index] : .claude
    }

    private func updateExplanation() {
        explanation.stringValue = switch selectedProvider {
        case .claude:
            "Signs in on claude.ai in your browser. Connect API Credits later on the account page."
        case .codex:
            "Uses the Codex CLI login on this Mac, or signs in to a separate Codex login in Terminal. Your CLI login is never changed."
        case .google:
            "Reads quota from the Antigravity CLI status line on this Mac without touching your Google login."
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

    @objc private func selectProvider(_ sender: Any?) { updateExplanation() }

    @objc private func cancel(_ sender: Any?) { end(.cancel) }

    @objc private func proceed(_ sender: Any?) { end(.continue) }

    private func end(_ response: NSApplication.ModalResponse) {
        withExtendedLifetime(self) {
            guard let window, let parent = window.sheetParent else { return }
            parent.endSheet(window, returnCode: response)
            window.orderOut(nil)
        }
    }
}
