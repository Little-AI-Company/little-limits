import AppKit
import Observation
import SwiftUI
import UsageCore
import UsageHistory
import UsageHistoryStore

enum ModelsTimeRange: Int, CaseIterable, Sendable, Equatable {
    case sevenDays
    case thirtyDays
    case ninetyDays
    case allTime

    var title: String {
        switch self {
        case .sevenDays: "7 Days"
        case .thirtyDays: "30 Days"
        case .ninetyDays: "90 Days"
        case .allTime: "All Time"
        }
    }

    var shortPeriodLabel: String? {
        switch self {
        case .sevenDays: "7d"
        case .thirtyDays: "30d"
        case .ninetyDays: "90d"
        case .allTime: nil
        }
    }

    func since(now: Date) -> Date? {
        switch self {
        case .sevenDays: now.addingTimeInterval(-7 * 86_400)
        case .thirtyDays: now.addingTimeInterval(-30 * 86_400)
        case .ninetyDays: now.addingTimeInterval(-90 * 86_400)
        case .allTime: nil
        }
    }
}

@MainActor @Observable
final class ModelsPageState {
    enum Content: Equatable {
        case loading
        case unavailable(String)
        case loaded(ModelsDisplayReport)
    }

    var content = Content.loading
}

@MainActor
final class ModelsViewController: NSViewController, WindowToolbarContributor {
    private static let providerFilterItem = NSToolbarItem.Identifier("ModelsProviderFilter")
    private static let timeRangeItem = NSToolbarItem.Identifier("ModelsTimeRange")

    private let model: ApplicationModel
    private let state = ModelsPageState()
    private var selectedRange: ModelsTimeRange = .thirtyDays
    private var userSelectedRange = false
    private var selectedProvider: HistoryProvider?
    private var providerChoices: [HistoryProvider?] = [nil, .claude, .codex]
    private var demoDatabase: HistoryDatabase?
    private var demoIncludesGoogle: Bool?
    private var observation: Task<Void, Never>?
    private weak var providerPopUp: NSPopUpButton?
    private weak var rangePopUp: NSPopUpButton?
    var onToolbarStateChange: (() -> Void)?

    init(model: ApplicationModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        syncProviderChoices()
        seedFromCacheIfAvailable()
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let hostingView = NSHostingView(rootView: ModelsView(state: state))
        hostingView.sizingOptions = []
        view = hostingView
    }

    let toolbarItemIdentifiers: [NSToolbarItem.Identifier] = [
        .flexibleSpace,
        ModelsViewController.providerFilterItem,
        ModelsViewController.timeRangeItem
    ]

