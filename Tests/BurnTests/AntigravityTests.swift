import Foundation
import SQLite3
import Testing
@testable import Burn

struct AntigravityTests {
    @Test func rateModelStripsEffortAndAliases() {
        #expect(AntigravityUsage.rateModel(for: "gemini-4-neon-high") == "gemini-4-neon")
        #expect(AntigravityUsage.rateModel(for: "gemini-4-hydrogen-tiered-high") == "gemini-4-hydrogen")
        #expect(AntigravityUsage.rateModel(for: "gemini-4-argon-trial") == "gemini-4-argon")
        #expect(AntigravityUsage.rateModel(for: "gemini-4-neon-n") == "gemini-4-neon")
        #expect(AntigravityUsage.rateModel(for: "gemini-4-neon-r") == "gemini-4-neon")
        #expect(AntigravityUsage.rateModel(for: "gemini-pro-orchestrator-neon") == "gemini-4-neon")
        #expect(AntigravityUsage.rateModel(for: "gemini-pro-orchestrator-argon") == "gemini-4-argon")
        #expect(AntigravityUsage.rateModel(for: "gemini-pro-orchestrator-g1-pro") == "gemini-4-argon")
        #expect(AntigravityUsage.rateModel(for: "gemini-pro-orchestrator") == "gemini-4-carbon")
        #expect(AntigravityUsage.rateModel(for: "gemini-4-hydrogen-orchestrator") == "gemini-4-hydrogen")
        #expect(AntigravityUsage.rateModel(for: "gemini-3-flash-agent") == "gemini-3.5-flash")
        #expect(AntigravityUsage.rateModel(for: "gemini-3-flash-high") == "gemini-3-flash-preview")
        #expect(AntigravityUsage.rateModel(for: "gemini-3.7-flash-safety-le") == "gemini-3.7-flash")
    }

    @Test func rememberModelAllowsSameRateModelVariants() {
        var map: [Int: String?] = [:]
        AntigravityUsage.rememberModel(&map, id: 1532, model: "gemini-4-neon")
        AntigravityUsage.rememberModel(&map, id: 1532, model: "gemini-4-neon-high")
        #expect(map[1532] == .some("gemini-4-neon"))
        AntigravityUsage.rememberModel(&map, id: 1532, model: "gemini-4-argon")
        #expect(map[1532] == .some(nil))
    }

    @Test func contextTiersPriceLongPrompts() {
        let doc: [String: Any] = [
            "gemini/gemini-3.1-pro-preview": [
                "input_cost_per_token": 2e-6,
                "output_cost_per_token": 1.2e-5,
                "cache_read_input_token_cost": 2e-7,
                "input_cost_per_token_above_200k_tokens": 4e-6,
                "output_cost_per_token_above_200k_tokens": 1.8e-5,
                "cache_read_input_token_cost_above_200k_tokens": 4e-7,
            ],
        ]
        let rates = ModelRates(table: ModelRates.parseTable(doc), overrides: [:], aliases: [:], hash: "test")
        let short = rates.cost(model: "gemini-3.1-pro-preview", rateModel: nil, speed: .standard,
                               uncached: 100_000, cached: 100_000, cacheCreation: 0, output: 1_000, reported: nil)
        #expect(abs(short - (100_000 * 2e-6 + 100_000 * 2e-7 + 1_000 * 1.2e-5)) < 1e-12)
        let long = rates.cost(model: "gemini-3.1-pro-preview", rateModel: nil, speed: .standard,
                              uncached: 100_001, cached: 100_000, cacheCreation: 0, output: 1_000, reported: nil)
        #expect(abs(long - (100_001 * 4e-6 + 100_000 * 4e-7 + 1_000 * 1.8e-5)) < 1e-12)

        // Null or zero-k tier keys must not create phantom tiers that shadow lower valid tiers.
        let docWithNulls: [String: Any] = [
            "gemini/gemini-3.1-pro-preview": [
                "input_cost_per_token": 2e-6,
                "output_cost_per_token": 1.2e-5,
                "cache_read_input_token_cost": 2e-7,
                "input_cost_per_token_above_0k_tokens": 9e-6,
                "input_cost_per_token_above_200k_tokens": 4e-6,
                "output_cost_per_token_above_200k_tokens": 1.8e-5,
                "cache_read_input_token_cost_above_200k_tokens": 4e-7,
                "input_cost_per_token_above_1000k_tokens": NSNull(),
                "input_cost_per_token_above_500k_tokens_priority": 8e-6,
            ],
        ]
        let ratesWithNulls = ModelRates(table: ModelRates.parseTable(docWithNulls), overrides: [:], aliases: [:], hash: "test")
        #expect(ratesWithNulls.resolve("gemini-3.1-pro-preview")?.contextTiers.map(\.thresholdTokens) == [200_000])
        let veryLong = ratesWithNulls.cost(model: "gemini-3.1-pro-preview", rateModel: nil, speed: .standard,
                                           uncached: 1_100_000, cached: 0, cacheCreation: 0, output: 1_000, reported: nil)
        #expect(abs(veryLong - (1_100_000 * 4e-6 + 1_000 * 1.8e-5)) < 1e-12)
    }

    @Test func modelNameNormalization() {
        #expect(AntigravityUsage.normalizeModelName("Gemini 4 Neon (High)") == "gemini-4-neon-high")
        #expect(AntigravityUsage.normalizeModelName("Claude 4.6 Opus") == "claude-opus-4-6")
        #expect(AntigravityUsage.isConcreteModel("gemini-4-neon"))
        #expect(AntigravityUsage.isConcreteModel("claude-opus-5-5"))
        #expect(!AntigravityUsage.isConcreteModel("gemini-3-flash-agent"))
        #expect(!AntigravityUsage.isConcreteModel("model_placeholder"))
    }

