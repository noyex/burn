import Foundation
import SQLite3

/// One usage record, as far as Wrapped needs it.
struct WrappedRecord: Sendable {
    let date: Date
    let provider: ProviderID
    let model: String
    let session: String?
    let cost: Double
    /// Everything the model was sent, cached or not.
    let read: Int64
    let cached: Int64
    let written: Int64
    /// The same request at list price with nothing cached; nil when it can't be priced.
    let uncachedCost: Double?

    var tokens: Int64 { read + written }
}

extension Calendar {
    /// Burn stores days as Gregorian dates, whatever calendar the Mac shows.
    static var wrapped: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        calendar.timeZone = .current
        return calendar
    }
}

/// Which year Wrapped tells, and when Burn offers it.
enum WrappedSeason {
    /// The year is offered in its December and in the January after; nil the rest of the time.
    static func year(at now: Date, calendar: Calendar = .wrapped) -> Int? {
        let parts = calendar.dateComponents([.year, .month], from: now)
        guard let year = parts.year else { return nil }
        return switch parts.month {
        case 12: year
        case 1: year - 1
        default: nil
        }
    }

    static func interval(_ year: Int, calendar: Calendar = .wrapped) -> DateInterval? {
        calendar.date(from: DateComponents(year: year, month: 1, day: 1)).flatMap { calendar.dateInterval(of: .year, for: $0) }
    }
}

/// A person's year with their agents. A part is nil when there is too little to say about it.
struct WrappedReport: Sendable {
    /// With fewer active days than this, a year has nothing to tell.
    static let minActiveDays = 3

    struct Day: Sendable, Equatable {
        let start: Date
        var cost = 0.0
        var tokens: Int64 = 0
        var active: Bool { tokens > 0 }
    }

    enum Unit: Sendable { case day, week, month }

    struct Spend: Sendable {
        let unit: Unit
        /// Contiguous, oldest first.
        let periods: [(start: Date, cost: Double)]
        let peak: Int
    }

    struct MainModel: Sendable {
        /// Days each model cost the most, most days first.
        let ranking: [(model: WrappedModel, days: Int)]
        /// Different models used all year.
        let count: Int
    }

    struct Hours: Sendable {
        /// Requests in each local hour, midnight first.
        let requests: [Int]
        let busiest: Int
        /// Share between 10 PM and 6 AM, 0...1.
        let night: Double
    }

    struct Streak: Sendable, Equatable {
        /// Indexes into `days`, both included.
        let range: ClosedRange<Int>
        var length: Int { range.count }
    }

    struct Hottest: Sendable {
        let day: Date
        let cost: Double
        /// Cost in each local hour of that day.
        let hours: [Double]
        /// Times the median active day.
        let times: Double
    }

    struct Parallel: Sendable {
        /// The start of the busiest minute.
        let at: Date
        /// Sessions that worked in that minute, clipped to `window`, earliest first.
        let sessions: [DateInterval]
        let window: DateInterval
    }

    struct Cache: Sendable {
        /// What the priced requests cost, and what they would have cost with nothing cached.
        let with: Double
        let without: Double
        /// Share of everything read that came from the cache, 0...1.
        let share: Double
        /// Some spend was billed by a provider and isn't in `with`.
        let partial: Bool
        var saved: Double { without - with }
    }

    struct Books: Sendable {
        let title: String
        let copies: Int
    }

    struct Title: Sendable, Equatable {
        enum Kind: String, Sendable, CaseIterable {
            case missionControl, marathon, nightShift, earlyShift, weekendShift, modelHopper, regular

            var name: String {
                switch self {
                case .missionControl: "Mission Control"
                case .marathon: "Marathon"
                case .nightShift: "Night Shift"
                case .earlyShift: "Early Shift"
                case .weekendShift: "Weekend Shift"
                case .modelHopper: "Model Hopper"
                case .regular: "Regular"
                }
            }
        }