    func makeToolbarItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        switch identifier {
        case Self.providerFilterItem:
            let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
            popUp.target = self
            popUp.action = #selector(chooseProvider(_:))
            popUp.setAccessibilityLabel("Filter models by provider")
            popUp.toolTip = "Filter model analytics by provider"
            providerPopUp = popUp
            rebuildProviderPopUp()
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Provider"
            item.paletteLabel = "Provider"
            item.view = popUp
            return item
        case Self.timeRangeItem:
            let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
            popUp.addItems(withTitles: ModelsTimeRange.allCases.map(\.title))
            popUp.selectItem(at: selectedRange.rawValue)
            popUp.target = self
            popUp.action = #selector(chooseTimeRange(_:))
            popUp.setAccessibilityLabel("Model history time range")
            popUp.toolTip = "Choose the time range for model metrics and activity trends"
            rangePopUp = popUp
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Time Range"
            item.paletteLabel = "Time Range"
            item.view = popUp
            return item
        default:
            return nil
        }
    }

    var windowSubtitle: String {
        guard case let .loaded(report) = state.content else {
            return model.isDemo ? "Demo data" : ""
        }
        let parts = [
            model.isDemo ? "Demo data" : nil,
            report.dateRangeText,
            report.responseCountText
        ].compactMap { $0 }
        return parts.joined(separator: " · ")
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        activate()
    }

    func activate() {
        syncProviderChoices()
        rebuildProviderPopUp()
        rangePopUp?.selectItem(at: selectedRange.rawValue)
        if observation == nil {
            startObservation()
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        observation?.cancel()
        observation = nil
    }

    @objc private func chooseProvider(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard providerChoices.indices.contains(index) else { return }
        let chosen = providerChoices[index]
        guard chosen != selectedProvider else { return }
        selectedProvider = chosen
        startObservation()
    }

    @objc private func chooseTimeRange(_ sender: NSPopUpButton) {
        guard let range = ModelsTimeRange(rawValue: sender.indexOfSelectedItem) else { return }
        userSelectedRange = true
        guard range != selectedRange else { return }
        selectedRange = range
        startObservation()
    }

    private func syncProviderChoices() {
        var choices: [HistoryProvider?] = [nil, .claude, .codex]
        if model.allowsGoogleAccounts {
            choices.append(.google)
        }
        providerChoices = choices
        if let selectedProvider, !choices.contains(where: { $0 == selectedProvider }) {
            self.selectedProvider = nil
        }
    }

    private func rebuildProviderPopUp() {
        guard let popUp = providerPopUp else { return }
        popUp.removeAllItems()
        for choice in providerChoices {
            let title: String = switch choice {
            case nil: "All Providers"
            case .claude: "Claude"
            case .codex: "Codex"
            case .google: "Google"
            }
            popUp.addItem(withTitle: title)
        }
        let index = providerChoices.firstIndex(where: { $0 == selectedProvider }) ?? 0
        popUp.selectItem(at: index)
    }

    private func startObservation() {
        observation?.cancel()
        observation = nil
        let range = selectedRange
        let provider = selectedProvider
        observation = Task { [weak self] in
            guard let self else { return }
            do {
                guard let database = try await self.database() else {
                    self.show(.unavailable(self.model.historyDatabaseError ?? "Model history is not available."))
                    return
                }
                let initialNow = Date()
                let since = range.since(now: initialNow)
                if !self.userSelectedRange, range == .thirtyDays, let since {
                    let initialMetrics = try await database.modelMetrics(since: since)
                    guard !Task.isCancelled else { return }
                    if initialMetrics.isEmpty {
                        let allTime = try await database.modelMetrics(since: nil)
                        guard !Task.isCancelled else { return }
                        if !allTime.isEmpty {
                            self.selectedRange = .allTime
                            self.rangePopUp?.selectItem(at: ModelsTimeRange.allTime.rawValue)
                            self.startObservation()
                            return
                        }
                    }
                }

                var previousMetrics: ModelMetricsReport?
                for try await report in database.modelMetricsUpdates(since: since) {
                    guard !Task.isCancelled else { return }
                    if let previousMetrics, previousMetrics == report { continue }
                    previousMetrics = report
                    if !self.model.isDemo, since == nil {
                        self.model.recordCachedModelMetrics(report)
                    }

                    let now = Date()
                    let calendar = Calendar.current
                    let effectiveSince = range.since(now: now)
                    let trends = try await database.activityTrends(
                        since: effectiveSince,
                        now: now,
                        provider: provider?.rawValue,
                        calendar: calendar)
                    guard !Task.isCancelled else { return }

                    let visibleProviders = Array(Set(report.models.map(\.provider)))
                        .filter { provider == nil || $0 == provider }
                    var topProgramsByProvider: [HistoryProvider: [TopShellProgram]] = [:]
                    if let provider {
                        topProgramsByProvider[provider] = trends.topPrograms
                    } else if visibleProviders.count == 1, let single = visibleProviders.first {
                        topProgramsByProvider[single] = trends.topPrograms
                    } else {
                        for visibleProvider in visibleProviders {
                            let providerTrends = try await database.activityTrends(
                                since: effectiveSince,
                                now: now,
                                provider: visibleProvider.rawValue,
                                calendar: calendar)
                            guard !Task.isCancelled else { return }
                            topProgramsByProvider[visibleProvider] = providerTrends.topPrograms
                        }
                    }

                    let programsSnapshot = topProgramsByProvider
                    let display = await Task.detached(priority: .userInitiated) {
                        ModelsDisplayReport(
                            metrics: report,
                            trends: trends,
                            topProgramsByProvider: programsSnapshot,
                            range: range,
                            selectedProvider: provider,
                            calendar: calendar)
                    }.value
                    guard !Task.isCancelled else { return }
                    self.show(.loaded(display))
                }
            } catch is CancellationError {
            } catch {
                self.show(.unavailable("Could not read model history: \(error.localizedDescription)"))
            }
        }
    }

    private func seedFromCacheIfAvailable() {
        guard !model.isDemo, selectedRange == .allTime, selectedProvider == nil else { return }
        if let cached = model.cachedModelMetrics ?? (try? model.historyDatabase?.cachedModelMetrics()) {
            model.recordCachedModelMetrics(cached)
            show(.loaded(ModelsDisplayReport(
                metrics: cached,
                trends: nil,
                topProgramsByProvider: [:],
                range: .allTime,
                selectedProvider: nil,
                calendar: .current)))
        }
    }

    private func show(_ content: ModelsPageState.Content) {
        guard state.content != content else { return }
        state.content = content
        onToolbarStateChange?()
    }

    private func database() async throws -> HistoryDatabase? {
        guard model.isDemo else { return model.historyDatabase }
        let includeGoogle = model.allowsGoogleAccounts
        if let demoDatabase, demoIncludesGoogle == includeGoogle { return demoDatabase }
        let created = try await Task.detached(priority: .userInitiated) {
            try ModelsDemoHistory.makeDatabase(includeGoogle: includeGoogle)
        }.value
        demoDatabase = created
        demoIncludesGoogle = includeGoogle
        return created
    }
}

@MainActor
final class ModelsSidebarCellView: NSTableCellView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: "chart.bar.xaxis", accessibilityDescription: nil)
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = BrandPalette.label
        image.setAccessibilityElement(false)
        let label = NSTextField(labelWithString: "Models")
        label.textColor = BrandPalette.label
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        imageView = image
        textField = label
        let row = NSStackView(views: [image, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            image.heightAnchor.constraint(equalToConstant: 16)
        ])
        setAccessibilityLabel("Models")
        setAccessibilityHelp("Show how each Claude, Codex, and Google model behaves, from local logs.")
    }

    required init?(coder: NSCoder) { nil }
}
