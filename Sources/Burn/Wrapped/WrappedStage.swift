import SwiftUI

extension EnvironmentValues {
    /// Draws every slide as it ends up, with nothing moving: for images and tests.
    @Entry var wrappedStill = false
    /// The colors of the slide being drawn.
    @Entry var wrappedLook = WrappedLook(fill: .base, ink: .text)
}

/// The theme tokens one slide is painted with. Every slide takes a pair the theme already has, so
/// a theme restyles the whole story.
struct WrappedLook: Equatable {
    let fill: ThemeToken
    let ink: ThemeToken

    @MainActor func inkColor(_ theme: Theme) -> Color { theme.color(ink) }
    /// Quiet parts of a chart, next to the one the sentence is about.
    @MainActor func track(_ theme: Theme) -> Color { inkColor(theme).opacity(0.26) }

    /// The part of the chart the sentence is about: a highlight where it reads on this fill, else the ink.
    @MainActor func mark(_ theme: Theme) -> Color {
        guard fill == .base || fill == .mono, let back = theme.style.color(fill, dark: theme.scheme == .dark) else {
            return inkColor(theme)
        }
        let readable = [ThemeToken.accent, .coral].first { token in
            guard let color = theme.style.color(token, dark: theme.scheme == .dark) else { return false }
            let (a, b) = (color.luminance + 0.05, back.luminance + 0.05)
            return max(a, b) / min(a, b) >= 2.8
        }
        return readable.map(theme.color) ?? inkColor(theme)
    }
}

/// Sizes a slide takes from the window.
struct WrappedMetrics {
    let size: CGSize

    static func clamp(_ low: CGFloat, _ value: CGFloat, _ high: CGFloat) -> CGFloat { min(max(value, low), high) }

    var margin: CGFloat { Self.clamp(28, size.width * 0.048, 88) }
    /// Below the window's buttons.
    var top: CGFloat { Self.clamp(46, size.height * 0.085, 88) }
    /// Above the player's buttons.
    var bottom: CGFloat { 36 + WrappedPlayerBar.inset + 22 }
    var headline: CGFloat { Self.clamp(32, min(size.width * 0.06, size.height * 0.1), 112) }
    var line: CGFloat { Self.clamp(15, min(size.width * 0.021, size.height * 0.033), 34) }
    var label: CGFloat { Self.clamp(13, size.width * 0.0145, 19) }
}

/// One sentence on top and one chart in all the room left under it.
struct WrappedPage<Chart: View>: View {
    let metrics: WrappedMetrics
    let title: String
    var line: String?
    /// Set to count a number up inside the title: from 0 to 1, what the title reads.
    var counting: ((Double) -> String)?
    /// The chart runs to both edges of the window.
    var bleed = false
    @ViewBuilder let chart: () -> Chart

    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: metrics.line * 0.6) {
                Group {
                    if let counting { CountingText(final: title, text: counting) } else { Text(title) }
                }
                .font(theme.font(metrics.headline, .display))
                .kerning(-metrics.headline * 0.03)
                .lineSpacing(-metrics.headline * 0.08)
                .accessibilityAddTraits(.isHeader)
                .settle(delay: 0.1)
                if let line {
                    Text(line).font(theme.font(metrics.line)).opacity(0.72).settle(delay: 0.24)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, metrics.margin)
            chart()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.top, WrappedMetrics.clamp(18, metrics.size.height * 0.05, 48))
                .padding(.horizontal, bleed ? 0 : metrics.margin)
        }
        .foregroundStyle(look.inkColor(theme))
        .padding(.top, metrics.top)
        .padding(.bottom, metrics.bottom)
        .frame(width: metrics.size.width, height: metrics.size.height, alignment: .topLeading)
    }
}

struct WrappedLabel: View {
    let text: String
    let metrics: WrappedMetrics
    var strong = false

    @PanelTheme private var theme

    init(_ text: String, _ metrics: WrappedMetrics, strong: Bool = false) {
        self.text = text
        self.metrics = metrics
        self.strong = strong
    }

    var body: some View {
        Text(text)
            .font(theme.font(metrics.label, strong ? .bold : .medium))
            .monospacedDigit()
            .opacity(strong ? 1 : 0.72)
            .lineLimit(1)
            .fixedSize()
    }
}

// MARK: - Motion