        let kind: Kind
        /// The number it was given for, in words.
        let reason: String
        /// How far past the bar for this title the year got; the highest one wins.
        let score: Double
    }

    let year: Int
    /// Every day from the first active one to the last, idle ones too.
    let days: [Day]
    let activeDays: Int
    let tokens: Int64
    let written: Int64
    let cost: Double
    let spend: Spend?
    /// Most expensive first, without the ones that round to $0.
    let providers: [(provider: ProviderID, cost: Double)]
    let mainModel: MainModel?
    let hours: Hours?
    let streak: Streak?
    let hottest: Hottest?
    let parallel: Parallel?
    let nonstop: DateInterval?
    let cache: Cache?
    let books: Books?
    /// Every title with a number behind it, best first.
    let titles: [Title]

    var isTooFew: Bool { activeDays < Self.minActiveDays }
    var title: Title { titles.first ?? Title(kind: .regular, reason: "\(activeDays) active days", score: 0) }
}

// MARK: - Building

extension WrappedReport {
    /// A pause longer than this ends a nonstop run.
    static let breakLength: TimeInterval = 15 * 60
    private static let nightHours: Set<Int> = [22, 23, 0, 1, 2, 3, 4, 5]
    private static let earlyHours: Set<Int> = [6, 7, 8]
    /// English word counts. A token is about three quarters of a word.
    private static let library: [(title: String, words: Double)] = [
        ("War and Peace", 587_000), ("Moby-Dick", 209_000), ("The Hobbit", 95_000), ("The Great Gatsby", 47_000),
    ]

