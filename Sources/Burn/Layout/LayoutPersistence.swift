import Foundation

/// Editor state the portable `LayoutDocument` has no field for: which screens are hidden from the
/// switcher, which screen and profile Burn opens on, and how wide each profile's panel is.
/// Lives in its own file next to the document so the shared format stays untouched.
struct LayoutEditorPreferences: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    /// Screen ids hidden from the switcher, by profile id.
    var hiddenScreens: [String: [String]]
    /// Screen each profile opens on, by profile id. Missing means the profile's last active screen.
    var defaultScreens: [String: String]
    /// Profile Burn opens with. Missing means the document's active profile.
    var defaultProfileId: String?
    /// Panel width in points, by profile id.
    var panelWidths: [String: Double]

    init(
        hiddenScreens: [String: [String]] = [:],
        defaultScreens: [String: String] = [:],
        defaultProfileId: String? = nil,
        panelWidths: [String: Double] = [:]
    ) {
        self.version = Self.currentVersion
        self.hiddenScreens = hiddenScreens
        self.defaultScreens = defaultScreens
        self.defaultProfileId = defaultProfileId
        self.panelWidths = panelWidths
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        hiddenScreens = try c.decodeIfPresent([String: [String]].self, forKey: .hiddenScreens) ?? [:]
        defaultScreens = try c.decodeIfPresent([String: String].self, forKey: .defaultScreens) ?? [:]
        defaultProfileId = try c.decodeIfPresent(String.self, forKey: .defaultProfileId)
        panelWidths = try c.decodeIfPresent([String: Double].self, forKey: .panelWidths) ?? [:]
    }

    func isHidden(screenId: String, profileId: String) -> Bool {
        hiddenScreens[profileId]?.contains(screenId) ?? false
    }

    mutating func setHidden(_ hidden: Bool, screenId: String, profileId: String) {
        var ids = hiddenScreens[profileId] ?? []
        ids.removeAll { $0 == screenId }
        if hidden { ids.append(screenId) }
        hiddenScreens[profileId] = ids.isEmpty ? nil : ids.sorted()
    }

    func panelWidth(for profileId: String) -> Double {
        LayoutPanelWidth.clamp(panelWidths[profileId] ?? LayoutPanelWidth.narrow)
    }

    mutating func setPanelWidth(_ width: Double, for profileId: String) {
        let clamped = LayoutPanelWidth.clamp(width)
        panelWidths[profileId] = clamped == LayoutPanelWidth.narrow ? nil : clamped
    }

    /// Drops entries pointing at profiles or screens that no longer exist, and never leaves a
    /// profile with every screen hidden.
    func pruned(for document: LayoutDocument) -> LayoutEditorPreferences {
        var next = self
        let profiles = Dictionary(document.profiles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        next.hiddenScreens = hiddenScreens.reduce(into: [:]) { result, entry in
            guard let profile = profiles[entry.key] else { return }
            let screenIds = Set(profile.screens.map(\.id))
            var kept = entry.value.filter { screenIds.contains($0) }
            if Set(kept) == screenIds, let first = profile.screens.first?.id { kept.removeAll { $0 == first } }
            if !kept.isEmpty { result[entry.key] = Array(Set(kept)).sorted() }
        }
        next.defaultScreens = defaultScreens.filter { entry in
            profiles[entry.key]?.screens.contains { $0.id == entry.value } ?? false
        }
        if let id = defaultProfileId, profiles[id] == nil { next.defaultProfileId = nil }
        next.panelWidths = panelWidths.filter { profiles[$0.key] != nil }
        return next
    }
}

/// Panel widths the editor offers, in points. Narrow matches Burn's usual popover.
enum LayoutPanelWidth {
    static let minimum: Double = 280
    static let maximum: Double = 720
    static let narrow: Double = 304
    static let medium: Double = 460
    static let wide: Double = 644
    static let presets: [Double] = [narrow, medium, wide]

    static func clamp(_ width: Double) -> Double {
        guard width.isFinite else { return narrow }
        return min(max(width, minimum), maximum).rounded()
    }

    static func title(_ width: Double) -> String {
        switch width {
        case narrow: "Narrow"
        case medium: "Medium"
        case wide: "Wide"
        default: "\(Int(width)) pt"
        }
    }
}

