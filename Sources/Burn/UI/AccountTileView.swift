import SwiftUI

/// A rendered account or group that a panel layout can place using `AccountTile.id`.
struct AccountTileView: View {
    let tile: AccountTile
    /// Set when a layout places the tile: it fills its cell and takes the widget's own style, if any.
    var layout: LayoutWidgetContext?

    var body: some View {
        let style = layout?.widget.themeRef?.surfaceToken == nil ? nil : layout?.style
        Group {
            switch tile.content {
            case .account(let member): AccountTileCard(member: member, style: style, fills: layout != nil)
            case .group(let group, let members):
                AccountGroupTile(group: group, members: members, style: style, fills: layout != nil)
            }
        }
        .frame(maxWidth: layout == nil ? nil : .infinity, maxHeight: layout == nil ? nil : .infinity, alignment: .topLeading)
    }
}

enum AccountIcon: String, CaseIterable, Identifiable {
    case person, work, home, star, team, code

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .person: "person.crop.circle"
        case .work: "briefcase"
        case .home: "house"
        case .star: "star"
        case .team: "person.2"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }
}

struct AccountTileGlyph: View {
    let member: AccountTileMember
    let ink: Color

    var body: some View {
        Group {
            if let icon = member.icon.flatMap(AccountIcon.init) {
                Image(systemName: icon.symbol).font(.system(size: 12, weight: .semibold))
            } else if let provider = member.provider {
                ProviderGlyph(provider: provider, size: 12, color: ink)
            } else {
                Image(systemName: "person.crop.circle").font(.system(size: 12, weight: .semibold))
            }
        }
        .foregroundStyle(ink)
        .accessibilityHidden(true)
    }
}

struct AccountGroupGlyph: View {
    let group: AccountGroup

    var body: some View {
        Image(systemName: group.icon.flatMap(AccountIcon.init)?.symbol ?? "square.stack")
            .font(.system(size: 12, weight: .semibold))
            .accessibilityHidden(true)
    }
}

struct AccountTileCard: View {
    let member: AccountTileMember
    /// A layout widget's own block style, replacing the account color.
    var style: LayoutStyleToken?
    var fills = false
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        let ink = style.map { theme.color($0.ink) } ?? member.color.map(theme.ink) ?? theme.text
        AccountTileRow(member: member, ink: ink)
            .frame(maxWidth: fills ? .infinity : nil, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
            .block(style?.fill ?? member.color?.tokens.fill ?? .neutral)
            .environment(\.blockLevel, member.windows.first.map { Double($0.left) / 100 })
    }
}