    /// `records` in any order; the ones outside `year` are ignored.
    init(year: Int, records: [WrappedRecord], calendar: Calendar = .wrapped) {
        self.year = year
        let interval = WrappedSeason.interval(year, calendar: calendar)
        let records = records
            .filter { r in interval.map { r.date >= $0.start && r.date < $0.end } ?? false }
            .sorted { $0.date < $1.date }

        // Calendar lookups are slow and years are long: every quarter hour is looked up once.
        // No time zone changes its offset within one.
        var slots: [Int: (day: Date, hour: Int, weekend: Bool)] = [:]
        func slot(_ date: Date) -> (day: Date, hour: Int, weekend: Bool) {
            let key = Int((date.timeIntervalSince1970 / 900).rounded(.down))
            if let hit = slots[key] { return hit }
            let made = (calendar.startOfDay(for: date), calendar.component(.hour, from: date), calendar.isDateInWeekend(date))
            slots[key] = made
            return made
        }
        var models: [String: WrappedModel?] = [:]
        // A model used in two tools is one model, in the color of the tool it was used in first.
        var named: [String: WrappedModel] = [:]
        func model(_ r: WrappedRecord) -> WrappedModel? {
            let key = r.provider.rawValue + "|" + r.model
            if let hit = models[key] { return hit }
            var made = WrappedModel(raw: r.model, ranIn: r.provider)
            if let new = made {
                made = named[new.name] ?? new
                named[new.name] = made
            }
            models[key] = .some(made)
            return made
        }

        var byDay: [Date: Day] = [:]
        var byProvider: [ProviderID: Double] = [:]
        var modelDays: [Date: [WrappedModel: Double]] = [:]
        var usedModels: Set<WrappedModel> = []
        var hourly = [Int](repeating: 0, count: 24)
        var weekend = 0
        var written: Int64 = 0, read: Int64 = 0, cached: Int64 = 0
        var cacheWith = 0.0, cacheWithout = 0.0
        for r in records {
            let at = slot(r.date)
            byDay[at.day, default: Day(start: at.day)].cost += r.cost
            byDay[at.day, default: Day(start: at.day)].tokens += r.tokens
            byProvider[r.provider, default: 0] += r.cost
            if let model = model(r) {
                usedModels.insert(model)
                modelDays[at.day, default: [:]][model, default: 0] += r.cost
            }
            hourly[at.hour] += 1
            if at.weekend { weekend += 1 }
            written += r.written
            read += r.read
            cached += r.cached
            if let uncached = r.uncachedCost {
                cacheWith += r.cost
                cacheWithout += uncached
            }
        }
        self.written = written

        var days: [Day] = []
        if let first = byDay.values.filter(\.active).map(\.start).min(), let last = byDay.values.filter(\.active).map(\.start).max() {
            var cursor = first
            while cursor <= last {
                days.append(byDay[cursor] ?? Day(start: cursor))
                // Through noon, so a day that starts at 1 AM after a clock change still lines up.
                guard let next = calendar.date(byAdding: .hour, value: 36, to: cursor) else { break }
                cursor = calendar.startOfDay(for: next)
            }
        }
        self.days = days
        let active = days.filter(\.active)
        activeDays = active.count
        tokens = days.reduce(0) { $0 + $1.tokens }
        cost = days.reduce(0) { $0 + $1.cost }

        spend = Self.spend(days, calendar: calendar)
        providers = byProvider.filter { $0.value >= 0.5 }.map { (provider: $0.key, cost: $0.value) }
            .sorted { ($0.cost, $1.provider.rawValue) > ($1.cost, $0.provider.rawValue) }

        var led: [WrappedModel: Int] = [:]
        for costs in modelDays.values {
            // Names break ties, so the same history always tells the same story.
            if let top = costs.filter({ $0.value > 0 }).max(by: { ($0.value, $1.key.name) < ($1.value, $0.key.name) }) {
                led[top.key, default: 0] += 1
            }
        }
        let ranking = led.map { (model: $0.key, days: $0.value) }
            .sorted { ($0.days, $1.model.name) > ($1.days, $0.model.name) }
        mainModel = ranking.isEmpty ? nil : MainModel(ranking: ranking, count: usedModels.count)

        let requests = hourly.reduce(0, +)
        func share(_ hours: Set<Int>) -> Double {
            requests == 0 ? 0 : Double(hours.reduce(0) { $0 + hourly[$1] }) / Double(requests)
        }
        hours = requests == 0 ? nil : Hours(requests: hourly, busiest: hourly.indices.max { hourly[$0] < hourly[$1] } ?? 0,
                                            night: share(Self.nightHours))
        streak = Self.streak(days)
        hottest = Self.hottest(active, records: records, hour: { slot($0).hour }, day: { slot($0).day })
        parallel = Self.parallel(records)
        nonstop = Self.nonstop(records)
        cache = cacheWithout - cacheWith >= 5 && read > 0
            ? Cache(with: cacheWith, without: cacheWithout, share: Double(cached) / Double(read),
                    partial: cost - cacheWith > cost * 0.01) : nil

        let words = Double(written) * 0.75
        books = Self.library.first { words / $0.words >= 3 }.map { Books(title: $0.title, copies: Int(words / $0.words)) }

        var titles: [Title] = []
        func consider(_ kind: Title.Kind, _ value: Double, bar: Double, _ reason: String) {
            if value > 0 { titles.append(Title(kind: kind, reason: reason, score: value / bar)) }
        }
        let percent = { (v: Double) in "\(Int((v * 100).rounded()))%" }
        let peak = parallel?.sessions.count ?? 0
        consider(.missionControl, Double(peak), bar: 10, "\(peak) sessions at once")
        consider(.marathon, Double(streak?.length ?? 0), bar: 21, "\(streak?.length ?? 0) days in a row")
        consider(.nightShift, share(Self.nightHours), bar: 0.35, "\(percent(share(Self.nightHours))) at night")
        consider(.earlyShift, share(Self.earlyHours), bar: 0.25, "\(percent(share(Self.earlyHours))) before 9 AM")
        let weekendShare = requests == 0 ? 0 : Double(weekend) / Double(requests)
        consider(.weekendShift, weekendShare, bar: 0.4, "\(percent(weekendShare)) on weekends")
        consider(.modelHopper, Double(usedModels.count), bar: 15, "\(usedModels.count) models used")
        titles.sort { ($0.score, $1.kind.rawValue) > ($1.score, $0.kind.rawValue) }
        // Below every bar the year was a regular one, and saying so beats a title nobody earned.
        if (titles.first?.score ?? 0) < 1 {
            titles.insert(Title(kind: .regular, reason: "\(active.count) active days", score: 1), at: 0)
        }
        self.titles = titles
    }

