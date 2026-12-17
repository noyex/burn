import Foundation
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

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
