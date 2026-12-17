import Foundation

/// Anonymous account or account-group placeholder carried by a `.burn` layout or profile file.
/// Never stores emails, tokens, local account ids or personal labels.
struct BurnAccountDescriptor: Equatable, Hashable, Sendable {
    var id: String
    var kind: BurnAccountSlot.Kind
    /// Optional allowlisted provider id (`claude`, `codex`, `cursor`, `antigravity`) for import UI filtering.
    var provider: String?
    /// Number of widget references (including group member qualifiers) pointing at this placeholder.
    var widgetCount: Int

    var slot: BurnAccountSlot { BurnAccountSlot(kind: kind, id: id) }
}

/// Sanitized payload of a `tileStyle` `.burn` file.
struct BurnTileStylePayload: Equatable, Hashable, Sendable {
    var surfaceToken: String?
    var appearance: LayoutThemeAppearance?
    /// Sanitized theme scope layer matching `overrides.widget-instances.<id>` from `docs/themes.md`.
    var layer: BurnJSON?
}

/// Validated, sanitized portable `.burn` document ready to preview, save or materialize.
struct BurnPortableDocument: Equatable, Sendable {
    var version: Int
    var kind: BurnFileKind
    var name: String
    var accounts: [BurnAccountDescriptor]
    var theme: BurnJSON?
    var layout: BurnJSON?
    var profile: BurnJSON?
    var tileStyle: BurnTileStylePayload?
    var canonicalJSON: BurnJSON

    func canonicalText() -> String { canonicalJSON.canonicalText() }
    func canonicalData() -> Data { canonicalJSON.canonicalData() }
}

/// Result of exporting Burn state into a portable `.burn` file.
struct BurnExportResult: Equatable, Sendable {
    var document: BurnPortableDocument
    var data: Data
    var text: String
    var issues: [BurnFileIssue]
    /// Export mapping from local account/group slot to the anonymous placeholder written to the file.
    var accountPlaceholders: [BurnAccountSlot: String]
    /// Export mapping from local widget id to the widget id written to the file.
    var widgetIdMap: [String: String]
}

/// Compact summary of a `tileStyle` payload for import preview UIs.
struct BurnTileStyleSummary: Equatable, Hashable, Sendable {
    var surfaceToken: String?
    var appearance: LayoutThemeAppearance?
    var hasLayer: Bool
    var layerSections: [String]
}

/// Read-only preview returned before any import mutates local layouts, themes or disk files.
struct BurnImportPreview: Equatable, Sendable {
    var kind: BurnFileKind
    var version: Int
    var name: String
    var includesEmbeddedTheme: Bool
    var profileCount: Int
    var screenCount: Int
    var widgetCount: Int
    var groupCount: Int
    var themeSections: [String]
    var tileStyleSummary: BurnTileStyleSummary?
    var requiredAccountMappings: [BurnAccountDescriptor]
    var issues: [BurnFileIssue]

    var requiresAccountMapping: Bool { !requiredAccountMappings.isEmpty }
}

/// Output of inspecting an untrusted `.burn` file.
struct BurnDecodedImport: Equatable, Sendable {
    var document: BurnPortableDocument
    var preview: BurnImportPreview
}

/// Result of probing a file's version header without mutating or failing on newer versions.
enum BurnFileVersionProbe: Equatable, Sendable {
    case supported(version: Int, kind: BurnFileKind)
    case newerVersion(Int)
    case unsupportedVersion(Int)
    case invalid(BurnFileError)

    var isUnknownNewerVersion: Bool {
        if case .newerVersion = self { return true }
        return false
    }
}

/// Local account or account group available on the receiving machine for explicit import remapping.
struct BurnLocalAccount: Equatable, Hashable, Sendable {
    var id: String
    var kind: BurnAccountSlot.Kind
    var provider: String?
}

/// Explicit user-selected binding from file placeholders (`account-1`, `account-group-1`) to local ids.
/// Importers never bind accounts automatically; every required placeholder must be present here.
struct BurnAccountMapping: Equatable, Sendable {
    var accounts: [String: String]
    var accountGroups: [String: String]

    static let empty = BurnAccountMapping(accounts: [:], accountGroups: [:])

    init(accounts: [String: String] = [:], accountGroups: [String: String] = [:]) {
        self.accounts = accounts
        self.accountGroups = accountGroups
    }

    func localId(for slot: BurnAccountSlot) -> String? {
        let raw = switch slot.kind {
        case .account: accounts[slot.id]
        case .accountGroup: accountGroups[slot.id]
        }
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }
}

/// How an imported multi-profile `layout` file merges into the local layout document.
enum BurnLayoutImportStrategy: String, Sendable {
    case replaceDocument
    case appendProfiles
}

/// Ready-to-save theme produced by `BurnPortableImporter.materializeTheme` or an embedded profile theme.
struct BurnThemeImportPlan: Equatable, Sendable {
    /// Non-colliding lowercase filename stem (never overwrites built-in or existing user themes).
    var suggestedThemeId: String
    var themeJSON: BurnJSON
    var themeData: Data
}

/// Ready-to-apply layout document produced by `BurnPortableImporter.materializeLayout`.
struct BurnLayoutImportPlan: Equatable, Sendable {
    var document: LayoutDocument
    var importedProfileIds: [String]
}

/// Ready-to-apply profile update produced by `BurnPortableImporter.materializeProfile`.
struct BurnProfileImportPlan: Equatable, Sendable {
    var document: LayoutDocument
    var importedProfileId: String
    var embeddedTheme: BurnThemeImportPlan?
}

/// Ready-to-apply single-tile styling produced by `BurnPortableImporter.materializeTileStyle`.
struct BurnTileStyleImportPlan: Equatable, Sendable {
    var document: LayoutDocument
    var targetWidgetId: String
    /// Sanitized theme scope layer to store under `overrides["widget-instances"][targetWidgetId]`.
    var widgetInstanceOverride: BurnJSON?
}

// MARK: - Codec (Export & Inspect)

/// Standalone encoder/decoder for portable `.burn` files.
/// Never reads or writes disk, never performs network I/O, and never touches host stores.
enum BurnPortableCodec {
    // MARK: Export