    /// Months for a long history, weeks or days for a short one, so there are always bars to compare.
    private static func spend(_ days: [Day], calendar: Calendar) -> Spend? {
        guard days.reduce(0, { $0 + $1.cost }) >= 1 else { return nil }
        let unit: Unit = days.count > 75 ? .month : days.count > 21 ? .week : .day
        var weeks = calendar
        weeks.firstWeekday = 2
        var periods: [(start: Date, cost: Double)] = []
        for day in days {
            let start = switch unit {
            case .day: day.start
            case .week: weeks.dateInterval(of: .weekOfYear, for: day.start)?.start ?? day.start
            case .month: calendar.dateInterval(of: .month, for: day.start)?.start ?? day.start
            }
            if periods.last?.start != start { periods.append((start, 0)) }
            periods[periods.count - 1].cost += day.cost
        }
        guard periods.count > 1 else { return nil }
        return Spend(unit: unit, periods: periods, peak: periods.indices.max { periods[$0].cost < periods[$1].cost } ?? 0)
    }

    private static func streak(_ days: [Day]) -> Streak? {
        var best: ClosedRange<Int>?
        var start: Int?
        for (i, day) in days.enumerated() {
            guard day.active else { start = nil; continue }
            let from = start ?? i
            start = from
            if i - from + 1 > (best?.count ?? 0) { best = from...i }
        }
        return best.flatMap { $0.count >= 3 ? Streak(range: $0) : nil }
    }

    private static func hottest(_ active: [Day], records: [WrappedRecord], hour: (Date) -> Int, day: (Date) -> Date) -> Hottest? {
        guard active.count >= minActiveDays, let top = active.max(by: { $0.cost < $1.cost }), top.cost >= 1 else { return nil }
        let costs = active.map(\.cost).sorted()
        let median = (costs[(costs.count - 1) / 2] + costs[costs.count / 2]) / 2
        guard median > 0, top.cost / median >= 1.5 else { return nil }
        var hours = [Double](repeating: 0, count: 24)
        for r in records where day(r.date) == top.start { hours[hour(r.date)] += r.cost }
        return Hottest(day: top.start, cost: top.cost, hours: hours, times: top.cost / median)
    }

    /// The minute most different sessions made a request in. `records` are sorted.
    private static func parallel(_ records: [WrappedRecord]) -> Parallel? {
        let key = { (r: WrappedRecord) in r.session.map { "\(r.provider.rawValue)|\($0)" } }
        var best: (minute: Int, sessions: Set<String>) = (0, [])
        var current: (minute: Int, sessions: Set<String>) = (0, [])
        for r in records {
            guard let session = key(r) else { continue }
            let minute = Int((r.date.timeIntervalSince1970 / 60).rounded(.down))
            if minute != current.minute { current = (minute, []) }
            current.sessions.insert(session)
            if current.sessions.count > best.sessions.count { best = current }
        }
        guard best.sessions.count >= 3 else { return nil }
        let at = Date(timeIntervalSince1970: Double(best.minute) * 60)
        let window = DateInterval(start: at - 30 * 60, end: at + 31 * 60)
        var spans: [String: DateInterval] = [:]
        for r in records where window.contains(r.date) {
            guard let session = key(r), best.sessions.contains(session) else { continue }
            let from = spans[session]?.start ?? r.date
            spans[session] = DateInterval(start: from, end: max(from, r.date))
        }
        let sessions = spans.sorted { ($0.value.start, $0.value.end, $0.key) < ($1.value.start, $1.value.end, $1.key) }.map(\.value)
        return Parallel(at: at, sessions: sessions, window: window)
    }

