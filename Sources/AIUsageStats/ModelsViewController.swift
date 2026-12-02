import AppKit
import Observation
import SwiftUI
import UsageHistory
import UsageHistoryStore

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
    private let model: ApplicationModel
    private let state = ModelsPageState()
    private var displayedReport: ModelMetricsReport?
    private var demoDatabase: HistoryDatabase?
    private var demoIncludesGoogle: Bool?
    private var observation: Task<Void, Never>?
    var onToolbarStateChange: (() -> Void)?

    init(model: ApplicationModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        seedFromCacheIfAvailable()
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let hostingView = NSHostingView(rootView: ModelsView(state: state))
        hostingView.sizingOptions = []
        view = hostingView
    }

    let toolbarItemIdentifiers: [NSToolbarItem.Identifier] = []
    func makeToolbarItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? { nil }

    var windowSubtitle: String {
        guard case let .loaded(report) = state.content, let range = report.dateRangeText else {
            return model.isDemo ? "Demo data" : ""
        }
        return model.isDemo ? "Demo data · \(range)" : range
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        seedFromCacheIfAvailable()
        guard observation == nil else { return }
        observation = Task { [weak self] in
            guard let self else { return }
            do {
                guard let database = try await database() else {
                    show(.unavailable(model.historyDatabaseError ?? "Model history is not available."))
                    return
                }
                for try await report in database.modelMetricsUpdates() {
                    if report == displayedReport { continue }
                    let display = await Task.detached(priority: .userInitiated) { ModelsDisplayReport(report) }.value
                    guard !Task.isCancelled else { return }
                    displayedReport = report
                    if !model.isDemo { model.recordCachedModelMetrics(report) }
                    show(.loaded(display))
                }
            } catch is CancellationError {
            } catch {
                show(.unavailable("Could not read model history: \(error.localizedDescription)"))
            }
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        observation?.cancel()
        observation = nil
    }

    private func seedFromCacheIfAvailable() {
        guard !model.isDemo, displayedReport == nil else { return }
        if let cached = model.cachedModelMetrics ?? (try? model.historyDatabase?.cachedModelMetrics()) {
            displayedReport = cached
            model.recordCachedModelMetrics(cached)
            show(.loaded(ModelsDisplayReport(cached)))
        }
    }

    private func show(_ content: ModelsPageState.Content) {
        guard state.content != content else { return }
        state.content = content
        onToolbarStateChange?()
    }

    private func database() async throws -> HistoryDatabase? {
        guard model.isDemo else { return model.historyDatabase }
        let includeGoogle = model.googleSupportEnabled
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
