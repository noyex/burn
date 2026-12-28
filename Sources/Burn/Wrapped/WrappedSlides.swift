import SwiftUI

enum WrappedSlide: String, CaseIterable, Identifiable {
    case start, spend, providers, mainModel, hours, streak, hottest, parallel, nonstop, cache, books, title, finale

    var id: String { rawValue }

    /// Seconds the slide stays before the next one.
    var duration: Double {
        switch self {
        case .start, .hottest, .title: 7
        default: 8
        }
    }

    /// The slides this year has enough history for, in order.
    static func all(for report: WrappedReport) -> [WrappedSlide] {
        allCases.filter { slide in
            switch slide {
            case .start, .title, .finale: true
            case .spend: report.spend != nil
            case .providers: report.providers.count > 1
            case .mainModel: report.mainModel != nil
            case .hours: report.hours != nil
            case .streak: report.streak != nil
            case .hottest: report.hottest != nil
            case .parallel: report.parallel != nil
            case .nonstop: report.nonstop != nil
            case .cache: report.cache != nil
            case .books: report.books != nil
            }
        }
    }

    func look(_ report: WrappedReport) -> WrappedLook {
        switch self {
        case .start, .providers, .finale: WrappedLook(fill: .base, ink: .text)
        case .spend, .cache: WrappedLook(fill: .accent, ink: .accentInk)
        case .mainModel: Self.look(report.mainModel?.ranking.first?.model.provider ?? .claude)
        case .hours, .books: WrappedLook(fill: .lavender, ink: .lavenderInk)
        case .streak, .nonstop: WrappedLook(fill: .mono, ink: .monoInk)
        case .hottest, .title: WrappedLook(fill: .coral, ink: .coralInk)
        case .parallel: WrappedLook(fill: .sky, ink: .skyInk)
        }
    }

    static func look(_ p: ProviderID) -> WrappedLook {
        let tokens = p.brandColor.tokens
        return WrappedLook(fill: tokens.fill, ink: tokens.ink)
    }
}

/// Every slide but the last one, which has its own controls.
struct WrappedSlideView: View {
    let slide: WrappedSlide
    let report: WrappedReport
    let metrics: WrappedMetrics

    var body: some View {
        Group {
            switch slide {
            case .start: StartSlide(report: report, metrics: metrics)
            case .spend: if let spend = report.spend { SpendSlide(report: report, spend: spend, metrics: metrics) }
            case .providers: ProvidersSlide(report: report, metrics: metrics)
            case .mainModel: if let main = report.mainModel { MainModelSlide(report: report, main: main, metrics: metrics) }
            case .hours: if let hours = report.hours { HoursSlide(hours: hours, metrics: metrics) }
            case .streak: if let streak = report.streak { StreakSlide(report: report, streak: streak, metrics: metrics) }
            case .hottest: if let hottest = report.hottest { HottestSlide(hottest: hottest, metrics: metrics) }
            case .parallel: if let parallel = report.parallel { ParallelSlide(parallel: parallel, metrics: metrics) }
            case .nonstop: if let run = report.nonstop { NonstopSlide(run: run, metrics: metrics) }
            case .cache: if let cache = report.cache { CacheSlide(cache: cache, metrics: metrics) }
            case .books: if let books = report.books { BooksSlide(report: report, books: books, metrics: metrics) }
            case .title: TitleSlide(report: report, metrics: metrics)
            case .finale: EmptyView()
            }
        }
        .environment(\.wrappedLook, slide.look(report))
    }
}

// MARK: - Slides

private struct StartSlide: View {
    let report: WrappedReport
    let metrics: WrappedMetrics
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        let since = report.days.first.map { WrappedFormat.longDay($0.start) } ?? ""
        WrappedPage(metrics: metrics, title: "\(WrappedFormat.tokens(report.tokens, at: 1)) tokens since \(since).",
                    counting: { "\(WrappedFormat.tokens(report.tokens, at: $0)) tokens since \(since)." }, bleed: true) {
            VStack(spacing: 10) {
                Columns(values: report.days.map { Double($0.tokens) }, idle: { $0 == 0 },
                        marked: { $0 == report.days.indices.max { report.days[$0].tokens < report.days[$1].tokens } })
                HStack {
                    WrappedLabel(report.days.first.map { WrappedFormat.shortDay($0.start) } ?? "", metrics)
                    Spacer()
                    WrappedLabel(report.days.last.map { WrappedFormat.shortDay($0.start) } ?? "", metrics)
                }
                .padding(.horizontal, metrics.margin)
                .settle(delay: 0.5)
            }
        }
    }
}

