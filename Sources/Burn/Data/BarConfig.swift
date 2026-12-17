import Foundation

/// What a menu bar entry draws next to its icon. Mirrored by `windows/crates/burn-core/src/bar.rs`.
enum BarGauge: String, Codable, CaseIterable, Sendable {
    case none, bar, ring

    var title: String {
        switch self {
        case .none: "None"
        case .bar: "Bar"
        case .ring: "Ring"
        }
    }
}

/// Which theme token colors an entry. `system` keeps the menu bar's own text color.
enum BarTone: String, Codable, CaseIterable, Sendable {
    case system, accent, coral, mono, lavender, sky

    var title: String { rawValue.capitalized }
}

struct BarLook: Codable, Equatable, Sendable {
    var icon = true
    /// The account's name before the number, to tell two accounts of one provider apart.
    var name = false
    var percent = true
    var gauge: BarGauge = .none
    var tone: BarTone = .system

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        icon = (try? c.decodeIfPresent(Bool.self, forKey: .icon)) ?? true
        name = (try? c.decodeIfPresent(Bool.self, forKey: .name)) ?? false
        percent = (try? c.decodeIfPresent(Bool.self, forKey: .percent)) ?? true
        gauge = (try? c.decodeIfPresent(BarGauge.self, forKey: .gauge)) ?? .none
        tone = (try? c.decodeIfPresent(BarTone.self, forKey: .tone)) ?? .system
    }

    /// An entry needs something to read: a name alone says nothing, so the number comes back.
    var normalized: BarLook {
        var look = self
        if !look.icon && !look.percent && look.gauge == .none { look.percent = true }
        return look
    }
}

/// One entry of the custom menu bar: an account, or whichever account is closest to its limit.
struct BarItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    /// Nil follows the most used account instead: of `group`, of `provider`, or of all of them.
    var account: AccountID?
    var provider: ProviderID?
    /// An `AccountGroup` id: the entry follows the most used account in that group.
    var group: String?
    static let highest = "highest"

    /// A window id, or `highest`.
    var window = BarItem.highest
    /// Short text for the name, in place of the account's own label.
    var nickname: String?
    /// Nil follows the bar's default look.
    var look: BarLook?
    var lowOnly: Bool?
    /// Percent left at or under which a low-only entry shows.
    var lowThreshold: Int?
    /// Starts a new group: a divider sits before it.
    var startsGroup = false

    init(id: String = UUID().uuidString, account: AccountID? = nil, provider: ProviderID? = nil,
         group: String? = nil, window: String = BarItem.highest) {
        self.id = id
        self.account = account
        self.provider = provider
        self.group = group
        self.window = window
    }

    /// Follows whichever account is most used instead of one account.
    var follows: Bool { account == nil }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        account = try? c.decodeIfPresent(AccountID.self, forKey: .account)
        provider = try? c.decodeIfPresent(ProviderID.self, forKey: .provider)
        group = try? c.decodeIfPresent(String.self, forKey: .group)
        window = (try? c.decodeIfPresent(String.self, forKey: .window)) ?? BarItem.highest
        nickname = try? c.decodeIfPresent(String.self, forKey: .nickname)
        look = try? c.decodeIfPresent(BarLook.self, forKey: .look)
        lowOnly = try? c.decodeIfPresent(Bool.self, forKey: .lowOnly)
        lowThreshold = try? c.decodeIfPresent(Int.self, forKey: .lowThreshold)
        startsGroup = (try? c.decodeIfPresent(Bool.self, forKey: .startsGroup)) ?? false
    }
}

/// The user's own menu bar. Until `customized`, the bar shows each signed-in provider as before.
struct BarConfig: Codable, Equatable, Sendable {
    static let defaultThreshold = 20
    static let thresholds = 1...99

    var customized = false
    var items: [BarItem] = []
    /// What entries look like unless they set their own.
    var look = BarLook()
    var lowOnly = false
    var lowThreshold = BarConfig.defaultThreshold
    /// Most used first within each group.
    var sortsByUsage = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        customized = (try? c.decodeIfPresent(Bool.self, forKey: .customized)) ?? false
        var seen: Set<String> = []
        // One unreadable entry must not take the rest with it.
        var list = (try? c.decodeIfPresent([Lossy<BarItem>].self, forKey: .items)) ?? []
        list = list.filter { $0.value.map { seen.insert($0.id).inserted } ?? false }
        items = list.compactMap(\.value)
        look = (try? c.decodeIfPresent(BarLook.self, forKey: .look)) ?? BarLook()
        lowOnly = (try? c.decodeIfPresent(Bool.self, forKey: .lowOnly)) ?? false
        lowThreshold = Self.clamped((try? c.decodeIfPresent(Int.self, forKey: .lowThreshold)) ?? Self.defaultThreshold)
        sortsByUsage = (try? c.decodeIfPresent(Bool.self, forKey: .sortsByUsage)) ?? false
    }

    static func clamped(_ threshold: Int) -> Int { min(max(threshold, thresholds.lowerBound), thresholds.upperBound) }

    func look(of item: BarItem) -> BarLook { (item.look ?? look).normalized }
    func isLowOnly(_ item: BarItem) -> Bool { item.lowOnly ?? lowOnly }
    func threshold(of item: BarItem) -> Int { Self.clamped(item.lowThreshold ?? lowThreshold) }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
}