    static func exportTheme(_ rawThemeData: Data, name: String? = nil) throws -> BurnExportResult {
        let parsed = try BurnJSON.parse(rawThemeData, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth)
        return try exportThemeJSON(parsed, name: name)
    }

    static func exportThemeJSON(_ themeJSON: BurnJSON, name: String? = nil) throws -> BurnExportResult {
        var log = BurnIssueLog()
        let sanitized = try BurnThemeSanitizer.sanitizeTheme(themeJSON, path: "theme", options: .standard, log: &log)
        try ensureNonEmptyTheme(sanitized, path: "theme")

        let displayName = resolveExportName(
            explicit: name,
            fallbackCandidate: sanitized.objectValue?["name"]?.stringValue,
            defaultName: "Burn Theme",
            log: &log
        )
        let envelope = buildEnvelope(kind: .theme, name: displayName, accounts: [], theme: sanitized)
        let doc = BurnPortableDocument(
            version: BurnFileFormat.currentVersion,
            kind: .theme,
            name: displayName,
            accounts: [],
            theme: sanitized,
            layout: nil,
            profile: nil,
            tileStyle: nil,
            canonicalJSON: envelope
        )
        return try finalizeExport(doc, issues: log.issues, accountPlaceholders: [:], widgetIdMap: [:])
    }

    static func exportLayout(
        _ document: LayoutDocument,
        name: String? = nil,
        localAccountProviders: [String: String] = [:]
    ) throws -> BurnExportResult {
        let rawData = try LayoutCodec.encode(LayoutEngine.normalize(document), pretty: false)
        let rawJSON = try BurnJSON.parse(rawData, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth)
        guard let rawObj = rawJSON.objectValue else {
            throw BurnFileError(.invalidPayload, path: "layout", message: "Layout must be an object.")
        }
        let layoutInput: BurnJSON = .object([
            "activeProfileId": rawObj["activeProfileId"] ?? .string(""),
            "profiles": rawObj["profiles"] ?? .array([]),
        ])

        var sanitizer = BurnLayoutSanitizer(
            mode: .export,
            allowsEmbeddedTheme: false,
            localAccountProviders: localAccountProviders
        )
        let sanitizedLayout = try sanitizer.sanitizeLayout(layoutInput, path: "layout")
        var log = BurnIssueLog()
        for issue in sanitizer.issues { log.add(issue.code, issue.path) }

        let descriptors = buildExportAccountDescriptors(from: sanitizer)
        let displayName = resolveExportName(
            explicit: name,
            fallbackCandidate: nil,
            defaultName: "Burn Layout",
            log: &log
        )
        let envelope = buildEnvelope(kind: .layout, name: displayName, accounts: descriptors, layout: sanitizedLayout)
        let doc = BurnPortableDocument(
            version: BurnFileFormat.currentVersion,
            kind: .layout,
            name: displayName,
            accounts: descriptors,
            theme: nil,
            layout: sanitizedLayout,
            profile: nil,
            tileStyle: nil,
            canonicalJSON: envelope
        )
        return try finalizeExport(
            doc,
            issues: log.issues,
            accountPlaceholders: sanitizer.accountPlaceholders,
            widgetIdMap: sanitizer.widgetIdMap
        )
    }

    static func exportProfile(
        _ profile: LayoutProfile,
        themeData: Data? = nil,
        name: String? = nil,
        localAccountProviders: [String: String] = [:]
    ) throws -> BurnExportResult {
        let themeJSON: BurnJSON? = try themeData.map {
            try BurnJSON.parse($0, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth)
        }
        return try exportProfile(
            profile,
            themeJSON: themeJSON,
            name: name,
            localAccountProviders: localAccountProviders
        )
    }

    static func exportProfile(
        _ profile: LayoutProfile,
        themeJSON: BurnJSON?,
        name: String? = nil,
        localAccountProviders: [String: String] = [:]
    ) throws -> BurnExportResult {
        let normalizedDoc = LayoutEngine.normalize(LayoutDocument(
            documentId: "export-temp",
            activeProfileId: profile.id,
            profiles: [profile]
        ))
        let normalizedProfile = normalizedDoc.profiles[0]
        let encoder = JSONEncoder()
        let rawProfileData = try encoder.encode(normalizedProfile)
        let rawProfileJSON = try BurnJSON.parse(rawProfileData, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth)

        var sanitizer = BurnLayoutSanitizer(
            mode: .export,
            allowsEmbeddedTheme: themeJSON != nil,
            localAccountProviders: localAccountProviders
        )
        var sanitizedProfile = try sanitizer.sanitizeProfile(rawProfileJSON, path: "profile")
        var log = BurnIssueLog()
        for issue in sanitizer.issues { log.add(issue.code, issue.path) }

        var sanitizedTheme: BurnJSON?
        if let themeJSON {
            let themeOptions = BurnThemeSanitizeOptions(widgetInstanceMap: sanitizer.widgetInstanceOverrideMap)
            let theme = try BurnThemeSanitizer.sanitizeTheme(themeJSON, path: "theme", options: themeOptions, log: &log)
            try ensureNonEmptyTheme(theme, path: "theme")
            sanitizedTheme = theme
            sanitizedProfile = bindEmbeddedTheme(
                in: sanitizedProfile,
                originalProfileThemeId: normalizedProfile.themeRef?.themeId
            )
        }

        let descriptors = buildExportAccountDescriptors(from: sanitizer)
        let displayName = resolveExportName(
            explicit: name,
            fallbackCandidate: sanitizedProfile.objectValue?["name"]?.stringValue,
            defaultName: "Burn Profile",
            log: &log
        )
        let envelope = buildEnvelope(
            kind: .profile,
            name: displayName,
            accounts: descriptors,
            theme: sanitizedTheme,
            profile: sanitizedProfile
        )
        let doc = BurnPortableDocument(
            version: BurnFileFormat.currentVersion,
            kind: .profile,
            name: displayName,
            accounts: descriptors,
            theme: sanitizedTheme,
            layout: nil,
            profile: sanitizedProfile,
            tileStyle: nil,
            canonicalJSON: envelope
        )
        return try finalizeExport(
            doc,
            issues: log.issues,
            accountPlaceholders: sanitizer.accountPlaceholders,
            widgetIdMap: sanitizer.widgetIdMap
        )
    }