private struct SpendSlide: View {
    let report: WrappedReport
    let spend: WrappedReport.Spend
    let metrics: WrappedMetrics

    var body: some View {
        let peak = spend.periods[spend.peak]
        let name = switch spend.unit {
        case .month: WrappedFormat.month(peak.start)
        case .week: "The week of \(WrappedFormat.longDay(peak.start))"
        case .day: WrappedFormat.longDay(peak.start)
        }
        WrappedPage(metrics: metrics, title: "That's \(WrappedFormat.money(report.cost, at: 1)) at API prices.",
                    line: "\(name) cost the most: \(WrappedFormat.money(peak.cost)).",
                    counting: { "That's \(WrappedFormat.money(report.cost, at: $0)) at API prices." }) {
            LabeledColumns(values: spend.periods.map(\.cost), marked: spend.peak, metrics: metrics,
                           value: { WrappedFormat.money($0) },
                           label: { i in
                               let start = spend.periods[i].start
                               return spend.unit == .month ? WrappedFormat.shortMonth(start) : WrappedFormat.shortDay(start)
                           })
        }
    }
}

private struct ProvidersSlide: View {
    let report: WrappedReport
    let metrics: WrappedMetrics
    @PanelTheme private var theme

    var body: some View {
        let top = report.providers[0]
        let total = report.providers.reduce(0) { $0 + $1.cost }
        WrappedPage(metrics: metrics, title: "\(top.provider.name) was \(WrappedFormat.percent(top.cost / total)) of it.") {
            GeometryReader { geo in
                let widths = WrappedLayout.widths(report.providers.map { $0.cost / total }, in: geo.size.width, gap: theme.gap, least: 128)
                HStack(spacing: theme.gap) {
                    ForEach(Array(report.providers.enumerated()), id: \.element.provider) { i, item in
                        block(item.provider, cost: item.cost, share: item.cost / total, big: widths[i] > 260)
                            .frame(width: widths[i])
                            .settle(delay: 0.25 + Double(i) * 0.09)
                    }
                }
            }
        }
    }

