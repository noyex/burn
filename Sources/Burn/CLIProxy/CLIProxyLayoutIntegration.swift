import Foundation

/// Read-only snapshot of the cached CLIProxyAPI controller state for layout widgets and catalog
/// metadata. Never triggers network calls, probes, or secret-store reads.
struct CLIProxyStatusSummary: Equatable, Sendable {
    let isConnected: Bool
    let activeCount: Int
    let totalCount: Int
    let coolingDownCount: Int
    let signInRequiredCount: Int
    let disabledCount: Int
    let otherCount: Int
    let endpointText: String?
    let versionText: String?
    let routingStrategy: String?
    let statusTitle: String
    let secondaryLine: String
    let catalogSubtitle: String
    let copyValue: String

    /// Fraction of shown accounts currently available (0...1), or nil when none exist or offline.
    var fraction: Double? {
        guard isConnected, totalCount > 0 else { return nil }
        return Double(activeCount) / Double(totalCount)
    }

    var detail: String? {
        if isConnected {
            return versionText ?? endpointText ?? "Connected"
        }
        return endpointText
    }

    func primaryValue(metric: String?) -> String {
        if isConnected {
            if metric == "accounts" {
                return totalCount > 0 ? "\(activeCount)/\(totalCount)" : "0"
            }
            if metric == "status" {
                return "Connected"
            }
            return totalCount > 0 ? "\(activeCount)/\(totalCount)" : "Connected"
        }
        return statusTitle
    }

    @MainActor
    init(proxy: CLIProxyController) {
        let shown = proxy.shownAccounts
        let active = shown.count { !$0.disabled && !$0.requiresSignIn && !$0.quotaBlocked && !$0.unavailable }
        let cooling = shown.count { !$0.disabled && !$0.requiresSignIn && $0.quotaBlocked }
        let signIn = shown.count { $0.requiresSignIn }
        let disabled = shown.count { $0.disabled }
        let other = proxy.otherAccountCount
        let endpoint = proxy.endpoint?.description
        let version = proxy.server?.version.map { "v\($0)" }
        let strategy: String? = switch proxy.routing?.strategy {
        case .roundRobin?: "Round robin"
        case .weightedRoundRobin?: "Weighted round robin"
        case .fillFirst?: "Fill first"
        case nil: nil
        }

        self.activeCount = active
        self.totalCount = shown.count
        self.coolingDownCount = cooling
        self.signInRequiredCount = signIn
        self.disabledCount = disabled
        self.otherCount = other
        self.endpointText = endpoint
        self.versionText = version
        self.routingStrategy = strategy

        switch proxy.phase {
        case .connected:
            self.isConnected = true
            self.statusTitle = "Connected"
            if shown.isEmpty {
                let extra = other > 0 ? "\(other) other \(other == 1 ? "provider" : "providers")" : "No accounts connected"
                self.secondaryLine = extra
                self.catalogSubtitle = "Connected · \(extra)"
                self.copyValue = "CLIProxyAPI connected · \(extra)"
            } else {
                var parts: [String] = ["\(active) active"]
                if cooling > 0 { parts.append("\(cooling) cooling down") }
                if signIn > 0 { parts.append("\(signIn) sign-in needed") }
                if disabled > 0 { parts.append("\(disabled) off") }
                if other > 0 { parts.append("+\(other) other") }
                let breakdown = parts.joined(separator: " · ")
                self.secondaryLine = breakdown
                self.catalogSubtitle = "Connected · \(shown.count) \(shown.count == 1 ? "account" : "accounts")"
                self.copyValue = "CLIProxyAPI connected · \(active) of \(shown.count) accounts active"
            }
        case .needsKey, .failed(.missingKey):
            self.isConnected = false
            self.statusTitle = "Key needed"
            self.secondaryLine = "Add management key in Settings"
            self.catalogSubtitle = "Management key required"
            self.copyValue = "CLIProxyAPI · management key needed"
        case .searching, .checking:
            self.isConnected = false
            self.statusTitle = "Checking…"
            self.secondaryLine = "Looking for local proxy"
            self.catalogSubtitle = "Checking local proxy"
            self.copyValue = "CLIProxyAPI · checking"
        case .failed(.unauthorized), .failed(.invalidKey):
            self.isConnected = false
            self.statusTitle = "Key rejected"
            self.secondaryLine = "Update management key in Settings"
            self.catalogSubtitle = "Management key rejected"
            self.copyValue = "CLIProxyAPI · key rejected"
        case .failed(.locked):
            self.isConnected = false
            self.statusTitle = "Locked"
            self.secondaryLine = "Management temporarily locked"
            self.catalogSubtitle = "Management locked"
            self.copyValue = "CLIProxyAPI · management locked"
        case .failed(.managementKeyNotSet), .failed(.managementUnavailable):
            self.isConnected = false
            self.statusTitle = "Management off"
            self.secondaryLine = "Enable v8 management in config"
            self.catalogSubtitle = "Management API disabled"
            self.copyValue = "CLIProxyAPI · management disabled"
        case .notFound, .failed(.notRunning), .idle:
            self.isConnected = false
            self.statusTitle = "Not running"
            self.secondaryLine = endpoint.map { "Last seen at \($0)" } ?? "Local proxy offline"
            self.catalogSubtitle = "Not running"
            self.copyValue = "CLIProxyAPI · not running"
        case .failed(let error):
            self.isConnected = false
            self.statusTitle = "Unavailable"
            self.secondaryLine = error.localizedDescription
            self.catalogSubtitle = "Connection error"
            self.copyValue = "CLIProxyAPI · unavailable"
        }
    }
}