    static func exportTileStyle(
        surfaceToken: String? = nil,
        appearance: LayoutThemeAppearance? = nil,
        layerData: Data? = nil,
        name: String? = nil
    ) throws -> BurnExportResult {
        let layerJSON: BurnJSON? = try layerData.map {
            try BurnJSON.parse($0, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth)
        }
        return try exportTileStyle(
            surfaceToken: surfaceToken,
            appearance: appearance,
            layerJSON: layerJSON,
            name: name
        )
    }

    static func exportTileStyle(
        surfaceToken: String? = nil,
        appearance: LayoutThemeAppearance? = nil,
        layerJSON: BurnJSON?,
        name: String? = nil
    ) throws -> BurnExportResult {
        var rawObj: [String: BurnJSON] = [:]
        if let surfaceToken { rawObj["surfaceToken"] = .string(surfaceToken) }
        if let appearance { rawObj["appearance"] = .string(appearance.rawValue) }
        if let layerJSON { rawObj["layer"] = layerJSON }

        var log = BurnIssueLog()
        let sanitized = try BurnThemeSanitizer.sanitizeTileStyle(.object(rawObj), path: "tileStyle", log: &log)
        let payload = decodeTileStylePayload(sanitized)
        let displayName = resolveExportName(explicit: name, fallbackCandidate: nil, defaultName: "Tile Style", log: &log)
        let envelope = buildEnvelope(kind: .tileStyle, name: displayName, accounts: [], tileStyle: sanitized)
        let doc = BurnPortableDocument(
            version: BurnFileFormat.currentVersion,
            kind: .tileStyle,
            name: displayName,
            accounts: [],
            theme: nil,
            layout: nil,
            profile: nil,
            tileStyle: payload,
            canonicalJSON: envelope
        )
        return try finalizeExport(doc, issues: log.issues, accountPlaceholders: [:], widgetIdMap: [:])
    }

    // MARK: Inspect & Probe

    static func inspect(_ text: String) throws -> BurnDecodedImport {
        try inspect(Data(text.utf8))
    }

    /// Parses, validates, bounds-checks and sanitizes an untrusted `.burn` file without applying it.
    static func inspect(_ data: Data) throws -> BurnDecodedImport {
        let root = try BurnJSON.parse(data, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth)
        guard let object = root.objectValue, object["format"]?.stringValue == BurnFileFormat.formatName else {
            throw BurnFileError(.notBurnFile, path: "format", message: "Not a Burn portable file.")
        }
        guard let versionNumber = object["version"]?.numberValue,
              versionNumber == versionNumber.rounded(),
              abs(versionNumber) < 1e9 else {
            throw BurnFileError(.invalidEnvelope, path: "version", message: "Missing or invalid file version.")
        }
        let version = Int(versionNumber)
        guard version == BurnFileFormat.currentVersion else {
            throw BurnFileError(
                .unsupportedVersion,
                path: "version",
                message: "Unsupported .burn file version \(version). Update Burn to open this file."
            )
        }
        guard let kindRaw = object["kind"]?.stringValue, let kind = BurnFileKind(rawValue: kindRaw) else {
            throw BurnFileError(.invalidEnvelope, path: "kind", message: "Unknown .burn file kind.")
        }

        var allowedKeys: Set<String> = ["format", "version", "kind", "name", kind.payloadKey]
        if kind == .profile { allowedKeys.insert("theme") }
        if kind == .layout || kind == .profile { allowedKeys.insert("accounts") }

        var log = BurnIssueLog()
        for key in object.keys.sorted(by: BurnText.utf16Less) where !allowedKeys.contains(key) {
            log.add(.droppedKey, key)
        }

        guard let payloadValue = object[kind.payloadKey] else {
            throw BurnFileError(.invalidPayload, path: kind.payloadKey, message: "Missing \(kind.payloadKey) payload.")
        }

        var sanitizedTheme: BurnJSON?
        var sanitizedLayout: BurnJSON?
        var sanitizedProfile: BurnJSON?
        var sanitizedTileStyleJSON: BurnJSON?
        var tileStylePayload: BurnTileStylePayload?
        var accountDescriptors: [BurnAccountDescriptor] = []

        switch kind {
        case .theme:
            let theme = try BurnThemeSanitizer.sanitizeTheme(payloadValue, path: "theme", options: .standard, log: &log)
            try ensureNonEmptyTheme(theme, path: "theme")
            sanitizedTheme = theme

        case .layout:
            var sanitizer = BurnLayoutSanitizer(mode: .import, allowsEmbeddedTheme: false)
            let layout = try sanitizer.sanitizeLayout(payloadValue, path: "layout")
            for issue in sanitizer.issues { log.add(issue.code, issue.path) }
            sanitizedLayout = layout
            accountDescriptors = try sanitizeImportedAccounts(
                object["accounts"],
                usedSlots: sanitizer.accountSlots,
                widgetCounts: sanitizer.accountWidgetCounts,
                log: &log
            )

        case .profile:
            var hasEmbeddedTheme = false
            if let rawTheme = object["theme"] {
                let theme = try BurnThemeSanitizer.sanitizeTheme(rawTheme, path: "theme", options: .standard, log: &log)
                try ensureNonEmptyTheme(theme, path: "theme")
                sanitizedTheme = theme
                hasEmbeddedTheme = true
            }
            var sanitizer = BurnLayoutSanitizer(mode: .import, allowsEmbeddedTheme: hasEmbeddedTheme)
            let profile = try sanitizer.sanitizeProfile(payloadValue, path: "profile")
            for issue in sanitizer.issues { log.add(issue.code, issue.path) }
            sanitizedProfile = profile
            accountDescriptors = try sanitizeImportedAccounts(
                object["accounts"],
                usedSlots: sanitizer.accountSlots,
                widgetCounts: sanitizer.accountWidgetCounts,
                log: &log
            )

        case .tileStyle:
            let style = try BurnThemeSanitizer.sanitizeTileStyle(payloadValue, path: "tileStyle", log: &log)
            sanitizedTileStyleJSON = style
            tileStylePayload = decodeTileStylePayload(style)
        }

        let defaultName: String = switch kind {
        case .theme: sanitizedTheme?.objectValue?["name"]?.stringValue ?? "Imported Theme"
        case .layout: "Imported Layout"
        case .profile: sanitizedProfile?.objectValue?["name"]?.stringValue ?? "Imported Profile"
        case .tileStyle: "Imported Tile Style"
        }
        let name: String
        if let rawName = object["name"] {
            if let text = rawName.stringValue, BurnText.isShareableLabel(text) {
                name = text
            } else {
                log.add(.replacedName, "name")
                name = defaultName
            }
        } else {
            name = defaultName
        }

        let envelope = buildEnvelope(
            kind: kind,
            name: name,
            accounts: accountDescriptors,
            theme: sanitizedTheme,
            layout: sanitizedLayout,
            profile: sanitizedProfile,
            tileStyle: sanitizedTileStyleJSON
        )
        let doc = BurnPortableDocument(
            version: version,
            kind: kind,
            name: name,
            accounts: accountDescriptors,
            theme: sanitizedTheme,
            layout: sanitizedLayout,
            profile: sanitizedProfile,
            tileStyle: tileStylePayload,
            canonicalJSON: envelope
        )
        let preview = buildPreview(for: doc, issues: log.issues)
        return BurnDecodedImport(document: doc, preview: preview)
    }

