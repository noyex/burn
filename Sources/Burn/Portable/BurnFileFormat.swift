import Foundation

/// Portable `.burn` file: one theme, layout, profile (with its theme) or tile style, shared between
/// macOS and Windows. Spec: `docs/burn-files.md`. Windows port: `windows/ui/src/lib/burnFile/`.
enum BurnFileFormat {
    static let formatName = "burn"
    static let currentVersion = 1
    static let fileExtension = "burn"
    /// Reverse-DNS type identifier for the future native file handler (Info.plist `UTExportedTypeDeclarations`).
    static let uniformTypeIdentifier = "app.burn.portable"
    static let mimeType = "application/vnd.burn+json"

    /// Theme id a profile file uses for the theme embedded next to it. Never a valid theme file name
    /// (the colon is illegal on Windows), so it can't collide with an installed theme.
    static let embeddedThemeId = "burn:embedded"

    static let maxBytes = 512 * 1024
    static let maxDepth = 32
    static let maxProfiles = 16
    static let maxScreensPerProfile = 16
    static let maxWidgetsPerScreen = 128
    static let maxGroupsPerScreen = 32
    static let maxOptionsPerWidget = 32
    static let maxListItems = 32
    static let maxLabelLength = 64
    static let maxAccounts = 64
    static let maxOverrideEntries = 64
    static let maxGradientColors = 8
    static let maxFonts = 4
    static let maxOptionNumber = 1_000_000.0

    /// Built-in theme names (docs/themes.md). An imported theme never takes one of these names,
    /// because a user file with the same name would replace the built-in theme.
    static let builtInThemeNames: Set<String> = [
        "aurora", "canvas", "circuit", "ember", "frost", "glass", "glow-dots",
        "graphite", "midnight", "neon", "nyx", "obsidian", "paper", "pastel",
        "porcelain", "prism", "rain", "raster", "terminal", "tide", "titanium",
    ]

    /// Known provider ids allowed as anonymous hints on exported account placeholders.
    static let knownProviders: Set<String> = ["claude", "codex", "cursor", "antigravity"]

    /// Safe settings sections allowed as `openSettings` click action targets.
    static let safeSettingsSections: Set<String> = ["general", "providers", "themes", "layout"]

    /// Maximum comma-separated tokens in a widget `source.scope` (for example `cpu,memory,disk`).
    static let maxScopeTokens = 8
}

enum BurnFileKind: String, CaseIterable, Sendable {
    case theme
    case layout
    case profile
    case tileStyle

    /// Payload key that must be present in the envelope for this kind.
    var payloadKey: String {
        switch self {
        case .theme: "theme"
        case .layout: "layout"
        case .profile: "profile"
        case .tileStyle: "tileStyle"
        }
    }
}

/// A fatal problem. Codes are shared with Windows (`BurnFileErrorCode`) and the fixtures.
struct BurnFileError: Error, Equatable, LocalizedError, Sendable {
    enum Code: String, Sendable {
        case tooLarge
        case tooDeep
        case invalidJSON
        case notBurnFile
        case unsupportedVersion
        case invalidEnvelope
        case invalidPayload
        case limitExceeded
        case emptyPayload
        case unmappedAccount
        case unknownLocalAccount
    }

    var code: Code
    var path: String
    var message: String

    init(_ code: Code, path: String, message: String) {
        self.code = code
        self.path = path
        self.message = message
    }

    var errorDescription: String? { message }
}

/// Something the sanitizer removed or changed. Shown in the export report and the import preview.
struct BurnFileIssue: Equatable, Hashable, Sendable {
    enum Code: String, Sendable {
        /// A key the format doesn't know; skipped.
        case droppedKey
        /// A value of the wrong type or format; skipped.
        case invalidValue
        /// A number outside its documented range; clamped.
        case clamped
        /// Background pictures reference local files and are never part of a `.burn` file.
        case droppedImage
        /// A title that names an account or looks like an email, path or URL.
        case droppedTitle
        /// A name that was empty, too long or looked personal; replaced by a generic one.
        case replacedName
        /// An identifier that wasn't a plain id; replaced by a generated one.
        case renamedId
        /// A local account id replaced by an anonymous placeholder.
        case anonymizedAccount
        /// A widget option that could carry personal text or commands.
        case droppedOption
        /// Shelf retention and capture are device settings; the local ones apply.
        case deviceSettings
        /// An `accounts` entry no widget uses.
        case unusedAccount
    }

