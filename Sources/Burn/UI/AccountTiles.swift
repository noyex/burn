import Foundation

/// A placement keeps its identity through renames, refreshes and presentation changes.
enum AccountTileID: Hashable {
    case account(AccountID)
    case group(String)
    case member(group: String, account: AccountID)
}

enum AccountTileSurface {
    case dashboard, usage
}

struct AccountTileMember: Identifiable {
    let id: AccountID
    let provider: ProviderID?
    let name: String
    let color: CardColor?
    let icon: String?
    let state: LimitState?
    let windows: [LimitWindow]

    var status: String {
        switch state {
        case nil: "Offline"
        case .loading: "Loading"
        case .loaded(let limits): limits.windows.isEmpty ? "No limits reported" : "Connected"
        case .signedOut: "Signed out"
        case .failed(_, let last): last == nil ? "Unavailable" : "Update failed"
        }
    }

    enum Availability: Equatable {
        case available, atLimit, unknown
    }

    func availability(at now: Date) -> Availability {
        guard case .loaded(let limits) = state else { return .unknown }
        let windows = limits.windows.filter { !$0.minor }
        let current = windows.filter { $0.percent.isFinite && ($0.resetsAt.map { $0 > now } ?? true) }
        if current.contains(where: { $0.percent >= 100 }) { return .atLimit }
        return !windows.isEmpty && windows.count == current.count ? .available : .unknown
    }
}

struct AccountTile: Identifiable {
    enum Content {
        case account(AccountTileMember)
        case group(AccountGroup, [AccountTileMember])
    }

    let id: AccountTileID
    let content: Content
    /// The current grid still owns sizing, ordering and editing for default local provider cards.
    var legacyProvider: ProviderID? = nil
}

extension AppModel {
    var supportsAccountManagement: Bool {
        let inventory = accounts.snapshots.values
        return inventory.count > 1 || inventory.contains { $0.account.id != Account.localID($0.account.provider) }
            || !settings.accountSettings.groups.isEmpty
    }

    /// Shared inventory for the tile projection and account/group editors.
    var panelAccounts: [AccountTileMember] {
        let byProvider = Dictionary(grouping: accounts.snapshots.values, by: \.account.provider)
        return orderedProviders.flatMap { provider in
            let snapshots = (byProvider[provider] ?? []).sorted {
                let local = Account.localID(provider)
                if ($0.account.id == local) != ($1.account.id == local) { return $0.account.id == local }
                return $0.account.id < $1.account.id
            }
            return snapshots.enumerated().map { index, snapshot in
                let fallback = snapshots.count == 1 ? provider.name : "\(provider.name) \(index + 1)"
                return tileMember(snapshot.account.id, snapshot: snapshot, fallback: fallback)
            }
        }
    }

    func accountTiles(for surface: AccountTileSurface) -> [AccountTile] {
        let preferences = settings.accountSettings
        let inventory = panelAccounts
        let byID = Dictionary(uniqueKeysWithValues: inventory.map { ($0.id, $0) })
        let counts = Dictionary(grouping: inventory, by: \.provider).mapValues(\.count)
        let grouped = Set(preferences.groups.flatMap(\.accountIDs))

        func isVisible(_ member: AccountTileMember) -> Bool {
            guard preferences.preferences[member.id]?.showsInPanel != false else { return false }
            if surface == .dashboard, let provider = member.provider { return settings.showsOnDashboard(provider) }
            return true
        }

        let standalone = inventory.filter { !grouped.contains($0.id) && isVisible($0) }.map { member in
            let provider = member.provider
            let custom = preferences.preferences[member.id]
            let usesProviderCard = provider.map { member.id == Account.localID($0) } == true && counts[provider] == 1
                && custom?.label == nil && custom?.color == nil && custom?.icon == nil
                && custom?.cardWindow == nil && custom?.hiddenCardWindows == nil && member.state?.limits?.lastUsedAt == nil
            return AccountTile(id: .account(member.id), content: .account(member), legacyProvider: usesProviderCard ? provider : nil)
        }
        let groups = preferences.groups.compactMap { group -> AccountTile? in
            guard surface != .dashboard || group.showsOnDashboard != false else { return nil }
            let members = group.accountIDs.map { byID[$0] ?? tileMember($0) }.filter(isVisible)
            guard !members.isEmpty else { return nil }
            return AccountTile(id: .group(group.id), content: .group(group, members))
        }
        return standalone + groups
    }

    func tileMember(_ id: AccountID, snapshot: AccountSnapshot? = nil, fallback: String? = nil) -> AccountTileMember {
        let preferences = settings.accountSettings.preferences[id]
        let provider = snapshot?.account.provider ?? id.split(separator: "/").first.flatMap { ProviderID(rawValue: String($0)) }
        let color = preferences?.color.flatMap(CardColor.init) ?? provider.map(settings.cardColor)
        let name = preferences?.label ?? snapshot?.account.label ?? fallback ?? provider?.name ?? "Disconnected account"
        let limits = snapshot?.state.limits
        // A hidden or minor window can still constrain availability. Display preferences only affect the rows.
        let windows: [LimitWindow]
        if let limits {
            let primary = cardWindow(for: limits, choice: preferences?.cardWindow)
            let hidden = preferences?.hiddenCardWindows.map(Set.init) ?? settings.hiddenCardWindows(limits.provider)
            windows = primary.map { [$0] + LimitWindow.cardSecondaries(limits.windows, primary: $0, hidden: hidden) } ?? []
        } else {
            windows = []
        }
        return AccountTileMember(id: id, provider: provider, name: name, color: color, icon: preferences?.icon,
                                 state: snapshot?.state, windows: windows.filter { $0.percent.isFinite })
    }
}