    /// Lightweight version header probe used before touching an existing file on disk.
    static func probeVersion(_ data: Data) -> BurnFileVersionProbe {
        do {
            let root = try BurnJSON.parse(data, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth)
            guard let object = root.objectValue, object["format"]?.stringValue == BurnFileFormat.formatName else {
                return .invalid(BurnFileError(.notBurnFile, path: "format", message: "Not a Burn portable file."))
            }
            guard let versionNumber = object["version"]?.numberValue,
                  versionNumber == versionNumber.rounded(),
                  abs(versionNumber) < 1e9 else {
                return .invalid(BurnFileError(.invalidEnvelope, path: "version", message: "Missing or invalid file version."))
            }
            let version = Int(versionNumber)
            if version > BurnFileFormat.currentVersion {
                return .newerVersion(version)
            }
            if version < BurnFileFormat.currentVersion {
                return .unsupportedVersion(version)
            }
            guard let kindRaw = object["kind"]?.stringValue, let kind = BurnFileKind(rawValue: kindRaw) else {
                return .invalid(BurnFileError(.invalidEnvelope, path: "kind", message: "Unknown .burn file kind."))
            }
            return .supported(version: version, kind: kind)
        } catch let error as BurnFileError {
            return .invalid(error)
        } catch {
            return .invalid(BurnFileError(.invalidJSON, path: "", message: "Not valid JSON."))
        }
    }

    // MARK: - Internal helpers

    private static func ensureNonEmptyTheme(_ theme: BurnJSON, path: String) throws {
        guard let object = theme.objectValue else {
            throw BurnFileError(.invalidPayload, path: path, message: "Theme must be an object.")
        }
        let hasStyle = object.keys.contains { $0 != "name" }
        guard hasStyle else {
            throw BurnFileError(.emptyPayload, path: path, message: "Theme has no usable styling.")
        }
    }

    private static func resolveExportName(
        explicit: String?,
        fallbackCandidate: String?,
        defaultName: String,
        log: inout BurnIssueLog
    ) -> String {
        if let explicit {
            if BurnText.isShareableLabel(explicit) { return explicit }
            log.add(.replacedName, "name")
        }
        if let fallbackCandidate, BurnText.isShareableLabel(fallbackCandidate) {
            return fallbackCandidate
        }
        return defaultName
    }

    private static func buildExportAccountDescriptors(from sanitizer: BurnLayoutSanitizer) -> [BurnAccountDescriptor] {
        sanitizer.accountSlots.map { slot in
            BurnAccountDescriptor(
                id: slot.id,
                kind: slot.kind,
                provider: sanitizer.accountProviders[slot],
                widgetCount: sanitizer.accountWidgetCounts[slot] ?? 0
            )
        }
    }

    private static func sanitizeImportedAccounts(
        _ value: BurnJSON?,
        usedSlots: [BurnAccountSlot],
        widgetCounts: [BurnAccountSlot: Int],
        log: inout BurnIssueLog
    ) throws -> [BurnAccountDescriptor] {
        var declaredProviders: [BurnAccountSlot: String] = [:]
        if let value {
            guard let list = value.arrayValue else {
                log.add(.invalidValue, "accounts")
                return usedSlots.map {
                    BurnAccountDescriptor(id: $0.id, kind: $0.kind, provider: nil, widgetCount: widgetCounts[$0] ?? 0)
                }
            }
            guard list.count <= BurnFileFormat.maxAccounts else {
                throw BurnFileError(.limitExceeded, path: "accounts", message: "More than \(BurnFileFormat.maxAccounts) accounts.")
            }
            let usedSet = Set(usedSlots)
            for (index, item) in list.enumerated() {
                let itemPath = burnPath("accounts", index)
                guard let obj = item.objectValue,
                      let id = obj["id"]?.stringValue,
                      BurnText.isSafeId(id),
                      let kindRaw = obj["kind"]?.stringValue,
                      let kind = BurnAccountSlot.Kind(rawValue: kindRaw) else {
                    log.add(.invalidValue, itemPath)
                    continue
                }
                for key in obj.keys.sorted(by: BurnText.utf16Less) where !["id", "kind", "provider"].contains(key) {
                    log.add(.droppedKey, burnPath(itemPath, key))
                }
                let slot = BurnAccountSlot(kind: kind, id: id)
                if !usedSet.contains(slot) {
                    log.add(.unusedAccount, itemPath)
                    continue
                }
                if let rawProvider = obj["provider"] {
                    if kind == .account,
                       let provider = rawProvider.stringValue,
                       BurnFileFormat.knownProviders.contains(provider) {
                        declaredProviders[slot] = provider
                    } else {
                        log.add(.invalidValue, burnPath(itemPath, "provider"))
                    }
                }
            }
        }
        return usedSlots.map { slot in
            BurnAccountDescriptor(
                id: slot.id,
                kind: slot.kind,
                provider: declaredProviders[slot],
                widgetCount: widgetCounts[slot] ?? 0
            )
        }
    }

