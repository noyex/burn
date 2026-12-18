import Foundation
import SwiftUI
import Testing
@testable import Burn

@MainActor
struct DesktopIntegrationTests {
    /// Mutable fake CLIProxyAPI transport and secret store for full onboarding -> connected ->
    /// offline reopen integration tests without touching any live proxy or Keychain.
    private final class ScriptedProxyState: @unchecked Sendable {
        enum Mode { case offline, online }
        private let lock = NSLock()
        var mode: Mode = .offline
        var storedKey: String?
        var accounts: [[String: Any]] = []

        func withLock<T>(_ body: (ScriptedProxyState) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(self)
        }
    }

    private struct ScriptedSecrets: CLIProxySecretStore {
        let state: ScriptedProxyState
        func managementKey(for endpoint: CLIProxyEndpoint) throws -> String? { state.withLock { $0.storedKey } }
        func setManagementKey(_ key: String, for endpoint: CLIProxyEndpoint) throws { state.withLock { $0.storedKey = key } }
        func removeManagementKey(for endpoint: CLIProxyEndpoint) throws { state.withLock { $0.storedKey = nil } }
    }

    private struct ScriptedTransport: CLIProxyTransport {
        let state: ScriptedProxyState

        func send(_ request: CLIProxyHTTPRequest) async throws -> CLIProxyHTTPResponse {
            let snapshot: (ScriptedProxyState.Mode, String?, [[String: Any]]) = state.withLock {
                ($0.mode, $0.storedKey, $0.accounts)
            }
            guard snapshot.0 == .online else { throw CLIProxyError.notRunning }

            func ok(_ body: Any, _ headers: [String: String] = [:]) throws -> CLIProxyHTTPResponse {
                CLIProxyHTTPResponse(
                    status: 200,
                    headers: headers,
                    body: try JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed])
                )
            }

            switch (request.method, request.url.path) {
            case ("GET", "/healthz"):
                return try ok(["status": "ok"])
            case ("GET", "/"):
                return try ok(["message": "CLI Proxy API Server"])
            default:
                break
            }

            guard request.headers["Authorization"] == "Bearer valid-secret" else {
                return CLIProxyHTTPResponse(status: 401, headers: [:], body: Data(#"{"error":"unauthorized"}"#.utf8))
            }

            switch (request.method, request.url.path) {
            case ("GET", "/v8/management/server/server-id"):
                return try ok(["server-id": "test-srv"], ["x-cpa-version": "8.1.28"])
            case ("GET", "/v8/management/credentials"):
                return try ok(["files": snapshot.2])
            case ("GET", "/v8/management/config/routing"):
                return try ok(["strategy": "fill-first", "session-affinity": true, "session-affinity-ttl": "30m"], ["etag": "\"e1\""])
            case ("POST", "/v8/management/requests/api-call"):
                let json = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                let auth = json?["auth_index"] as? String
                let used = auth == "codex-side" ? 100.0 : 25.0
                let inner: [String: Any] = [
                    "rate_limit": [
                        "primary_window": [
                            "used_percent": used,
                            "limit_window_seconds": 18000,
                            "reset_at": Date.now.timeIntervalSince1970 + 7200,
                        ],
                        "secondary_window": [
                            "used_percent": 30.0,
                            "limit_window_seconds": 604_800,
                            "reset_at": Date.now.timeIntervalSince1970 + 300_000,
                        ],
                    ],
                ]
                let bodyText = String(decoding: try JSONSerialization.data(withJSONObject: inner), as: UTF8.self)
                return try ok(["status_code": 200, "body": bodyText])
            default:
                return try ok([String: Any]())
            }
        }
    }

    private struct FakeService: CLIProxyServiceControl {
        func detect() async -> CLIProxyInstall { .manual }
        func run(_ command: CLIProxyServiceCommand, on install: CLIProxyInstall) async throws {}
    }

    private func makeEnvironment(state: ScriptedProxyState, defaults: UserDefaults) -> CLIProxyEnvironment {
        let transport = ScriptedTransport(state: state)
        let secrets = ScriptedSecrets(state: state)
        return CLIProxyEnvironment(
            configHint: { nil },
            probe: { (try? await CLIProxyDiscovery.probe($0, transport: transport)) != nil },
            makeClient: { CLIProxyClient(endpoint: $0, transport: transport, secrets: secrets) },
            service: FakeService(),
            openURL: { _ in },
            openFile: { _ in },
            createConfig: { _, _ in },
            defaults: defaults
        )
    }

