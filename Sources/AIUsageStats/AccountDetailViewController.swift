import AppKit
import SwiftUI
import UsageCore

@MainActor
final class AccountDetailViewController: NSViewController, WindowToolbarContributor, NSMenuItemValidation, NSTextFieldDelegate {
    private static let refreshAccountItem = NSToolbarItem.Identifier("AccountRefresh")
    private static let reconnectItem = NSToolbarItem.Identifier("AccountReconnect")
    private static let billingItem = NSToolbarItem.Identifier("AccountBilling")
    private static let codexSignInWait = "Waiting for Codex sign-in in Terminal…"

    private enum AttentionAction: Equatable {
        case copyCodexCommand(copied: Bool)
        case openCodexTerminal
        case cancelCodexSetup(removeIfUnread: Bool)
        case allowKeychain
        case copyCodexLogin(copied: Bool)
        case reconnect
        case refresh(title: String)
        case manageConsole
        case reviewManualBalance
    }

    private struct AttentionItem: Equatable {
        let symbolName: String
        let isDestructive: Bool
        let title: String
        let detail: String?
        let toolTip: String
        let actions: [AttentionAction]
    }

    private struct ConnectionDetailRow: Equatable {
        let key: String
        let value: String
        let isError: Bool
        let pathToReveal: String?
        let pathCopied: Bool
    }

    private let model: ApplicationModel
    private let scroll = NSScrollView()
    private let headerIcon = NSImageView()
    private let nameField = NSTextField(string: "")
    private let planLabel = InterfaceControls.label("", size: 12)
    private let identitySubline = InterfaceControls.label("", size: 12)
    private let menuBarCheckbox = NSButton(checkboxWithTitle: "Show in Menu Bar", target: nil, action: nil)
    private let attentionStack = NSStackView()
    private let usageLastReadLabel = InterfaceControls.label("", size: 12)
    private let usageReadings = AccountReadingView()
    private let usageContextRow = NSStackView()
    private let usageContextIcon = NSImageView()
    private let usageContextLabel = InterfaceControls.label("", size: 12)
    private let historyModel = AccountHistoryModel()
    private lazy var historyHostingView: NSHostingView<AccountHistoryView> = {
        let hosting = NSHostingView(rootView: AccountHistoryView(model: historyModel))
        hosting.sizingOptions = [.intrinsicContentSize]
        return hosting
    }()
    private let creditReadings = AccountReadingView()
    private let consoleButton = NSButton(title: "Connect API Credits…", target: nil, action: nil)
    private let disconnectConsoleButton = NSButton(title: "Disconnect API Credits", target: nil, action: nil)
    private let connectionGridContainer = NSView()
    private var connectionGrid: NSGridView?
    private let deleteAccountButton = NSButton(title: "Delete Account…", target: nil, action: nil)
    private let manualDisclosure = NSButton(title: "", target: nil, action: nil)
    private let manualToggleTitleButton = NSButton(title: "Manual balance", target: nil, action: nil)
    private let manualEditor = NSStackView()
    private let manualHelp = InterfaceControls.label("Copy the amount from billing. It does not update by itself.")
    private let manualFeedbackLabel = InterfaceControls.label("", size: 12)
    private let accountEditor = NSStackView()
    private let emptyState = InterfaceControls.label("", size: 13)
    private let accountLoadError = NSStackView()
    private let accountLoadMessage = InterfaceControls.label("", size: 13)
    private let retryAccountLoadButton = NSButton(title: "Retry Loading Accounts", target: nil, action: nil)
    private let manualCategory = NSPopUpButton(frame: .zero, pullsDown: false)
    private let balanceField = NSTextField(string: "")
    private let balanceDate = NSDatePicker()
    private let expiryKnown = NSButton(checkboxWithTitle: "Set expiration", target: nil, action: nil)
    private let expiryDate = NSDatePicker()
    private let saveBalanceButton = NSButton(title: "Save Balance", target: nil, action: nil)
    private let clearBalanceButton = NSButton(title: "Clear Balance", target: nil, action: nil)
    private let status = InterfaceControls.label("")
    private weak var refreshAccountToolbarItem: NSToolbarItem?
    private weak var reconnectToolbarItem: NSToolbarItem?
    private weak var billingToolbarItem: NSToolbarItem?
    private var accountID: UUID?
    private var displayedAccountID: UUID?
    private var displayedCredits: [CreditBalance] = []
    private var displayedAttention: [AttentionItem] = []
    private var displayedConnectionRows: [ConnectionDetailRow] = []
    private var selectedCategoryID: String?
    private var editorNeedsReload = true
    private var editorReloadRevision: Int?
    private var isRevertingNameEdit = false
    private var copiedCodexCommand = false
    private var copiedCodexLogin = false
    private var copiedConfigPath = false
    private var pendingManualSaveFeedback = false
    private var manualSaveFeedbackRevision: Int?
    private(set) var windowSubtitle = ""

    var onToolbarStateChange: (() -> Void)?
    var onReconnect: ((UUID) -> Void)?
    var onConsoleConnection: ((UUID) -> Void)?
    var onConsoleDisconnection: ((UUID) -> Void)?
    var onRenameAccount: ((UUID, String?) -> Void)?
    var onDeleteAccount: ((UUID) -> Void)?
    var onToggleMenuBar: ((UUID, Bool) -> Void)?
    var isAccountLoadComplete: () -> Bool = { false }
    var onRetryAccountLoad: (() -> Void)?

