import Foundation
import Testing
@testable import Burn

@MainActor
struct BarConfigTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let team = Account(sourceID: "proxy", provider: .codex, key: "team", label: "Team")
    static let side = Account(sourceID: "proxy", provider: .codex, key: "side", label: "Side")
    static let old = Account(sourceID: "proxy", provider: .codex, key: "old", label: "Old")
    static let claude = Account(sourceID: Account.localSourceID(.claude), provider: .claude, key: "default", label: nil)

    static func limits(_ windows: [(String, Double)], provider: ProviderID = .codex, age: TimeInterval = 0) -> ProviderLimits {
        ProviderLimits(provider: provider, plan: nil,
                       windows: windows.map { LimitWindow(id: $0.0, label: $0.0, percent: $0.1, resetsAt: nil) },
                       fetchedAt: now.addingTimeInterval(-age))
    }

    /// Two Codex accounts with different windows, a third that never loaded, and Claude.
    static func snapshots(sideState: LimitState? = nil) -> [AccountID: AccountSnapshot] {
        let list = [
            AccountSnapshot(account: team, state: .loaded(limits([("5h", 22), ("week", 47)]))),
            AccountSnapshot(account: side, state: sideState ?? .loaded(limits([("week", 86)], age: 2 * 3600))),
            AccountSnapshot(account: old, state: .failed("Offline", last: nil)),
            AccountSnapshot(account: claude, state: .loaded(limits([("5h", 38), ("week", 61)], provider: .claude))),
        ]
        return Dictionary(uniqueKeysWithValues: list.map { ($0.account.id, $0) })
    }

    static func config(_ items: [BarItem]) -> BarConfig {
        var config = BarConfig()
        config.customized = true
        config.items = items
        return config
    }

    static func resolve(_ config: BarConfig, accounts: AccountSettings = AccountSettings(),
                        snapshots: [AccountID: AccountSnapshot] = snapshots()) -> [BarReading] {
        BarResolver.resolve(config, snapshots: snapshots, accounts: accounts, now: now)
    }

    @Test func missingConfigKeepsTheProviderBar() throws {
        let suite = "BurnTests.Bar.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["cursor"], forKey: "menuBar.hidden")
        defaults.set(["claude": "week"], forKey: "menuBar.windows")
        let settings = Settings(defaults: defaults)
        #expect(settings.barConfig == BarConfig())
        #expect(!settings.barConfig.customized)
        #expect(!settings.showsInMenuBar(.cursor))
        #expect(settings.menuBarWindow(.claude) == "week")

        var bar = Self.config([BarItem(id: "a", account: Self.team.id, provider: .codex, window: "5h")])
        bar.lowOnly = true
        bar.lowThreshold = 15
        settings.setBarConfig(bar)
        let restored = Settings(defaults: defaults)
        #expect(restored.barConfig == bar)
        // The provider choices stay as they were, for when the custom bar is turned off.
        #expect(!restored.showsInMenuBar(.cursor))
        #expect(restored.menuBarWindow(.claude) == "week")
    }

    @Test func decodesPartialAndDamagedFiles() throws {
        let json = """
        {"customized": true, "lowThreshold": 500, "future": 1, "look": {"gauge": "spiral", "name": true},
         "items": [{"id": "a", "account": "x", "window": "5h", "look": {"gauge": "ring", "tone": "coral"}},
                   {"id": "a", "provider": "codex"},
                   {"provider": "codex"},
                   {"id": "b", "provider": "nope", "startsGroup": true, "lowOnly": true, "lowThreshold": 0},
                   {"id": "c", "group": "work"}]}
        """
        let config = try JSONDecoder().decode(BarConfig.self, from: Data(json.utf8))
        #expect(config.customized)
        #expect(config.items.map(\.id) == ["a", "b", "c"])
        #expect(config.items[0].look?.gauge == .ring)
        #expect(config.items[0].look?.tone == .coral)
        #expect(config.items[1].provider == nil)
        #expect(config.items[1].startsGroup)
        #expect(config.items[2].group == "work")
        #expect(config.lowThreshold == 99)
        #expect(config.threshold(of: config.items[1]) == 1)
        // An unknown gauge falls back without losing the rest of the look.
        #expect(config.look.gauge == .none)
        #expect(config.look.name)
        #expect(try JSONDecoder().decode(BarConfig.self, from: Data("{}".utf8)) == BarConfig())
        #expect(try JSONDecoder().decode(BarConfig.self, from: Data(#"{"items": 3}"#.utf8)) == BarConfig())
    }

    /// The same file the Windows app reads in `bar.rs`, so a config moves between the two.
    @Test func sharesItsFormatWithWindows() throws {
        var item = BarItem(id: "x", account: Self.team.id, provider: .codex, window: "week")
        item.nickname = "T"
        item.look = BarLook()
        item.look?.gauge = .bar
        item.startsGroup = true
        var config = Self.config([item])
        config.sortsByUsage = true
        let data = try JSONEncoder().encode(config)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["customized", "items", "look", "lowOnly", "lowThreshold", "sortsByUsage"])
        let first = try #require((object["items"] as? [[String: Any]])?.first)
        #expect(first["account"] as? String == Self.team.id)
        #expect((first["look"] as? [String: Any])?["gauge"] as? String == "bar")
        #expect(try JSONDecoder().decode(BarConfig.self, from: data) == config)
    }

    @Test func twoCodexAccountsWithStaleAndOfflineData() {
        let items = [
            BarItem(id: "team", account: Self.team.id, provider: .codex, window: "5h"),
            // Side only reports a weekly window: a 5h choice falls back to its most used one.
            BarItem(id: "side", account: Self.side.id, provider: .codex, window: "5h"),
            // Never loaded: left out instead of drawn as zero.
            BarItem(id: "old", account: Self.old.id, provider: .codex),
            BarItem(id: "gone", account: "codex/signed/out", provider: .codex),
        ]
        let readings = Self.resolve(Self.config(items))
        #expect(readings.map(\.itemID) == ["team", "side"])
        #expect(readings[0].percent == 22)
        #expect(readings[0].windowLabel == "5h")
        #expect(!readings[0].stale)
        #expect(readings[1].percent == 86)
        #expect(readings[1].windowLabel == "week")
        #expect(readings[1].stale)
        #expect(readings.map(\.name) == ["Team", "Side"])
    }

    @Test func failedReadKeepsTheLastNumberMarkedStale() {
        let snapshots = Self.snapshots(sideState: .failed("503", last: Self.limits([("week", 40)])))
        let readings = Self.resolve(Self.config([BarItem(id: "side", account: Self.side.id)]), snapshots: snapshots)
        #expect(readings.map(\.percent) == [40])
        #expect(readings.first?.stale == true)
        let signedOut = Self.snapshots(sideState: .signedOut)
        #expect(Self.resolve(Self.config([BarItem(id: "side", account: Self.side.id)]), snapshots: signedOut).isEmpty)
    }

    @Test func mostUsedPrefersFreshReadings() {
        let item = BarItem(id: "codex", provider: .codex)
        // Side is higher (86) but two hours old; Team's 47 is current.
        let readings = Self.resolve(Self.config([item]))
        #expect(readings.map(\.accountID) == [Self.team.id])
        #expect(readings.first?.percent == 47)
        // With nothing fresh, the stale one still shows.
        let only = Self.snapshots().filter { $0.key != Self.team.id }
        #expect(Self.resolve(Self.config([item]), snapshots: only).map(\.accountID) == [Self.side.id])
        // Across every provider, Claude's week is the most used fresh window.
        #expect(Self.resolve(Self.config([BarItem(id: "any")])).map(\.accountID) == [Self.claude.id])
    }

    @Test func followsAccountGroupsAndBarPreferences() {
        var accounts = AccountSettings()
        accounts.groups = [AccountGroup(id: "work", name: "Work", accountIDs: [Self.team.id, Self.claude.id])]
        let group = BarItem(id: "g", group: "work")
        #expect(Self.resolve(Self.config([group]), accounts: accounts).map(\.accountID) == [Self.claude.id])
        // Hidden from the bar in the account's preferences: skipped when following, kept when named.
        accounts.preferences[Self.claude.id] = AccountPreferences(label: "Mine", showsInBar: false)
        #expect(Self.resolve(Self.config([group]), accounts: accounts).map(\.accountID) == [Self.team.id])
        let named = Self.resolve(Self.config([BarItem(id: "c", account: Self.claude.id)]), accounts: accounts)
        #expect(named.map(\.name) == ["Mine"])
        // A deleted group follows nobody.
        #expect(Self.resolve(Self.config([BarItem(id: "x", group: "deleted")]), accounts: accounts).isEmpty)
    }

    @Test func namesPreferNicknameThenLabelThenSource() {
        var accounts = AccountSettings()
        accounts.preferences[Self.team.id] = AccountPreferences(label: "Company")
        var item = BarItem(id: "t", account: Self.team.id)
        #expect(Self.resolve(Self.config([item]), accounts: accounts).first?.name == "Company")
        item.nickname = "  "
        #expect(Self.resolve(Self.config([item]), accounts: accounts).first?.name == "Company")
        item.nickname = "Co"
        #expect(Self.resolve(Self.config([item]), accounts: accounts).first?.name == "Co")
        #expect(Self.resolve(Self.config([BarItem(id: "c", account: Self.claude.id)])).first?.name == nil)
    }

    @Test func lowOnlyUsesTheRoundedShareLeft() {
        var config = Self.config([
            BarItem(id: "team", account: Self.team.id, window: "5h"),
            BarItem(id: "side", account: Self.side.id),
        ])
        config.lowOnly = true
        // Team has 78% left, Side 14%.
        #expect(Self.resolve(config).map(\.itemID) == ["side"])
        config.lowThreshold = 14
        #expect(Self.resolve(config).map(\.itemID) == ["side"])
        config.lowThreshold = 13
        #expect(Self.resolve(config).isEmpty)
        // An entry can opt out of the shared rule or set its own threshold.
        config.items[0].lowOnly = false
        config.items[1].lowThreshold = 50
        #expect(Self.resolve(config).map(\.itemID) == ["team", "side"])
        #expect(BarResolver.preview(config.items[1], config: config, snapshots: Self.snapshots(),
                                    accounts: AccountSettings(), now: Self.now)?.percent == 86)
    }

    @Test func groupsSortAndKeepTheirDividers() {
        var claude = BarItem(id: "claude", account: Self.claude.id, window: "5h")
        claude.startsGroup = true
        var hidden = BarItem(id: "old", account: Self.old.id)
        hidden.startsGroup = true
        var config = Self.config([
            BarItem(id: "team", account: Self.team.id, window: "5h"),
            BarItem(id: "side", account: Self.side.id),
            hidden,
            claude,
        ])
        var readings = Self.resolve(config)
        #expect(readings.map(\.itemID) == ["team", "side", "claude"])
        // The group's first entry has no data, so its divider moves to the next one.
        #expect(readings.map(\.startsGroup) == [false, false, true])
        config.sortsByUsage = true
        readings = Self.resolve(config)
        #expect(readings.map(\.itemID) == ["side", "team", "claude"])
        #expect(readings.map(\.startsGroup) == [false, false, true])
        // A divider never leads the bar.
        config.items[0].startsGroup = true
        #expect(Self.resolve(config).first?.startsGroup == false)
    }

    @Test func entryAlwaysHasSomethingToRead() {
        var look = BarLook()
        look.icon = false
        look.percent = false
        look.name = true
        #expect(look.normalized.percent)
        look.gauge = .ring
        #expect(!look.normalized.percent)
    }
}
