import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Burn

@MainActor
struct PanelLayoutIntegrationTests {
    private let work = PanelLayoutDemo.work
    private let personal = PanelLayoutDemo.personal

    @Test func accountTileIDsRoundTripThroughLayoutSources() throws {
        let ids: [AccountTileID] = [.account(work), .group("team"), .member(group: "team", account: work)]
        for id in ids {
            #expect(AccountTileID(layoutSource: id.layoutSource) == id)
        }
        #expect(AccountTileID.member(group: "team", account: work).layoutSource
            == LayoutSourceRef(domain: .account, targetId: work, qualifier: "team"))
        #expect(AccountTileID(layoutSource: LayoutSourceRef(domain: .provider, targetId: "claude")) == nil)
        // An account on its own and the same account inside a group are separate library entries.
        let keys = ids.map { LayoutSourceOption.key($0.layoutSource) }
        #expect(Set(keys).count == keys.count)
    }

    @Test func accountCardTakesAccountColorUnlessTheWidgetHasItsOwn() {
        let source = AccountTileID.account(work).layoutSource
        func context(_ surface: String?) -> LayoutWidgetContext {
            let widget = LayoutWidget(id: "w", kind: .accountCard, source: source, frame: LayoutFrame(x: 0, y: 0, w: 6, h: 2),
                                      themeRef: surface.map { LayoutThemeReference(surfaceToken: $0) })
            return LayoutWidgetContext(widget: widget, catalog: .standard(includesProxy: false), size: CGSize(width: 160, height: 112),
                                       columns: 6, rows: 2, isEditing: false)
        }
        #expect(context(nil).colored(.sky).style == .sky)
        #expect(context("accent").colored(.sky).style == .accent)
        #expect(context(nil).colored(nil).style == .neutral)
    }

    @Test func migrationSeedsAccountsAndKeepsPersonalDataOutOfWidgetIDs() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let model = sandbox.model
        model.loadLayout()
        let layout = try #require(model.layout)
        let path = sandbox.directory.appendingPathComponent("layout.json").path
        #expect(FileManager.default.fileExists(atPath: path))

        let screens = layout.profile.screens
        let roles = Set(screens.compactMap(\.builtInRole))
        #expect(roles.isSuperset(of: [.dashboard, .usage, .system, .shelf]))
        let dashboard = try #require(screens.first { $0.builtInRole == .dashboard })
        let group = try #require(dashboard.widgets.first { $0.source == AccountTileID.group("team").layoutSource })
        #expect(group.kind == .accountGroupSummary)
        #expect(!group.hidden)

        let widgets = screens.flatMap(\.widgets)
        #expect(Set(widgets.map(\.id)).count == widgets.count)
        for widget in widgets {
            for secret in [work, personal, "Work", "Personal", "Codex team"] {
                #expect(!widget.id.contains(secret))
            }
        }
    }

    @Test func catalogOffersAccountsGroupsAndMembers() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let catalog = sandbox.model.panelWidgetCatalog
        #expect(catalog.categories.contains { $0.id == LayoutWidgetCatalog.accountsCategory.id })
        let sources = Set(catalog.items.map(\.source))
        #expect(sources.contains(AccountTileID.account(work).layoutSource))
        #expect(sources.contains(AccountTileID.group("team").layoutSource))
        #expect(sources.contains(AccountTileID.member(group: "team", account: personal).layoutSource))
        #expect(Set(catalog.items.map(\.id)).count == catalog.items.count)
        #expect(catalog.sourceTitle(AccountTileID.account(work).layoutSource) == "Work")

        var extended = false
        sandbox.model.extendLayoutCatalog = { _ in extended = true }
        _ = sandbox.model.panelWidgetCatalog
        #expect(extended)
    }

    @Test func placementsSurviveRenamesRemovalsAndReloads() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let model = sandbox.model
        model.loadLayout()
        var layout = try #require(model.layout)
        let dashboard = try #require(layout.profile.screens.first { $0.builtInRole == .dashboard })
        layout.showScreen(dashboard.id)
        let groupWidget = try #require(dashboard.widgets.first { $0.kind == .accountGroupSummary })

        // Two instances of the same account, plus the same account as a group member.
        layout.beginEditing()
        let catalog = model.panelWidgetCatalog
        let solo = try #require(catalog.items.first { $0.source == AccountTileID.account(work).layoutSource })
        let member = try #require(catalog.items.first {
            $0.source == AccountTileID.member(group: "team", account: work).layoutSource
        })
        layout.add(solo)
        layout.add(solo)
        layout.add(member)
        layout.setHidden(true, [groupWidget.id])
        layout.endEditing()
        let placed = layout.screen.widgets
        #expect(placed.filter { $0.source == solo.source }.count == 2)

        // A rename changes the title, never the placement.
        var settings = model.settings.accountSettings
        settings.preferences[work]?.label = "Studio"
        model.settings.setAccountSettings(settings)
        let tile = try #require(model.layoutAccountTile(for: solo.source))
        guard case .account(let renamed) = tile.content else { throw Failure("expected an account") }
        #expect(renamed.name == "Studio")

        // Leaving the group makes the member placement read as offline instead of vanishing.
        settings.groups[0].accountIDs = [personal]
        model.settings.setAccountSettings(settings)
        let detached = try #require(model.layoutAccountTile(for: member.source))
        guard case .account(let offline) = detached.content else { throw Failure("expected an account") }
        #expect(offline.state == nil)

        // A deleted group has nothing to render, but its placement is kept.
        settings.groups = []
        model.settings.setAccountSettings(settings)
        #expect(model.layoutAccountTile(for: AccountTileID.group("team").layoutSource) == nil)

        model.reloadLayout()
        layout = try #require(model.layout)
        let reloaded = try #require(layout.profile.screens.first { $0.id == dashboard.id })
        #expect(reloaded.widgets.map(\.id) == placed.map(\.id))
        #expect(reloaded.widgets.first { $0.id == groupWidget.id }?.hidden == true)
    }

    @Test func widgetValuesComeFromLiveData() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let model = sandbox.model
        func widget(_ kind: LayoutWidgetKind, _ source: LayoutSourceRef, metric: String? = nil) -> LayoutWidget {
            LayoutWidget(id: "w-test", kind: kind, source: source, frame: LayoutFrame(x: 0, y: 0, w: 6, h: 2),
                         options: metric.map { [LayoutOptionKey.metric: .string($0)] })
        }
        #expect(model.layoutCopyValue(for: widget(.providerTile, LayoutSourceRef(domain: .provider, targetId: "claude"),
                                                  metric: "week")) == "81%")
        #expect(model.layoutCopyValue(for: widget(.accountGroupSummary, AccountTileID.group("team").layoutSource))
            == "1 of 2 accounts available")
        #expect(model.layoutCopyValue(for: widget(.spendSummary, LayoutSourceRef(domain: .spend, targetId: "summary"),
                                                  metric: "week")) == Format.money(96.75))
        #expect(model.layoutCopyValue(for: widget(.resourceMetric, LayoutSourceRef(domain: .system, targetId: "battery")))
            == "84%")
    }

    @Test func spendPeriodChangesTheWidgetAndSurvivesReload() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let app = sandbox.model
        app.loadLayout()
        let layout = try #require(app.layout)
        let usage = try #require(layout.profile.screens.first { $0.builtInRole == .usage })
        layout.showScreen(usage.id)
        let original = try #require(usage.widgets.first { $0.kind == .spendSummary })
        let classic = app.period
        layout.update(original.id) { $0.title = "Renamed" }
        layout.undo()
        #expect(app.spendPeriodBinding(for: original).wrappedValue == .today)
        #expect(layout.catalog.metrics(for: original.source).map(\.id) == Period.allCases.map(\.rawValue))
        for period in [Period.week, .month, .today, .all] {
            let current = try #require(layout.screen.widgets.first { $0.id == original.id })
            app.spendPeriodBinding(for: current).wrappedValue = period
            let updated = try #require(layout.screen.widgets.first { $0.id == original.id })
            #expect(app.layoutUsageSummary(for: updated)?.period == period)
            #expect(app.layoutCopyValue(for: updated) == app.layoutUsage[period].map { Format.money($0.cost) })
            #expect(app.period == classic)
        }
        #expect(!layout.canUndo)
        #expect(layout.canRedo)
        layout.redo()
        #expect(layout.screen.widgets.first { $0.id == original.id }?.metric == "all")
        layout.undo()
        #expect(layout.screen.widgets.first { $0.id == original.id }?.metric == "all")
        layout.flush()
        app.reloadLayout()
        let saved = try #require(app.layout?.profile.screens.flatMap(\.widgets).first { $0.id == original.id })
        #expect(app.layoutPeriod(for: saved) == .all)
    }

    @Test func classicPanelStaysUntilTheEditorOpens() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        #expect(sandbox.model.layout == nil)
        #expect(!FileManager.default.fileExists(atPath: sandbox.directory.appendingPathComponent("layout.json").path))
        sandbox.model.openLayoutEditor()
        #expect(sandbox.model.layout?.isEditing == true)
    }

    @Test func settingsShelfRetentionFollowsTheLayout() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let model = sandbox.model
        model.settings.shelfRetentionDays = 30
        model.loadLayout()
        #expect(model.shelfRetentionDays == 30)
        model.shelfRetentionDays = 1
        #expect(model.activeShelfSemantics?.retentionDays == 1)
        #expect(model.settings.shelfRetentionDays == 1)
    }

    @Test func classicPanelIsReversibleAcrossRelaunches() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let model = sandbox.model
        let settings = model.settings
        let classic = (settings.providerOrder, settings.panelLayout, settings.panelOrder, settings.cardSizes(for: [.claude, .cursor]))

        model.openLayoutEditor()
        let layout = try #require(model.layout)
        let hidden = try #require(layout.screen.widgets.first { !$0.hidden })
        layout.setHidden(true, [hidden.id])
        layout.endEditing()

        model.useClassicPanel()
        #expect(model.layout == nil)
        #expect(model.hasSavedLayout)
        #expect(settings.classicPanel)
        #expect(FileManager.default.fileExists(atPath: sandbox.directory.appendingPathComponent("layout.json").path))
        #expect(settings.providerOrder == classic.0 && settings.panelLayout == classic.1 && settings.panelOrder == classic.2)
        #expect(settings.cardSizes(for: [.claude, .cursor]) == classic.3)

        func relaunch() throws -> AppModel {
            let defaults = try #require(UserDefaults(suiteName: sandbox.suite))
            return AppModel(accounts: model.accounts, settings: Settings(defaults: defaults),
                            persistence: LayoutPersistence(directory: sandbox.directory),
                            fixtureUsage: PanelLayoutDemo.usage(now: .now),
                            shelfDirectory: sandbox.directory.appendingPathComponent("Shelf"))
        }
        let classicLaunch = try relaunch()
        #expect(classicLaunch.layout == nil)
        #expect(classicLaunch.hasSavedLayout)

        classicLaunch.useLayoutPanel()
        let reopened = try #require(classicLaunch.layout)
        #expect(reopened.profile.screens.flatMap(\.widgets).first { $0.id == hidden.id }?.hidden == true)

        let layoutLaunch = try relaunch()
        #expect(layoutLaunch.layout != nil)
        #expect(!layoutLaunch.settings.classicPanel)
    }

    @Test func demoShelfStaysInItsSandbox() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let shelf = sandbox.model.shelf
        #expect(shelf.directory.standardizedFileURL != ShelfStore.directory.standardizedFileURL)
        let root = sandbox.directory.resolvingSymlinksInPath().path
        #expect(shelf.directory.resolvingSymlinksInPath().path.hasPrefix(root))
        #expect(shelf.items.count == 4)
        #expect(shelf.items.allSatisfy { $0.url.resolvingSymlinksInPath().path.hasPrefix(root) })
    }

    @Test func classicPanelDropsLayoutSummariesBeforeFurtherImports() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let db = UsageDatabase(path: sandbox.directory.appendingPathComponent("usage.sqlite").path)
        let conn = try SQLiteConnection(path: db.path)
        try conn.exec(UsageStore.schema)
        let app = AppModel(accounts: sandbox.model.accounts, settings: sandbox.model.settings,
                           shelfDirectory: sandbox.directory.appendingPathComponent("Shelf"), usageDatabase: db)
        app.loadLayout(loadingUsage: false)
        await app.loadUsage()
        #expect(app.layoutUsage[.today]?.cost == 0)
        app.useClassicPanel()
        try conn.exec("""
            INSERT INTO usage (id, provider, model, ts_ms, ts, day, cost_usd, origin) VALUES
              ('a', 'claude', '', unixepoch() * 1000, '', '', 1, 'log'),
              ('b', 'codex', 'Unknown model', unixepoch() * 1000, '', '', 2, 'log')
            """)
        await app.loadUsage()
        #expect(app.layoutUsage.isEmpty)
        #expect(app.usage?.costByModel["Unknown model"] == 3)
        app.period = .today
        #expect(app.usage?.cost != 0)
    }

    @Test func groupDetailClosesWithClassicPanel() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()
        sandbox.model.layoutDetail = .group("everyone")
        sandbox.model.useClassicPanel()
        #expect(sandbox.model.layoutDetail == nil)
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}