    /// The longest stretch in which the next request always came before a break. `records` are sorted.
    private static func nonstop(_ records: [WrappedRecord]) -> DateInterval? {
        guard let first = records.first else { return nil }
        var start = first.date, previous = first.date
        var best = DateInterval(start: start, end: start)
        for r in records {
            if r.date.timeIntervalSince(previous) > breakLength { start = r.date }
            previous = r.date
            if previous.timeIntervalSince(start) > best.duration { best = DateInterval(start: start, end: previous) }
        }
        return best.duration >= 2 * 3600 ? best : nil
    }
}

// MARK: - Reading

extension UsageDatabase {
    /// Whether the year has enough in it to be worth telling. Cheap: runs on every usage load.
    func hasWrapped(_ year: Int) throws -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        return try SQLiteConnection(path: path, flags: SQLITE_OPEN_READONLY).scalarInt("""
        SELECT COUNT(*) FROM (SELECT DISTINCT day FROM usage
        WHERE day >= '\(year)-01-01' AND day < '\(year + 1)-01-01' LIMIT \(WrappedReport.minActiveDays))
        """) >= WrappedReport.minActiveDays
    }

    /// Synchronous and slow on a long history; call off the main actor.
    func wrapped(_ year: Int, rates: ModelRates) throws -> WrappedReport {
        guard let interval = WrappedSeason.interval(year), FileManager.default.fileExists(atPath: path) else {
            return WrappedReport(year: year, records: [])
        }
        let conn = try SQLiteConnection(path: path, flags: SQLITE_OPEN_READONLY)
        let find = try conn.prepare("""
        SELECT ts_ms, provider, model, session_id, cost_usd, input, cache_read, cache_write, output,
               rate_model, speed, reported_cost
        FROM usage WHERE ts_ms >= ? AND ts_ms < ?
        """)
        defer { sqlite3_finalize(find) }
        sqlite3_bind_int64(find, 1, Int64(interval.start.timeIntervalSince1970 * 1000))
        sqlite3_bind_int64(find, 2, Int64(interval.end.timeIntervalSince1970 * 1000))
        func text(_ i: Int32) -> String? { sqlite3_column_text(find, i).map { String(cString: $0) } }
        var records: [WrappedRecord] = []
        while true {
            let rc = sqlite3_step(find)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw UsageDatabaseError.query(conn.message) }
            guard let provider = text(1).flatMap(ProviderID.init) else { continue }
            let model = text(2) ?? ""
            let cost = sqlite3_column_double(find, 4)
            let input = sqlite3_column_int64(find, 5), cached = sqlite3_column_int64(find, 6)
            let read = input + cached + sqlite3_column_int64(find, 7), written = sqlite3_column_int64(find, 8)
            var uncached: Double?
            // A price the provider billed says nothing about what the cache took off it.
            if sqlite3_column_type(find, 11) == SQLITE_NULL, cost > 0 {
                let list = rates.cost(model: model, rateModel: text(9), speed: text(10).flatMap(Speed.init) ?? .standard,
                                      uncached: read, cached: 0, cacheCreation: 0, output: written, reported: nil)
                if list > 0 { uncached = list }
            }
            records.append(WrappedRecord(
                date: Date(timeIntervalSince1970: Double(sqlite3_column_int64(find, 0)) / 1000), provider: provider,
                model: model, session: text(3).flatMap { $0.isEmpty ? nil : $0 }, cost: cost, read: read, cached: cached,
                written: written, uncachedCost: uncached))
        }
        return WrappedReport(year: year, records: records)
    }
}