/// One entry ready to draw.
struct BarReading: Equatable, Sendable {
    let itemID: String
    let accountID: AccountID
    let provider: ProviderID
    let name: String?
    let windowLabel: String
    /// Share used, 0...100 (may exceed 100).
    let percent: Double
    let resetsAt: Date?
    let look: BarLook
    /// The last read failed or is old: the number is kept, but drawn faded.
    let stale: Bool
    /// A divider goes before it. Never set on the first entry.
    var startsGroup = false
}

enum BarResolver {
    /// Limits refresh every two minutes; a reading this old means the refreshes keep failing.
    static let staleAfter: TimeInterval = 15 * 60

    /// Turns the config and the cached account snapshots into what the bar draws. Reads only the
    /// cache, so it never triggers a fetch. Entries without data are left out, not shown as zero.
    static func resolve(_ config: BarConfig, snapshots: [AccountID: AccountSnapshot],
                        accounts: AccountSettings = AccountSettings(), now: Date = .now) -> [BarReading] {
        var segments: [[BarReading]] = [[]]
        var pendingBreak = false
        for item in config.items {
            if item.startsGroup { pendingBreak = true }
            guard let reading = reading(for: item, config: config, snapshots: snapshots, accounts: accounts, now: now)
            else { continue }
            if pendingBreak, !segments.joined().isEmpty { segments.append([]) }
            pendingBreak = false
            segments[segments.count - 1].append(reading)
        }
        if config.sortsByUsage {
            // Equal readings keep the order the user gave them.
            segments = segments.map { segment in
                segment.enumerated()
                    .sorted { $0.element.percent != $1.element.percent ? $0.element.percent > $1.element.percent : $0.offset < $1.offset }
                    .map(\.element)
            }
        }
        var result: [BarReading] = []
        for (i, segment) in segments.enumerated() {
            for (j, var reading) in segment.enumerated() {
                reading.startsGroup = i > 0 && j == 0
                result.append(reading)
            }
        }
        return result
    }

    /// Accounts an entry may show: the one it names, or every candidate it follows.
    static func candidates(for item: BarItem, snapshots: [AccountID: AccountSnapshot],
                           accounts: AccountSettings) -> [AccountSnapshot] {
        if let id = item.account { return snapshots[id].map { [$0] } ?? [] }
        var members: Set<AccountID>?
        if let group = item.group {
            // A group that was deleted follows nobody rather than everybody.
            guard let found = accounts.groups.first(where: { $0.id == group }) else { return [] }
            members = Set(found.accountIDs)
        }
        // Ties go to the lower id, so the choice doesn't flicker between refreshes.
        return snapshots.values
            .filter { s in
                (item.provider == nil || s.account.provider == item.provider)
                    && (members?.contains(s.account.id) ?? true)
                    && accounts.preferences[s.account.id]?.showsInBar != false
            }
            .sorted { $0.account.id < $1.account.id }
    }

    static func isStale(_ snapshot: AccountSnapshot, now: Date) -> Bool {
        switch snapshot.state {
        case .failed: return true
        case .loaded(let limits): return now.timeIntervalSince(limits.fetchedAt) > staleAfter
        case .loading, .signedOut: return false
        }
    }

    /// What one entry would show, ignoring "only when low": for settings, to say why it is hidden.
    static func preview(_ item: BarItem, config: BarConfig, snapshots: [AccountID: AccountSnapshot],
                        accounts: AccountSettings, now: Date = .now) -> BarReading? {
        reading(for: item, config: config, snapshots: snapshots, accounts: accounts, now: now, ignoringLow: true)
    }

    private static func reading(for item: BarItem, config: BarConfig, snapshots: [AccountID: AccountSnapshot],
                                accounts: AccountSettings, now: Date, ignoringLow: Bool = false) -> BarReading? {
        var picked: (snapshot: AccountSnapshot, window: LimitWindow, stale: Bool)?
        for snapshot in candidates(for: item, snapshots: snapshots, accounts: accounts) {
            guard let w = snapshot.state.limits.flatMap({ window(item.window, in: $0) }) else { continue }
            let stale = isStale(snapshot, now: now)
            if let current = picked {
                // A fresh reading beats a stale one: an offline account shouldn't hold the spot on an old number.
                if stale && !current.stale { continue }
                if stale == current.stale, w.percent <= current.window.percent { continue }
            }
            picked = (snapshot, w, stale)
        }
        guard let (snapshot, w, stale) = picked else { return nil }
        if !ignoringLow, config.isLowOnly(item), left(w.percent) > config.threshold(of: item) { return nil }
        let nickname = item.nickname?.trimmingCharacters(in: .whitespaces)
        let name = [nickname, accounts.preferences[snapshot.account.id]?.label, snapshot.account.label]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return BarReading(itemID: item.id, accountID: snapshot.account.id, provider: snapshot.account.provider,
                          name: name, windowLabel: w.label, percent: w.percent, resetsAt: w.resetsAt,
                          look: config.look(of: item), stale: stale)
    }

    /// Share left as the bar rounds it, so "only when low" agrees with the number on screen.
    static func left(_ percent: Double) -> Int { Int(min(max(100 - percent, 0), 100).rounded()) }

    /// The chosen window, or the most used one when the choice is `highest` or no longer reported.
    static func window(_ choice: String, in limits: ProviderLimits) -> LimitWindow? {
        if choice != BarItem.highest, let w = limits.windows.first(where: { $0.id == choice }) { return w }
        return limits.windows.max { $0.percent < $1.percent }
    }
}