    private static func bindEmbeddedTheme(in profile: BurnJSON, originalProfileThemeId: String?) -> BurnJSON {
        guard var profileObj = profile.objectValue else { return profile }
        var refObj = profileObj["themeRef"]?.objectValue ?? [:]
        refObj["themeId"] = .string(BurnFileFormat.embeddedThemeId)
        profileObj["themeRef"] = .object(refObj)

        if let originalProfileThemeId, !originalProfileThemeId.isEmpty,
           let screens = profileObj["screens"]?.arrayValue {
            profileObj["screens"] = .array(screens.map { screen in
                rewriteThemeId(in: screen, from: originalProfileThemeId, to: BurnFileFormat.embeddedThemeId)
            })
        }
        return .object(profileObj)
    }

    private static func rewriteThemeId(in node: BurnJSON, from oldId: String, to newId: String) -> BurnJSON {
        switch node {
        case var .object(obj):
            if var ref = obj["themeRef"]?.objectValue, ref["themeId"]?.stringValue == oldId {
                ref["themeId"] = .string(newId)
                obj["themeRef"] = .object(ref)
            }
            for key in ["screens", "widgets", "groups"] {
                if let items = obj[key]?.arrayValue {
                    obj[key] = .array(items.map { rewriteThemeId(in: $0, from: oldId, to: newId) })
                }
            }
            return .object(obj)
        default:
            return node
        }
    }

    private static func decodeTileStylePayload(_ value: BurnJSON) -> BurnTileStylePayload {
        let obj = value.objectValue ?? [:]
        return BurnTileStylePayload(
            surfaceToken: obj["surfaceToken"]?.stringValue,
            appearance: obj["appearance"]?.stringValue.flatMap(LayoutThemeAppearance.init(rawValue:)),
            layer: obj["layer"]
        )
    }

    private static func buildEnvelope(
        kind: BurnFileKind,
        name: String,
        accounts: [BurnAccountDescriptor],
        theme: BurnJSON? = nil,
        layout: BurnJSON? = nil,
        profile: BurnJSON? = nil,
        tileStyle: BurnJSON? = nil
    ) -> BurnJSON {
        var obj: [String: BurnJSON] = [
            "format": .string(BurnFileFormat.formatName),
            "version": .number(Double(BurnFileFormat.currentVersion)),
            "kind": .string(kind.rawValue),
            "name": .string(name),
        ]
        if !accounts.isEmpty {
            obj["accounts"] = .array(accounts.map { descriptor in
                var entry: [String: BurnJSON] = [
                    "id": .string(descriptor.id),
                    "kind": .string(descriptor.kind.rawValue),
                ]
                if let provider = descriptor.provider {
                    entry["provider"] = .string(provider)
                }
                return .object(entry)
            })
        }
        if let theme { obj["theme"] = theme }
        if let layout { obj["layout"] = layout }
        if let profile { obj["profile"] = profile }
        if let tileStyle { obj["tileStyle"] = tileStyle }
        return .object(obj)
    }

    private static func finalizeExport(
        _ document: BurnPortableDocument,
        issues: [BurnFileIssue],
        accountPlaceholders: [BurnAccountSlot: String],
        widgetIdMap: [String: String]
    ) throws -> BurnExportResult {
        let text = document.canonicalText()
        let data = Data(text.utf8)
        guard data.count <= BurnFileFormat.maxBytes else {
            throw BurnFileError(
                .tooLarge,
                path: "",
                message: "Exported .burn file exceeds \(BurnFileFormat.maxBytes) bytes."
            )
        }
        return BurnExportResult(
            document: document,
            data: data,
            text: text,
            issues: issues,
            accountPlaceholders: accountPlaceholders,
            widgetIdMap: widgetIdMap
        )
    }

    private static func buildPreview(for document: BurnPortableDocument, issues: [BurnFileIssue]) -> BurnImportPreview {
        var profiles: [BurnJSON] = []
        if let layout = document.layout?.objectValue, let list = layout["profiles"]?.arrayValue {
            profiles = list
        } else if let profile = document.profile {
            profiles = [profile]
        }

        var screenCount = 0
        var widgetCount = 0
        var groupCount = 0
        for profile in profiles {
            let screens = profile.objectValue?["screens"]?.arrayValue ?? []
            screenCount += screens.count
            for screen in screens {
                widgetCount += screen.objectValue?["widgets"]?.arrayValue?.count ?? 0
                groupCount += screen.objectValue?["groups"]?.arrayValue?.count ?? 0
            }
        }

        let themeSections: [String]
        if let themeObj = document.theme?.objectValue {
            themeSections = themeObj.keys
                .filter { $0 != "name" }
                .sorted(by: BurnText.utf16Less)
        } else {
            themeSections = []
        }

        let tileStyleSummary: BurnTileStyleSummary? = document.tileStyle.map { payload in
            let sections = payload.layer?.objectValue?.keys.sorted(by: BurnText.utf16Less) ?? []
            return BurnTileStyleSummary(
                surfaceToken: payload.surfaceToken,
                appearance: payload.appearance,
                hasLayer: payload.layer != nil,
                layerSections: sections
            )
        }

        return BurnImportPreview(
            kind: document.kind,
            version: document.version,
            name: document.name,
            includesEmbeddedTheme: document.kind == .profile && document.theme != nil,
            profileCount: profiles.count,
            screenCount: screenCount,
            widgetCount: widgetCount,
            groupCount: groupCount,
            themeSections: themeSections,
            tileStyleSummary: tileStyleSummary,
            requiredAccountMappings: document.accounts,
            issues: issues
        )
    }
}

// MARK: - Importer (Explicit Account Remapping & Materialization)