    private func block(_ p: ProviderID, cost: Double, share: Double, big: Bool) -> some View {
        let ink = theme.ink(p)
        let size = big ? metrics.headline * 0.82 : metrics.headline * 0.42
        return VStack(alignment: .leading, spacing: 2) {
            ProviderGlyph(provider: p, size: big ? 30 : 22, color: ink)
            Spacer(minLength: 0)
            Text(WrappedFormat.money(cost)).font(theme.font(size, .display)).kerning(-size * 0.03).monospacedDigit()
            Text("\(p.name) \(WrappedFormat.percent(share))").font(theme.font(metrics.label)).opacity(0.75)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .foregroundStyle(ink)
        .padding(big ? 22 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .themedFill(p.brandColor.tokens.fill, in: theme.blockShape, theme: theme)
    }
}

enum WrappedLayout {
    /// Shares of the width, with room for the numbers in the smallest block.
    static func widths(_ shares: [Double], in width: CGFloat, gap: CGFloat, least: CGFloat) -> [CGFloat] {
        let room = max(width - gap * CGFloat(shares.count - 1), 0)
        let least = min(least, room / CGFloat(max(shares.count, 1)))
        var small: Set<Int> = []
        while true {
            let rest = shares.indices.filter { !small.contains($0) }
            let total = max(rest.reduce(0) { $0 + shares[$1] }, 0.0001)
            let left = room - least * CGFloat(small.count)
            // Room given to the small blocks can push the next one below the least.
            let more = rest.filter { left * shares[$0] / total < least }
            if more.isEmpty { return shares.indices.map { small.contains($0) ? least : left * shares[$0] / total } }
            small.formUnion(more)
        }
    }
}

private struct MainModelSlide: View {
    let report: WrappedReport
    let main: WrappedReport.MainModel
    let metrics: WrappedMetrics
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        let top = main.ranking[0]
        WrappedPage(metrics: metrics, title: "\(top.model.name) was your main model.",
                    line: "It cost the most on \(top.days) of \(WrappedFormat.days(report.activeDays)). You used \(main.count == 1 ? "one model" : "\(main.count) models").") {
            let shown = Array(main.ranking.prefix(5))
            let size = metrics.line * 1.15
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.model) { i, item in
                    GridRow {
                        Text(item.model.name).font(theme.font(size, i == 0 ? .bold : .medium)).lineLimit(1).fixedSize()
                        Unfold(delay: 0.25 + Double(i) * 0.07, duration: 0.8) { t in
                            GeometryReader { geo in
                                HStack(spacing: 10) {
                                    theme.smallShape.fill(i == 0 ? look.mark(theme) : look.track(theme))
                                        .frame(width: max((geo.size.width - 90) * Double(item.days) / Double(top.days), 4))
                                        .scaleEffect(x: t, anchor: .leading)
                                    Text(WrappedFormat.days(item.days)).font(theme.font(metrics.label, i == 0 ? .bold : .medium))
                                        .monospacedDigit().fixedSize().opacity(i == 0 ? t : 0.75 * t)
                                }
                                .animation(theme.motionEnabled ? .timingCurve(0.22, 1, 0.36, 1, duration: 0.8).delay(0.25 + Double(i) * 0.07) : nil, value: t)
                            }
                        }
                        .padding(.vertical, 7)
                    }
                    .frame(maxHeight: 74)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct HoursSlide: View {
    let hours: WrappedReport.Hours
    let metrics: WrappedMetrics

    var body: some View {
        WrappedPage(metrics: metrics, title: "You peak at \(WrappedFormat.hour(hours.busiest)).",
                    line: "\(WrappedFormat.percent(hours.night)) of your requests came between 10 PM and 6 AM.") {
            VStack(spacing: 10) {
                Columns(values: hours.requests.map(Double.init), gap: 5, idle: { _ in false }, marked: { $0 == hours.busiest })
                HourAxis(metrics: metrics)
            }
        }
    }
}

private struct StreakSlide: View {
    let report: WrappedReport
    let streak: WrappedReport.Streak
    let metrics: WrappedMetrics
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        let first = report.days[streak.range.lowerBound].start, last = report.days[streak.range.upperBound].start
        WrappedPage(metrics: metrics, title: "\(streak.length) days in a row.",
                    line: "\(WrappedFormat.longDay(first)) to \(WrappedFormat.longDay(last)). \(report.activeDays) active days in total.") {
            GeometryReader { geo in
                // 0 is Monday.
                let offset = (Calendar.wrapped.component(.weekday, from: report.days[0].start) + 5) % 7
                let weeks = (offset + report.days.count + 6) / 7
                let gap: CGFloat = weeks > 30 ? 3 : 4
                let labels = metrics.label + 14
                let width = min((geo.size.width + gap) / CGFloat(weeks) - gap, 64)
                // A full year makes narrow columns, so the days stretch to use the height.
                let cell = CGSize(width: width, height: min((geo.size.height - labels + gap) / 7 - gap, width * 2.6))
                let places = report.days.indices.map { $0 + offset }
                let radius = min(theme.style.radius, width * 0.24)
                VStack(alignment: .leading, spacing: 10) {
                    Unfold(duration: 1.2) { t in
                        ZStack {
                            shape(places.filter { !report.days[$0 - offset].active }, weeks, cell, gap, radius, t)
                                .fill(look.inkColor(theme).opacity(0.1))
                            shape(places.filter { report.days[$0 - offset].active && !streak.range.contains($0 - offset) }, weeks, cell, gap, radius, t)
                                .fill(look.inkColor(theme).opacity(0.38))
                            shape(streak.range.map { $0 + offset }, weeks, cell, gap, radius, t)
                                .fill(look.mark(theme))
                        }
                    }
                    .frame(width: CGFloat(weeks) * (cell.width + gap) - gap, height: 7 * (cell.height + gap) - gap)
                    .accessibilityHidden(true)
                    ZStack(alignment: .topLeading) {
                        ForEach(months(offset: offset, weeks: weeks), id: \.week) { month in
                            WrappedLabel(month.name, metrics).offset(x: CGFloat(month.week) * (cell.width + gap))
                        }
                    }
                    .settle(delay: 0.5)
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func shape(_ cells: [Int], _ weeks: Int, _ cell: CGSize, _ gap: CGFloat, _ radius: CGFloat, _ t: Double) -> CalendarShape {
        CalendarShape(cells: cells, weeks: weeks, cell: cell, gap: gap, radius: radius, t: t)
    }

    /// Months at the week they start in, dropped where two names would touch.
    private func months(offset: Int, weeks: Int) -> [(week: Int, name: String)] {
        var out: [(week: Int, name: String)] = []
        var previous = -1
        for (i, day) in report.days.enumerated() {
            let month = Calendar.wrapped.component(.month, from: day.start)
            guard month != previous else { continue }
            previous = month
            let week = (i + offset) / 7
            if let last = out.last, week - last.week < 3 {
                // The first month can be a few days long; its neighbor says more.
                if out.count == 1 { out[0] = (week, WrappedFormat.shortMonth(day.start)) }
                continue
            }
            if week < weeks - 1 || out.isEmpty { out.append((week, WrappedFormat.shortMonth(day.start))) }
        }
        return out
    }
}

private struct HottestSlide: View {
    let hottest: WrappedReport.Hottest
    let metrics: WrappedMetrics

    var body: some View {
        let peak = hottest.hours.indices.max { hottest.hours[$0] < hottest.hours[$1] } ?? 0
        let times = hottest.times >= 10 ? "\(Int(hottest.times.rounded()))" : String(format: "%.1f", hottest.times)
        WrappedPage(metrics: metrics, title: "\(WrappedFormat.longDay(hottest.day)) burned \(WrappedFormat.money(hottest.cost)).",
                    line: "\(times) times a normal day. \(WrappedFormat.money(hottest.hours[peak])) of it went in one hour, at \(WrappedFormat.hour(peak)).") {
            VStack(spacing: 10) {
                Columns(values: hottest.hours, gap: 5, idle: { $0 == 0 }, marked: { $0 == peak })
                HourAxis(metrics: metrics)
            }
        }
    }
}

private struct ParallelSlide: View {
    let parallel: WrappedReport.Parallel
    let metrics: WrappedMetrics
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        let window = parallel.window
        let at = parallel.at.addingTimeInterval(30).timeIntervalSince(window.start) / window.duration
        WrappedPage(metrics: metrics, title: "\(parallel.sessions.count) sessions in the same minute.",
                    line: "\(WrappedFormat.longDay(parallel.at)), \(WrappedFormat.time(parallel.at)).") {
            VStack(spacing: 10) {
                GeometryReader { geo in
                    let row = min(geo.size.height / CGFloat(parallel.sessions.count), 26)
                    let height = row * CGFloat(parallel.sessions.count)
                    ZStack(alignment: .topLeading) {
                        Unfold(duration: 1.4) { t in
                            SessionsShape(spans: parallel.sessions.map { s in
                                let from = s.start.timeIntervalSince(window.start) / window.duration
                                return from...max(from, s.end.timeIntervalSince(window.start) / window.duration)
                            }, row: row, radius: min(theme.style.radius, 3), t: t)
                            .fill(look.inkColor(theme).opacity(0.55))
                        }
                        Rectangle().fill(look.inkColor(theme)).frame(width: 2)
                            .offset(x: geo.size.width * at - 1)
                            .settle(delay: 0.7)
                    }
                    .frame(height: height)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .accessibilityHidden(true)
                HStack {
                    WrappedLabel(WrappedFormat.time(window.start), metrics).frame(maxWidth: .infinity, alignment: .leading)
                    WrappedLabel(WrappedFormat.time(parallel.at), metrics, strong: true)
                    WrappedLabel(WrappedFormat.time(window.end), metrics).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .settle(delay: 0.5)
            }
        }
    }
}

private struct NonstopSlide: View {
    let run: DateInterval
    let metrics: WrappedMetrics
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        let end = WrappedFormat.end(of: run)
        WrappedPage(metrics: metrics, title: "\(Format.minutes(Int(run.duration / 60))) without a break.",
                    line: "\(WrappedFormat.longDay(run.start)), \(WrappedFormat.time(run.start)) to \(end). Never 15 minutes without a request.") {
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height) - metrics.label * 3.6
                let width = side * 0.15
                let parts = Calendar.wrapped.dateComponents([.hour, .minute], from: run.start)
                let from = (Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60) / 24
                ZStack {
                    Circle().inset(by: width / 2).stroke(look.inkColor(theme).opacity(0.14), lineWidth: width)
                    Unfold(duration: 1.2) { t in
                        Circle().inset(by: width / 2)
                            .trim(from: 0, to: min(run.duration / 86_400, 1) * t)
                            .stroke(look.mark(theme), lineWidth: width)
                            .rotationEffect(.degrees(from * 360 - 90))
                    }
                    ForEach([0, 6, 12, 18], id: \.self) { hour in
                        let angle = Double(hour) / 24 * 2 * .pi
                        WrappedLabel(WrappedFormat.hour(hour), metrics)
                            .offset(x: sin(angle) * (side / 2 + metrics.label * 2.4), y: -cos(angle) * (side / 2 + metrics.label))
                    }
                }
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
            }
        }
    }
}

private struct CacheSlide: View {
    let cache: WrappedReport.Cache
    let metrics: WrappedMetrics
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        WrappedPage(metrics: metrics, title: "The cache saved you \(WrappedFormat.money(cache.saved)).",
                    line: "\(WrappedFormat.percent(cache.share)) of what your agents read came from it."
                        + (cache.partial ? " Requests with a price set by the provider aren't in the bars." : ""),
                    counting: { "The cache saved you \(WrappedFormat.money(cache.saved, at: $0))." }) {
            VStack(alignment: .leading, spacing: theme.gap) {
                bar("Without the cache", cache.without, delay: 0.25, strong: false)
                bar("With the cache", cache.with, delay: 0.4, strong: true)
            }
            .frame(maxHeight: 420, alignment: .bottom)
        }
    }

    private func bar(_ name: String, _ cost: Double, delay: Double, strong: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(WrappedFormat.money(cost)).font(theme.font(metrics.headline * 0.5, .display)).monospacedDigit()
                WrappedLabel(name, metrics)
            }
            .settle(delay: delay)
            GeometryReader { geo in
                Unfold(delay: delay, duration: 0.8) { t in
                    theme.smallShape.fill(strong ? look.mark(theme) : look.track(theme))
                        .frame(width: max(geo.size.width * cost / cache.without, 4))
                        .scaleEffect(x: t, anchor: .leading)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

private struct BooksSlide: View {
    let report: WrappedReport
    let books: WrappedReport.Books
    let metrics: WrappedMetrics
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        WrappedPage(metrics: metrics, title: "Your agents wrote \(books.title) \(WrappedFormat.count(books.copies)) times.",
                    line: "\(Format.tokens(report.written)) tokens of output, about as many words as that many copies.") {
            GeometryReader { geo in
                let (shelves, count, each) = Self.shelves(books.copies, width: geo.size.width)
                VStack(alignment: .leading, spacing: 8) {
                    Unfold(duration: 1.3) { t in
                        ZStack(alignment: .topLeading) {
                            ShelvesShape(count: count, shelves: shelves, gap: 14, t: t).fill(look.inkColor(theme).opacity(0.82))
                            VStack(spacing: 14) {
                                ForEach(0..<shelves, id: \.self) { _ in
                                    Rectangle().fill(look.track(theme)).frame(height: 3).frame(maxHeight: .infinity, alignment: .bottom)
                                }
                            }
                        }
                    }
                    if each > 1 { WrappedLabel("Each book is \(each) copies", metrics) }
                }
                .accessibilityHidden(true)
            }
        }
    }

    /// Enough shelves for spines you can tell apart; past four, one spine stands for several copies.
    static func shelves(_ copies: Int, width: CGFloat) -> (shelves: Int, count: Int, each: Int) {
        let perShelf = max(Int(width / 8), 1)
        let each = max(1, Int((Double(copies) / Double(perShelf * 4)).rounded(.up)))
        let count = max(copies / each, 1)
        return (min(4, max(1, Int((Double(count) / Double(perShelf)).rounded(.up)))), count, each)
    }
}

private struct TitleSlide: View {
    let report: WrappedReport
    let metrics: WrappedMetrics
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        WrappedPage(metrics: metrics, title: "Your title: \(report.title.kind.name).") {
            let size = metrics.headline * 0.52
            VStack(spacing: 0) {
                ForEach(Array(report.titles.prefix(6).enumerated()), id: \.element.kind) { i, title in
                    HStack(alignment: .firstTextBaseline) {
                        Text(title.kind.name).font(theme.font(size, .display)).kerning(-size * 0.02)
                        Spacer(minLength: 16)
                        Text(title.reason).font(theme.font(metrics.line, i == 0 ? .bold : .medium)).monospacedDigit()
                    }
                    .lineLimit(1)
                    .opacity(i == 0 ? 1 : 0.68)
                    .frame(maxHeight: size * 2.4)
                    .settle(delay: 0.3 + Double(i) * 0.07)
                    if i < min(report.titles.count, 6) - 1 {
                        Rectangle().fill(look.inkColor(theme).opacity(0.2)).frame(height: 1)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}

// MARK: - Charts

/// Columns with one of them told apart.
private struct Columns: View {
    let values: [Double]
    var gap: CGFloat?
    let idle: (Double) -> Bool
    let marked: (Int) -> Bool
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        GeometryReader { geo in
            let most = max(values.max() ?? 0, 0.0001)
            let step = geo.size.width / CGFloat(max(values.count, 1))
            let gap = gap ?? min(max(step * 0.2, 0.5), 6)
            let radius = min(theme.style.radius, 4)
            Unfold(duration: 1.1) { t in
                ZStack {
                    shape(most, gap, radius, t) { !marked($0) }.fill(look.inkColor(theme).opacity(0.5))
                    shape(most, gap, radius, t, only: marked).fill(look.mark(theme))
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func shape(_ most: Double, _ gap: CGFloat, _ radius: CGFloat, _ t: Double, only: (Int) -> Bool) -> ColumnsShape {
        ColumnsShape(values: values.enumerated().map { only($0) && !idle($1) ? $1 / most : nil }, gap: gap, radius: radius, t: t)
    }
}

/// A few wide columns with their value on top and their name below.
private struct LabeledColumns: View {
    let values: [Double]
    let marked: Int
    let metrics: WrappedMetrics
    let value: (Double) -> String
    let label: (Int) -> String
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        GeometryReader { geo in
            let most = max(values.max() ?? 0, 0.0001)
            let step = geo.size.width / CGFloat(max(values.count, 1))
            let room = geo.size.height - metrics.label * 3.6 - 16
            // Names that would touch are left out, but never the marked one's.
            let every = max(1, Int((metrics.label * 4.6 / step).rounded(.up)))
            HStack(alignment: .bottom, spacing: min(step * 0.12, 12)) {
                ForEach(values.indices, id: \.self) { i in
                    let named = i == marked || (i % every == 0 && abs(i - marked) >= every)
                    VStack(spacing: 8) {
                        WrappedLabel(value(values[i]), metrics, strong: i == marked)
                            .opacity(named ? 1 : 0)
                            .settle(delay: 0.5 + Double(i) * 0.03)
                        Unfold(delay: 0.2 + Double(i) * 0.04, duration: 0.8) { t in
                            theme.smallShape.fill(i == marked ? look.mark(theme) : look.track(theme))
                                .frame(height: max(room * values[i] / most, 4))
                                .scaleEffect(y: t, anchor: .bottom)
                        }
                        WrappedLabel(label(i), metrics, strong: i == marked).opacity(named ? 1 : 0)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

private struct HourAxis: View {
    let metrics: WrappedMetrics

    var body: some View {
        HStack(spacing: 0) {
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                WrappedLabel(WrappedFormat.hour(hour), metrics).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .settle(delay: 0.5)
    }
}
