import SwiftUI

/// The standard look of a widget: a themed block in the widget's style token with its icon and
/// title on top. Hosts wrap their content in it so every widget follows the theme the same way.
struct LayoutWidgetBlock<Body: View>: View {
    let context: LayoutWidgetContext
    /// Optional trailing detail in the title row, e.g. a plan name.
    var detail: String?
    var provider: ProviderID?
    @ViewBuilder let content: (Color) -> Body

    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        let ink = theme.color(context.style.ink)
        let small = context.sizeClass == .small
        VStack(alignment: .leading, spacing: small ? 4 : 8) {
            if context.widget.showsTitle {
                HStack(spacing: 5) {
                    if let provider, context.widget.iconSymbol == nil, context.size.width >= 105 {
                        ProviderGlyph(provider: provider, size: 12, color: ink)
                    } else if context.size.width >= 120 {
                        Image(systemName: context.symbol).font(.system(size: 11, weight: .semibold))
                    }
                    Text(context.title).font(theme.font(12, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    if let detail, !small {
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
        .accessibilityElement(children: .combine)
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
