import Foundation
import Testing
@testable import Burn

@MainActor
struct AccountTests {
    @Test func accountIDsUseSourceProviderAndOpaqueKey() {
        #expect(Account.localID(.codex) == "codex/6c6f63616c2e636f646578/64656661756c74")
        #expect(Account.id(sourceID: "proxy/a", provider: .codex, key: "ż") == "codex/70726f78792f61/c5bc")
        #expect(Account.id(sourceID: "a/b", provider: .codex, key: "c")
                != Account.id(sourceID: "a", provider: .codex, key: "b/c"))
    }

    @Test(.timeLimit(.minutes(1))) func fastAccountsPublishWhileAnotherReadIsInFlight() async throws {
        let (slowGate, releaseSlow) = AsyncStream<Void>.makeStream()
        defer { releaseSlow.finish() }
        let (published, signalFast) = AsyncStream<Void>.makeStream()
        let fastID = Account.id(sourceID: "proxy.a", provider: .codex, key: "fast")
        let slowID = Account.id(sourceID: "proxy.a", provider: .codex, key: "slow")
        let otherID = Account.id(sourceID: "proxy.b", provider: .codex, key: "fast")
        let calls = ReadCounts()
        let store = AccountStore(sources: [
            AccountSource(id: "proxy.a") {
                [
                    DiscoveredAccount(provider: .codex, key: "slow", label: "Work") {
                        await calls.record("slow")
                        for await _ in slowGate {}
                        return Self.limits(15)
                    },
                    DiscoveredAccount(provider: .codex, key: "fast", label: "Work") {
                        await calls.record("fast")
                        return Self.limits(51)
                    },
                    DiscoveredAccount(provider: .codex, key: "fast", label: "Renamed") {
                        Issue.record("Duplicate account read")
                        return Self.limits(99)
                    },
                ]
            },
            AccountSource(id: "proxy.b") {
                [DiscoveredAccount(provider: .codex, key: "fast", label: "Work") { Self.limits(70) }]
            },
        ])
        let running = Task {
            await store.refresh {
                if store.snapshots[fastID]?.state.limits != nil, store.snapshots[otherID]?.state.limits != nil {
                    signalFast.finish()
                }
            }
        }
        var updates = published.makeAsyncIterator()
        _ = await updates.next()
        let slow = try #require(store.snapshots[slowID])
        guard case .loading = slow.state else {
            Issue.record("Slow account completed before its fixture was released")
            return
        }
        #expect(store.snapshots[fastID]?.state.limits?.windows.first?.percent == 51)
        #expect(store.snapshots[otherID]?.state.limits?.windows.first?.percent == 70)
        #expect(store.snapshots[fastID]?.account.label == "Work")
        await store.refresh(staleAfter: .seconds(60))
        #expect(await calls.count("fast") == 1)
        releaseSlow.finish()
        await running.value
        #expect(await calls.count("slow") == 1)
        #expect(store.snapshots[slowID]?.state.limits?.windows.first?.percent == 15)
    }

    @Test func errorsAndRemovalAreScopedToTheAccountAndSource() async {
        let results = FixtureSource()
        let store = AccountStore(sources: [
            AccountSource(id: "proxy") { try await results.discover() },
            AccountSource(id: "local.codex") {
                [DiscoveredAccount(provider: .codex, key: "default") { Self.limits(73) }]
            },
        ])
        let one = Account.id(sourceID: "proxy", provider: .codex, key: "one")
        let two = Account.id(sourceID: "proxy", provider: .codex, key: "two")
        await store.refresh()
        await results.setPhase(1)
        await store.refresh()
        guard case .failed(_, let last) = store.snapshots[one]?.state,
              case .signedOut = store.snapshots[two]?.state else {
            Issue.record("Expected independent transient and sign-in errors")
            return
        }
        #expect(last?.windows.first?.percent == 10)

        await results.setPhase(2)
        await store.refresh()
        #expect(store.snapshots[one]?.state.limits?.windows.first?.percent == 10)
        #expect(store.snapshots[two] != nil)
        await results.setPhase(3)
        await store.refresh()
        #expect(store.snapshots[one] == nil)
        #expect(store.snapshots[two] == nil)
        #expect(store.snapshots[Account.localID(.codex)]?.state.limits?.windows.first?.percent == 73)
    }

    @Test(.timeLimit(.minutes(1))) func aLateReadCannotOverwriteARediscoveredAccount() async {
        let (slowGate, releaseSlow) = AsyncStream<Void>.makeStream()
        defer { releaseSlow.finish() }
        let (started, signalStarted) = AsyncStream<Void>.makeStream()
        let counts = ReadCounts()
        let source = AccountSource(id: "proxy") {
            switch await counts.record("discovery") {
            case 1:
                return [DiscoveredAccount(provider: .codex, key: "account") {
                    signalStarted.finish()
                    for await _ in slowGate {}
                    return Self.limits(99)
                }]
            case 2: return []
            default:
                return [DiscoveredAccount(provider: .codex, key: "account") { Self.limits(12) }]
            }
        }
        let store = AccountStore(sources: [source])
        let id = Account.id(sourceID: "proxy", provider: .codex, key: "account")
        let running = Task { await store.refresh() }
        var discovery = started.makeAsyncIterator()
        _ = await discovery.next()

        await store.refresh()
        #expect(store.snapshots[id] == nil)
        await store.refresh()
        #expect(store.snapshots[id]?.state.limits?.windows.first?.percent == 12)
        releaseSlow.finish()
        await running.value
        #expect(store.snapshots[id]?.state.limits?.windows.first?.percent == 12)
    }

    @Test func savesGroupsAlongsideLegacyPreferences() throws {
        let suite = "BurnTests.Accounts.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["claude"], forKey: "menuBar.hidden")
        defaults.set(["claude": "week"], forKey: "menuBar.windows")
        let settings = Settings(defaults: defaults)
        #expect(settings.accountSettings == AccountSettings())
        #expect(!settings.showsInMenuBar(.claude))
        #expect(settings.cardWindow(.claude) == "week")

        let id = Account.localID(.claude)
        var accounts = AccountSettings()
        accounts.preferences[id] = AccountPreferences(label: "Work", showsInBar: true)
        accounts.groups = [
            AccountGroup(id: "one", name: "One", accountIDs: [id, id, "offline"]),
            AccountGroup(id: "one", name: "Duplicate", accountIDs: []),
            AccountGroup(id: "two", name: "Two", accountIDs: [id]),
        ]
        settings.setAccountSettings(accounts)
        let restored = Settings(defaults: defaults)
        #expect(restored.accountSettings == settings.accountSettings)
        #expect(restored.accountSettings.groups.map(\.accountIDs) == [[id, "offline"], [id]])
        #expect(restored.accountSettings.preferences[id]?.label == "Work")
        #expect(!restored.showsInMenuBar(.claude))
        #expect(restored.menuBarWindow(.claude) == "week")
    }

    nonisolated fileprivate static func limits(_ percent: Double) -> ProviderLimits {
        ProviderLimits(provider: .codex, plan: nil,
                       windows: [LimitWindow(id: "5h", label: "5h", percent: percent, resetsAt: nil)],
                       fetchedAt: .now)
    }
}

private actor ReadCounts {
    var counts: [String: Int] = [:]
    @discardableResult
    func record(_ key: String) -> Int {
        counts[key, default: 0] += 1
        return count(key)
    }
    func count(_ key: String) -> Int { counts[key, default: 0] }
}

private actor FixtureSource {
    var phase = 0
    func setPhase(_ next: Int) { phase = next }
    func discover() throws -> [DiscoveredAccount] {
        switch phase {
        case 0:
            return [
                DiscoveredAccount(provider: .codex, key: "one") { AccountTests.limits(10) },
                DiscoveredAccount(provider: .codex, key: "two") { AccountTests.limits(20) },
            ]
        case 1:
            return [
                DiscoveredAccount(provider: .codex, key: "one") { throw LimitsError.http(503) },
                DiscoveredAccount(provider: .codex, key: "two") { throw LimitsError.tokenExpired },
            ]
        case 2: throw LimitsError.http(503)
        default: return []
        }
    }
}
