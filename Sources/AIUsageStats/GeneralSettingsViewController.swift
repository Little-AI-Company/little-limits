import AppKit
import ServiceManagement
import UsageCore

@MainActor
final class GeneralSettingsViewController: NSViewController {
    private static let labelColumnWidth: CGFloat = 132
    private let model: ApplicationModel
    private let demoBanner = InterfaceControls.label(
        "These settings cannot be changed while you look at the demo.")
    private let loginButton = NSButton(checkboxWithTitle: "Open Little Limits when I log in", target: nil, action: nil)
    private let loginStatus = InterfaceControls.label("")
    private let loginSettingsButton = NSButton(title: "Open Login Items…", target: nil, action: nil)
    private let loginStatusRow = NSStackView()
    private let iconButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let menuBarModeButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let menuBarAccountsStack = InterfaceControls.stack([], spacing: 6)
    private let menuBarEmptyNote = InterfaceControls.label(
        "Add an account to choose which accounts appear in the menu bar.")
    private let menuBarColorsButton = NSButton(checkboxWithTitle: "Color the numbers when room is getting low", target: nil, action: nil)
    private var menuBarAccountIDsByButton: [ObjectIdentifier: UUID] = [:]
    private var menuBarAccountButtons: [(id: UUID, button: NSButton)] = []
    private var renderedMenuBarAccounts: [(id: UUID, title: String)] = []
    private var selectedAccountsModeWhenEmpty = false
    private let storesIconChoice: Bool
    private let morningDigest: MorningDigest
    private let digestButton = NSButton(checkboxWithTitle: "Send me a morning digest at", target: nil, action: nil)
    private let digestTime = NSDatePicker()
    private let weekdaysButton = NSButton(checkboxWithTitle: "Only on weekdays", target: nil, action: nil)
    private let digestStatus = InterfaceControls.label("")
    private let digestSettingsButton = NSButton(title: "Open Notifications Settings…", target: nil, action: nil)
    private let digestStatusRow = NSStackView()
    private let quotaAlerts: QuotaAlerts
    private let nudgeButton = NSButton(checkboxWithTitle: "Remind me when at least", target: nil, action: nil)
    private let nudgeThreshold = NSPopUpButton(frame: .zero, pullsDown: false)
    private let runDryButton = NSButton(checkboxWithTitle: "Warn me when an account will run out and another has room", target: nil, action: nil)
    private let googleButton = NSButton(checkboxWithTitle: "Include Antigravity (Google)", target: nil, action: nil)
    private let addBurnButton = NSButton(title: "Add Task", target: nil, action: nil)
    private let burnRows = InterfaceControls.stack([], spacing: 6)
    private let burnSetup = InterfaceControls.stack([], spacing: 8)
    private var burnFields: [NSTextField] = []
    private var burnProviders: [NSPopUpButton] = []
    private var renderedBurnSnapshot: (items: [BurnItem], providers: [Provider], isDemo: Bool)?
    private var copySources: [NSButton: (text: String, title: String)] = [:]

