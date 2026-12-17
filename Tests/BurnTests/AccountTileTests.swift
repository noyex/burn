import Foundation
import Testing
@testable import Burn

@MainActor
struct AccountTileTests {
    @Test func projectsOverlappingGroupsAndStandaloneAccountsFromOneInventory() async throws {
        let suite = "BurnTests.AccountTiles.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = Settings(defaults: defaults)
        let sourceID = "fixture"
        let work = Account.id(sourceID: sourceID, provider: .codex, key: "work")
        let personal = Account.id(sourceID: sourceID, provider: .codex, key: "personal")
        let standalone = Account.id(sourceID: sourceID, provider: .codex, key: "standalone")
        let offline = Account.id(sourceID: sourceID, provider: .codex, key: "offline")
        let store = AccountStore(sources: [
            AccountSource(id: sourceID) {
                ["work", "personal", "standalone"].map { key in
                    DiscoveredAccount(provider: .codex, key: key) { Self.limits() }
                }
            },
            AccountSource(id: Account.localSourceID(.claude)) {
                [DiscoveredAccount(provider: .claude, key: "default") { Self.limits(provider: .claude) }]
            },
        ])
        let model = AppModel(accounts: store, settings: settings)
        await store.refresh()

        var saved = AccountSettings()
        saved.preferences[work] = AccountPreferences(label: "Studio", cardWindow: "week", color: "sky", icon: "work")
        saved.preferences[offline] = AccountPreferences(label: "Away")
        saved.groups = [
            AccountGroup(id: "team", name: "Team", accountIDs: [work, offline, personal], presentation: "combined", color: "lavender"),
            AccountGroup(id: "work", name: "Work", accountIDs: [work], presentation: "compact", icon: "code", showsOnDashboard: false),
        ]
        settings.setAccountSettings(saved)
        #expect(Settings(defaults: defaults).accountSettings == saved)

        let dashboard = model.accountTiles(for: .dashboard)
        let usage = model.accountTiles(for: .usage)
        #expect(dashboard.map(\.id) == [.account(Account.localID(.claude)), .account(standalone), .group("team")])
        #expect(usage.map(\.id) == dashboard.map(\.id) + [.group("work")])
        #expect(usage.compactMap(\.legacyProvider) == [.claude])
        let team = try #require(usage.first { $0.id == .group("team") })
        guard case .group(let group, let members) = team.content else {
            Issue.record("Expected the saved account group")
            return
        }
        #expect(group.mode == .combined)
        #expect(members.map(\.id) == [work, offline, personal])
        #expect(members[0].name == "Studio")
        #expect(members[0].state?.limits?.lastUsedAt != nil)
        #expect(members[0].windows.map(\.id) == ["week", "5h"])
        #expect(members[1].name == "Away")
        #expect(members[1].status == "Offline")
        #expect(members[1].availability(at: .now) == .unknown)

        settings.setShowsOnDashboard(.codex, false)
        #expect(model.accountTiles(for: .dashboard).map(\.id) == [.account(Account.localID(.claude))])
        #expect(model.accountTiles(for: .usage).map(\.id) == usage.map(\.id))
        saved.groups.removeAll()
        saved.preferences[work]?.showsInPanel = false
        settings.setAccountSettings(saved)
        #expect(Set(model.accountTiles(for: .usage).map(\.id)) == [.account(Account.localID(.claude)), .account(standalone), .account(personal)])
    }

    @Test func combinedAvailabilityUsesOnlyCurrentAccountWideLimits() {
        let now = Date(timeIntervalSince1970: 1_000)
        let expired = LimitWindow(id: "week", label: "Week", percent: 100, resetsAt: now.addingTimeInterval(-1))
        let exhausted = LimitWindow(id: "week", label: "Week", percent: 100, resetsAt: now.addingTimeInterval(10))
        let modelCap = LimitWindow(id: "model", label: "Model", percent: 100, resetsAt: nil, minor: true)
        let open = LimitWindow(id: "5h", label: "5h", percent: 12, resetsAt: nil)
        func availability(_ state: LimitState) -> AccountTileMember.Availability {
            AccountTileMember(id: "fixture", provider: .codex, name: "Fixture", color: nil, icon: nil,
                              state: state, windows: [open]).availability(at: now)
        }
        func loaded(_ windows: [LimitWindow]) -> LimitState {
            .loaded(ProviderLimits(provider: .codex, plan: "Plus", windows: windows, fetchedAt: now))
        }
        #expect(availability(loaded([open, modelCap])) == .available)
        #expect(availability(loaded([open, expired])) == .unknown)
        #expect(availability(loaded([open, exhausted])) == .atLimit)
        #expect(availability(loaded([modelCap])) == .unknown)
        #expect(availability(.failed("Fixture", last: Self.limits())) == .unknown)
        #expect(availability(.signedOut) == .unknown)
        #expect(availability(.loading) == .unknown)
    }

    @Test func readsGroupsSavedBeforePresentationPreferencesExisted() throws {
        let data = Data(#"{"groups":[{"id":"team","name":"Team","accountIDs":["some-account"]}]}"#.utf8)
        let saved = try JSONDecoder().decode(AccountSettings.self, from: data)
        #expect(saved.groups.first?.mode == .stacked)
        #expect(saved.groups.first?.accountIDs == ["some-account"])
    }

    nonisolated private static func limits(provider: ProviderID = .codex) -> ProviderLimits {
        ProviderLimits(provider: provider, plan: "Pro", windows: [
            LimitWindow(id: "5h", label: "5h", percent: 30, resetsAt: nil),
            LimitWindow(id: "week", label: "Week", percent: 45, resetsAt: nil),
        ], fetchedAt: .now, lastUsedAt: provider == .codex ? .now.addingTimeInterval(-7200) : nil)
    }
}