private struct AccountGroupTile: View {
    let group: AccountGroup
    let members: [AccountTileMember]
    var style: LayoutStyleToken?
    var fills = false
    @State private var expanded = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.patternsMoving) private var liveClock
    @PanelTheme private var panelTheme

    private var theme: Theme { panelTheme }
    private var color: CardColor? { group.color.flatMap(CardColor.init) }
    private var ink: Color { style.map { theme.color($0.ink) } ?? color.map(theme.ink) ?? theme.text }
    private var fill: ThemeToken { style?.fill ?? color?.tokens.fill ?? .neutral }

    @Environment(\.showAccountGroup) private var showAll

    /// The combined summary opens the full group instead of expanding inside a fixed layout cell.
    private var opensInFull: Bool { fills && showAll != nil }

    var body: some View {
        if fills {
            // A layout cell has a fixed height: show the accounts that fit, then a way to see all of them.
            ViewThatFits(in: .vertical) {
                ForEach(Array((0...members.count).reversed()), id: \.self) { shown in
                    content(showing: shown)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(GroupBlock(fill: fill, applies: group.mode != .separate))
        } else {
            content(showing: members.count).modifier(GroupBlock(fill: fill, applies: group.mode != .separate))
        }
    }

    @ViewBuilder
    private func content(showing shown: Int) -> some View {
        let hidden = members.count - shown
        if group.mode == .separate {
            VStack(alignment: .leading, spacing: theme.gap) {
                title.block(fill, padding: 10)
                ForEach(members.prefix(shown)) { member in
                    AccountTileCard(member: member)
                        .id(AccountTileID.member(group: group.id, account: member.id))
                }
                if hidden > 0 { more(hidden).block(fill, padding: 10) }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if group.mode == .combined {
                    Button {
                        if opensInFull { showAll?(group.id) } else { expanded.toggle() }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            title
                                .overlay(alignment: .trailing) {
                                    Image(systemName: opensInFull ? "chevron.right" : expanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(ink)
                                }
                            if liveClock {
                                TimelineView(.periodic(from: .now, by: 30)) { context in
                                    availability(at: context.date)
                                }
                            } else {
                                availability(at: .now)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityHint(opensInFull ? "Show every account" : expanded ? "Hide account details" : "Show account details")
                    .accessibilityAddTraits(expanded && !opensInFull ? .isSelected : [])
                } else {
                    title
                }
                if group.mode != .combined || (expanded && !opensInFull) {
                    ForEach(members.prefix(shown)) { member in
                        divider
                        AccountTileRow(member: member, ink: ink, compact: group.mode == .compact, showMemberColor: true)
                    }
                    if hidden > 0 {
                        divider
                        more(hidden)
                    }
                }
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(ink.opacity(0.17)).frame(height: 1).padding(.vertical, 8)
    }

    /// Shown when the cell cuts accounts off; opens the whole group where the host allows it.
    @ViewBuilder
    private func more(_ hidden: Int) -> some View {
        if let showAll {
            Button { showAll(group.id) } label: {
                HStack(spacing: 4) {
                    Text("Show all \(members.count) accounts").font(theme.font(11, .bold))
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(ink)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("\(hidden) more not shown here")
        } else {
            Text("\(hidden) more").font(theme.font(11)).foregroundStyle(ink.opacity(0.75))
        }
    }

    private var title: some View {
        HStack(spacing: 6) {
            AccountGroupGlyph(group: group)
            Text(group.name).font(theme.font(13, .bold)).lineLimit(1)
        }
        .foregroundStyle(ink)
        .padding(.trailing, group.mode == .combined ? 18 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func availability(at now: Date) -> some View {
        let states = members.map { $0.availability(at: now) }
        let available = states.count { $0 == .available }
        let limited = states.count { $0 == .atLimit }
        let unknown = states.count { $0 == .unknown }
        return VStack(alignment: .leading, spacing: 3) {
            Text("\(available) of \(members.count) accounts available")
                .font(theme.font(16, .bold))
            if limited > 0 || unknown > 0 {
                Text([limited > 0 ? "\(limited) at limit" : nil, unknown > 0 ? "\(unknown) unknown" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(theme.font(11))
                    .foregroundStyle(ink.opacity(0.75))
            }
        }
        .foregroundStyle(ink)
    }
}

private struct AccountTileRow: View {
    let member: AccountTileMember
    let ink: Color
    var compact = false
    var showMemberColor = false

    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            if compact, member.windows.count > 1 {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        heading
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityHint(expanded ? "Hide additional limits" : "Show additional limits")
            } else {
                heading
            }
            ForEach(compact && !expanded ? Array(member.windows.prefix(1)) : member.windows) { window in
                limit(window)
            }
            if let lastUsed = member.state?.limits?.lastUsedAt {
                HStack(spacing: 4) {
                    Text("Last used")
                    // The rest of the UI is English whatever the system language.
                    Text(lastUsed.formatted(.relative(presentation: .named).locale(Locale(identifier: "en_US"))))
                }
                .font(panelTheme.font(10))
                .foregroundStyle(ink.opacity(0.75))
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(ink)
    }

    private var heading: some View {
        let theme = panelTheme
        return HStack(spacing: 6) {
            if showMemberColor, let color = member.color {
                AccountTileGlyph(member: member, ink: theme.ink(color))
                    .frame(width: 20, height: 20)
                    .themedFill(color.tokens.fill, in: theme.smallShape, theme: theme)
            } else {
                AccountTileGlyph(member: member, ink: ink)
            }
            Text(member.name).font(theme.font(12, .bold)).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 4)
            if let plan = member.state?.limits?.plan {
                Text(plan).font(theme.font(11)).lineLimit(1)
            }
            if !compact || member.status != "Connected" || member.state?.limits?.plan == nil {
                Text(member.status)
                    .font(theme.font(10))
                    .foregroundStyle(ink.opacity(0.75))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func limit(_ window: LimitWindow) -> some View {
        let reset = Format.reset(window.resetsAt)
        let resetText = reset == "now" ? "Reset due" : "Resets \(reset)"
        let remaining = window.left == 0 && window.percent < 100 ? "<1% left" : "\(window.left)% left"
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(window.label).lineLimit(1)
            if !reset.isEmpty {
                Text(resetText).foregroundStyle(ink.opacity(0.75)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(remaining).font(panelTheme.font(11, .bold)).themeDigits(panelTheme)
        }
        .font(panelTheme.font(11))
        .accessibilityElement(children: .combine)
    }
}

/// The group's single block, for every mode but separate tiles (each account is its own block there).
private struct GroupBlock: ViewModifier {
    let fill: ThemeToken
    let applies: Bool

    func body(content: Content) -> some View {
        if applies { content.block(fill) } else { content }
    }
}

extension EnvironmentValues {
    /// Opens an account group in full, for layout cells too small to show every account.
    @Entry var showAccountGroup: ((String) -> Void)? = nil
}