/// Runs from 0 to 1 once the slide is on screen, and hands the value to what it draws.
struct Unfold<Content: View>: View {
    var delay = 0.2
    var duration = 1.0
    @ViewBuilder let content: (Double) -> Content

    @Environment(\.wrappedStill) private var still
    @PanelTheme private var theme
    @State private var shown = false

    var body: some View {
        content(shown || still ? 1 : 0)
            .onAppear {
                withAnimation(theme.motionEnabled ? .linear(duration: duration * theme.style.motion.durationScale).delay(delay) : nil) {
                    shown = true
                }
            }
    }
}

private struct Settle: ViewModifier {
    let delay: Double
    @Environment(\.wrappedStill) private var still
    @PanelTheme private var theme
    @State private var shown = false

    func body(content: Content) -> some View {
        let on = shown || still
        content
            .opacity(on ? 1 : 0)
            .blur(radius: on ? 0 : 5)
            .offset(y: on ? 0 : 14)
            .onAppear {
                withAnimation(theme.motionEnabled
                    ? .timingCurve(0.22, 1, 0.36, 1, duration: 0.6 * theme.style.motion.durationScale).delay(delay) : nil) {
                    shown = true
                }
            }
    }
}

extension View {
    /// Fades, sharpens and slides the view into place when its slide appears.
    func settle(delay: Double) -> some View { modifier(Settle(delay: delay)) }
}

/// Text whose number runs up to its final value, over the space the final text takes.
private struct CountingText: View {
    let final: String
    let text: (Double) -> String

    var body: some View {
        // Same digits as the running text, or the two would break into lines differently.
        Text(final).monospacedDigit().hidden().overlay(alignment: .topLeading) {
            Unfold(delay: 0.15, duration: 1.1) { t in Frame(t: t, final: final, text: text) }
        }
        .accessibilityRepresentation { Text(final) }
    }

    private struct Frame: View, Animatable {
        var t: Double
        let final: String
        let text: (Double) -> String
        // Only read while the view is drawn, on the main actor.
        nonisolated var animatableData: Double {
            get { t }
            set { t = newValue }
        }
        var body: some View { Text(t >= 1 ? final : text(1 - pow(1 - t, 4))).monospacedDigit() }
    }
}

/// How far item `i` of `n` has come at time `t` when each starts a little after the one before.
private func staggered(_ i: Int, of n: Int, at t: Double, spread: Double = 0.5) -> Double {
    let start = n > 1 ? Double(i) / Double(n - 1) * spread : 0
    let local = min(max((t - start) / (1 - spread), 0), 1)
    return 1 - pow(1 - local, 4)
}

// MARK: - Marks

/// Columns that grow from the baseline, left to right. Nil leaves a place empty, so two of these
/// over each other can color some columns apart.
struct ColumnsShape: Shape {
    /// 0...1 of the full height.
    let values: [Double?]
    var gap: CGFloat
    var radius: CGFloat
    /// The least a column stands, so a small day still shows.
    var least: CGFloat = 2
    var t: Double

    var animatableData: Double {
        get { t }
        set { t = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !values.isEmpty else { return path }
        let step = (rect.width + gap) / CGFloat(values.count)
        let width = max(step - gap, 0.5)
        for (i, value) in values.enumerated() {
            guard let value else { continue }
            let height = max(rect.height * value, least) * staggered(i, of: values.count, at: t)
            guard height > 0 else { continue }
            let r = min(radius, width / 2, height)
            path.addRoundedRect(in: CGRect(x: rect.minX + CGFloat(i) * step, y: rect.maxY - height, width: width, height: height),
                                cornerRadii: .init(topLeading: r, topTrailing: r), style: .continuous)
        }
        return path
    }
}

/// Days as cells: a column per week, Monday on top.
struct CalendarShape: Shape {
    /// Place in the grid, counted down the weeks.
    let cells: [Int]
    let weeks: Int
    let cell: CGSize
    let gap: CGFloat
    let radius: CGFloat
    var t: Double