    var code: Code
    var path: String

    init(_ code: Code, _ path: String) {
        self.code = code
        self.path = path
    }
}

/// Text and identifier rules. Every check is a plain character test so Swift and TypeScript agree exactly.
enum BurnText {
    static func utf16Less(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.lexicographicallyPrecedes(rhs.utf16)
    }

    /// `[A-Za-z0-9][A-Za-z0-9._-]{0,63}` without `..`: ids, tokens, provider and theme names.
    static func isSafeId(_ value: String) -> Bool {
        let units = Array(value.utf16)
        guard !units.isEmpty, units.count <= BurnFileFormat.maxLabelLength else { return false }
        for (index, unit) in units.enumerated() {
            let alnum = (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
            if index == 0 {
                if !alnum { return false }
            } else if !(alnum || unit == 0x2E || unit == 0x5F || unit == 0x2D) {
                return false
            }
            if index > 0, unit == 0x2E, units[index - 1] == 0x2E {
                return false
            }
        }
        return true
    }

    /// Safe `source.scope`: either a single safe id or a comma-separated list of safe ids
    /// (such as `cpu,memory,disk` from the Windows system overview widget).
    static func isSafeScope(_ value: String) -> Bool {
        let units = Array(value.utf16)
        guard !units.isEmpty, units.count <= BurnFileFormat.maxLabelLength else { return false }
        let parts = value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= BurnFileFormat.maxScopeTokens else { return false }
        return parts.allSatisfy(isSafeId)
    }

    /// SF Symbol style icon names: `[a-z0-9.]{1,64}` without `..`.
    static func isSafeIcon(_ value: String) -> Bool {
        let units = Array(value.utf16)
        guard !units.isEmpty, units.count <= BurnFileFormat.maxLabelLength else { return false }
        for (index, unit) in units.enumerated() {
            guard (unit >= 0x30 && unit <= 0x39) || (unit >= 0x61 && unit <= 0x7A) || unit == 0x2E else {
                return false
            }
            if index > 0, unit == 0x2E, units[index - 1] == 0x2E {
                return false
            }
        }
        return true
    }

    static func isHexColor(_ value: String) -> Bool {
        let units = Array(value.utf16)
        guard units.count == 7 || units.count == 9, units[0] == 0x23 else { return false }
        return units.dropFirst().allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) || ($0 >= 0x61 && $0 <= 0x66)
        }
    }

    /// Non-empty, trimmed, at most 64 UTF-16 units, no control or bidirectional override characters.
    static func isCleanLabel(_ value: String) -> Bool {
        let units = Array(value.utf16)
        guard !units.isEmpty, units.count <= BurnFileFormat.maxLabelLength else { return false }
        if isSpace(units.first!) || isSpace(units.last!) { return false }
        for unit in units {
            if unit < 0x20 || unit == 0x7F || (unit >= 0x80 && unit <= 0x9F) { return false }
            if (unit >= 0x202A && unit <= 0x202E) || (unit >= 0x2066 && unit <= 0x2069) { return false }
            if unit == 0x200E || unit == 0x200F || unit == 0xFEFF { return false }
        }
        return true
    }

    /// True when text looks like an email, handle, URL, URI scheme, path traversal or local file path.
    /// Such text never leaves the machine and is never accepted in portable labels.
    static func looksPersonal(_ value: String) -> Bool {
        if value.contains("@") || value.contains("://") || value.contains("\\") || value.contains("..") {
            return true
        }
        if value.hasPrefix("/") || value.hasPrefix("~") || value.hasPrefix("./") { return true }
        let lower = value.lowercased()
        let blockedSchemes = ["javascript:", "data:", "vbscript:", "mailto:", "file:"]
        if blockedSchemes.contains(where: { lower.hasPrefix($0) }) { return true }
        let blockedPathFragments = ["/users/", "/home/", "/var/", "/etc/", "/tmp/", "/library/", "/applications/"]
        if blockedPathFragments.contains(where: { lower.contains($0) }) { return true }
        let units = Array(value.utf16)
        if units.count >= 3, units[1] == 0x3A, units[2] == 0x2F || units[2] == 0x5C {
            let first = units[0]
            if (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A) { return true }
        }
        return false
    }

    /// True when a widget or `widget-instances` override id looks like a legacy or canonical account/group
    /// identifier (such as `account:<id>`, `group:<id>`, `member:<g>:<a>`, or `w-usage-account-<slug>`)
    /// rather than a clean anonymous portable id (`widget-account-1`, `widget-group-1`, `account-1`, `account-group-1`).
    static func isPersonalInstanceKey(_ value: String) -> Bool {
        let lower = value.lowercased()
        if lower.hasPrefix("account:") || lower.hasPrefix("group:") || lower.hasPrefix("member:") {
            return true
        }
        if isAnonymousAccountWidgetId(lower) {
            return false
        }
        if lower.contains("-account-") || lower.contains("-group-") || lower.contains("_account_") || lower.contains("_group_") {
            return true
        }
        return false
    }

    /// Matches clean generated anonymous account/group widget or placeholder ids:
    /// `widget-account-<n>`, `widget-group-<n>`, `account-<n>`, `account-group-<n>`.
    static func isAnonymousAccountWidgetId(_ value: String) -> Bool {
        let prefixes = ["widget-account-", "widget-group-", "account-group-", "account-"]
        for prefix in prefixes where value.hasPrefix(prefix) {
            let suffix = String(value.dropFirst(prefix.count))
            if isPositiveInteger(suffix) { return true }
        }
        return false
    }

    static func isPositiveInteger(_ value: String) -> Bool {
        let units = Array(value.utf16)
        guard !units.isEmpty, units[0] >= 0x31 && units[0] <= 0x39 else { return false }
        return units.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    /// Deterministic numbered id (`<prefix>-1`, `<prefix>-2`, ...) that does not collide with `existing`.
    static func nextNumberedId(prefix: String, existing: Set<String>) -> String {
        var index = 1
        while existing.contains("\(prefix)-\(index)") {
            index += 1
        }
        return "\(prefix)-\(index)"
    }

    /// Safe lowercase theme file id derived from a display name, never colliding with built-in themes or `existing`.
    static func slugifyThemeId(_ name: String, existing: Set<String>) -> String {
        var slug = ""
        var previousDash = false
        for unit in name.lowercased().utf16 {
            let alnum = (unit >= 0x30 && unit <= 0x39) || (unit >= 0x61 && unit <= 0x7A)
            if alnum {
                slug.unicodeScalars.append(UnicodeScalar(unit)!)
                previousDash = false
            } else if !slug.isEmpty && !previousDash {
                slug.append("-")
                previousDash = true
            }
            if slug.count >= 48 { break }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty { slug = "imported-theme" }
        let blocked = existing.union(BurnFileFormat.builtInThemeNames)
        if !blocked.contains(slug) { return slug }
        if BurnFileFormat.builtInThemeNames.contains(slug) && !blocked.contains("\(slug)-imported") {
            return "\(slug)-imported"
        }
        var suffix = 2
        while blocked.contains("\(slug)-\(suffix)") {
            suffix += 1
        }
        return "\(slug)-\(suffix)"
    }

    /// A label safe to write into a shared file.
    static func isShareableLabel(_ value: String) -> Bool {
        isCleanLabel(value) && !looksPersonal(value)
    }

    /// Rounds to 4 decimals the way JavaScript's `Math.round` does (halves go up).
    static func round4(_ value: Double) -> Double {
        let scaled = (value * 10000 + 0.5).rounded(.down) / 10000
        return scaled == 0 ? 0 : scaled
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0xA0 || unit == 0x3000
    }
}

/// Collects issues while walking a payload.
struct BurnIssueLog {
    private(set) var issues: [BurnFileIssue] = []

    mutating func add(_ code: BurnFileIssue.Code, _ path: String) {
        issues.append(BurnFileIssue(code, path))
    }
}

func burnPath(_ base: String, _ key: String) -> String {
    base.isEmpty ? key : "\(base).\(key)"
}

func burnPath(_ base: String, _ index: Int) -> String {
    "\(base)[\(index)]"
}