/// Applies an inspected `.burn` file into Burn's theme or layout models after the user confirms the preview.
/// Never auto-binds accounts and never overwrites existing themes or profiles.
enum BurnPortableImporter {
    /// Verifies every placeholder in `decoded.preview.requiredAccountMappings` has an explicit local binding.
    static func validateAccountMapping(
        _ mapping: BurnAccountMapping,
        for decoded: BurnDecodedImport,
        availableLocalAccounts: [BurnLocalAccount]? = nil
    ) throws {
        let localBySlot: Set<BurnAccountSlot>? = availableLocalAccounts.map { list in
            Set(list.map { BurnAccountSlot(kind: $0.kind, id: $0.id) })
        }
        for descriptor in decoded.preview.requiredAccountMappings {
            guard let localId = mapping.localId(for: descriptor.slot) else {
                throw BurnFileError(
                    .unmappedAccount,
                    path: "accounts.\(descriptor.id)",
                    message: "Select a local \(descriptor.kind == .account ? "account" : "account group") for \(descriptor.id)."
                )
            }
            if let localBySlot, !localBySlot.contains(BurnAccountSlot(kind: descriptor.kind, id: localId)) {
                throw BurnFileError(
                    .unknownLocalAccount,
                    path: "accounts.\(descriptor.id)",
                    message: "Local \(descriptor.kind == .account ? "account" : "account group") '\(localId)' was not found."
                )
            }
        }
    }

    static func materializeTheme(
        _ decoded: BurnDecodedImport,
        existingThemeIds: Set<String> = [],
        preferredThemeId: String? = nil
    ) throws -> BurnThemeImportPlan {
        guard decoded.document.kind == .theme, let themeJSON = decoded.document.theme else {
            throw BurnFileError(.invalidPayload, path: "theme", message: "Expected a theme .burn file.")
        }
        return makeThemePlan(themeJSON, fallbackName: decoded.document.name, existingThemeIds: existingThemeIds, preferredThemeId: preferredThemeId)
    }

    static func materializeLayout(
        _ decoded: BurnDecodedImport,
        into existingDocument: LayoutDocument? = nil,
        strategy: BurnLayoutImportStrategy = .replaceDocument,
        accountMapping: BurnAccountMapping = .empty,
        availableLocalAccounts: [BurnLocalAccount]? = nil,
        localShelfPolicy: ShelfSemantics? = nil,
        documentId: String? = nil
    ) throws -> BurnLayoutImportPlan {
        guard decoded.document.kind == .layout, let layoutJSON = decoded.document.layout else {
            throw BurnFileError(.invalidPayload, path: "layout", message: "Expected a layout .burn file.")
        }
        try validateAccountMapping(accountMapping, for: decoded, availableLocalAccounts: availableLocalAccounts)

        let localShelf = localShelfPolicy ?? existingShelfDeviceSettings(from: existingDocument)
        let remappedLayout = applyRemappingAndLocalShelf(
            layoutJSON,
            accountMapping: accountMapping,
            embeddedThemeId: nil,
            localShelf: localShelf
        )

        guard let layoutObj = remappedLayout.objectValue,
              let activeProfileId = layoutObj["activeProfileId"]?.stringValue,
              let profilesJSON = layoutObj["profiles"] else {
            throw BurnFileError(.invalidPayload, path: "layout", message: "Layout payload is malformed.")
        }
        let importedProfiles = try decodeProfiles(profilesJSON)

        switch strategy {
        case .replaceDocument:
            let nextDoc = LayoutEngine.normalize(LayoutDocument(
                schemaVersion: LayoutSchema.currentVersion,
                documentId: documentId ?? existingDocument?.documentId ?? "layout-imported",
                activeProfileId: activeProfileId,
                profiles: importedProfiles
            ))
            return BurnLayoutImportPlan(
                document: nextDoc,
                importedProfileIds: nextDoc.profiles.map(\.id)
            )

        case .appendProfiles:
            guard var base = existingDocument else {
                let nextDoc = LayoutEngine.normalize(LayoutDocument(
                    schemaVersion: LayoutSchema.currentVersion,
                    documentId: documentId ?? "layout-imported",
                    activeProfileId: activeProfileId,
                    profiles: importedProfiles
                ))
                return BurnLayoutImportPlan(
                    document: nextDoc,
                    importedProfileIds: nextDoc.profiles.map(\.id)
                )
            }
            var usedIds = Set(base.profiles.map(\.id))
            var addedIds: [String] = []
            for var profile in importedProfiles {
                let uniqueId = LayoutEngine.nextStableId(base: profile.id, existingIds: usedIds)
                usedIds.insert(uniqueId)
                profile.id = uniqueId
                base.profiles.append(profile)
                addedIds.append(uniqueId)
            }
            let normalized = LayoutEngine.normalize(base)
            return BurnLayoutImportPlan(document: normalized, importedProfileIds: addedIds)
        }
    }

    static func materializeProfile(
        _ decoded: BurnDecodedImport,
        into existingDocument: LayoutDocument,
        existingThemeIds: Set<String> = [],
        preferredThemeId: String? = nil,
        accountMapping: BurnAccountMapping = .empty,
        availableLocalAccounts: [BurnLocalAccount]? = nil,
        localShelfPolicy: ShelfSemantics? = nil,
        activate: Bool = true
    ) throws -> BurnProfileImportPlan {
        guard decoded.document.kind == .profile, let profileJSON = decoded.document.profile else {
            throw BurnFileError(.invalidPayload, path: "profile", message: "Expected a profile .burn file.")
        }
        try validateAccountMapping(accountMapping, for: decoded, availableLocalAccounts: availableLocalAccounts)

        let embeddedThemeId = decoded.document.theme.map {
            makeThemePlan($0, fallbackName: decoded.document.name, existingThemeIds: existingThemeIds,
                          preferredThemeId: preferredThemeId).suggestedThemeId
        }

        let localShelf = localShelfPolicy ?? existingShelfDeviceSettings(from: existingDocument)
        let remappedProfileJSON = applyRemappingAndLocalShelf(
            profileJSON,
            accountMapping: accountMapping,
            embeddedThemeId: embeddedThemeId,
            localShelf: localShelf
        )
        var profile = try decodeProfile(remappedProfileJSON)

        var nextDoc = existingDocument
        let existingIds = Set(nextDoc.profiles.map(\.id))
        let uniqueProfileId = LayoutEngine.nextStableId(base: profile.id, existingIds: existingIds)
        profile.id = uniqueProfileId
        nextDoc.profiles.append(profile)
        if activate {
            nextDoc.activeProfileId = uniqueProfileId
        }
        let normalized = LayoutEngine.normalize(nextDoc)
        // Normalization preserves screen and widget order while making widget IDs unique across profiles.
        let finalProfile = normalized.profiles[normalized.profiles.count - 1]
        var screenIds: [String: String] = [:]
        var widgetIds: [String: String] = [:]
        for (original, final) in zip(profile.screens, finalProfile.screens) {
            screenIds[original.id] = final.id
            for (originalWidget, finalWidget) in zip(original.widgets, final.widgets) {
                widgetIds[originalWidget.id] = finalWidget.id
            }
        }
        let embeddedThemePlan = decoded.document.theme.map { theme -> BurnThemeImportPlan in
            let id = embeddedThemeId!
            let remapped = remapThemeScopes(theme, screenIds: screenIds, widgetIds: widgetIds)
            return BurnThemeImportPlan(suggestedThemeId: id, themeJSON: remapped, themeData: remapped.canonicalData())
        }
        return BurnProfileImportPlan(
            document: normalized,
            importedProfileId: finalProfile.id,
            embeddedTheme: embeddedThemePlan
        )
    }

