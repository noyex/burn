import AppKit
import SwiftUI

/// The picture of the year to share. It names no projects, and money only when asked to.
/// Always the light side of the theme, like `ShareCard`.
struct WrappedCard: View {
    let report: WrappedReport
    var showsSpend = false

    static let size = CGSize(width: 800, height: 450)
    private let theme = Theme(.light)
    /// Larger than the panel's blocks, so the corners scale with them.
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: theme.style.radius * 24 / 14, style: .continuous)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                total
                VStack(spacing: 10) {
                    if let top = report.mainModel?.ranking.first {
                        block(WrappedSlide.look(top.model.provider), value: top.model.name, label: "main model", glyph: top.model.provider)
                    }
                    HStack(spacing: 10) {
                        if let streak = report.streak {
                            block(.init(fill: .sky, ink: .skyInk), value: "\(streak.length)", label: "days in a row")
                        }
                        if let hours = report.hours {
                            block(.init(fill: .lavender, ink: .lavenderInk), value: WrappedFormat.hour(hours.busiest), label: "busiest hour")
                        }
                    }
                    HStack(spacing: 10) {
                        if let parallel = report.parallel {
                            block(.init(fill: .neutral, ink: .text), value: "\(parallel.sessions.count)", label: "sessions at once")
                        }
                        block(.init(fill: .neutral, ink: .text), value: "\(report.activeDays)", label: "active days")
                    }
                }
                .frame(width: 370)
            }
            HStack(spacing: 6) {
                Image(systemName: "flame.fill").font(.system(size: 13, weight: .semibold))
                Text("Burn Wrapped \(String(report.year))").font(theme.font(14, .bold))
                Spacer()
                Text("github.com/noyex/burn").font(theme.font(14))
            }
            .foregroundStyle(theme.secondary)
            .padding(.horizontal, 6)
        }
        .padding(18)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(theme.base)
        .environment(\.colorScheme, .light)
    }

    private var total: some View {
        let look = WrappedLook(fill: .accent, ink: .accentInk)
        let most = max(report.days.map(\.tokens).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 0) {
            Text(report.title.kind.name).font(theme.font(18, .bold))
            Text(report.title.reason).font(theme.font(15)).opacity(0.7)
            Spacer(minLength: 8)
            Text(WrappedFormat.tokens(report.tokens, at: 1))
                .font(theme.font(84, .display)).kerning(-3).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            Text(showsSpend ? "tokens, \(Format.money(report.cost)) at API prices" : "tokens burned")
                .font(theme.font(17)).opacity(0.75).lineLimit(1).minimumScaleFactor(0.7)
            ColumnsShape(values: report.days.map { $0.active ? Double($0.tokens) / Double(most) : nil },
                         gap: report.days.count > 120 ? 0.5 : 1.5, radius: min(theme.style.radius, 2), t: 1)
                .fill(look.inkColor(theme))
                .frame(height: 78)
                .padding(.top, 16)
        }
        .foregroundStyle(look.inkColor(theme))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .themedFill(.accent, in: shape, theme: theme)
    }

    private func block(_ look: WrappedLook, value: String, label: String, glyph: ProviderID? = nil) -> some View {
        let ink = look.inkColor(theme)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if let glyph { ProviderGlyph(provider: glyph, size: 28, color: ink) }
                Text(value).font(theme.font(38, .display)).kerning(-1).lineLimit(1).minimumScaleFactor(0.6)
            }
            Text(label).font(theme.font(15)).opacity(0.75)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .themedFill(look.fill, in: shape, theme: theme)
    }
}

/// The last slide: the card, and what to do with it.
struct WrappedFinale: View {
    let report: WrappedReport
    let metrics: WrappedMetrics
    /// Previews keep their hands off the clipboard and the disk.
    let isolated: Bool
    let onReplay: () -> Void

    @State private var showsSpend = false
    @State private var copied: Task<Void, Never>?
    @PanelTheme private var theme

    var body: some View {
        let room = CGSize(width: metrics.size.width - metrics.margin * 2,
                          height: metrics.size.height - metrics.top - metrics.line * 2.6 - metrics.bottom)
        let scale = min(room.width / WrappedCard.size.width, room.height / WrappedCard.size.height)
        VStack(spacing: metrics.line * 0.9) {
            Text("That was your \(String(report.year)).")
                .font(theme.font(metrics.line * 1.5, .display))
                .accessibilityAddTraits(.isHeader)
                .settle(delay: 0.1)
            WrappedCard(report: report, showsSpend: showsSpend)
                .clipShape(theme.blockShape)
                .overlay { theme.blockShape.strokeBorder(theme.hairline) }
                .compositingGroup()
                .shadow(color: theme.shadow, radius: 24, y: 10)
                .scaleEffect(scale)
                .frame(width: WrappedCard.size.width * scale, height: WrappedCard.size.height * scale)
                .environment(\.patternsMoving, false)
                .accessibilityElement(children: .combine)
                .settle(delay: 0.2)
        }
        .foregroundStyle(theme.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, metrics.top)
        .overlay(alignment: .bottom) {
            HStack(spacing: 8) {
                Button("Replay", action: onReplay).buttonStyle(WrappedButtonStyle())
                Button(showsSpend ? "Hide spend" : "Show spend") {
                    withAnimation(theme.animation(0.2)) { showsSpend.toggle() }
                }
                .buttonStyle(WrappedButtonStyle())
                Button("Save…", action: save).buttonStyle(WrappedButtonStyle())
                Button(action: copy) { Text(copied == nil ? "Copy image" : "Copied").frame(minWidth: 78) }
                    .buttonStyle(WrappedButtonStyle(prominent: true))
                    .keyboardShortcut("c")
            }
            .padding(.bottom, WrappedPlayerBar.inset)
        }
        .onDisappear { copied?.cancel() }
    }

    private func copy() {
        guard !isolated, ShareImage.copy(WrappedCard(report: report, showsSpend: showsSpend)) else { return }
        copied?.cancel()
        copied = Task {
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { copied = nil }
        }
    }

    private func save() {
        guard !isolated, let png = ShareImage.png(WrappedCard(report: report, showsSpend: showsSpend)) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "burn-wrapped-\(report.year).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try png.write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
    }
}
