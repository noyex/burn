import Testing
@testable import Burn

@Suite("Built-in model rates")
struct ModelRatesTests {
    /// 1M each of input, cache read, 5 min write, 1 h write and output.
    private func cost(_ model: String, _ speed: Speed) -> Double {
        ModelRates.empty.cost(model: model, rateModel: nil, speed: speed, uncached: 1_000_000, cached: 1_000_000,
                              cacheCreation: 2_000_000, cacheCreation1h: 1_000_000, output: 1_000_000, reported: nil)
    }

    @Test func pricesClaude56WithoutTable() {
        #expect(abs(cost("claude-opus-5-6", .standard) - 37.2) < 1e-9)
        #expect(abs(cost("claude-opus-5-6[1m]", .fast) - 74.4) < 1e-9)
        #expect(abs(cost("claude-sonnet-5-6", .standard) - 18.6) < 1e-9)
        #expect(abs(cost("anthropic/claude-sonnet-5-6", .fast) - 18.6) < 1e-9)
    }

    @Test func pricesBedrockNames() {
        #expect(abs(cost("anthropic.claude-sonnet-5-6", .standard) - 18.6) < 1e-9)
        #expect(abs(cost("bedrock/global.anthropic.claude-opus-5-6", .standard) - 37.2) < 1e-9)
    }

    /// Without the version, costs stored while offline would never be recomputed.
    @Test func emptyHashCoversBuiltinVersion() {
        #expect(ModelRates.empty.hash.contains(ModelRates.builtinVersion))
    }
}