    static func materializeTileStyle(
        _ decoded: BurnDecodedImport,
        targetProfileId: String,
        targetScreenId: String,
        targetWidgetId: String,
        into existingDocument: LayoutDocument
    ) throws -> BurnTileStyleImportPlan {
        guard decoded.document.kind == .tileStyle, let payload = decoded.document.tileStyle else {
            throw BurnFileError(.invalidPayload, path: "tileStyle", message: "Expected a tileStyle .burn file.")
        }
        var nextDoc = existingDocument
        guard let pIdx = nextDoc.profiles.firstIndex(where: { $0.id == targetProfileId }) else {
            throw LayoutError.profileNotFound(targetProfileId)
        }
        guard let sIdx = nextDoc.profiles[pIdx].screens.firstIndex(where: { $0.id == targetScreenId }) else {
            throw LayoutError.screenNotFound(targetScreenId)
        }
        guard let wIdx = nextDoc.profiles[pIdx].screens[sIdx].widgets.firstIndex(where: { $0.id == targetWidgetId }) else {
            throw LayoutError.widgetNotFound(targetWidgetId)
        }

        if payload.surfaceToken != nil || payload.appearance != nil {
            var ref = nextDoc.profiles[pIdx].screens[sIdx].widgets[wIdx].themeRef ?? LayoutThemeReference()
            if let surfaceToken = payload.surfaceToken { ref.surfaceToken = surfaceToken }
            if let appearance = payload.appearance { ref.appearance = appearance }
            nextDoc.profiles[pIdx].screens[sIdx].widgets[wIdx].themeRef = ref.isEmpty ? nil : ref
        }

        return BurnTileStyleImportPlan(
            document: LayoutEngine.normalize(nextDoc),
            targetWidgetId: targetWidgetId,
            widgetInstanceOverride: payload.layer
        )
    }

    // MARK: - Helpers

    private static func remapThemeScopes(
        _ theme: BurnJSON,
        screenIds: [String: String],
        widgetIds: [String: String]
    ) -> BurnJSON {
        guard var root = theme.objectValue, var overrides = root["overrides"]?.objectValue else { return theme }
        for (scope, ids) in [("screens", screenIds), ("widget-instances", widgetIds)] {
            guard let entries = overrides[scope]?.objectValue else { continue }
            let targetIds = Set(ids.values)
            var remapped = entries.filter { ids[$0.key] == nil && !targetIds.contains($0.key) }
            for (oldId, newId) in ids {
                if let layer = entries[oldId] { remapped[newId] = layer }
            }
            overrides[scope] = .object(remapped)
        }
        root["overrides"] = .object(overrides)
        return .object(root)
    }

    private static func makeThemePlan(
        _ themeJSON: BurnJSON,
        fallbackName: String,
        existingThemeIds: Set<String>,
        preferredThemeId: String?
    ) -> BurnThemeImportPlan {
        let seed = preferredThemeId ?? themeJSON.objectValue?["name"]?.stringValue ?? fallbackName
        let themeId = BurnText.slugifyThemeId(seed, existing: existingThemeIds)
        return BurnThemeImportPlan(
            suggestedThemeId: themeId,
            themeJSON: themeJSON,
            themeData: themeJSON.canonicalData()
        )
    }

    private static func existingShelfDeviceSettings(from document: LayoutDocument?) -> ShelfSemantics {
        guard let document else { return .standard }
        let active = document.profiles.first { $0.id == document.activeProfileId } ?? document.profiles.first
        return active?.screens.first { $0.kind == .shelf }?.shelf ?? .standard
    }