/// Renders account groups in fixed layout cells to PNGs, to check that cut-off accounts stay reachable.
///
///     BURN_LAYOUT_SNAPSHOT_DIR=/tmp/shots swift test --filter PanelLayoutGroupSnapshots
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BURN_LAYOUT_SNAPSHOT_DIR"] != nil))
struct PanelLayoutGroupSnapshots {
    @Test(arguments: [ColorScheme.light, .dark])
    func groupsInSmallCells(scheme: ColorScheme) async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BURN_LAYOUT_SNAPSHOT_DIR"] ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (mode, height) in [("stacked", 260.0), ("separate", 300.0), ("compact", 150.0)] {
            var settings = sandbox.model.settings.accountSettings
            settings.groups[1].presentation = mode
            sandbox.model.settings.setAccountSettings(settings)
            let source = AccountTileID.group("everyone").layoutSource
            let tile = try #require(sandbox.model.layoutAccountTile(for: source))
            let widget = LayoutWidget(id: "w-snapshot", kind: .accountGroupSummary, source: source,
                                      frame: LayoutFrame(x: 0, y: 0, w: 12, h: 6))
            let context = LayoutWidgetContext(widget: widget, catalog: sandbox.model.panelWidgetCatalog,
                                              size: CGSize(width: 280, height: height), columns: 12, rows: 6, isEditing: false)
            let view = AccountTileView(tile: tile, layout: context)
                .frame(width: 280, height: height)
                .clipped()
                .padding(10)
                .background(Theme(scheme).base)
                .environment(\.colorScheme, scheme)
                .environment(\.showAccountGroup) { _ in }
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            let png = try #require(image.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("group-\(mode)-\(scheme == .dark ? "dark" : "light").png"))
        }
    }
}

