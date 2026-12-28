import Foundation
import SQLite3
import SwiftUI
import Testing
@testable import Burn

@Suite("Wrapped")
struct WrappedTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        return calendar
    }()

    private func at(_ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, year: Int = 2026) -> Date {
        Self.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func record(_ date: Date, _ provider: ProviderID = .claude, model: String = "claude-opus-5-5", session: String? = "s",
                        cost: Double = 1, read: Int64 = 900, cached: Int64 = 800, written: Int64 = 100,
                        uncached: Double? = nil) -> WrappedRecord {
        WrappedRecord(date: date, provider: provider, model: model, session: session, cost: cost, read: read,
                      cached: cached, written: written, uncachedCost: uncached)
    }

    private func report(_ records: [WrappedRecord]) -> WrappedReport {
        WrappedReport(year: 2026, records: records, calendar: Self.calendar)
    }

    @Test func seasonIsDecemberAndTheJanuaryAfter() {
        #expect(WrappedSeason.year(at: at(11, 30, 23, 59), calendar: Self.calendar) == nil)
        #expect(WrappedSeason.year(at: at(12, 1, 0), calendar: Self.calendar) == 2026)
        #expect(WrappedSeason.year(at: at(1, 31, year: 2027), calendar: Self.calendar) == 2026)
        #expect(WrappedSeason.year(at: at(2, 1, 0, year: 2027), calendar: Self.calendar) == nil)
    }

    @Test func yearsAreGregorianOnEveryMac() {
        // The default for the season, the report and the slides, whatever `Calendar.current` is.
        #expect(Calendar.wrapped.identifier == .gregorian)
        #expect(Calendar.wrapped.timeZone == .current)
    }

    @Test func oneModelHasOneNameInEveryTool() {
        func name(_ raw: String, _ tool: ProviderID) -> String? { WrappedModel(raw: raw, ranIn: tool)?.name }
        #expect(name("claude-opus-5-5", .claude) == "Opus 5.5")
        #expect(name("claude-opus-5-5[1m]", .claude) == "Opus 5.5")
        #expect(name("us.anthropic.claude-opus-5-5", .claude) == "Opus 5.5")
        #expect(name("claude-haiku-4-5-20251001", .claude) == "Haiku 4.5")
        #expect(name("us.anthropic.claude-opus-4-5-20251101-v1:0", .claude) == "Opus 4.5")
        #expect(name("anthropic.claude-opus-4-6-v1", .claude) == "Opus 4.6")
        #expect(name("claude-opus-4-5@20251101", .claude) == "Opus 4.5")
        // Only Bedrock's Claude ids end in a revision.
        #expect(name("deepseek-v3", .cursor) == "Deepseek V3")
        // A fine-tune carries its owner's name, which must not reach the card.
        #expect(name("ft:gpt-5:acme-corp::ab12", .codex) == "GPT-5")
        #expect(name("gpt-6.3-astra", .codex) == "GPT-6.3 Astra")
        // "-max" is effort in Cursor but part of the name in Codex.
        #expect(name("gpt-5.1-codex-max", .codex) == "GPT-5.1 Codex Max")
        #expect(name("gemini-4-neon", .antigravity) == "Gemini 4 Neon")
        #expect(name("cursor-grok-4.6-high-fast", .cursor) == "Grok 4.6")
        #expect(name("composer-2.5-fast", .cursor) == "Composer 2.5")
        #expect(name("default", .cursor) == "Cursor Auto")
        #expect(name("", .claude) == nil)
        #expect(name("<synthetic>", .claude) == nil)
        #expect(WrappedModel(raw: "claude-opus-5-5-thinking-high", ranIn: .cursor) == WrappedModel(raw: "claude-opus-5-5", ranIn: .claude))
    }

    @Test func daysAreContiguousAcrossAClockChangeAndOtherYearsAreLeftOut() {
        let year = report([record(at(3, 27)), record(at(3, 31)), record(at(12, 31, 23, year: 2025)), record(at(1, 1, 0, year: 2027))])
        // Clocks go forward on March 29.
        #expect(year.days.map(\.start) == [27, 28, 29, 30, 31].map { at(3, $0, 0) })
        #expect(year.activeDays == 2)
        #expect(year.tokens == 2000)
        #expect(year.isTooFew)
    }

    @Test func streakIsTheLongestRunOfActiveDays() {
        let year = report([1, 2, 5, 6, 7, 8, 10].map { record(at(6, $0)) })
        #expect(year.streak == .init(range: 4...7))
        #expect(report([1, 3, 5].map { record(at(6, $0)) }).streak == nil)
    }

    @Test func nonstopRunEndsAtTheFirstLongPause() {
        var records = (0...18).map { record(at(6, 1, 9 + $0 * 10 / 60, $0 * 10 % 60)) }
        records.append(record(at(6, 1, 12, 16)))
        #expect(report(records).nonstop == DateInterval(start: at(6, 1, 9), end: at(6, 1, 12)))
    }

    @Test func parallelCountsDifferentSessionsInOneMinute() throws {
        var records = (0..<4).map { record(at(6, 1, 12, 0) + Double($0) * 10, session: "a\($0)") }
        // The same session again, and one a minute later, don't add up.
        records.append(record(at(6, 1, 12, 0) + 50, session: "a0"))
        records.append(record(at(6, 1, 12, 1), session: "late"))
        records.append(record(at(6, 1, 12, 20), session: "a1"))
        let parallel = try #require(report(records).parallel)
        #expect(parallel.sessions.count == 4)
        #expect(parallel.at == at(6, 1, 12, 0))
        #expect(parallel.sessions.map(\.duration).max() == 1190.0)
    }

    @Test func cacheComparesOnlyWhatCouldBePriced() throws {
        let year = report([record(at(6, 1), cost: 10, uncached: 60), record(at(6, 2), cost: 500, uncached: nil)])
        let cache = try #require(year.cache)
        #expect(cache.with == 10)
        #expect(cache.saved == 50)
        #expect(cache.partial)
        #expect(abs(cache.share - 800.0 / 900) < 0.0001)
    }

    @Test func mainModelIsTheOneThatLedMostDaysNotTheMostExpensive() throws {
        let records = [record(at(6, 1)), record(at(6, 2)),
                       record(at(6, 2), .cursor, model: "claude-opus-5-5-high"),
                       record(at(6, 3), .codex, model: "gpt-6-astra", cost: 900)]
        let main = try #require(report(records).mainModel)
        #expect(main.ranking.map(\.model.name) == ["Opus 5.5", "GPT-6 Astra"])
        #expect(main.ranking.map(\.days) == [2, 1])
        #expect(main.count == 2)
    }

    @Test func aModelUsedInTwoToolsIsOneModel() throws {
        let main = try #require(report([record(at(6, 1), .cursor, model: "grok-4.6"), record(at(6, 2), .claude, model: "grok-4.6")]).mainModel)
        #expect(main.ranking.map(\.days) == [2])
        #expect(main.ranking.first?.model.provider == .cursor)
        #expect(main.count == 1)
    }

    @Test func hottestDayIsComparedToTheTrueMedian() throws {
        let year = report([1, 1, 10, 10.5].enumerated().map { record(at(6, $0.offset + 1), cost: $0.element) })
        #expect(try #require(year.hottest).times == 10.5 / 5.5)
    }

    @Test func aYearWorthCentsSkipsTheMoney() {
        let slides = WrappedSlide.all(for: report([1, 2, 3].map { record(at(6, $0), $0 == 1 ? .codex : .claude, cost: 0.1) }))
        #expect(!slides.contains(.spend) && !slides.contains(.providers))
    }

    @Test func tokensEndOnWhatTheRestOfBurnSays() {
        for total: Int64 in [900, 1_900, 1_960_000, 9_900_000, 999_000_000, 23_940_000_000] {
            #expect(WrappedFormat.tokens(total, at: 1) == Format.tokens(total))
        }
        #expect(WrappedFormat.tokens(2_000_000_000, at: 0.1) == "0.2B")
    }

    @Test func aRunSaysWhichDayItEnded() {
        func end(_ from: Date, _ to: Date) -> String { WrappedFormat.end(of: DateInterval(start: from, end: to), calendar: Self.calendar) }
        // Times are written in the Mac's own time zone, so only the day part is checked.
        #expect(!end(at(6, 1, 9), at(6, 1, 12)).contains("day"))
        #expect(end(at(6, 1, 20), at(6, 2, 1)).hasSuffix(" the next day"))
        #expect(end(at(6, 1, 20), at(6, 3, 12)).hasPrefix("June 3, "))
    }

    @Test func anOrdinaryYearIsARegularOne() {
        let year = report([1, 3, 5].map { record(at(6, $0)) })
        #expect(year.title.kind == .regular)
        #expect(!year.isTooFew)
        let nights = report((1...20).map { record(at(6, $0 * 7 % 28 + 1, 23), session: "\($0)") })
        #expect(nights.title.kind == .nightShift)
    }

    @Test func slidesWithoutEnoughHistoryAreSkipped() {
        #expect(WrappedSlide.all(for: report([1, 3, 5].map { record(at(6, $0)) }))
            == [.start, .spend, .mainModel, .hours, .title, .finale])
        #expect(WrappedSlide.all(for: DemoData.wrapped()) == WrappedSlide.allCases)
    }

    @Test @MainActor func smallestProviderKeepsRoomForItsNumber() {
        let widths = WrappedLayout.widths([0.9, 0.09, 0.01], in: 1000, gap: 10, least: 120)
        #expect(widths[1] == 120 && widths[2] == 120)
        #expect(abs(widths.reduce(20, +) - 1000) < 0.5)
        // Making room for the last one pushes the middle two below the least as well.
        let tight = WrappedLayout.widths([0.6, 0.195, 0.195, 0.01], in: 687, gap: 6, least: 128)
        #expect(tight.dropFirst().allSatisfy { $0 == 128 })
        #expect(abs(tight.reduce(18, +) - 687) < 0.5)
    }

    @Test @MainActor func playerStepsStopsAtTheEndAndReplays() {
        let player = WrappedPlayer(slides: [.start, .title, .finale])
        player.step(-1)
        #expect(player.slide == .start && player.run == 0)
        player.step(1)
        player.step(5)
        #expect(player.isLast)
        #expect(player.since == nil)
        player.toggle()
        #expect(player.slide == .start && !player.paused && player.since != nil)
        player.hidden = true
        #expect(player.since == nil && !player.paused)
        player.stop()
    }

    @Test @MainActor func playerWaitsWhenCoveredFromTheStart() {
        let player = WrappedPlayer(slides: [.start, .finale])
        player.hidden = true
        player.start()
        #expect(player.since == nil)
        player.hidden = false
        #expect(player.since != nil)
        player.stop()
    }

    @Test @MainActor func replayStaysStillWithReduceMotion() {
        let player = WrappedPlayer(slides: [.start, .finale], paused: true)
        player.step(1)
        player.replay()
        #expect(player.slide == .start && player.paused && player.since == nil)
    }

    @Test func databaseReadsAYearAndPricesItWithoutTheCache() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("wrapped-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let conn = try SQLiteConnection(path: path)
        try conn.exec(UsageStore.schema)
        for (i, day) in ["2026-06-01", "2026-06-02", "2026-06-03", "2025-06-01"].enumerated() {
            let ms = Int64(ISO8601DateFormatter().date(from: "\(day)T12:00:00Z")!.timeIntervalSince1970 * 1000)
            // 1M cached input tokens at $0.20 instead of $4.
            try conn.exec("""
            INSERT INTO usage (id, provider, model, ts_ms, ts, day, session_id, cache_read, cost_usd, origin)
            VALUES ('\(i)', 'claude', 'claude-opus-5-6', \(ms), '\(day)T12:00:00', '\(day)', 's', 1000000, 0.2, 'log')
            """)
        }
        let db = UsageDatabase(path: path)
        #expect(try db.hasWrapped(2026))
        #expect(try !db.hasWrapped(2025))
        let year = try db.wrapped(2026, rates: .empty)
        #expect(year.activeDays == 3)
        let cache = try #require(year.cache)
        #expect(abs(cache.without - 12) < 0.0001)
        #expect(abs(cache.with - 0.6) < 0.0001)
    }
}