    private static func applyRemappingAndLocalShelf(
        _ node: BurnJSON,
        accountMapping: BurnAccountMapping,
        embeddedThemeId: String?,
        localShelf: ShelfSemantics
    ) -> BurnJSON {
        guard var obj = node.objectValue else { return node }

        if let profiles = obj["profiles"]?.arrayValue {
            obj["profiles"] = .array(profiles.map {
                applyRemappingAndLocalShelf($0, accountMapping: accountMapping, embeddedThemeId: embeddedThemeId, localShelf: localShelf)
            })
            return .object(obj)
        }

        if let embeddedThemeId, var ref = obj["themeRef"]?.objectValue,
           ref["themeId"]?.stringValue == BurnFileFormat.embeddedThemeId {
            ref["themeId"] = .string(embeddedThemeId)
            obj["themeRef"] = .object(ref)
        }

        if let screens = obj["screens"]?.arrayValue {
            obj["screens"] = .array(screens.map {
                applyRemappingAndLocalShelf($0, accountMapping: accountMapping, embeddedThemeId: embeddedThemeId, localShelf: localShelf)
            })
        }

        if obj["kind"]?.stringValue == LayoutScreenKind.shelf.rawValue {
            var shelf = obj["shelf"]?.objectValue ?? [
                "expanded": .bool(ShelfSemantics.standard.expanded),
                "compactColumns": .number(Double(ShelfSemantics.standard.compactColumns)),
                "expandedColumns": .number(Double(ShelfSemantics.standard.expandedColumns)),
                "showFooterActions": .bool(ShelfSemantics.standard.showFooterActions),
            ]
            shelf["retentionDays"] = .number(Double(localShelf.retentionDays))
            shelf["captureEnabled"] = .bool(localShelf.captureEnabled)
            obj["shelf"] = .object(shelf)
        }

        if let groups = obj["groups"]?.arrayValue {
            obj["groups"] = .array(groups.map {
                applyRemappingAndLocalShelf($0, accountMapping: accountMapping, embeddedThemeId: embeddedThemeId, localShelf: localShelf)
            })
        }

        if let widgets = obj["widgets"]?.arrayValue {
            obj["widgets"] = .array(widgets.map { widget in
                guard var widgetObj = widget.objectValue else { return widget }
                if let embeddedThemeId, var ref = widgetObj["themeRef"]?.objectValue,
                   ref["themeId"]?.stringValue == BurnFileFormat.embeddedThemeId {
                    ref["themeId"] = .string(embeddedThemeId)
                    widgetObj["themeRef"] = .object(ref)
                }
                if var source = widgetObj["source"]?.objectValue,
                   let domain = source["domain"]?.stringValue,
                   let targetId = source["targetId"]?.stringValue {
                    if domain == LayoutSourceDomain.account.rawValue {
                        if let mapped = accountMapping.localId(for: BurnAccountSlot(kind: .account, id: targetId)) {
                            source["targetId"] = .string(mapped)
                        }
                        if let qualifier = source["qualifier"]?.stringValue,
                           let mappedGroup = accountMapping.localId(for: BurnAccountSlot(kind: .accountGroup, id: qualifier)) {
                            source["qualifier"] = .string(mappedGroup)
                        }
                    } else if domain == LayoutSourceDomain.accountGroup.rawValue {
                        if let mapped = accountMapping.localId(for: BurnAccountSlot(kind: .accountGroup, id: targetId)) {
                            source["targetId"] = .string(mapped)
                        }
                    }
                    widgetObj["source"] = .object(source)
                }
                return .object(widgetObj)
            })
        }

        return .object(obj)
    }

    private static func decodeProfiles(_ profilesJSON: BurnJSON) throws -> [LayoutProfile] {
        do {
            return try JSONDecoder().decode([LayoutProfile].self, from: profilesJSON.canonicalData())
        } catch {
            throw BurnFileError(.invalidPayload, path: "layout.profiles", message: "Could not materialize layout profiles.")
        }
    }

    private static func decodeProfile(_ profileJSON: BurnJSON) throws -> LayoutProfile {
        do {
            return try JSONDecoder().decode(LayoutProfile.self, from: profileJSON.canonicalData())
        } catch {
            throw BurnFileError(.invalidPayload, path: "profile", message: "Could not materialize profile.")
        }
    }
}

// MARK: - Safe Disk Operations

/// Non-destructive file reader/writer for `.burn` files and imported theme JSON files.
/// Never overwrites existing files by default, rejects oversized files before loading them into RAM,
/// and refuses to overwrite any `.burn` file on disk carrying a newer unknown format version.
enum BurnPortableFileStore {
    static func readFile(at url: URL) throws -> BurnDecodedImport {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        if let size = attributes[.size] as? NSNumber, size.int64Value > Int64(BurnFileFormat.maxBytes) {
            throw BurnFileError(
                .tooLarge,
                path: "",
                message: "File is larger than \(BurnFileFormat.maxBytes) bytes."
            )
        }
        let data = try Data(contentsOf: url)
        return try BurnPortableCodec.inspect(data)
    }

    static func probeFileVersion(at url: URL) -> BurnFileVersionProbe {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return .invalid(BurnFileError(.invalidJSON, path: "", message: "File does not exist."))
        }
        if let size = attributes[.size] as? NSNumber, size.int64Value > Int64(BurnFileFormat.maxBytes) {
            return .invalid(BurnFileError(.tooLarge, path: "", message: "File is larger than \(BurnFileFormat.maxBytes) bytes."))
        }
        guard let data = try? Data(contentsOf: url) else {
            return .invalid(BurnFileError(.invalidJSON, path: "", message: "File could not be read."))
        }
        return BurnPortableCodec.probeVersion(data)
    }

    /// Writes an exported `.burn` file atomically without overwriting existing files unless `allowOverwrite` is true.
    /// Even when `allowOverwrite` is true, an existing `.burn` file from a newer Burn version is never overwritten.
    @discardableResult
    static func writeExport(_ result: BurnExportResult, to url: URL, allowOverwrite: Bool = false) throws -> URL {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        guard allowOverwrite else { return try writeNewFile(result.data, to: url) }
        if fm.fileExists(atPath: url.path),
           case let .newerVersion(version) = probeFileVersion(at: url) {
            throw BurnFileError(
                .unsupportedVersion,
                path: "version",
                message: "Refusing to overwrite .burn file from newer Burn version \(version)."
            )
        }
        try result.data.write(to: url, options: .atomic)
        return url
    }

    /// Saves an imported theme JSON into `themesDirectory` without ever overwriting an existing or built-in theme.
    @discardableResult
    static func saveThemeSafely(_ plan: BurnThemeImportPlan, in themesDirectory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: themesDirectory, withIntermediateDirectories: true)

        let existingFiles = (try? fm.contentsOfDirectory(atPath: themesDirectory.path)) ?? []
        let existingIds = Set(existingFiles.compactMap { name -> String? in
            name.hasSuffix(".json") ? String(name.dropLast(".json".count)).lowercased() : nil
        })
        let safeId = BurnText.slugifyThemeId(plan.suggestedThemeId, existing: existingIds)
        return try writeNewFile(plan.themeData, to: themesDirectory.appendingPathComponent("\(safeId).json"))
    }

    private static func writeNewFile(_ data: Data, to url: URL) throws -> URL {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".burn-\(UUID().uuidString).tmp")
        try data.write(to: temp, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: temp) }
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        for suffix in 1...10_000 {
            let name = suffix == 1 ? stem : "\(stem)-\(suffix)"
            let candidate = directory.appendingPathComponent(name).appendingPathExtension(ext)
            do {
                try fm.linkItem(at: temp, to: candidate)
                return candidate
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    static func nonCollidingURL(for url: URL) -> URL {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        var suffix = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }
}