@MainActor
extension AppModel {
    static let cliProxySource = LayoutSourceRef(domain: .proxy, targetId: "local")

    /// Accepts both macOS (`local`) and Windows (`local-router`) canonical proxy targets for
    /// cross-platform layouts without inventing placeholder data for unknown targets.
    func layoutProxySummary(for source: LayoutSourceRef) -> CLIProxyStatusSummary? {
        guard source.domain == .proxy, source.targetId == "local" || source.targetId == "local-router" else {
            return nil
        }
        return CLIProxyStatusSummary(proxy: proxy)
    }

    /// Wired into `AppModel.extendLayoutCatalog` so the layout editor catalog exposes the real
    /// cached CLIProxyAPI status source alongside discovered proxy accounts.
    func appendCLIProxyCatalog(to catalog: inout LayoutWidgetCatalog) {
        let summary = CLIProxyStatusSummary(proxy: proxy)
        let source = Self.cliProxySource
        let option = LayoutSourceOption(
            source: source,
            title: "CLIProxyAPI",
            symbol: "network",
            subtitle: summary.catalogSubtitle,
            metrics: [
                LayoutMetricOption(id: "status", title: "Status"),
                LayoutMetricOption(id: "accounts", title: "Accounts"),
            ]
        )
        if !catalog.sources.contains(where: { $0.id == option.id }) {
            catalog.sources.append(option)
        }
        let item = LayoutCatalogItem(
            id: "proxy-local",
            categoryId: LayoutWidgetCatalog.accountsCategory.id,
            title: "CLIProxyAPI",
            subtitle: summary.catalogSubtitle,
            symbol: "network",
            kind: .proxyStatus,
            source: source,
            size: (6, 2),
            keywords: ["proxy", "cliproxy", "cliproxyapi", "router", "server", "status"]
        )
        if !catalog.items.contains(where: { $0.id == item.id }) {
            catalog.items.append(item)
        }
        if !catalog.categories.contains(where: { $0.id == LayoutWidgetCatalog.accountsCategory.id }) {
            let insertAt = max(0, catalog.categories.count - 1)
            catalog.categories.insert(LayoutWidgetCatalog.accountsCategory, at: insertAt)
        }
    }
}