    init(model: ApplicationModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    let toolbarItemIdentifiers: [NSToolbarItem.Identifier] = [
        .flexibleSpace,
        AccountDetailViewController.reconnectItem,
        AccountDetailViewController.billingItem,
        .space,
        AccountDetailViewController.refreshAccountItem
    ]

    func makeToolbarItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        let item: NSToolbarItem
        switch identifier {
        case Self.refreshAccountItem:
            item = makeSymbolItem(
                identifier,
                title: "Refresh Account",
                symbol: "arrow.clockwise",
                action: #selector(refreshSelectedAccount(_:)))
            refreshAccountToolbarItem = item
        case Self.reconnectItem:
            item = makeSymbolItem(
                identifier,
                title: "Reconnect…",
                symbol: "arrow.triangle.2.circlepath",
                action: #selector(reconnect(_:)))
            reconnectToolbarItem = item
        case Self.billingItem:
            item = makeSymbolItem(
                identifier,
                title: "Billing",
                symbol: "creditcard",
                action: #selector(openBilling(_:)))
            billingToolbarItem = item
        default: return nil
        }
        updateToolbarItems()
        return item
    }

    private func updateToolbarItems() {
        let profile = profile
        let canSave = !model.isDemo && profile != nil && !model.isRefreshing && !model.isChangingAccounts
        refreshAccountToolbarItem?.isEnabled = canRefreshAccount
        refreshAccountToolbarItem?.toolTip = model.isRefreshing ? "Refreshing…" : "Read this account's usage again (⇧⌘R)"
        reconnectToolbarItem?.isEnabled = canSave && profile?.source != .codexDefaultLogin
        reconnectToolbarItem?.toolTip = switch profile?.source {
        case .codexDefaultLogin: "This account reads the Codex CLI login on this Mac"
        case .codexCLI: "Sign in to this Codex account again in Terminal"
        case .antigravityCLI: "Update the Antigravity CLI status-line connection for this account"
        default: "Sign in to this Claude subscription again in your browser"
        }
        billingToolbarItem?.isEnabled = profile != nil
        billingToolbarItem?.toolTip = monthlyGrantNeedsLink ? "Open Claude subscription billing in your browser"
            : profile?.provider == .codex ? "Open OpenAI billing in your browser"
            : profile?.provider == .google ? "Open Google AI plan and credits in your browser"
            : "Open Claude Platform billing in your browser"
    }

    private func makeSymbolItem(_ identifier: NSToolbarItem.Identifier, title: String, symbol: String,
                                action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = title
        item.paletteLabel = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.isBordered = true
        item.autovalidates = false
        item.target = self
        item.action = action
        return item
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        historyModel.cancel()
    }

    override func loadView() {
        let root = NSView()
        view = root

        headerIcon.imageScaling = .scaleProportionallyUpOrDown
        headerIcon.contentTintColor = BrandPalette.label
        headerIcon.setAccessibilityElement(false)
        headerIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            headerIcon.widthAnchor.constraint(equalToConstant: 28),
            headerIcon.heightAnchor.constraint(equalToConstant: 28)
        ])

        nameField.font = .systemFont(ofSize: 17, weight: .semibold)
        nameField.textColor = BrandPalette.label
        nameField.isBordered = false
        nameField.drawsBackground = false
        nameField.focusRingType = .default
        nameField.usesSingleLineMode = true
        nameField.lineBreakMode = .byTruncatingTail
        nameField.delegate = self
        nameField.setAccessibilityLabel("Account name")
        nameField.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true

        planLabel.textColor = BrandPalette.secondaryLabel
        planLabel.setContentHuggingPriority(.required, for: .horizontal)
        planLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let nameRow = NSStackView(views: [nameField, planLabel])
        nameRow.orientation = .horizontal
        nameRow.alignment = .firstBaseline
        nameRow.spacing = 8
        nameRow.detachesHiddenViews = true

        identitySubline.isSelectable = true
        identitySubline.textColor = BrandPalette.secondaryLabel
        identitySubline.lineBreakMode = .byTruncatingTail

        let identityTextStack = NSStackView(views: [nameRow, identitySubline])
        identityTextStack.orientation = .vertical
        identityTextStack.alignment = .leading
        identityTextStack.spacing = 2
        identityTextStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        menuBarCheckbox.target = self
        menuBarCheckbox.action = #selector(toggleMenuBar(_:))
        menuBarCheckbox.toolTip = "Show this account's remaining quota in the menu bar."
        menuBarCheckbox.setContentHuggingPriority(.required, for: .horizontal)
        menuBarCheckbox.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let headerRow = NSStackView(views: [headerIcon, identityTextStack, headerSpacer, menuBarCheckbox])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 12

        attentionStack.orientation = .vertical
        attentionStack.alignment = .leading
        attentionStack.spacing = 8
        attentionStack.detachesHiddenViews = true
        attentionStack.isHidden = true

        usageLastReadLabel.textColor = BrandPalette.secondaryLabel
        usageLastReadLabel.alignment = .right
        usageLastReadLabel.setContentHuggingPriority(.required, for: .horizontal)

        let usageSpacer = NSView()
        usageSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let usageHeading = NSStackView(views: [Self.heading("Usage"), usageSpacer, usageLastReadLabel])
        usageHeading.orientation = .horizontal
        usageHeading.alignment = .firstBaseline
        usageHeading.spacing = 8

        usageContextIcon.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        usageContextIcon.setAccessibilityElement(false)
        usageContextIcon.setContentHuggingPriority(.required, for: .horizontal)
        usageContextLabel.textColor = BrandPalette.secondaryLabel
        usageContextRow.orientation = .horizontal
        usageContextRow.alignment = .centerY
        usageContextRow.spacing = 6
        usageContextRow.detachesHiddenViews = true
        usageContextRow.addArrangedSubview(usageContextIcon)
        usageContextRow.addArrangedSubview(usageContextLabel)
        usageContextRow.isHidden = true

        consoleButton.target = self
        consoleButton.action = #selector(connectConsole(_:))
        consoleButton.toolTip = "Sign in separately to Claude Platform to read API Credits."
        consoleButton.setContentHuggingPriority(.required, for: .horizontal)
        disconnectConsoleButton.target = self
        disconnectConsoleButton.action = #selector(disconnectConsole(_:))
        disconnectConsoleButton.toolTip = "Stop automatic API Credits readings while keeping the separate Claude Platform sign-in."

        manualCategory.target = self
        manualCategory.action = #selector(selectCredit(_:))
        manualCategory.setAccessibilityLabel("Credit balance category")
        balanceField.placeholderString = "0.00"
        balanceField.delegate = self
        balanceField.setAccessibilityLabel("Manual credit balance")
        balanceField.widthAnchor.constraint(equalToConstant: 130).isActive = true
        balanceDate.datePickerStyle = .textFieldAndStepper
        balanceDate.datePickerElements = [.yearMonthDay, .hourMinute]
        balanceDate.dateValue = Date()
        balanceDate.maxDate = Date()
        balanceDate.target = self
        balanceDate.action = #selector(manualFieldChanged(_:))
        balanceDate.setAccessibilityLabel("Balance confirmed date")
        expiryKnown.target = self
        expiryKnown.action = #selector(toggleExpiry(_:))
        expiryDate.datePickerStyle = .textFieldAndStepper
        expiryDate.datePickerElements = [.yearMonthDay, .hourMinute]
        expiryDate.dateValue = Date()
        expiryDate.target = self
        expiryDate.action = #selector(manualFieldChanged(_:))
        expiryDate.setAccessibilityLabel("Credit expiration date")
        saveBalanceButton.target = self
        saveBalanceButton.action = #selector(saveBalance(_:))
        clearBalanceButton.target = self
        clearBalanceButton.action = #selector(clearBalance(_:))
        manualFeedbackLabel.isHidden = true

        let expiryControls = InterfaceControls.stack([expiryKnown, expiryDate], spacing: 6)
        let form = NSGridView(views: [
            [InterfaceControls.label("Category"), manualCategory],
            [InterfaceControls.label("Amount (USD)"), balanceField],
            [InterfaceControls.label("Confirmed"), balanceDate],
            [InterfaceControls.label("Expires"), expiryControls]
        ])
        form.columnSpacing = 12
        form.rowSpacing = 10
        form.column(at: 0).xPlacement = .trailing
        form.column(at: 1).xPlacement = .leading
        form.rowAlignment = .firstBaseline
        form.cell(atColumnIndex: 0, rowIndex: 3).yPlacement = .top
        let balanceActions = NSStackView(views: [saveBalanceButton, clearBalanceButton, manualFeedbackLabel])
        balanceActions.orientation = .horizontal
        balanceActions.alignment = .centerY
        balanceActions.spacing = 8
        balanceActions.detachesHiddenViews = true
        manualEditor.orientation = .vertical
        manualEditor.alignment = .leading
        manualEditor.spacing = 12
        manualHelp.textColor = BrandPalette.secondaryLabel
        for view in [manualHelp, form, balanceActions] { manualEditor.addArrangedSubview(view) }
        manualHelp.widthAnchor.constraint(equalTo: manualEditor.widthAnchor).isActive = true
        manualEditor.isHidden = true

        manualDisclosure.bezelStyle = .disclosure
        manualDisclosure.setButtonType(.onOff)
        manualDisclosure.target = self
        manualDisclosure.action = #selector(toggleManualEditor(_:))
        manualDisclosure.setAccessibilityLabel("Show manual balance editor")

        manualToggleTitleButton.isBordered = false
        manualToggleTitleButton.font = .systemFont(ofSize: 13)
        manualToggleTitleButton.contentTintColor = BrandPalette.label
        manualToggleTitleButton.target = self
        manualToggleTitleButton.action = #selector(toggleManualEditorFromLabel(_:))
        manualToggleTitleButton.setAccessibilityLabel("Manual balance")

        let manualHeading = NSStackView(views: [manualDisclosure, manualToggleTitleButton])
        manualHeading.orientation = .horizontal
        manualHeading.alignment = .centerY
        manualHeading.spacing = 6

        let creditsLabel = Self.heading("Credits")
        creditsLabel.setContentHuggingPriority(.required, for: .horizontal)
        let creditsHeading = NSStackView(views: [creditsLabel, consoleButton, disconnectConsoleButton])
        creditsHeading.orientation = .horizontal
        creditsHeading.alignment = .firstBaseline
        creditsHeading.spacing = 12
        creditsHeading.detachesHiddenViews = true

        let connectionSection = InterfaceControls.stack([Self.heading("Connection Details"), connectionGridContainer], spacing: 10)
        connectionGridContainer.widthAnchor.constraint(equalTo: connectionSection.widthAnchor).isActive = true

        deleteAccountButton.bezelStyle = .rounded
        deleteAccountButton.contentTintColor = BrandPalette.destructive
        deleteAccountButton.target = self
        deleteAccountButton.action = #selector(deleteAccount(_:))
        deleteAccountButton.toolTip = "Remove this account profile from Little Limits"
        let deleteSpacer = NSView()
        deleteSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let deleteRow = NSStackView(views: [deleteSpacer, deleteAccountButton])
        deleteRow.orientation = .horizontal
        deleteRow.alignment = .centerY

        accountEditor.orientation = .vertical
        accountEditor.alignment = .leading
        accountEditor.spacing = 12
        accountEditor.detachesHiddenViews = true
        let headerSeparator = InterfaceControls.separator()
        let historySeparator = InterfaceControls.separator()
        let creditsSeparator = InterfaceControls.separator()
        let connectionSeparator = InterfaceControls.separator()
        let sections: [NSView] = [
            headerRow,
            headerSeparator,
            attentionStack,
            usageHeading,
            usageReadings,
            usageContextRow,
            historySeparator,
            historyHostingView,
            creditsSeparator,
            creditsHeading,
            creditReadings,
            manualHeading,
            manualEditor,
            connectionSeparator,
            connectionSection,
            deleteRow
        ]
        for view in sections {
            accountEditor.addArrangedSubview(view)
            if view !== manualHeading && view !== usageContextRow {
                view.widthAnchor.constraint(equalTo: accountEditor.widthAnchor).isActive = true
            }
        }
        accountEditor.setCustomSpacing(14, after: headerRow)
        accountEditor.setCustomSpacing(16, after: headerSeparator)
        accountEditor.setCustomSpacing(16, after: attentionStack)
        accountEditor.setCustomSpacing(16, after: historySeparator)
        accountEditor.setCustomSpacing(16, after: historyHostingView)
        accountEditor.setCustomSpacing(16, after: creditsSeparator)
        accountEditor.setCustomSpacing(16, after: connectionSeparator)
        accountEditor.setCustomSpacing(16, after: connectionSection)

        let document = FlippedDocumentView()
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        BrandPalette.applySoftTopScrollEdgeEffect(to: scroll)
        document.translatesAutoresizingMaskIntoConstraints = false

        retryAccountLoadButton.target = self
        retryAccountLoadButton.action = #selector(retryAccountLoad(_:))
        let loadErrorTitle = Self.heading("Accounts Could Not Be Loaded")
        accountLoadMessage.textColor = BrandPalette.label
        emptyState.textColor = BrandPalette.label
        status.textColor = BrandPalette.secondaryLabel
        accountLoadError.orientation = .vertical
        accountLoadError.alignment = .leading
        accountLoadError.spacing = 12
        for component in [loadErrorTitle, accountLoadMessage, retryAccountLoadButton] {
            accountLoadError.addArrangedSubview(component)
        }
        accountLoadMessage.widthAnchor.constraint(equalTo: accountLoadError.widthAnchor).isActive = true

        let detailStack = InterfaceControls.stack([accountEditor, accountLoadError, emptyState, status], spacing: 16)
        detailStack.detachesHiddenViews = true
        detailStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(detailStack)
        root.addSubview(scroll)
        for view in [accountEditor, accountLoadError, emptyState, status] {
            view.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            detailStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            detailStack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: BrandPalette.pageHorizontalMargin),
            detailStack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -BrandPalette.pageHorizontalMargin),
            detailStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24)
        ])
    }

    func focusNameEditor() {
        _ = view
        guard model.canEditAccountMetadata, accountID != nil, let window = view.window else { return }
        scroll.documentView?.scroll(.zero)
        window.makeFirstResponder(nameField)
        nameField.currentEditor()?.selectAll(nil)
    }

    func render(accountID: UUID?) {
        _ = view
        let switchedAccount = self.accountID != accountID
        self.accountID = accountID
        if switchedAccount {
            copiedCodexCommand = false
            copiedCodexLogin = false
            copiedConfigPath = false
            pendingManualSaveFeedback = false
            manualSaveFeedbackRevision = nil
            clearManualFeedback()
        }
        status.stringValue = model.isDemo ? "Demo accounts cannot be changed."
            : model.isAllowingKeychainAccess ? "Allowing Keychain access…"
            : model.isSigningInClaude ? "Claude sign-in is in progress."
            : model.isChangingAccounts ? "Updating account…" : ""
        status.isHidden = status.stringValue.isEmpty
        if pendingManualSaveFeedback, let target = manualSaveFeedbackRevision, model.completedAccountChanges >= target {
            pendingManualSaveFeedback = false
            manualSaveFeedbackRevision = nil
            showManualFeedback("Saved", isError: false)
        }
        let savedChangeCompleted = editorReloadRevision.map { model.completedAccountChanges >= $0 } ?? false
        if displayedAccountID != accountID || (!model.isChangingAccounts && (editorNeedsReload || savedChangeCompleted)) {
            editorNeedsReload = false
            editorReloadRevision = nil
            renderSelection()
        }
        updateSelectionDescription()
        updateEditorAvailability()
        renderAccountLoadState()
    }

    private func renderAccountLoadState() {
        let hasLoadError = model.hasAccountLoadFailure
        accountLoadError.isHidden = !hasLoadError
        accountLoadMessage.stringValue = hasLoadError ? model.message ?? "" : ""
        retryAccountLoadButton.isEnabled = hasLoadError && isAccountLoadComplete() && onRetryAccountLoad != nil
        emptyState.isHidden = !model.profiles.isEmpty || hasLoadError
        emptyState.stringValue = isAccountLoadComplete()
            ? "Add a Claude or Codex account to see remaining quota."
            : "Loading accounts…"
        view.window?.recalculateKeyViewLoop()
    }

    @objc private func retryAccountLoad(_ sender: Any?) {
        guard isAccountLoadComplete(), model.hasAccountLoadFailure else { return }
        onRetryAccountLoad?()
    }

    private func renderSelection() {
        displayedAccountID = accountID
        guard let id = accountID, let profile = model.profiles.first(where: { $0.id == id }) else {
            accountEditor.isHidden = true
            emptyState.isHidden = false
            displayedCredits = []
            manualCategory.removeAllItems()
            historyModel.update(profile: nil, snapshot: nil, isDemo: model.isDemo, database: nil)
            updateManualFields()
            return
        }
        accountEditor.isHidden = false
        emptyState.isHidden = true
        let savedManual = model.manualCredits[id] ?? []
        let pendingManual = model.pendingManualCredits[id] ?? []
        displayedCredits = UsageService.unavailableCredits(for: profile.provider)
            .filter { $0.id == "api_balance" || $0.id == "monthly_grant" }
            .map { fallback in savedManual.first(where: { $0.id == fallback.id })
                ?? pendingManual.first(where: { $0.id == fallback.id }) ?? fallback }
        manualCategory.removeAllItems()
        manualCategory.addItems(withTitles: displayedCredits.map(\.title))
        if let selectedCategoryID, let index = displayedCredits.firstIndex(where: { $0.id == selectedCategoryID }) {
            manualCategory.selectItem(at: index)
        }
        updateManualFields()
    }

    private var profile: AccountProfile? { model.profiles.first(where: { $0.id == accountID }) }
    private var canModifyAccounts: Bool { !model.isDemo && !model.isChangingAccounts && !model.isRefreshing }

    private func updateEditorAvailability() {
        let editable = !model.isDemo && accountID != nil
        let canSave = editable && !model.isRefreshing && !model.isChangingAccounts
        let profile = profile
        let platformConnected = profile.map { $0.provider == .claude && model.consoleConnections[$0.id] != nil } ?? false
        updateToolbarItems()
        nameField.isEditable = model.canEditAccountMetadata && profile != nil
        menuBarCheckbox.isEnabled = model.canEditAccountMetadata && profile != nil
        consoleButton.isHidden = profile?.provider != .claude
        consoleButton.title = platformConnected ? "Manage API Credits…" : "Connect API Credits…"
        consoleButton.isEnabled = canSave && profile?.provider == .claude
        disconnectConsoleButton.isHidden = !platformConnected
        disconnectConsoleButton.isEnabled = canSave && platformConnected
        manualDisclosure.isEnabled = accountID != nil
        manualToggleTitleButton.isEnabled = accountID != nil
        deleteAccountButton.isEnabled = canModifyAccounts && profile != nil
        let index = manualCategory.indexOfSelectedItem
        let hasCredit = displayedCredits.indices.contains(index)
        manualCategory.isEnabled = editable && hasCredit
        balanceField.isEnabled = editable && hasCredit
        balanceDate.isEnabled = editable && hasCredit
        expiryKnown.isEnabled = editable && hasCredit
        expiryDate.isEnabled = editable && hasCredit && expiryKnown.state == .on
        saveBalanceButton.isEnabled = canSave && hasCredit
        clearBalanceButton.isEnabled = canSave && hasCredit && displayedCredits[index].source == .manual
        updateManualDescription()
    }

    private func updateManualFields() {
        let index = manualCategory.indexOfSelectedItem
        guard displayedCredits.indices.contains(index) else {
            balanceField.stringValue = ""
            balanceField.isEnabled = false
            saveBalanceButton.isEnabled = false
            clearBalanceButton.isEnabled = false
            balanceDate.isEnabled = false
            expiryKnown.isEnabled = false
            expiryDate.isEnabled = false
            return
        }
        let credit = displayedCredits[index]
        selectedCategoryID = credit.id
        balanceField.stringValue = credit.amount.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
        balanceDate.dateValue = credit.asOf ?? Date()
        balanceDate.maxDate = Date()
        expiryKnown.state = credit.expiresAt == nil ? .off : .on
        expiryDate.dateValue = credit.expiresAt ?? Date()
        let available = !model.isDemo && !model.isRefreshing && !model.isChangingAccounts
        balanceField.isEnabled = available
        balanceDate.isEnabled = available
        expiryKnown.isEnabled = available
        expiryDate.isEnabled = available && expiryKnown.state == .on
        saveBalanceButton.isEnabled = available
        clearBalanceButton.isEnabled = available && credit.source == .manual && credit.amount != nil
        updateManualDescription()
    }

    private func updateManualDescription() {
        let index = manualCategory.indexOfSelectedItem
        let needsConfirmation = displayedCredits.indices.contains(index) && accountID.map { id in
            (model.pendingManualCredits[id] ?? []).contains { $0.id == displayedCredits[index].id }
                && !(model.manualCredits[id] ?? []).contains { $0.id == displayedCredits[index].id }
        } == true
        manualHelp.stringValue = needsConfirmation
            ? "This saved balance came from the earlier unverified connection. Confirm it in billing, then choose Save Balance before it is shown as this account's balance."
            : "Enter the amount shown in billing. This dated record does not update automatically."
    }

    private func updateSelectionDescription() {
        guard let id = accountID, let profile = profile else {
            setSubtitle("")
            return
        }
        let snapshot = model.snapshots[id]
        setSubtitle([InterfaceFormatting.provider(profile.provider), snapshot?.planName].compactMap { $0 }.joined(separator: " · "))
        let now = Date()

        updateHeader(profile: profile, snapshot: snapshot)
        updateUsageSection(profile: profile, snapshot: snapshot, now: now)
        historyModel.update(
            profile: profile,
            snapshot: snapshot,
            isDemo: model.isDemo,
            database: model.historyDatabase,
            now: now)
        updateCreditsSection(profile: profile, snapshot: snapshot, now: now)
        renderAttention(profile: profile, snapshot: snapshot, now: now)
        updateConnectionDetails(profile: profile, snapshot: snapshot)
    }

    private func updateHeader(profile: AccountProfile, snapshot: AccountSnapshot?) {
        headerIcon.image = ProviderIcons.images[profile.provider]
        let defaultName = Self.defaultName(for: profile)
        nameField.placeholderString = defaultName
        if nameField.currentEditor() == nil {
            let trimmedCustom = profile.customLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (trimmedCustom?.isEmpty == false ? trimmedCustom : nil) ?? defaultName
            if nameField.stringValue != displayName {
                nameField.stringValue = displayName
            }
        }
        let plan = snapshot?.planName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        planLabel.stringValue = plan
        planLabel.isHidden = plan.isEmpty

        let subline = "\(InterfaceFormatting.accountEmail(profile)) · \(InterfaceFormatting.accountSourceLabel(profile.source))"
        if identitySubline.stringValue != subline {
            identitySubline.stringValue = subline
        }
        let showsInMenuBar = model.showsInMenuBar(profile.id)
        menuBarCheckbox.state = showsInMenuBar ? .on : .off
    }

    private func updateUsageSection(profile: AccountProfile, snapshot: AccountSnapshot?, now: Date) {
        if model.isRefreshing {
            usageLastReadLabel.stringValue = "Refreshing…"
        } else if let fetchedAt = snapshot?.fetchedAt {
            usageLastReadLabel.stringValue = "Last read \(Self.shortTime(fetchedAt))"
        } else {
            usageLastReadLabel.stringValue = ""
        }
        usageLastReadLabel.isHidden = usageLastReadLabel.stringValue.isEmpty

        let windows = snapshot?.windows ?? []
        let awaitingSignIn = model.isAwaitingCodexSignIn(profile.id)
        let isOutdated = snapshot.map { InterfaceFormatting.isOutdated($0, now: now) } ?? true

        usageReadings.render(windows.isEmpty
            ? [AccountReadingView.Reading(
                label: "Usage",
                value: "Unavailable",
                timing: "",
                detail: awaitingSignIn ? Self.codexSignInWait
                    : snapshot?.detail ?? "No usage reading yet. Choose Refresh Account to read usage.")]
            : windows.map { usage in
                let title = InterfaceFormatting.usageTitle(usage)
                let reading = snapshot.map { InterfaceFormatting.reading(usage, snapshot: $0, now: now) }
                    ?? (value: InterfaceFormatting.remaining(usage), timing: "")
                let isMeasured = usage.isActive != false && usage.utilizationPercent?.isFinite == true
                let remainingFraction = isMeasured ? min(1, max(0, (100 - (usage.utilizationPercent ?? 0)) / 100)) : nil
                let tone: HomeReadingTone = (!isOutdated && isMeasured)
                    ? HomeInterfaceFormatting.tone(for: usage, now: now)
                    : .neutral
                let pace: QuotaPace? = (!isOutdated && usage.role == .weekly && tone != .critical)
                    ? QuotaPace(window: usage, now: now)
                    : nil
                let paceFraction = pace.map { min(1, max(0, (100 - $0.elapsedPercent) / 100)) }

                var timing = reading.timing
                if timing.hasPrefix("Resets in "), let date = usage.resetsAt {
                    timing += " · \(HomeInterfaceFormatting.scheduleText(date, now: now, calendar: .current))"
                }
                if let pace {
                    timing = timing.isEmpty
                        ? HomeInterfaceFormatting.paceText(pace.verdict)
                        : "\(timing) · \(HomeInterfaceFormatting.paceText(pace.verdict))"
                }

                var detail = "\(title): \(reading.value). \(InterfaceFormatting.reset(usage, snapshot: snapshot, now: now))"
                if let pace {
                    detail += ". \(HomeInterfaceFormatting.paceSentence(pace))."
                }

                return AccountReadingView.Reading(
                    label: title,
                    value: reading.value,
                    timing: timing,
                    detail: detail,
                    remainingFraction: remainingFraction,
                    paceFraction: paceFraction,
                    tone: tone,
                    isStale: isOutdated)
            })

        updateUsageContextLine(profile: profile, snapshot: snapshot, now: now, isOutdated: isOutdated)
    }

    private func updateUsageContextLine(profile: AccountProfile, snapshot: AccountSnapshot?, now: Date, isOutdated: Bool) {
        if case .exhausted(let usableAt) = AccountUsability(snapshot: snapshot, now: now) {
            usageContextIcon.image = NSImage(systemSymbolName: "exclamationmark.octagon.fill", accessibilityDescription: nil)
            usageContextIcon.contentTintColor = isOutdated ? BrandPalette.secondaryLabel : BrandPalette.destructive
            usageContextIcon.isHidden = false
            usageContextLabel.stringValue = HomeInterfaceFormatting.usableText(usableAt, now: now)
            usageContextLabel.textColor = isOutdated ? BrandPalette.secondaryLabel : BrandPalette.destructive
            usageContextLabel.toolTip = usableAt.map { "Usable at \(InterfaceFormatting.exactDate($0))." }
            usageContextRow.isHidden = false
            return
        }

        let providerAccounts = model.profiles.filter { $0.provider == profile.provider }
        if providerAccounts.count > 1 {
            let overview = UsageOverview(profiles: model.profiles, snapshots: model.snapshots, now: now)
            let pick = UseNowRule.pick(provider: profile.provider, accounts: overview.accounts, now: now, calendar: .current)
            if pick.pickedAccount(in: overview.accounts)?.id == profile.id {
                usageContextIcon.image = NSImage(systemSymbolName: "arrow.right.circle.fill", accessibilityDescription: nil)
                usageContextIcon.contentTintColor = BrandPalette.markBlue
                usageContextIcon.isHidden = false
                usageContextLabel.stringValue = "Recommended to use first for \(profile.provider.title)"
                usageContextLabel.textColor = BrandPalette.secondaryLabel
                usageContextLabel.toolTip = pick.reason
                usageContextRow.isHidden = false
                return
            }
        }

        usageContextRow.isHidden = true
    }

    private func updateCreditsSection(profile: AccountProfile, snapshot: AccountSnapshot?, now: Date) {
        let credits = snapshot?.credits ?? UsageService.unavailableCredits(for: profile.provider)
        var creditRows = credits.filter { !$0.id.hasPrefix("quota_reset_") }.map { credit in
            AccountReadingView.Reading(
                label: InterfaceFormatting.compactCreditTitle(credit),
                value: InterfaceFormatting.credit(credit),
                timing: InterfaceFormatting.compactCreditTiming(credit, now: now),
                detail: InterfaceFormatting.creditDetail(credit, now: now))
        }
        if let earned = InterfaceFormatting.earnedResets(credits, isCurrentReading: snapshot?.state == .available, now: now) {
            creditRows.append(AccountReadingView.Reading(
                label: "Earned resets",
                value: earned.value,
                timing: earned.timing,
                detail: earned.detail))
        }
        creditReadings.render(creditRows)
    }

    private func renderAttention(profile: AccountProfile, snapshot: AccountSnapshot?, now: Date) {
        var items: [AttentionItem] = []

        if !model.isAwaitingCodexSignIn(profile.id) {
            copiedCodexCommand = false
        }

        if model.isAwaitingCodexSignIn(profile.id) {
            let hasCommand = model.pendingCodexLoginCommand(for: profile.id) != nil
            var actions: [AttentionAction] = []
            if hasCommand { actions.append(.copyCodexCommand(copied: copiedCodexCommand)) }
            actions.append(.openCodexTerminal)
            actions.append(.cancelCodexSetup(removeIfUnread: profile.providerAccountID == nil))
            items.append(AttentionItem(
                symbolName: "person.crop.circle.badge.clock",
                isDestructive: false,
                title: Self.codexSignInWait,
                detail: "Finish sign-in in Terminal. This page updates automatically when complete.",
                toolTip: "Finish the sign-in in Terminal. This page updates when it completes.",
                actions: actions))
        } else if let snapshot {
            switch snapshot.state {
            case .authenticationRequired:
                if profile.source == .claudeOAuth, snapshot.needsKeychainPermission {
                    let cause = Self.singleLineDetail(snapshot.detail)
                        ?? "Allow access to read the saved Claude sign-in without signing in again."
                    items.append(AttentionItem(
                        symbolName: "key.fill",
                        isDestructive: true,
                        title: "Keychain access needed",
                        detail: cause,
                        toolTip: snapshot.detail ?? cause,
                        actions: [.allowKeychain]))
                } else if profile.source == .codexDefaultLogin {
                    items.append(AttentionItem(
                        symbolName: "person.crop.circle.badge.exclamationmark.fill",
                        isDestructive: true,
                        title: "Sign-in required · Run codex login in Terminal, then refresh.",
                        detail: Self.singleLineDetail(snapshot.detail),
                        toolTip: snapshot.detail ?? "Run codex login in Terminal, then refresh this account.",
                        actions: [.copyCodexLogin(copied: copiedCodexLogin), .refresh(title: "Refresh")]))
                } else {
                    let title = snapshot.windows.isEmpty
                        ? "Sign-in required"
                        : "Sign-in required · showing last known readings"
                    items.append(AttentionItem(
                        symbolName: "person.crop.circle.badge.exclamationmark.fill",
                        isDestructive: true,
                        title: title,
                        detail: Self.singleLineDetail(snapshot.detail),
                        toolTip: snapshot.detail ?? "Reconnect this account to read current quota.",
                        actions: [.reconnect]))
                }
            case .unavailable:
                if profile.source == .antigravityCLI, snapshot.fetchedAt == nil {
                    items.append(AttentionItem(
                        symbolName: "clock",
                        isDestructive: false,
                        title: "Waiting for first Antigravity CLI session. Run agy in Terminal to record quota.",
                        detail: nil,
                        toolTip: snapshot.detail ?? "Run agy in Terminal to record Antigravity quota.",
                        actions: [.refresh(title: "Refresh")]))
                } else {
                    items.append(AttentionItem(
                        symbolName: "exclamationmark.circle",
                        isDestructive: false,
                        title: "Unavailable",
                        detail: Self.singleLineDetail(snapshot.detail),
                        toolTip: snapshot.detail ?? "Could not read quota from the provider.",
                        actions: [.refresh(title: "Try Again")]))
                }
            case .stale:
                items.append(AttentionItem(
                    symbolName: "clock",
                    isDestructive: false,
                    title: staleMessage(snapshot.fetchedAt),
                    detail: Self.singleLineDetail(snapshot.detail),
                    toolTip: snapshot.detail ?? "Refresh to read current usage.",
                    actions: [.refresh(title: "Refresh")]))
            case .available:
                if profile.source == .antigravityCLI, snapshot.fetchedAt == nil {
                    items.append(AttentionItem(
                        symbolName: "clock",
                        isDestructive: false,
                        title: "Waiting for first Antigravity CLI session. Run agy in Terminal to record quota.",
                        detail: nil,
                        toolTip: "Run agy in Terminal to record Antigravity quota.",
                        actions: [.refresh(title: "Refresh")]))
                } else if snapshot.fetchedAt.map({ !AccountSnapshot.isObservationCurrent($0, now: now) }) == true
                    || snapshot.currentWindows.contains(where: { $0.resetsAt.map { $0 <= now } == true }) {
                    items.append(AttentionItem(
                        symbolName: "clock",
                        isDestructive: false,
                        title: staleMessage(snapshot.fetchedAt),
                        detail: Self.singleLineDetail(snapshot.detail),
                        toolTip: snapshot.detail ?? "Refresh to read current usage.",
                        actions: [.refresh(title: "Refresh")]))
                } else if snapshot.fetchedAt == nil && !snapshot.windows.isEmpty {
                    items.append(AttentionItem(
                        symbolName: "clock",
                        isDestructive: false,
                        title: "Last read time unknown",
                        detail: nil,
                        toolTip: "No observation time was reported.",
                        actions: []))
                }
            }
        } else if profile.source == .antigravityCLI {
            items.append(AttentionItem(
                symbolName: "clock",
                isDestructive: false,
                title: "Waiting for first Antigravity CLI session. Run agy in Terminal to record quota.",
                detail: nil,
                toolTip: "Run agy in Terminal to record Antigravity quota.",
                actions: [.refresh(title: "Refresh")]))
        } else {
            items.append(AttentionItem(
                symbolName: "clock",
                isDestructive: false,
                title: "No reading yet",
                detail: nil,
                toolTip: "Refresh to read current usage.",
                actions: [.refresh(title: "Refresh")]))
        }

        if let consoleError = model.consoleMessages[profile.id], items.count < 2 {
            items.append(AttentionItem(
                symbolName: "exclamationmark.circle",
                isDestructive: false,
                title: "API Credits need attention",
                detail: Self.singleLineDetail(consoleError),
                toolTip: consoleError,
                actions: [.manageConsole]))
        }

        if !(model.pendingManualCredits[profile.id] ?? []).isEmpty, items.count < 2 {
            items.append(AttentionItem(
                symbolName: "exclamationmark.circle",
                isDestructive: false,
                title: "Manual balance needs confirmation",
                detail: "Review the saved balance before it is shown for this account.",
                toolTip: "Confirm the saved manual balance in billing.",
                actions: [.reviewManualBalance]))
        }

        if profile.source == .claudeCLI, items.count < 2,
           !items.contains(where: { $0.actions.contains(.reconnect) }) {
            items.append(AttentionItem(
                symbolName: "info.circle",
                isDestructive: false,
                title: "Using legacy Claude Code capture. Reconnect in your browser for live readings.",
                detail: nil,
                toolTip: "Reconnect this account in your browser to read subscription quota directly.",
                actions: [.reconnect]))
        }

        if items == displayedAttention {
            updateAttentionButtonStates()
            return
        }
        displayedAttention = items
        for arranged in attentionStack.arrangedSubviews {
            attentionStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        for item in items {
            let row = makeAttentionRow(for: item)
            attentionStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: attentionStack.widthAnchor).isActive = true
        }
        attentionStack.isHidden = items.isEmpty
    }

    private func makeAttentionRow(for item: AttentionItem) -> NSView {
        let symbol = NSImageView()
        symbol.image = NSImage(systemSymbolName: item.symbolName, accessibilityDescription: nil)
        symbol.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        symbol.contentTintColor = item.isDestructive ? BrandPalette.destructive : BrandPalette.secondaryLabel
        symbol.setAccessibilityElement(false)
        symbol.setContentHuggingPriority(.required, for: .horizontal)
        symbol.setContentCompressionResistancePriority(.required, for: .horizontal)

        let titleField = InterfaceControls.label(item.title, size: 13, weight: item.isDestructive ? .medium : .regular)
        titleField.textColor = BrandPalette.label
        titleField.toolTip = item.toolTip

        let textStack = NSStackView(views: [titleField])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        if let detail = item.detail, !detail.isEmpty {
            let detailField = InterfaceControls.label(detail, size: 12)
            detailField.textColor = BrandPalette.secondaryLabel
            detailField.toolTip = item.toolTip
            textStack.addArrangedSubview(detailField)
            detailField.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true
        }

        let buttonStack = NSStackView()
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .centerY
        buttonStack.spacing = 8
        buttonStack.setContentHuggingPriority(.required, for: .horizontal)
        for action in item.actions {
            buttonStack.addArrangedSubview(makeAttentionButton(for: action))
        }

        let row = NSStackView(views: [symbol, textStack])
        if !item.actions.isEmpty { row.addArrangedSubview(buttonStack) }
        row.orientation = .horizontal
        row.alignment = item.detail == nil ? .centerY : .top
        row.spacing = 10
        row.setCustomSpacing(8, after: symbol)
        row.toolTip = item.toolTip
        return row
    }

    private func makeAttentionButton(for action: AttentionAction) -> NSButton {
        let button: NSButton
        switch action {
        case .copyCodexCommand(let copied):
            button = NSButton(title: copied ? "Copied" : "Copy Command", target: self, action: #selector(copyCodexCommand(_:)))
            button.toolTip = "Copy the Codex sign-in command for your terminal"
        case .openCodexTerminal:
            button = NSButton(title: "Open Terminal", target: self, action: #selector(openCodexTerminal(_:)))
            button.toolTip = "Open Terminal with the Codex sign-in command"
        case .cancelCodexSetup(let removeIfUnread):
            button = NSButton(title: removeIfUnread ? "Cancel Setup" : "Cancel", target: self, action: #selector(cancelCodexSetup(_:)))
            button.toolTip = removeIfUnread ? "Cancel sign-in and remove this unread account" : "Stop waiting for Terminal sign-in"
        case .allowKeychain:
            button = NSButton(title: "Allow Keychain Access…", target: self, action: #selector(allowKeychainAccess(_:)))
            button.toolTip = "Reads this account's existing saved sign-in. macOS may ask for access. This does not start a new sign-in or replace credentials."
            button.isEnabled = canModifyAccounts && !model.isAllowingKeychainAccess
        case .copyCodexLogin(let copied):
            button = NSButton(title: copied ? "Copied" : "Copy codex login", target: self, action: #selector(copyCodexLogin(_:)))
            button.toolTip = "Copy codex login to paste in Terminal"
        case .reconnect:
            button = NSButton(title: "Reconnect…", target: self, action: #selector(reconnect(_:)))
            button.isEnabled = canModifyAccounts && profile?.source != .codexDefaultLogin
        case .refresh(let title):
            button = NSButton(title: title, target: self, action: #selector(refreshSelectedAccount(_:)))
            button.isEnabled = canRefreshAccount
        case .manageConsole:
            button = NSButton(title: "Manage API Credits…", target: self, action: #selector(connectConsole(_:)))
            button.isEnabled = canModifyAccounts && profile?.provider == .claude
        case .reviewManualBalance:
            button = NSButton(title: "Review Balance…", target: self, action: #selector(reviewManualBalance(_:)))
            button.isEnabled = accountID != nil
        }
        button.controlSize = .small
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    private func updateAttentionButtonStates() {
        for case let row as NSStackView in attentionStack.arrangedSubviews {
            for case let buttonStack as NSStackView in row.arrangedSubviews {
                for case let button as NSButton in buttonStack.arrangedSubviews {
                    switch button.action {
                    case #selector(allowKeychainAccess(_:)):
                        button.isEnabled = canModifyAccounts && !model.isAllowingKeychainAccess
                    case #selector(reconnect(_:)):
                        button.isEnabled = canModifyAccounts && profile?.source != .codexDefaultLogin
                    case #selector(refreshSelectedAccount(_:)):
                        button.isEnabled = canRefreshAccount
                    case #selector(connectConsole(_:)):
                        button.isEnabled = canModifyAccounts && profile?.provider == .claude
                    case #selector(reviewManualBalance(_:)):
                        button.isEnabled = accountID != nil
                    default:
                        break
                    }
                }
            }
        }
    }

    private func staleMessage(_ fetchedAt: Date?) -> String {
        guard let fetchedAt else { return "Stale" }
        return "Stale · last read \(Self.shortTime(fetchedAt))"
    }

    private static func shortTime(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private func setSubtitle(_ subtitle: String) {
        guard windowSubtitle != subtitle else { return }
        windowSubtitle = subtitle
        onToolbarStateChange?()
    }

    @objc private func toggleManualEditorFromLabel(_ sender: Any?) {
        manualDisclosure.state = manualDisclosure.state == .on ? .off : .on
        toggleManualEditor(manualDisclosure)
    }

    @objc private func toggleManualEditor(_ sender: NSButton) {
        let isOpen = sender.state == .on
        manualEditor.isHidden = !isOpen
        if isOpen {
            balanceDate.maxDate = Date()
        }
        sender.setAccessibilityLabel(isOpen ? "Hide manual balance editor" : "Show manual balance editor")
        view.window?.recalculateKeyViewLoop()
    }

    @objc private func reviewManualBalance(_ sender: Any?) {
        if manualDisclosure.state != .on {
            manualDisclosure.state = .on
            toggleManualEditor(manualDisclosure)
        }
        if let id = accountID, let pendingID = model.pendingManualCredits[id]?.first?.id,
           let index = displayedCredits.firstIndex(where: { $0.id == pendingID }) {
            manualCategory.selectItem(at: index)
            selectCredit(manualCategory)
        }
        view.window?.makeFirstResponder(saveBalanceButton.isEnabled ? saveBalanceButton : balanceField)
        manualEditor.scrollToVisible(manualEditor.bounds)
    }

    private func updateConnectionDetails(profile: AccountProfile, snapshot: AccountSnapshot?) {
        let id = profile.id
        var rows: [ConnectionDetailRow] = []
        let email = InterfaceFormatting.accountEmail(profile)
        rows.append(ConnectionDetailRow(key: "Email", value: email, isError: false, pathToReveal: nil, pathCopied: false))
        if email == "Email unavailable" {
            rows.append(ConnectionDetailRow(
                key: "Saved name",
                value: InterfaceFormatting.accountIdentity(profile),
                isError: false,
                pathToReveal: nil,
                pathCopied: false))
        }
        if let plan = snapshot?.planName {
            rows.append(ConnectionDetailRow(key: "Plan", value: plan, isError: false, pathToReveal: nil, pathCopied: false))
        }
        let sourceDetail = switch profile.source {
        case .claudeOAuth: "This account's Claude subscription sign-in. The usage endpoint is experimental."
        case .claudeCLI: "Captured Claude Code quota. Choose Reconnect… to read subscription usage directly."
        case .codexCLI: "This account's own Codex CLI login. Your existing CLI login is preserved."
        case .codexDefaultLogin: "The Codex CLI login on this Mac, read without changing it."
        case .antigravityCLI: "Captured Antigravity CLI quota. Updates when Antigravity runs."
        case .manual: "Dated manual readings."
        case .demo: "Example account. Readings are fictional."
        }
        rows.append(ConnectionDetailRow(key: "Source", value: sourceDetail, isError: false, pathToReveal: nil, pathCopied: false))
        if let path = profile.sourcePath {
            rows.append(ConnectionDetailRow(
                key: "Configuration",
                value: path,
                isError: false,
                pathToReveal: path,
                pathCopied: copiedConfigPath))
        }
        if let organization = model.consoleConnections[id] {
            rows.append(ConnectionDetailRow(
                key: "API Credits org",
                value: organization,
                isError: false,
                pathToReveal: nil,
                pathCopied: false))
        }
        if let snapshot {
            rows.append(ConnectionDetailRow(
                key: "Last read",
                value: snapshot.fetchedAt.map(InterfaceFormatting.exactDate) ?? "Unknown",
                isError: false,
                pathToReveal: nil,
                pathCopied: false))
            for window in snapshot.windows {
                let title = InterfaceFormatting.usageTitle(window)
                if window.isActive == false {
                    rows.append(ConnectionDetailRow(key: title, value: "Inactive", isError: false, pathToReveal: nil, pathCopied: false))
                } else {
                    rows.append(ConnectionDetailRow(
                        key: "\(title) resets",
                        value: window.resetsAt.map(InterfaceFormatting.exactDate) ?? "Reset time unknown",
                        isError: false,
                        pathToReveal: nil,
                        pathCopied: false))
                }
            }
            var seenExpiries = Set<String>()
            for credit in snapshot.credits {
                if let date = credit.expiresAt {
                    let key = "\(InterfaceFormatting.compactCreditTitle(credit)) expires"
                    let value = InterfaceFormatting.exactDate(date)
                    let token = "\(key):\(value)"
                    if seenExpiries.insert(token).inserted {
                        rows.append(ConnectionDetailRow(key: key, value: value, isError: false, pathToReveal: nil, pathCopied: false))
                    }
                }
                if let asOf = credit.asOf, credit.source == .manual {
                    rows.append(ConnectionDetailRow(
                        key: "\(InterfaceFormatting.compactCreditTitle(credit)) confirmed",
                        value: InterfaceFormatting.exactDate(asOf),
                        isError: false,
                        pathToReveal: nil,
                        pathCopied: false))
                }
            }
            if model.isAwaitingCodexSignIn(id) {
                rows.append(ConnectionDetailRow(
                    key: "Status",
                    value: Self.codexSignInWait,
                    isError: false,
                    pathToReveal: nil,
                    pathCopied: false))
            } else if let detail = snapshot.detail {
                let isError = snapshot.state == .unavailable || snapshot.state == .authenticationRequired
                rows.append(ConnectionDetailRow(
                    key: isError ? "Error" : "Status",
                    value: detail,
                    isError: isError,
                    pathToReveal: nil,
                    pathCopied: false))
            }
        }
        if let message = model.consoleMessages[id] {
            rows.append(ConnectionDetailRow(
                key: "API Credits error",
                value: message,
                isError: true,
                pathToReveal: nil,
                pathCopied: false))
        }

        guard rows != displayedConnectionRows else { return }
        displayedConnectionRows = rows
        connectionGrid?.removeFromSuperview()

        let gridRows = rows.map { row -> [NSView] in
            let keyLabel = NSTextField(labelWithString: row.key)
            keyLabel.font = .systemFont(ofSize: 12)
            keyLabel.textColor = BrandPalette.secondaryLabel
            keyLabel.alignment = .right
            keyLabel.setContentHuggingPriority(.required, for: .horizontal)
            keyLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            let valueView: NSView
            if let path = row.pathToReveal {
                let pathField = NSTextField(labelWithString: path)
                pathField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                pathField.textColor = BrandPalette.label
                pathField.isSelectable = true
                pathField.lineBreakMode = .byTruncatingMiddle
                pathField.toolTip = path
                pathField.setContentHuggingPriority(.defaultLow, for: .horizontal)
                pathField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

                let revealButton = NSButton(title: "Reveal in Finder", target: self, action: #selector(revealConfigurationPath(_:)))
                revealButton.controlSize = .small
                revealButton.toolTip = "Show this configuration path in Finder"
                revealButton.setContentHuggingPriority(.required, for: .horizontal)
                revealButton.setContentCompressionResistancePriority(.required, for: .horizontal)

                let copyButton = NSButton(title: row.pathCopied ? "Copied" : "Copy Path", target: self, action: #selector(copyConfigurationPath(_:)))
                copyButton.controlSize = .small
                copyButton.toolTip = "Copy this configuration path"
                copyButton.setContentHuggingPriority(.required, for: .horizontal)
                copyButton.setContentCompressionResistancePriority(.required, for: .horizontal)

                let rowStack = NSStackView(views: [pathField, revealButton, copyButton])
                rowStack.orientation = .horizontal
                rowStack.alignment = .centerY
                rowStack.spacing = 8
                valueView = rowStack
            } else {
                let valueField = InterfaceControls.label(row.value, size: 12)
                valueField.isSelectable = true
                valueField.textColor = row.isError ? BrandPalette.destructive : BrandPalette.label
                valueField.setContentHuggingPriority(.defaultLow, for: .horizontal)
                valueView = valueField
            }
            return [keyLabel, valueView]
        }

        let grid = NSGridView(views: gridRows)
        grid.columnSpacing = 14
        grid.rowSpacing = 6
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        let fittedKeyWidth = gridRows.compactMap { $0.first?.fittingSize.width }.max() ?? 148
        grid.column(at: 0).width = min(max(ceil(fittedKeyWidth) + 6, 136), 220)
        grid.column(at: 1).xPlacement = .fill
        grid.translatesAutoresizingMaskIntoConstraints = false
        connectionGridContainer.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: connectionGridContainer.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: connectionGridContainer.trailingAnchor),
            grid.topAnchor.constraint(equalTo: connectionGridContainer.topAnchor),
            grid.bottomAnchor.constraint(equalTo: connectionGridContainer.bottomAnchor)
        ])
        connectionGrid = grid
    }

    // MARK: Actions

    @objc private func toggleMenuBar(_ sender: NSButton) {
        guard let id = accountID, model.canEditAccountMetadata else { return }
        let shows = sender.state == .on
        if let onToggleMenuBar {
            onToggleMenuBar(id, shows)
        } else {
            model.setShowsInMenuBar(shows, for: id)
        }
    }

    @objc private func deleteAccount(_ sender: Any?) {
        guard canModifyAccounts, let id = accountID else { return }
        onDeleteAccount?(id)
    }

    @objc private func copyCodexCommand(_ sender: Any?) {
        guard let id = accountID, let command = model.pendingCodexLoginCommand(for: id) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copiedCodexCommand = true
        updateSelectionDescription()
    }

    @objc private func openCodexTerminal(_ sender: Any?) {
        guard let id = accountID else { return }
        model.reopenCodexLoginTerminal(for: id)
    }

    @objc private func cancelCodexSetup(_ sender: Any?) {
        guard let id = accountID, let profile = profile else { return }
        model.cancelCodexSignIn(id: id, removeIfUnread: profile.providerAccountID == nil)
    }

    @objc private func copyCodexLogin(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("codex login", forType: .string)
        copiedCodexLogin = true
        updateSelectionDescription()
    }

    @objc private func revealConfigurationPath(_ sender: Any?) {
        guard let path = profile?.sourcePath else { return }
        let expanded = NSString(string: path).expandingTildeInPath
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expanded)])
    }

    @objc private func copyConfigurationPath(_ sender: Any?) {
        guard let path = profile?.sourcePath else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        copiedConfigPath = true
        updateSelectionDescription()
    }

    @objc private func allowKeychainAccess(_ sender: Any?) {
        guard canModifyAccounts, !model.isAllowingKeychainAccess, view.window?.attachedSheet == nil,
              let id = accountID, profile?.source == .claudeOAuth else { return }
        model.allowKeychainAccess(id)
    }

    @objc private func reconnect(_ sender: Any?) {
        guard let accountID else { return }
        onReconnect?(accountID)
    }

    @objc private func connectConsole(_ sender: Any?) {
        guard canModifyAccounts, view.window?.attachedSheet == nil,
              let id = accountID, profile?.provider == .claude else { return }
        onConsoleConnection?(id)
    }

    @objc private func disconnectConsole(_ sender: Any?) {
        guard canModifyAccounts, view.window?.attachedSheet == nil,
              let id = accountID, model.consoleConnections[id] != nil else { return }
        onConsoleDisconnection?(id)
    }

    @objc private func selectCredit(_ sender: Any?) {
        if displayedCredits.indices.contains(manualCategory.indexOfSelectedItem) {
            selectedCategoryID = displayedCredits[manualCategory.indexOfSelectedItem].id
        }
        clearManualFeedback()
        updateManualFields()
    }

    @objc private func toggleExpiry(_ sender: Any?) {
        expiryDate.isEnabled = expiryKnown.state == .on
        clearManualFeedback()
    }

    @objc private func manualFieldChanged(_ sender: Any?) {
        clearManualFeedback()
    }

    @objc private func saveBalance(_ sender: Any?) {
        guard let id = accountID, displayedCredits.indices.contains(manualCategory.indexOfSelectedItem) else { return }
        balanceDate.maxDate = Date()
        let original = displayedCredits[manualCategory.indexOfSelectedItem]
        guard let amount = Self.parseBalanceAmount(balanceField.stringValue) else {
            showManualFeedback("Enter a balance of zero or greater.", isError: true)
            return
        }
        clearManualFeedback()
        let credit = CreditBalance(
            id: original.id,
            title: original.title,
            amount: amount,
            unit: original.unit,
            expiresAt: expiryKnown.state == .on ? expiryDate.dateValue : nil,
            source: .manual,
            asOf: balanceDate.dateValue,
            detail: "Entered manually from the billing dashboard.")
        let targetRevision = model.completedAccountChanges + 1
        editorReloadRevision = targetRevision
        pendingManualSaveFeedback = true
        manualSaveFeedbackRevision = targetRevision
        model.setManualCredit(accountID: id, credit: credit)
    }

    @objc private func clearBalance(_ sender: Any?) {
        guard let id = accountID, displayedCredits.indices.contains(manualCategory.indexOfSelectedItem) else { return }
        clearManualFeedback()
        let original = displayedCredits[manualCategory.indexOfSelectedItem]
        let credit = CreditBalance(id: original.id, title: original.title, amount: nil, unit: original.unit, source: .manual)
        editorReloadRevision = model.completedAccountChanges + 1
        model.setManualCredit(accountID: id, credit: credit)
    }

    private func showManualFeedback(_ text: String, isError: Bool) {
        manualFeedbackLabel.stringValue = text
        manualFeedbackLabel.textColor = isError ? BrandPalette.destructive : BrandPalette.success
        manualFeedbackLabel.isHidden = text.isEmpty
    }

    private func clearManualFeedback() {
        manualFeedbackLabel.stringValue = ""
        manualFeedbackLabel.isHidden = true
    }

    private static func parseBalanceAmount(_ raw: String) -> Decimal? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("$") {
            cleaned = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while cleaned.hasSuffix("$") {
            cleaned = String(cleaned.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let locale = Locale.current
        let decimalSeparator = locale.decimalSeparator ?? "."
        if let grouping = locale.groupingSeparator, !grouping.isEmpty, grouping != decimalSeparator {
            cleaned = cleaned.replacingOccurrences(of: grouping, with: "")
        }
        if decimalSeparator != "," {
            cleaned = cleaned.replacingOccurrences(of: ",", with: "")
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let scanner = Scanner(string: cleaned)
        scanner.locale = locale
        scanner.charactersToBeSkipped = nil
        guard let amount = scanner.scanDecimal(), scanner.isAtEnd, amount >= 0 else { return nil }
        return amount
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === balanceField {
            clearManualFeedback()
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === nameField else { return }
        if !isRevertingNameEdit {
            commitNameEdit()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === nameField else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitNameEdit()
            view.window?.makeFirstResponder(nil)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            isRevertingNameEdit = true
            if let profile = profile {
                let defaultName = Self.defaultName(for: profile)
                let saved = profile.customLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
                nameField.stringValue = (saved?.isEmpty == false ? saved : nil) ?? defaultName
            }
            view.window?.makeFirstResponder(nil)
            isRevertingNameEdit = false
            return true
        }
        return false
    }

    private func commitNameEdit() {
        guard let profile = profile, model.canEditAccountMetadata else { return }
        let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultName = Self.defaultName(for: profile)
        let desired: String? = (trimmed.isEmpty || trimmed == defaultName) ? nil : trimmed
        let existingRaw = profile.customLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = existingRaw?.isEmpty == false ? existingRaw : nil
        nameField.stringValue = desired ?? defaultName
        guard desired != existing else { return }
        if let onRenameAccount {
            onRenameAccount(profile.id, desired)
        } else {
            model.renameAccount(id: profile.id, customLabel: desired)
        }
    }

    private var monthlyGrantNeedsLink: Bool {
        guard let id = accountID, profile?.provider == .claude else { return false }
        return model.snapshots[id]?.credits.contains { $0.id == "monthly_grant" && $0.status == "Not linked" } == true
    }

    @objc func openSelectedAccountBilling(_ sender: Any?) { openBilling(sender) }

    @objc func refreshSelectedAccount(_ sender: Any?) {
        guard canRefreshAccount, let id = accountID else { return }
        model.refreshAccount(id)
    }

    private var canRefreshAccount: Bool {
        profile != nil && !model.isDemo && !model.isRefreshing && !model.isChangingAccounts
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openSelectedAccountBilling(_:)): profile != nil && view.window?.attachedSheet == nil
        case #selector(refreshSelectedAccount(_:)): canRefreshAccount
        default: true
        }
    }

    @objc private func openBilling(_ sender: Any?) {
        guard view.window?.attachedSheet == nil, let provider = profile?.provider else { return }
        let address = monthlyGrantNeedsLink ? "https://claude.ai/settings/billing"
            : provider == .claude ? "https://platform.claude.com/settings/billing"
            : provider == .codex ? "https://platform.openai.com/settings/organization/billing/overview"
            : "https://one.google.com/ai"
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private static func defaultName(for profile: AccountProfile) -> String {
        if let email = profile.providerEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            if let at = email.firstIndex(of: "@") {
                let local = String(email[..<at])
                if !local.isEmpty { return local }
            }
            return email
        }
        let fallback = profile.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? "\(profile.provider.title) Account" : fallback
    }

    private static func singleLineDetail(_ detail: String?) -> String? {
        guard let detail else { return nil }
        let firstLine = detail.split(whereSeparator: \.isNewline).first.map(String.init) ?? detail
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func heading(_ text: String) -> NSTextField {
        let label = InterfaceControls.label(text, size: 15, weight: .semibold)
        label.textColor = BrandPalette.label
        return label
    }
}

@MainActor
private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}