/// Reads and writes the layout document and editor preferences in Burn's support folder.
///
/// Writes are atomic (temp file plus rename), the previous good document is kept as
/// `layout.json.bak`, an unreadable file is copied aside before it is replaced, and a document
/// written by a newer Burn is never overwritten.
struct LayoutPersistence: Sendable {
    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Application Support/Burn`, next to the themes folder and the usage database.
    static var standard: LayoutPersistence {
        LayoutPersistence(directory: URL(fileURLWithPath: UsageStore.supportDir, isDirectory: true))
    }

    var documentURL: URL { directory.appendingPathComponent("layout.json") }
    var backupURL: URL { directory.appendingPathComponent("layout.json.bak") }
    var preferencesURL: URL { directory.appendingPathComponent("layout-editor.json") }

    /// Where the loaded document came from.
    enum Origin: Equatable, Sendable {
        /// Read from `layout.json`.
        case stored
        /// `layout.json` was unreadable; the last good copy was used.
        case restoredFromBackup
        /// No layout file yet: converted from the Burn 1.x settings.
        case migrated
        /// `layout.json` and its backup were unreadable: converted from the Burn 1.x settings.
        case recoveredFromLegacy
        /// `layout.json` was written by a newer Burn. Shown from the 1.x settings and never saved.
        case newerVersion(Int)
    }

    struct Loaded: Sendable {
        var document: LayoutDocument
        var preferences: LayoutEditorPreferences
        var origin: Origin

        /// False when saving would destroy a newer Burn's layout.
        var canSave: Bool {
            if case .newerVersion = origin { return false }
            return true
        }
    }

    enum SaveError: Error, Equatable, LocalizedError {
        case newerVersionOnDisk(Int)

        var errorDescription: String? {
            switch self {
            case let .newerVersionOnDisk(version):
                "The saved layout comes from a newer Burn (format \(version)), so it was left as is."
            }
        }
    }

    /// Loads the document, falling back to `legacy` (the Burn 1.x conversion) when there is no
    /// usable file. Never writes anything.
    func load(legacy: () -> LayoutDocument) -> Loaded {
        let preferences = loadPreferences()
        let fm = FileManager.default

        func finish(_ document: LayoutDocument, _ origin: Origin) -> Loaded {
            let normalized = LayoutEngine.normalize(document)
            return Loaded(document: normalized, preferences: preferences.pruned(for: normalized), origin: origin)
        }

        guard fm.fileExists(atPath: documentURL.path) else {
            return finish(legacy(), .migrated)
        }
        switch Self.read(documentURL) {
        case let .success(document):
            return finish(document, .stored)
        case let .failure(LayoutError.unsupportedSchemaVersion(version)) where version > LayoutSchema.currentVersion:
            return finish(legacy(), .newerVersion(version))
        case .failure:
            if case let .success(backup) = Self.read(backupURL) {
                return finish(backup, .restoredFromBackup)
            }
            return finish(legacy(), .recoveredFromLegacy)
        }
    }

    /// Writes both files atomically. Skips the document when nothing changed on disk.
    func save(_ document: LayoutDocument, preferences: LayoutEditorPreferences) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let data = try LayoutCodec.encode(LayoutEngine.normalize(document), pretty: true)
        if let existing = try? Data(contentsOf: documentURL) {
            if existing != data {
                switch Self.decode(existing) {
                case .success:
                    try existing.write(to: backupURL, options: .atomic)
                case let .failure(LayoutError.unsupportedSchemaVersion(version)) where version > LayoutSchema.currentVersion:
                    throw SaveError.newerVersionOnDisk(version)
                case .failure:
                    try quarantine(existing)
                }
                try data.write(to: documentURL, options: .atomic)
            }
        } else {
            try data.write(to: documentURL, options: .atomic)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let prefs = try encoder.encode(preferences.pruned(for: document))
        if (try? Data(contentsOf: preferencesURL)) != prefs {
            try prefs.write(to: preferencesURL, options: .atomic)
        }
    }

    func loadPreferences() -> LayoutEditorPreferences {
        guard let data = try? Data(contentsOf: preferencesURL),
              let prefs = try? JSONDecoder().decode(LayoutEditorPreferences.self, from: data),
              prefs.version <= LayoutEditorPreferences.currentVersion
        else { return LayoutEditorPreferences() }
        return prefs
    }

    /// Keeps an unreadable layout next to the new one instead of throwing it away.
    private func quarantine(_ data: Data) throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        var url = directory.appendingPathComponent("layout.unreadable-\(stamp).json")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("layout.unreadable-\(stamp)-\(n).json")
            n += 1
        }
        try data.write(to: url, options: .atomic)
    }

    private static func read(_ url: URL) -> Result<LayoutDocument, Error> {
        guard let data = try? Data(contentsOf: url) else { return .failure(LayoutError.invalidJSON("unreadable file")) }
        return decode(data)
    }

    private static func decode(_ data: Data) -> Result<LayoutDocument, Error> {
        Result { try LayoutCodec.decodeNormalized(data) }
    }
}
