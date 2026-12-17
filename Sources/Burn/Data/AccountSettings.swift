import Foundation

/// Optional overrides for an account wherever it appears.
struct AccountPreferences: Codable, Equatable {
    var label: String?
    var showsInPanel: Bool?
    var showsInBar: Bool?
    var cardWindow: String?
    var barWindow: String?
    var hiddenCardWindows: [String]?
}

struct AccountGroup: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var accountIDs: [AccountID]
}

struct AccountSettings: Codable, Equatable {
    var preferences: [AccountID: AccountPreferences] = [:]
    var groups: [AccountGroup] = []

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preferences = try container.decodeIfPresent([AccountID: AccountPreferences].self, forKey: .preferences) ?? [:]
        groups = try container.decodeIfPresent([AccountGroup].self, forKey: .groups) ?? []
    }

    mutating func normalize() {
        var groupIDs: Set<String> = []
        groups = groups.filter { !$0.id.isEmpty && groupIDs.insert($0.id).inserted }.map { group in
            var group = group
            var accountIDs: Set<AccountID> = []
            group.accountIDs = group.accountIDs.filter { !$0.isEmpty && accountIDs.insert($0).inserted }
            // Keep references through sign-out and let the same account appear in several groups.
            return group
        }
    }
}