    var animatableData: Double {
        get { t }
        set { t = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for place in cells {
            let (week, weekday) = (place / 7, place % 7)
            let grown = staggered(week, of: weeks, at: t, spread: 0.7)
            guard grown > 0 else { continue }
            let box = CGRect(x: rect.minX + CGFloat(week) * (cell.width + gap), y: rect.minY + CGFloat(weekday) * (cell.height + gap),
                             width: cell.width, height: cell.height)
                .insetBy(dx: cell.width * (1 - grown) / 2, dy: cell.height * (1 - grown) / 2)
            let r = min(radius, box.width / 2)
            path.addRoundedRect(in: box, cornerSize: CGSize(width: r, height: r), style: .continuous)
        }
        return path
    }
}

/// One line per session across a window of time, drawn from left to right.
struct SessionsShape: Shape {
    /// Start and end of each line, 0...1 of the width.
    let spans: [ClosedRange<Double>]
    let row: CGFloat
    let radius: CGFloat
    var t: Double

    var animatableData: Double {
        get { t }
        set { t = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let height = max(row * 0.62, 1)
        for (i, span) in spans.enumerated() {
            let from = rect.width * span.lowerBound
            // Unveiled by one edge that sweeps over all of them, like time passing.
            let to = min(max(rect.width * span.upperBound, from + 3), rect.width * t)
            guard to > from else { continue }
            path.addRoundedRect(in: CGRect(x: rect.minX + from, y: rect.minY + CGFloat(i) * row, width: to - from, height: height),
                                cornerSize: CGSize(width: min(height / 2, radius), height: min(height / 2, radius)), style: .continuous)
        }
        return path
    }
}

/// Book spines standing on shelves.
struct ShelvesShape: Shape {
    let count: Int
    let shelves: Int
    let gap: CGFloat
    var t: Double

    var animatableData: Double {
        get { t }
        set { t = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let perShelf = Int((Double(count) / Double(shelves)).rounded(.up))
        let height = (rect.height - gap * CGFloat(shelves - 1)) / CGFloat(shelves)
        let step = min(rect.width / CGFloat(perShelf), height * 0.32)
        for i in 0..<count {
            let (shelf, place) = (i / perShelf, i % perShelf)
            // The same uneven row of books on every draw.
            let noise = sin(Double(i + 1) * 12.9898) * 43758.5453
            let tall = 0.72 + 0.28 * (noise - noise.rounded(.down))
            let full = (height - 5) * tall
            let drawn = full * staggered(i, of: count, at: t, spread: 0.7)
            let floor = rect.minY + CGFloat(shelf) * (height + gap) + height - 5
            path.addRect(CGRect(x: rect.minX + CGFloat(place) * step, y: floor - drawn, width: max(step * 0.78, 1), height: drawn))
        }
        return path
    }
}

// MARK: - Words

enum WrappedFormat {
    private static func date(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = .wrapped
        f.dateFormat = format
        return f.string(from: date)
    }

    static func longDay(_ d: Date) -> String { date(d, "MMMM d") }
    static func shortDay(_ d: Date) -> String { date(d, "MMM d") }
    static func month(_ d: Date) -> String { date(d, "MMMM") }
    static func shortMonth(_ d: Date) -> String { date(d, "MMM") }
    static func time(_ d: Date) -> String { date(d, "h:mm a") }

    /// When a run ended, with the date only when it isn't obvious.
    static func end(of run: DateInterval, calendar: Calendar = .wrapped) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: run.start), to: calendar.startOfDay(for: run.end)).day ?? 0
        return switch days {
        case 0: time(run.end)
        case 1: "\(time(run.end)) the next day"
        default: "\(longDay(run.end)), \(time(run.end))"
        }
    }

    static func hour(_ h: Int) -> String {
        switch h {
        case 0: "midnight"
        case 12: "noon"
        default: "\(h % 12 == 0 ? 12 : h % 12) \(h < 12 ? "AM" : "PM")"
        }
    }

    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }
    static func count(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "en_US"))) }
    static func days(_ n: Int) -> String { n == 1 ? "1 day" : "\(count(n)) days" }

    /// `share` of the way to `total`, in the unit the total ends up in, so it doesn't jump on the way.
    /// Ends on what `Format.tokens` says everywhere else.
    static func tokens(_ total: Int64, at share: Double) -> String {
        let v = Double(total) * share
        return switch total {
        case 1_000_000_000...: String(format: "%.1fB", v / 1e9)
        case 1_000_000...: String(format: "%.0fM", v / 1e6)
        case 1_000...: String(format: "%.0fK", v / 1e3)
        default: "\(Int(v))"
        }
    }

    /// Whole dollars: nobody retells a year in cents.
    static func money(_ total: Double, at share: Double = 1) -> String {
        "$" + count(Int((total * share).rounded()))
    }
}