/// Renders an account card next to a provider card in the sizes a layout gives them, to check
/// that both read the same way.
///
///     BURN_LAYOUT_SNAPSHOT_DIR=/tmp/shots swift test --filter PanelLayoutAccountCardSnapshots
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BURN_LAYOUT_SNAPSHOT_DIR"] != nil))
struct PanelLayoutAccountCardSnapshots {
    @Test(arguments: [ColorScheme.light, .dark])
    func accountCardsMatchProviderCards(scheme: ColorScheme) async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BURN_LAYOUT_SNAPSHOT_DIR"] ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let catalog = sandbox.model.panelWidgetCatalog
        let sources: [(LayoutWidgetKind, LayoutSourceRef)] = [
            (.providerCard, LayoutSourceRef(domain: .provider, targetId: ProviderID.codex.rawValue)),
            (.accountCard, AccountTileID.account(PanelLayoutDemo.work).layoutSource),
            (.accountCard, AccountTileID.account(PanelLayoutDemo.ci).layoutSource),
        ]
        let metrics = LayoutCanvasMetrics(width: 340, columns: 12, gap: 8)
        for (w, h) in [(12, 2), (6, 2), (6, 1), (4, 3), (12, 3)] {
            let frame = LayoutFrame(x: 0, y: 0, w: w, h: h)
            let size = metrics.rect(for: frame).size
            let cells = HStack(alignment: .top, spacing: 10) {
                ForEach(Array(sources.enumerated()), id: \.offset) { _, entry in
                    let widget = LayoutWidget(id: "w-\(entry.1.targetId)", kind: entry.0, source: entry.1, frame: frame)
                    let context = LayoutWidgetContext(widget: widget, catalog: catalog, size: size, columns: w,
                                                      rows: h, isEditing: false)
                    PanelLayoutWidget(app: sandbox.model, context: context).frame(width: size.width, height: size.height)
                }
            }
            let view = cells
                .padding(10)
                .background(Theme(scheme).base)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            let png = try #require(image.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("account-card-\(w)x\(h)-\(scheme == .dark ? "dark" : "light").png"))
        }
    }
}