    init(model: ApplicationModel, storesIconChoice: Bool, morningDigest: MorningDigest, quotaAlerts: QuotaAlerts) {
        self.model = model
        self.storesIconChoice = storesIconChoice
        self.morningDigest = morningDigest
        self.quotaAlerts = quotaAlerts
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView()
        view = root

        demoBanner.textColor = BrandPalette.secondaryLabel
        demoBanner.isHidden = !model.isDemo

        let generalForm = settingsForm([
            ("Opening", startupSetup(), .fill),
            ("App icon", configureIconButton(), .leading),
            ("Menu bar shows", menuBarSetup(), .fill)
        ])
        let notificationsForm = settingsForm([
            ("Morning digest", digestSetup(), .fill),
            ("Reminders", alertSetup(), .fill),
            ("Task list", backlogSetup(), .fill)
        ])

        let sections: [NSView] = [
            demoBanner,
            sectionView(title: "General", content: generalForm),
            sectionView(title: "Notifications", content: notificationsForm),
            sectionView(title: "Antigravity (Google)", content: googleSetup()),
            sectionView(title: "Let Your AI Assistant Check Your Limits", content: assistantSetup())
        ]

        let content = InterfaceControls.stack(sections, spacing: 20)
        content.detachesHiddenViews = true
        content.translatesAutoresizingMaskIntoConstraints = false
        for item in sections {
            item.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }

        let scroll = NSScrollView()
        let document = SettingsDocumentView()
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        BrandPalette.applySoftTopScrollEdgeEffect(to: scroll)
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        root.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: BrandPalette.pageHorizontalMargin),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -BrandPalette.pageHorizontalMargin),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24)
        ])

        refresh()
    }

    private func sectionView(title: String, content: NSView) -> NSView {
        let heading = warm(InterfaceControls.label(title))
        heading.font = BrandTypography.sectionTitle
        let section = InterfaceControls.stack([heading, content], spacing: 16)
        heading.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        content.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        return CardSurfaceView(content: section)
    }

    private func startupSetup() -> NSView {
        loginButton.target = self
        loginButton.action = #selector(toggleLogin(_:))
        loginButton.setAccessibilityLabel("Open Little Limits when I log in")
        loginStatus.textColor = BrandPalette.secondaryLabel
        loginStatus.setContentHuggingPriority(.defaultLow, for: .horizontal)
        loginSettingsButton.target = self
        loginSettingsButton.action = #selector(openLoginItemsSettings(_:))
        loginSettingsButton.controlSize = .small
        loginSettingsButton.setAccessibilityLabel("Open Login Items in System Settings")
        loginSettingsButton.setContentHuggingPriority(.required, for: .horizontal)
        loginSettingsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        loginStatusRow.orientation = .horizontal
        loginStatusRow.alignment = .firstBaseline
        loginStatusRow.spacing = 8
        loginStatusRow.detachesHiddenViews = true
        loginStatusRow.addArrangedSubview(loginStatus)
        loginStatusRow.addArrangedSubview(loginSettingsButton)
        let startup = InterfaceControls.stack([loginButton, loginStatusRow], spacing: 6)
        startup.detachesHiddenViews = true
        loginStatusRow.widthAnchor.constraint(lessThanOrEqualTo: startup.widthAnchor).isActive = true
        return startup
    }

    private func menuBarSetup() -> NSView {
        menuBarModeButton.addItems(withTitles: [
            "Tightest limit for each service",
            "Account to use first",
            "Accounts I choose"
        ])
        menuBarModeButton.target = self
        menuBarModeButton.action = #selector(changeMenuBarMode(_:))
        menuBarModeButton.setAccessibilityLabel("What the menu bar shows")

        menuBarAccountsStack.edgeInsets = NSEdgeInsets(top: 2, left: 2, bottom: 2, right: 0)
        menuBarEmptyNote.textColor = BrandPalette.secondaryLabel

        menuBarColorsButton.target = self
        menuBarColorsButton.action = #selector(toggleMenuBarColors(_:))
        menuBarColorsButton.setAccessibilityLabel("Color the numbers in the menu bar when room is getting low")

        let setup = InterfaceControls.stack([
            menuBarModeButton,
            menuBarAccountsStack,
            menuBarEmptyNote,
            menuBarColorsButton
        ], spacing: 8)
        setup.detachesHiddenViews = true
        menuBarAccountsStack.widthAnchor.constraint(equalTo: setup.widthAnchor).isActive = true
        menuBarEmptyNote.widthAnchor.constraint(equalTo: setup.widthAnchor).isActive = true
        return setup
    }

    private func refreshMenuBarState() {
        let isDemo = model.isDemo
        if model.menuBarAccountIDs != nil {
            selectedAccountsModeWhenEmpty = false
            menuBarModeButton.selectItem(at: 2)
        } else if selectedAccountsModeWhenEmpty, model.profiles.isEmpty {
            menuBarModeButton.selectItem(at: 2)
        } else if model.menuBarShowsUseFirst {
            selectedAccountsModeWhenEmpty = false
            menuBarModeButton.selectItem(at: 1)
        } else {
            selectedAccountsModeWhenEmpty = false
            menuBarModeButton.selectItem(at: 0)
        }
        menuBarModeButton.isEnabled = !isDemo

        let showCheckboxes = model.menuBarAccountIDs != nil && !model.profiles.isEmpty
        if showCheckboxes {
            let names = InterfaceFormatting.accountNames(model.profiles)
            let entries = model.profiles.map { profile in
                (id: profile.id, title: names[profile.id] ?? InterfaceFormatting.accountIdentity(profile))
            }
            let sameEntries = entries.count == renderedMenuBarAccounts.count
                && zip(entries, renderedMenuBarAccounts).allSatisfy { $0.id == $1.id && $0.title == $1.title }
            if !sameEntries {
                menuBarAccountsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
                menuBarAccountIDsByButton = [:]
                menuBarAccountButtons = []
                for entry in entries {
                    let checkbox = NSButton(checkboxWithTitle: entry.title, target: self,
                                            action: #selector(toggleMenuBarAccount(_:)))
                    checkbox.setAccessibilityLabel("Show \(entry.title) in menu bar")
                    menuBarAccountsStack.addArrangedSubview(checkbox)
                    menuBarAccountIDsByButton[ObjectIdentifier(checkbox)] = entry.id
                    menuBarAccountButtons.append((entry.id, checkbox))
                }
                renderedMenuBarAccounts = entries
            }
            for item in menuBarAccountButtons {
                item.button.state = model.showsInMenuBar(item.id) ? .on : .off
                item.button.isEnabled = !isDemo
            }
        }
        menuBarAccountsStack.isHidden = !showCheckboxes
        menuBarEmptyNote.isHidden = !(selectedAccountsModeWhenEmpty && model.profiles.isEmpty)

        menuBarColorsButton.state = model.menuBarColorsLowNumbers ? .on : .off
        menuBarColorsButton.isEnabled = !isDemo
    }

    @objc private func changeMenuBarMode(_ sender: NSPopUpButton) {
        guard !model.isDemo else { return }
        switch sender.indexOfSelectedItem {
        case 0:
            selectedAccountsModeWhenEmpty = false
            model.showLowestPerProviderInMenuBar()
        case 1:
            selectedAccountsModeWhenEmpty = false
            model.showUseFirstPerProviderInMenuBar()
        case 2:
            if model.menuBarAccountIDs == nil {
                if model.profiles.isEmpty {
                    selectedAccountsModeWhenEmpty = true
                } else {
                    selectedAccountsModeWhenEmpty = false
                    for profile in model.profiles {
                        model.setShowsInMenuBar(true, for: profile.id)
                    }
                }
            }
        default:
            break
        }
        refreshMenuBarState()
    }

    @objc private func toggleMenuBarAccount(_ sender: NSButton) {
        guard !model.isDemo, let id = menuBarAccountIDsByButton[ObjectIdentifier(sender)] else { return }
        model.setShowsInMenuBar(sender.state == .on, for: id)
        refreshMenuBarState()
    }

    @objc private func toggleMenuBarColors(_ sender: NSButton) {
        guard !model.isDemo else { return }
        model.setMenuBarColorsLowNumbers(sender.state == .on)
        refreshMenuBarState()
    }

    private func digestSetup() -> NSView {
        morningDigest.onPermissionChange = { [weak self] in self?.refreshDigestState() }
        digestButton.target = self
        digestButton.action = #selector(changeDigest(_:))
        weekdaysButton.target = self
        weekdaysButton.action = #selector(changeDigest(_:))
        digestTime.datePickerStyle = .textFieldAndStepper
        digestTime.datePickerElements = .hourMinute
        digestTime.target = self
        digestTime.action = #selector(changeDigest(_:))
        digestTime.setAccessibilityLabel("Morning digest time")
        let first = NSStackView(views: [digestButton, digestTime])
        first.orientation = .horizontal
        first.alignment = .firstBaseline
        first.spacing = 6
        digestStatus.textColor = BrandPalette.secondaryLabel
        digestStatus.setContentHuggingPriority(.defaultLow, for: .horizontal)
        digestSettingsButton.target = self
        digestSettingsButton.action = #selector(openNotificationSettings(_:))
        digestSettingsButton.controlSize = .small
        digestSettingsButton.setAccessibilityLabel("Open Notifications Settings")
        digestSettingsButton.setContentHuggingPriority(.required, for: .horizontal)
        digestSettingsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        digestStatusRow.orientation = .horizontal
        digestStatusRow.alignment = .firstBaseline
        digestStatusRow.spacing = 8
        digestStatusRow.detachesHiddenViews = true
        digestStatusRow.addArrangedSubview(digestStatus)
        digestStatusRow.addArrangedSubview(digestSettingsButton)
        let setup = InterfaceControls.stack([first, weekdaysButton, digestStatusRow], spacing: 6)
        setup.detachesHiddenViews = true
        digestStatusRow.widthAnchor.constraint(lessThanOrEqualTo: setup.widthAnchor).isActive = true
        return setup
    }

    private func alertSetup() -> NSView {
        for threshold in QuotaAlerts.thresholds { nudgeThreshold.addItem(withTitle: "\(threshold)%") }
        nudgeButton.target = self
        nudgeButton.action = #selector(changeAlerts(_:))
        nudgeButton.setAccessibilityLabel("Remind me when part of a week would go to waste")
        nudgeThreshold.target = self
        nudgeThreshold.action = #selector(changeAlerts(_:))
        nudgeThreshold.setAccessibilityLabel("Share of the week that would go to waste")
        runDryButton.target = self
        runDryButton.action = #selector(changeAlerts(_:))
        let nudgeSuffix = warm(InterfaceControls.label("of a week would go to waste", size: 13))
        if model.isDemo { nudgeSuffix.textColor = .disabledControlTextColor }
        let first = NSStackView(views: [nudgeButton, nudgeThreshold, nudgeSuffix])
        first.orientation = .horizontal
        first.alignment = .firstBaseline
        first.spacing = 6
        let hour = { (value: Int) in
            Calendar.current.date(bySettingHour: value, minute: 0, second: 0, of: Date())?.formatted(date: .omitted, time: .shortened) ?? "\(value):00"
        }
        let note = warm(InterfaceControls.label(
            "No reminders from \(hour(QuotaAlerts.quietStartHour)) to \(hour(QuotaAlerts.quietEndHour))."), secondary: true)
        let setup = InterfaceControls.stack([first, runDryButton, note], spacing: 6)
        note.widthAnchor.constraint(equalTo: setup.widthAnchor).isActive = true
        return setup
    }

    private func refreshAlertState() {
        let isDemo = model.isDemo
        let threshold = quotaAlerts.preferences.nudgeThreshold
        nudgeThreshold.selectItem(at: QuotaAlerts.thresholds.firstIndex(of: threshold ?? 25) ?? 0)
        nudgeButton.state = threshold != nil ? .on : .off
        nudgeButton.isEnabled = !isDemo
        nudgeThreshold.isEnabled = !isDemo && threshold != nil
        runDryButton.state = quotaAlerts.preferences.warnsRunDry ? .on : .off
        runDryButton.isEnabled = !isDemo
    }

    @objc private func changeAlerts(_ sender: Any) {
        guard !model.isDemo else { return }
        var preferences = quotaAlerts.preferences
        let index = nudgeThreshold.indexOfSelectedItem
        preferences.nudgeThreshold = nudgeButton.state == .on && QuotaAlerts.thresholds.indices.contains(index)
            ? QuotaAlerts.thresholds[index] : nil
        nudgeThreshold.isEnabled = nudgeButton.state == .on
        preferences.warnsRunDry = runDryButton.state == .on
        quotaAlerts.update(preferences)
    }

    private func backlogSetup() -> NSView {
        addBurnButton.target = self
        addBurnButton.action = #selector(addBurnItem(_:))
        let note = warm(InterfaceControls.label("Jot down things to do with spare room. A reminder offers you the first one."), secondary: true)
        burnSetup.addArrangedSubview(addBurnButton)
        burnSetup.addArrangedSubview(note)
        note.widthAnchor.constraint(equalTo: burnSetup.widthAnchor).isActive = true
        return burnSetup
    }

    private var backlogProviders: [Provider] {
        if model.allowsGoogleAccounts || quotaAlerts.preferences.burnList.contains(where: { $0.provider == .google }) {
            return Provider.allCases
        }
        return [.claude, .codex]
    }

    private func rebuildBurnRows(force: Bool = false) {
        let items = quotaAlerts.preferences.burnList
        let choices = backlogProviders
        let isDemo = model.isDemo
        addBurnButton.isEnabled = !isDemo
        if !force, let rendered = renderedBurnSnapshot,
           rendered.items == items, rendered.providers == choices, rendered.isDemo == isDemo {
            return
        }
        renderedBurnSnapshot = (items, choices, isDemo)
        burnRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        burnFields = []
        burnProviders = []
        let anyTitle = choices.count > 2 ? "Any" : "Either"
        for (index, item) in items.enumerated() {
            let field = NSTextField(string: item.text)
            field.placeholderString = "Write tests for the history store"
            field.target = self
            field.action = #selector(changeBurnList(_:))
            (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
            field.isEnabled = !isDemo
            field.setAccessibilityLabel("Task \(index + 1)")
            let provider = NSPopUpButton(frame: .zero, pullsDown: false)
            provider.addItems(withTitles: [anyTitle] + choices.map(InterfaceFormatting.provider))
            provider.selectItem(at: item.provider.flatMap { choices.firstIndex(of: $0).map { $0 + 1 } } ?? 0)
            provider.target = self
            provider.action = #selector(changeBurnList(_:))
            provider.isEnabled = !isDemo
            provider.setAccessibilityLabel("Provider for task \(index + 1)")
            let moveUp = makeReorderButton(symbolName: "chevron.up", accessibilityLabel: "Move task up",
                                           tag: index, action: #selector(moveBurnItemUp(_:)),
                                           isEnabled: !isDemo && index > 0)
            let moveDown = makeReorderButton(symbolName: "chevron.down", accessibilityLabel: "Move task down",
                                             tag: index, action: #selector(moveBurnItemDown(_:)),
                                             isEnabled: !isDemo && index < items.count - 1)
            let remove = NSButton(title: "Remove", target: self, action: #selector(removeBurnItem(_:)))
            remove.tag = index
            remove.isEnabled = !isDemo
            remove.setAccessibilityLabel("Remove task \(index + 1)")
            let row = NSStackView(views: [field, provider, moveUp, moveDown, remove])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            burnRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: burnRows.widthAnchor).isActive = true
            burnFields.append(field)
            burnProviders.append(provider)
        }
        if burnFields.isEmpty, burnRows.superview != nil {
            burnSetup.removeView(burnRows)
        } else if !burnFields.isEmpty, burnRows.superview == nil {
            burnSetup.insertArrangedSubview(burnRows, at: 0)
            burnRows.widthAnchor.constraint(equalTo: burnSetup.widthAnchor).isActive = true
        }
    }

    private func makeReorderButton(symbolName: String, accessibilityLabel: String, tag: Int,
                                   action: Selector, isEnabled: Bool) -> NSButton {
        let button = NSButton(frame: .zero)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)
        button.imagePosition = .imageOnly
        button.target = self
        button.action = action
        button.tag = tag
        button.isEnabled = isEnabled
        button.toolTip = accessibilityLabel
        button.setAccessibilityLabel(accessibilityLabel)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    private func currentBurnList() -> [BurnItem] {
        let choices = backlogProviders
        return zip(burnFields, burnProviders).map { field, provider in
            let choiceIndex = provider.indexOfSelectedItem - 1
            return BurnItem(text: field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                            provider: choices.indices.contains(choiceIndex) ? choices[choiceIndex] : nil)
        }
    }

    @objc private func changeBurnList(_ sender: Any) {
        guard !model.isDemo else { return }
        var preferences = quotaAlerts.preferences
        preferences.burnList = currentBurnList().filter { !$0.text.isEmpty }
        quotaAlerts.update(preferences)
        renderedBurnSnapshot = (preferences.burnList, backlogProviders, model.isDemo)
    }

    @objc private func addBurnItem(_ sender: NSButton) {
        guard !model.isDemo else { return }
        if let blank = burnFields.first(where: { $0.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            view.window?.makeFirstResponder(blank)
            return
        }
        var preferences = quotaAlerts.preferences
        preferences.burnList = currentBurnList().filter { !$0.text.isEmpty } + [BurnItem(text: "", provider: nil)]
        quotaAlerts.update(preferences)
        rebuildBurnRows(force: true)
        view.window?.makeFirstResponder(burnFields.last)
    }

    @objc private func moveBurnItemUp(_ sender: NSButton) {
        moveBurnItem(at: sender.tag, by: -1)
    }

    @objc private func moveBurnItemDown(_ sender: NSButton) {
        moveBurnItem(at: sender.tag, by: 1)
    }

    private func moveBurnItem(at index: Int, by offset: Int) {
        guard !model.isDemo else { return }
        var list = currentBurnList()
        let destination = index + offset
        guard list.indices.contains(index), list.indices.contains(destination) else { return }
        list.swapAt(index, destination)
        var preferences = quotaAlerts.preferences
        preferences.burnList = list.filter { !$0.text.isEmpty }
        quotaAlerts.update(preferences)
        rebuildBurnRows(force: true)
        if burnFields.indices.contains(destination) {
            view.window?.makeFirstResponder(burnFields[destination])
        }
    }

    @objc private func removeBurnItem(_ sender: NSButton) {
        guard !model.isDemo else { return }
        var list = currentBurnList()
        guard list.indices.contains(sender.tag) else { return }
        list.remove(at: sender.tag)
        var preferences = quotaAlerts.preferences
        preferences.burnList = list.filter { !$0.text.isEmpty }
        quotaAlerts.update(preferences)
        rebuildBurnRows(force: true)
    }

    private func refreshDigestState() {
        let isDemo = model.isDemo
        let preferences = morningDigest.preferences
        digestButton.state = preferences.isEnabled ? .on : .off
        digestButton.isEnabled = !isDemo
        weekdaysButton.state = preferences.weekdaysOnly ? .on : .off
        weekdaysButton.isEnabled = !isDemo && preferences.isEnabled
        digestTime.isEnabled = !isDemo && preferences.isEnabled
        let calendar = Calendar.current
        digestTime.dateValue = preferences.time(on: Date(), calendar: calendar) ?? Date()
        let denied = !isDemo && preferences.isEnabled && morningDigest.permission == .denied
        digestStatus.stringValue = denied ? "Notifications are off for Little Limits." : ""
        digestSettingsButton.isEnabled = denied
        digestStatusRow.isHidden = !denied
    }

    @objc private func changeDigest(_ sender: Any) {
        guard !model.isDemo else { return }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: digestTime.dateValue)
        morningDigest.update(MorningDigest.Preferences(isEnabled: digestButton.state == .on,
                                                       minutesAfterMidnight: (parts.hour ?? 8) * 60 + (parts.minute ?? 0),
                                                       weekdaysOnly: weekdaysButton.state == .on))
        refreshDigestState()
    }

    @objc private func openNotificationSettings(_ sender: Any) {
        guard !model.isDemo,
              let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    private func settingsForm(_ rows: [(title: String, content: NSView, alignment: NSGridCell.Placement)]) -> NSGridView {
        let form = NSGridView(views: rows.map { row in
            let title = NSTextField(labelWithString: row.title)
            title.font = .systemFont(ofSize: 13)
            title.textColor = BrandPalette.label
            return [title, row.content]
        })
        form.columnSpacing = 12
        form.rowSpacing = 20
        form.column(at: 0).width = Self.labelColumnWidth
        form.column(at: 0).xPlacement = .leading
        form.column(at: 1).xPlacement = .fill
        form.rowAlignment = .firstBaseline
        for row in rows where row.alignment != .fill {
            form.cell(for: row.content)?.xPlacement = row.alignment
        }
        return form
    }

    private func googleSetup() -> NSView {
        googleButton.target = self
        googleButton.action = #selector(toggleGoogleSupport(_:))
        googleButton.setAccessibilityLabel("Include Antigravity (Google)")
        let note = warm(InterfaceControls.label(
            "Shows Antigravity next to Claude and Codex, and on the Models page. Uses your Antigravity sign-in and local transcripts on this Mac."),
            secondary: true)
        let setup = InterfaceControls.stack([googleButton, note], spacing: 6)
        note.widthAnchor.constraint(equalTo: setup.widthAnchor).isActive = true
        return setup
    }

    private func refreshGoogleState() {
        googleButton.state = model.googleSupportEnabled ? .on : .off
        googleButton.isEnabled = !model.isDemo
    }

    @objc private func toggleGoogleSupport(_ sender: NSButton) {
        guard !model.isDemo else { return }
        model.setGoogleSupportEnabled(sender.state == .on)
        rebuildBurnRows(force: true)
    }

    private func assistantSetup() -> NSView {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/little-limits").path
        let quoted = "'" + helper.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let rows = [
            copyableCommand(title: "Claude Code", text: "claude mcp add --scope user little-limits -- \(quoted) mcp",
                            buttonTitle: "Copy Command", accessibilityName: "Claude Code install command"),
            copyableCommand(title: "Codex", text: "codex mcp add little-limits -- \(quoted) mcp",
                            buttonTitle: "Copy Command", accessibilityName: "Codex install command"),
            copyableCommand(title: "Antigravity", text: "agy mcp add little-limits -- \(quoted) mcp",
                            buttonTitle: "Copy Command", accessibilityName: "Antigravity install command"),
            copyableCommand(title: "Claude Desktop", text: Self.claudeDesktopConfiguration(helper: helper),
                            buttonTitle: "Copy Settings", accessibilityName: "Claude Desktop configuration",
                            help: "Paste into claude_desktop_config.json"),
            copyableCommand(title: "Terminal", text: "\(quoted) status",
                            buttonTitle: "Copy Command", accessibilityName: "Terminal status command")
        ]
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 12
        grid.rowSpacing = 8
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .leading
        grid.column(at: 1).xPlacement = .fill
        grid.column(at: 2).xPlacement = .trailing
        let note = warm(InterfaceControls.label("Copy the line for the assistant you use, paste it in Terminal, and press Return. For Claude Desktop, paste the settings into claude_desktop_config.json."), secondary: true)
        let setup = InterfaceControls.stack([grid, note], spacing: 14)
        for view in [grid, note] { view.widthAnchor.constraint(equalTo: setup.widthAnchor).isActive = true }
        return setup
    }

    private func copyableCommand(title: String, text: String, buttonTitle: String, accessibilityName: String,
                                 help: String? = nil) -> [NSView] {
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13)
        name.textColor = BrandPalette.label
        name.setContentHuggingPriority(.required, for: .horizontal)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        let command = NSTextField(labelWithString: text)
        command.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        command.textColor = BrandPalette.secondaryLabel
        command.lineBreakMode = .byTruncatingMiddle
        command.maximumNumberOfLines = 1
        command.toolTip = help.map { "\($0)\n\n\(text)" } ?? text
        command.setContentHuggingPriority(.defaultLow, for: .horizontal)
        command.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        command.setAccessibilityLabel(accessibilityName)
        let copy = NSButton(title: buttonTitle, target: self, action: #selector(copyCommand(_:)))
        copy.toolTip = command.toolTip
        copy.setAccessibilityLabel("Copy \(accessibilityName)")
        copy.setContentHuggingPriority(.required, for: .horizontal)
        copy.setContentCompressionResistancePriority(.required, for: .horizontal)
        copySources[copy] = (text, buttonTitle)
        return [name, command, copy]
    }

    private static func claudeDesktopConfiguration(helper: String) -> String {
        struct Server: Encodable { let command: String; let args: [String] }
        struct Configuration: Encodable { let mcpServers: [String: Server] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let configuration = Configuration(mcpServers: ["little-limits": Server(command: helper, args: ["mcp"])])
        guard let data = try? encoder.encode(configuration) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    @objc private func copyCommand(_ sender: NSButton) {
        guard let text = copySources[sender]?.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        for (button, source) in copySources { button.title = button === sender ? "Copied" : source.title }
    }

    private func resetCopyButtonTitles() {
        for (button, source) in copySources {
            button.title = source.title
        }
    }

    private func warm(_ field: NSTextField, secondary: Bool = false) -> NSTextField {
        field.textColor = secondary ? BrandPalette.secondaryLabel : BrandPalette.label
        return field
    }

    private func configureIconButton() -> NSPopUpButton {
        for choice in AppIconChoice.allCases {
            iconButton.addItem(withTitle: choice.title)
            guard let item = iconButton.lastItem else { continue }
            item.representedObject = choice.rawValue
            if let image = choice.image(in: .main)?.copy() as? NSImage {
                image.size = NSSize(width: 16, height: 16)
                item.image = image
            }
        }
        iconButton.selectItem(at: AppIconChoice.allCases.firstIndex(of: AppIconChoice(defaults: .standard)) ?? 0)
        iconButton.target = self
        iconButton.action = #selector(chooseIcon(_:))
        iconButton.setAccessibilityLabel("App icon")
        return iconButton
    }

    func refresh() {
        _ = view
        demoBanner.isHidden = !model.isDemo
        refreshLoginState()
        refreshMenuBarState()
        refreshDigestState()
        refreshAlertState()
        refreshGoogleState()
        rebuildBurnRows()
        resetCopyButtonTitles()
    }

    func focusInitialControl() {
        _ = view
        view.window?.makeFirstResponder(model.isDemo ? iconButton : loginButton)
    }

    private func refreshLoginState() {
        if model.isDemo {
            loginButton.state = .off
            loginButton.isEnabled = false
            loginStatus.stringValue = ""
            loginSettingsButton.isEnabled = false
            loginSettingsButton.isHidden = true
            loginStatusRow.isHidden = true
            return
        }
        loginButton.isEnabled = true
        let state = SMAppService.mainApp.status
        loginButton.state = state == .enabled || state == .requiresApproval ? .on : .off
        switch state {
        case .requiresApproval:
            loginStatus.stringValue = "macOS needs your approval in Login Items."
            loginSettingsButton.isHidden = false
            loginSettingsButton.isEnabled = true
        case .enabled, .notFound, .notRegistered:
            loginStatus.stringValue = ""
            loginSettingsButton.isHidden = true
            loginSettingsButton.isEnabled = false
        @unknown default:
            loginStatus.stringValue = "macOS did not say if this is on."
            loginSettingsButton.isHidden = true
            loginSettingsButton.isEnabled = false
        }
        loginStatusRow.isHidden = loginStatus.stringValue.isEmpty
    }

    @objc private func openLoginItemsSettings(_ sender: Any) {
        guard !model.isDemo else { return }
        SMAppService.openSystemSettingsLoginItems()
    }

    @objc private func chooseIcon(_ sender: NSPopUpButton) {
        guard let choice = (sender.selectedItem?.representedObject as? String).flatMap(AppIconChoice.init(rawValue:)) else { return }
        if storesIconChoice { UserDefaults.standard.set(choice.rawValue, forKey: AppIconChoice.defaultsKey) }
        choice.apply()
    }

    @objc private func toggleLogin(_ sender: NSButton) {
        guard !model.isDemo else { return }
        do {
            if sender.state == .on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could Not Change This Setting"
            alert.informativeText = error.localizedDescription
            if let window = view.window { alert.beginSheetModal(for: window) }
        }
        refreshLoginState()
    }
}

private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}