    @Test func cliproxyOnboardingTwoCodexGroupedTileExpansionAndOfflineReopen() async throws {
        let suite = "Burn.DesktopIntegration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("burn-desktop-integration-\(UUID().uuidString)", isDirectory: true)
        let shelf = directory.appendingPathComponent("Shelf", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        let state = ScriptedProxyState()
        state.withLock {
            $0.mode = .offline
            $0.storedKey = nil
            $0.accounts = [
                [
                    "name": "codex-work.json",
                    "auth_index": "codex-work",
                    "provider": "codex",
                    "email": "work@example.com",
                    "status": "active",
                    "id_token": ["plan_type": "pro"],
                ],
                [
                    "name": "codex-side.json",
                    "auth_index": "codex-side",
                    "provider": "codex",
                    "email": "side@example.com",
                    "status": "active",
                    "id_token": ["plan_type": "plus"],
                ],
            ]
        }

        func makeApp() -> AppModel {
            let proxy = CLIProxyController(environment: makeEnvironment(state: state, defaults: defaults))
            let store = AccountStore(sources: [proxy.accountSource()])
            return AppModel(
                accounts: store,
                settings: Settings(defaults: defaults),
                proxy: proxy,
                persistence: LayoutPersistence(directory: directory),
                fixtureUsage: PanelLayoutDemo.usage(now: .now),
                shelfDirectory: shelf
            )
        }

        // 1. Offline start: extendLayoutCatalog exposes the real proxy status source with honest offline state.
        let app = makeApp()
        await app.proxy.refresh()
        #expect(app.proxy.phase == .notFound)
        let offlineSummary = try #require(app.layoutProxySummary(for: AppModel.cliProxySource))
        #expect(!offlineSummary.isConnected)
        #expect(offlineSummary.statusTitle == "Not running")
        #expect(app.layoutProxySummary(for: LayoutSourceRef(domain: .proxy, targetId: "local-router"))?.statusTitle == "Not running")
        #expect(app.layoutProxySummary(for: LayoutSourceRef(domain: .proxy, targetId: "unknown")) == nil)

        let initialCatalog = app.panelWidgetCatalog
        let proxyItem = try #require(initialCatalog.items.first { $0.kind == .proxyStatus && $0.source == AppModel.cliProxySource })
        #expect(proxyItem.subtitle == "Not running")

        // 2. Proxy starts without a stored management key -> needsKey onboarding state.
        state.withLock { $0.mode = .online }
        await app.proxy.refresh()
        #expect(app.proxy.phase == .needsKey)
        #expect(app.layoutProxySummary(for: AppModel.cliProxySource)?.statusTitle == "Key needed")

        // 3. User stores valid management key -> connected and AppModel's onAccountsChanged hook
        // automatically populates both Codex accounts in AccountStore with their limits.
        await app.proxy.storeKey("valid-secret")
        #expect(app.proxy.phase == .connected)

        let codexWorkID = Account.id(sourceID: CLIProxyAccounts.sourceID, provider: .codex, key: "codex-work")
        let codexSideID = Account.id(sourceID: CLIProxyAccounts.sourceID, provider: .codex, key: "codex-side")
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline,
              app.accounts.snapshots[codexWorkID]?.state.limits == nil
              || app.accounts.snapshots[codexSideID]?.state.limits == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(app.accounts.snapshots[codexWorkID]?.state.limits != nil)
        #expect(app.accounts.snapshots[codexSideID]?.state.limits != nil)

        let connectedSummary = try #require(app.layoutProxySummary(for: AppModel.cliProxySource))
        #expect(connectedSummary.isConnected)
        #expect(connectedSummary.totalCount == 2)
        #expect(connectedSummary.activeCount == 2)
        #expect(connectedSummary.primaryValue(metric: nil) == "2/2")
        #expect(connectedSummary.detail == "v8.1.28")
        #expect(connectedSummary.routingStrategy == "Fill first")

        // 4. User puts both Codex accounts into one combined grouped tile and places it + proxy tile on the layout.
        var accountSettings = app.settings.accountSettings
        accountSettings.preferences[codexWorkID] = AccountPreferences(label: "Codex Work", color: "sky")
        accountSettings.preferences[codexSideID] = AccountPreferences(label: "Codex Side", color: "coral")
        accountSettings.groups = [
            AccountGroup(id: "codex-team", name: "Codex team", accountIDs: [codexWorkID, codexSideID],
                         presentation: AccountGroupMode.combined.rawValue, color: "lavender"),
        ]
        app.settings.setAccountSettings(accountSettings)

        app.loadLayout()
        let layout = try #require(app.layout)
        layout.catalog = app.panelWidgetCatalog
        layout.beginEditing()
        let liveProxyItem = try #require(layout.catalog.items.first { $0.kind == .proxyStatus })
        let groupSource = AccountTileID.group("codex-team").layoutSource
        let groupItem = try #require(layout.catalog.items.first { $0.source == groupSource })
        layout.add(liveProxyItem)
        if !layout.screen.widgets.contains(where: { $0.source == groupSource }) {
            layout.add(groupItem)
        }
        layout.endEditing()

        let placedGroupWidget = try #require(layout.profile.screens.flatMap(\.widgets).first { $0.source == groupSource })
        let placedProxyWidget = try #require(layout.profile.screens.flatMap(\.widgets).first { $0.kind == .proxyStatus })

        // Combined availability reflects 1 available (25% used) and 1 at limit (100% used).
        #expect(app.layoutCopyValue(for: placedGroupWidget) == "1 of 2 accounts available")
        #expect(app.layoutCopyValue(for: placedProxyWidget) == "CLIProxyAPI connected · 2 of 2 accounts active")

        // Expanding the grouped tile opens detail with both Codex accounts.
        app.layoutDetail = .group("codex-team")
        let expandedTile = try #require(app.layoutAccountTile(for: groupSource))
        guard case let .group(expandedGroup, expandedMembers) = expandedTile.content else {
            Issue.record("Expected grouped tile")
            return
        }
        #expect(expandedGroup.id == "codex-team")
        #expect(expandedMembers.map(\.name) == ["Codex Work", "Codex Side"])
        #expect(expandedMembers.allSatisfy { $0.state?.limits != nil })

        // 5. CLIProxyAPI stops and Burn reopens: placements stay, proxy reports Not running, both Codex accounts show Offline.
        state.withLock { $0.mode = .offline }
        let reopened = makeApp()
        await reopened.proxy.refresh()
        await reopened.accounts.refresh()

        #expect(reopened.proxy.phase == .notFound)
        let reopenedLayout = try #require(reopened.layout)
        let allReloadedWidgets = reopenedLayout.profile.screens.flatMap(\.widgets)
        #expect(allReloadedWidgets.contains { $0.id == placedGroupWidget.id && $0.source == groupSource })
        #expect(allReloadedWidgets.contains { $0.id == placedProxyWidget.id && $0.kind == .proxyStatus })

        let offlineTile = try #require(reopened.layoutAccountTile(for: groupSource))
        guard case let .group(_, offlineMembers) = offlineTile.content else {
            Issue.record("Expected grouped tile after reopen")
            return
        }
        #expect(offlineMembers.map(\.name) == ["Codex Work", "Codex Side"])
        #expect(offlineMembers.allSatisfy { $0.state == nil && $0.status == "Offline" })
        #expect(reopened.layoutCopyValue(for: placedGroupWidget) == "0 of 2 accounts available")
        #expect(reopened.layoutCopyValue(for: placedProxyWidget) == "CLIProxyAPI · not running")
    }

    @Test func macLayoutThemeScopesIndependentIDsProfileThemeAndPreviewScreen() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer {
            ThemeStore.shared.registerScopes([], from: "layout-test")
            sandbox.discard()
        }
        let model = sandbox.model
        model.loadLayout()
        let layout = try #require(model.layout)
        layout.catalog = model.panelWidgetCatalog

        // Default migrated profile leaves themeRef nil so Settings -> Theme stays authoritative.
        #expect(layout.profile.themeRef == nil)

        // Add a custom screen and duplicate a converted provider widget.
        layout.beginEditing()
        layout.addScreen(named: "Ops")
        let customScreen = try #require(layout.profile.screens.first { $0.name == "Ops" })
        let proxyItem = try #require(layout.catalog.items.first { $0.kind == .proxyStatus })
        layout.showScreen(customScreen.id)
        layout.add(proxyItem)

        let usageScreen = try #require(layout.profile.screens.first { $0.builtInRole == .usage })
        layout.showScreen(usageScreen.id)
        let originalClaude = try #require(usageScreen.widgets.first { $0.id == "w-usage-provider-claude" })
        layout.select(originalClaude.id)
        layout.duplicate()
        layout.endEditing()

        let updatedUsage = try #require(layout.profile.screens.first { $0.id == usageScreen.id })
        let claudeCopies = updatedUsage.widgets.filter { $0.source == originalClaude.source && $0.id != originalClaude.id }
        let duplicateClaude = try #require(claudeCopies.first)

        // Independent stable IDs: original keeps legacy fallback "claude", duplicate has none.
        #expect(originalClaude.themeInstanceFallback == ThemeWidgetInstanceID("claude"))
        #expect(duplicateClaude.themeInstanceFallback == nil)
        #expect(originalClaude.themeScope(on: updatedUsage).widgetInstance == ThemeWidgetInstanceID(originalClaude.id))
        #expect(duplicateClaude.themeScope(on: updatedUsage).widgetInstance == ThemeWidgetInstanceID(duplicateClaude.id))

        // Styling the duplicate's scope never leaks to the original, and legacy "claude" only styles original.
        let themeJSON = """
        {
          "name": "Scope check",
          "overrides": {
            "widget-instances": {
              "claude": { "light": { "coral": "#112233" } },
              "\(duplicateClaude.id)": { "light": { "coral": "#445566" } }
            }
          }
        }
        """
        let parsed = ResolvedTheme.parse(Data(themeJSON.utf8), name: "scope-check").theme
        let originalResolved = parsed.resolved(for: originalClaude.themeScope(on: updatedUsage))
        let duplicateResolved = parsed.resolved(for: duplicateClaude.themeScope(on: updatedUsage))
        #expect(originalResolved.color(.coral, dark: false) == RGBA(hex: 0x112233))
        #expect(duplicateResolved.color(.coral, dark: false) == RGBA(hex: 0x445566))

        // Real grid scopes register cleanly with ThemeStore.registerScopes, including provider-card,
        // spend, system, proxy, custom screen, and friendly duplicate labels.
        let scopes = layout.themeStudioScopes
        ThemeStore.shared.registerScopes(scopes, from: "layout-test")
        #expect(ThemeStore.shared.registeredScopes["layout-test"] == scopes)

        #expect(scopes.contains { $0.scope == .screen(ThemeScreenID(customScreen.id)) && $0.title == "Ops screen" })
        #expect(scopes.contains { $0.scope == .screen("screen-system") })
        #expect(scopes.contains { $0.scope == .screen("screen-shelf") })
        #expect(scopes.contains { $0.scope == .widgetType(.providerCard) && $0.title == "Provider cards" })
        #expect(scopes.contains { $0.scope == .widgetType(.spend) && $0.title == "Spend summary" })
        #expect(scopes.contains { $0.scope == .widgetType("system") })
        #expect(scopes.contains { $0.scope == .widgetType("proxy") })
        #expect(scopes.contains { $0.scope == .widgetInstance(ThemeWidgetInstanceID(duplicateClaude.id)) && $0.title.contains("#2") })

        // Theme Studio preview resolves exact edited screen across custom, System, Shelf, and widgets.
        let updatedCustom = try #require(layout.profile.screens.first { $0.id == customScreen.id })
        let proxyOnCustom = try #require(updatedCustom.widgets.first { $0.kind == .proxyStatus })
        #expect(layout.screen(for: .screen(ThemeScreenID(customScreen.id)))?.id == customScreen.id)
        #expect(layout.screen(for: .screen(.system))?.builtInRole == .system)
        #expect(layout.screen(for: .screen(.shelf))?.builtInRole == .shelf)
        #expect(layout.screen(for: .widgetInstance(ThemeWidgetInstanceID(proxyOnCustom.id)))?.id == customScreen.id)
        #expect(layout.screen(for: .widgetType("proxy"))?.id == customScreen.id)

        // Profile theme override persists and resolves cleanly.
        layout.setProfileTheme("default", for: layout.profile.id)
        #expect(layout.profile.themeRef?.themeId == "default")
        #expect(ThemeStore.shared.presentation(for: layout.profile.themeRef)?.look == .standard)
        layout.setProfileTheme(nil, for: layout.profile.id)
        #expect(layout.profile.themeRef == nil)
        #expect(ThemeStore.shared.presentation(for: layout.profile.themeRef) == nil)
    }
}