    @Test func firstPartyRatesWinForBareModelNames() {
        let doc: [String: Any] = [
            "gemini/gemini-4-hydrogen": [
                "input_cost_per_token": 1.5e-6,
                "output_cost_per_token": 7.5e-6,
                "cache_read_input_token_cost": 7.5e-8,
            ],
            "openrouter/google/gemini-4-hydrogen": [
                "input_cost_per_token": 1.5e-6,
                "output_cost_per_token": 7.5e-6,
                "cache_read_input_token_cost": 7.5e-8,
                "cache_creation_input_token_cost": 8.33e-8,
            ],
            "vendor/ambig": ["input_cost_per_token": 1e-6, "output_cost_per_token": 1e-6],
            "other/ambig": ["input_cost_per_token": 2e-6, "output_cost_per_token": 2e-6],
        ]
        let table = ModelRates.parseTable(doc)
        let rates = ModelRates(table: table, overrides: [:], aliases: [:], hash: "test")
        #expect(rates.resolve("gemini-4-hydrogen")?.standard.input == 1.5e-6)
        #expect(rates.resolve("ambig") == nil)
    }

    @Test func parsesQuotaSummaryAndHidesUnusedSyntheticReset() {
        let reqAt = parseISODate("2026-11-22T11:23:29Z")!
        let json: [String: Any] = [
            "groups": [
                [
                    "displayName": "Gemini Models",
                    "buckets": [
                        [
                            "bucketId": "gemini-weekly",
                            "window": "weekly",
                            "resetTime": "2026-11-29T11:17:09Z",
                            "description": "used some",
                            "remainingFraction": 0.97,
                        ],
                        [
                            "bucketId": "gemini-5h",
                            "window": "5h",
                            "resetTime": "2026-11-22T16:17:09Z",
                            "description": "used some",
                            "remainingFraction": 0.91,
                        ],
                    ],
                ],
                [
                    "displayName": "Claude and GPT models",
                    "buckets": [
                        [
                            "bucketId": "3p-5h",
                            "window": "5h",
                            "resetTime": "2026-11-22T16:23:29Z",
                            "remainingFraction": 1,
                        ],
                    ],
                ],
                [
                    "displayName": "Gemini 4 Argon",
                    "buckets": [
                        [
                            "bucketId": "gemini-argon-wtu-weekly",
                            "window": "weekly",
                            "resetTime": "2026-11-29T11:23:29Z",
                            "remainingFraction": 1,
                        ],
                    ],
                ],
            ],
        ]
        let windows = AntigravityLimitsFetcher.parseSummary(json, requestedAt: reqAt)
        #expect(windows.map(\.id) == ["5h", "week", "3p-5h", "gemini-argon-wtu-weekly"])
        #expect(windows.map(\.label) == ["5h", "Week", "3P 5h", "Argon"])
        #expect(windows.map(\.minor) == [false, false, true, true])
        #expect(abs(windows[0].percent - 9.0) < 1e-6)
        #expect(windows[0].resetsAt != nil)
        #expect(windows[2].resetsAt == nil)
    }

    @Test func decodesGoKeyringPrefixes() {
        #expect(AntigravityLimitsFetcher.decodeGoKeyringSecret("go-keyring-base64:aGVsbG8=") == "hello")
        #expect(AntigravityLimitsFetcher.decodeGoKeyringSecret("go-keyring-encoded:68656c6c6f") == "hello")
        #expect(AntigravityLimitsFetcher.decodeGoKeyringSecret("plain") == "plain")
    }

    @Test func expiredCliTokenKeepsRefreshToken() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func token(expiry: String) -> String {
            #"{"token":{"access_token":"a","refresh_token":"r","expiry":"\#(expiry)"},"auth_method":"consumer"}"#
        }
        // `now` is 2027-01-15T08:00:00Z.
        #expect(AntigravityLimitsFetcher.parseCliToken(token(expiry: "2027-01-15T09:00:00Z"), now: now)
            == .valid(accessToken: "a", authMethod: .personal))
        #expect(AntigravityLimitsFetcher.parseCliToken(token(expiry: "2027-01-15T07:00:00Z"), now: now)
            == .expired(refreshToken: "r", authMethod: .personal))
        #expect(AntigravityLimitsFetcher.parseCliToken(#"{"token":{"access_token":"a"}}"#, now: now)
            == .expired(refreshToken: nil, authMethod: nil))
    }

    @Test func parsesLoadCodeAssistPlan() {
        #expect(AntigravityLimitsFetcher.parsePlan([
            "currentTier": ["id": "free-tier", "name": "Gemini Code Assist Free"],
            "paidTier": ["id": "g1-ultra-tier", "name": "Google AI Ultra"],
        ]) == "Ultra")
        #expect(AntigravityLimitsFetcher.parsePlan([
            "currentTier": ["id": "free-tier"],
            "paidTier": ["id": "g1-pro-tier", "name": "Google AI Pro"],
        ]) == "Pro")
        #expect(AntigravityLimitsFetcher.parsePlan([
            "paidTier": ["id": "g1-plus-tier", "name": "Google AI Plus"],
        ]) == "Plus")
        #expect(AntigravityLimitsFetcher.parsePlan([
            "currentTier": ["id": "standard-tier", "name": "Gemini Code Assist Standard"],
        ]) == "Standard")
        #expect(AntigravityLimitsFetcher.parsePlan([
            "currentTier": ["id": "free-tier"],
        ]) == "Free")
        #expect(AntigravityLimitsFetcher.parsePlan([
            "currentTier": ["id": "custom-tier", "name": "Google AI Max"],
        ]) == "Max")
        #expect(AntigravityLimitsFetcher.parsePlan([:]) == nil)
    }
}
