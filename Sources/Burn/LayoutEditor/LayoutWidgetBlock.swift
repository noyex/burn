import SwiftUI

/// The standard look of a widget: a themed block in the widget's style token with its icon and
/// title on top. Hosts wrap their content in it so every widget follows the theme the same way.
struct LayoutWidgetBlock<Body: View>: View {
    let context: LayoutWidgetContext
    /// Optional trailing detail in the title row, e.g. a plan name.
    var detail: String?
    var provider: ProviderID?
    var period: Binding<Period>?
    @ViewBuilder let content: (Color) -> Body

    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        let ink = theme.color(context.style.ink)
        let small = context.sizeClass == .small
        VStack(alignment: .leading, spacing: small || period != nil ? 4 : 8) {
            if context.widget.showsTitle || period != nil {
                HStack(spacing: 5) {
                    if context.widget.showsTitle {
                        if let provider, context.widget.iconSymbol == nil, context.size.width >= 105 {
                            ProviderGlyph(provider: provider, size: 12, color: ink)
                        } else if context.size.width >= 120 {
                            Image(systemName: context.symbol).font(.system(size: 11, weight: .semibold))
                        }
                        Text(context.title).font(theme.font(12, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 4)
                    if let period {
                        ViewThatFits(in: .horizontal) {
                            PillSegmented(options: Period.allCases, selection: period,
                                          style: .init(track: ink.opacity(0.08), selected: ink,
                                                       selectedText: theme.color(context.style.fill), text: ink.opacity(0.7)),
                                          compact: true, accessibilityLabel: "Period") { $0.title }
                                .fixedSize()
                            Menu {
                                Picker("Period", selection: period) {
                                    ForEach(Period.allCases) { Text($0.title).tag($0) }
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(period.wrappedValue.title).font(theme.font(11, .bold))
                                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                                }
                                .foregroundStyle(ink)
                                .frame(minHeight: 20)
                                .contentShape(Rectangle())
                            }
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .accessibilityLabel("Period")
                            .accessibilityValue(period.wrappedValue.title)
                        }
                    } else if let detail, !small {
                        Text(detail).font(theme.font(10.5)).opacity(0.6).lineLimit(1)
                    }
                }
                .foregroundStyle(ink)
            }
            content(ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .block(context.style.fill, padding: small ? 10 : 12)
        .accessibilityElement(children: period == nil ? .combine : .contain)
    }
}

/// A ring showing what's left, for the ring display style.
struct LayoutRing: View {
    let fraction: Double
    let ink: Color
    var lineWidth: CGFloat = 5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(ink.opacity(0.2), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(ink, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: fraction)
        .accessibilityHidden(true)
    }
}
