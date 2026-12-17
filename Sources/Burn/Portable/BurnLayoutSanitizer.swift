import Foundation

/// One local account (or account group) slot in a layout: a placeholder in a file, a real id on the machine.
struct BurnAccountSlot: Equatable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case account
        case accountGroup
    }

    var kind: Kind
    var id: String
}

/// Reduces layout profiles to the portable allowlist. Export mode also replaces account and group ids
/// (including group member qualifiers and account-derived widget ids) with anonymous placeholders;
/// import mode collects the placeholders that need an explicit local account or group mapping.
/// Mirrors `windows/ui/src/lib/burnFile/layoutSanitizer.ts`.
struct BurnLayoutSanitizer {
    enum Mode {
        case export
        case `import`
    }

    let mode: Mode
    /// Whether `themeRef.themeId` may be `burn:embedded` (profile files with an embedded theme only).
    let allowsEmbeddedTheme: Bool
    /// Export only: optional allowlisted provider ids (`claude`, `codex`, `cursor`, `antigravity`)
    /// keyed by local account id, emitted as anonymous hints for the import remapper.
    let localAccountProviders: [String: String]

    private(set) var log = BurnIssueLog()
    /// Placeholder (export) or file id (import) per account slot, in order of first use.
    private(set) var accountSlots: [BurnAccountSlot] = []
    /// Export only: local slot to anonymous placeholder id.
    private(set) var accountPlaceholders: [BurnAccountSlot: String] = [:]
    /// Export only: portable slot to allowlisted provider id (when known).
    private(set) var accountProviders: [BurnAccountSlot: String] = [:]
    /// Original widget id to the id written to the file.
    private(set) var widgetIdMap: [String: String] = [:]
    /// Export only: maps local widget ids and legacy instance keys (`account:<id>`, `group:<id>`,
    /// `member:<group>:<account>`) to sanitized anonymous widget ids for embedded theme overrides.
    private(set) var widgetInstanceOverrideMap: [String: String] = [:]
    /// Widget reference count per portable slot (`accountSlots` keys).
    private(set) var accountWidgetCounts: [BurnAccountSlot: Int] = [:]

    private var reservedIds: Set<String> = []
    private var assignedProfileIds: Set<String> = []
    private var assignedWidgetIds: Set<String> = []
    private var profileIdMap: [String: String] = [:]

    private static let boolOptionKeys: Set<String> = [
        "compactHeader", "hideTitle", "showProgress", "showReset", "showBadge",
        "showSparkline", "showHeader", "customSurfaceToken", "customTitle",
    ]
    private static let safeIdOptionKeys: Set<String> = ["icon", "metric"]
    private static let listOptionKeys: Set<String> = ["hiddenWindows", "stats"]
    private static let choiceOptions: [String: Set<String>] = [
        "display": ["automatic", "number", "bar", "ring", "chart", "compact"],
        "density": ["comfortable", "compact", "minimal"],
        "legacySize": ["s", "m", "l"],
        "orderMode": ["manual", "closestToLimit"],
    ]
    private static let simpleMacClickActions: Set<String> = ["refresh", "copy", "details"]
    private static let simpleWindowsClickActions: Set<String> = [
        "none", "refreshSource", "copySummary", "toggleExpanded",
    ]

    init(
        mode: Mode,
        allowsEmbeddedTheme: Bool,
        localAccountProviders: [String: String] = [:]
    ) {
        self.mode = mode
        self.allowsEmbeddedTheme = allowsEmbeddedTheme
        self.localAccountProviders = localAccountProviders
    }

    var issues: [BurnFileIssue] { log.issues }

    // MARK: - Entry points

    /// `{ activeProfileId, profiles }` for layout files.
    mutating func sanitizeLayout(_ value: BurnJSON, path: String) throws -> BurnJSON {
        guard let object = value.objectValue else {
            throw BurnFileError(.invalidPayload, path: path, message: "Layout must be an object.")
        }
        for key in object.keys.sorted(by: BurnText.utf16Less) where !["activeProfileId", "profiles"].contains(key) {
            log.add(.droppedKey, burnPath(path, key))
        }
        guard let profiles = object["profiles"]?.arrayValue, !profiles.isEmpty else {
            throw BurnFileError(.invalidPayload, path: burnPath(path, "profiles"), message: "A layout needs at least one profile.")
        }
        guard profiles.count <= BurnFileFormat.maxProfiles else {
            throw BurnFileError(.limitExceeded, path: burnPath(path, "profiles"), message: "More than \(BurnFileFormat.maxProfiles) profiles.")
        }
        reservedIds = Self.collectIds(value)
        var out: [BurnJSON] = []
        for (index, profile) in profiles.enumerated() {
            out.append(try sanitizeProfileBody(profile, index: index, path: burnPath(burnPath(path, "profiles"), index)))
        }
        var active = out[0].objectValue!["id"]!
        if let requested = object["activeProfileId"]?.stringValue, let mapped = profileIdMap[requested] {
            active = .string(mapped)
        }
        return .object(["activeProfileId": active, "profiles": .array(out)])
    }

    /// A single profile, for profile files.
    mutating func sanitizeProfile(_ value: BurnJSON, path: String) throws -> BurnJSON {
        reservedIds = Self.collectIds(value)
        return try sanitizeProfileBody(value, index: 0, path: path)
    }

    // MARK: - Profiles and screens

    private mutating func sanitizeProfileBody(_ value: BurnJSON, index: Int, path: String) throws -> BurnJSON {
        guard let object = value.objectValue else {
            throw BurnFileError(.invalidPayload, path: path, message: "Profile must be an object.")
        }
        let known: Set<String> = ["id", "name", "activeScreenId", "themeRef", "screens"]
        for key in object.keys.sorted(by: BurnText.utf16Less) where !known.contains(key) {
            log.add(.droppedKey, burnPath(path, key))
        }
        var out: [String: BurnJSON] = [:]
        let originalId = object["id"]?.stringValue
        let id = Self.assignId(
            originalId,
            prefix: "profile",
            forceGenerate: false,
            assigned: &assignedProfileIds,
            reservedIds: reservedIds,
            log: &log,
            path: burnPath(path, "id")
        )
        if let originalId, profileIdMap[originalId] == nil { profileIdMap[originalId] = id }
        out["id"] = .string(id)
        out["name"] = .string(label(object["name"], fallback: "Profile \(index + 1)", path: burnPath(path, "name")))
        if let themeRef = sanitizeThemeRef(object["themeRef"], path: burnPath(path, "themeRef")) {
            out["themeRef"] = themeRef
        }

        let screensPath = burnPath(path, "screens")
        guard let screens = object["screens"]?.arrayValue, !screens.isEmpty else {
            throw BurnFileError(.invalidPayload, path: screensPath, message: "A profile needs at least one screen.")
        }
        guard screens.count <= BurnFileFormat.maxScreensPerProfile else {
            throw BurnFileError(.limitExceeded, path: screensPath, message: "More than \(BurnFileFormat.maxScreensPerProfile) screens.")
        }

        // Pass 1: assign sanitized ids for every valid screen so widget click actions can validate
        // and remap cross-screen references cleanly in pass 2.
        var assignedScreenIds: Set<String> = []
        var screenIdMap: [String: String] = [:]
        var plannedScreens: [(index: Int, id: String, object: [String: BurnJSON], kind: String)] = []
        for (screenIndex, screen) in screens.enumerated() {
            let screenPath = burnPath(screensPath, screenIndex)
            guard let screenObj = screen.objectValue,
                  let kind = screenObj["kind"]?.stringValue,
                  LayoutScreenKind(rawValue: kind) != nil else {
                log.add(.invalidValue, screenPath)
                continue
            }
            let originalScreenId = screenObj["id"]?.stringValue
            let screenId = Self.assignId(
                originalScreenId,
                prefix: "screen",
                forceGenerate: false,
                assigned: &assignedScreenIds,
                reservedIds: reservedIds,
                log: &log,
                path: burnPath(screenPath, "id")
            )
            if let originalScreenId, screenIdMap[originalScreenId] == nil {
                screenIdMap[originalScreenId] = screenId
            }
            plannedScreens.append((screenIndex, screenId, screenObj, kind))
        }

        guard !plannedScreens.isEmpty else {
            throw BurnFileError(.invalidPayload, path: screensPath, message: "No usable screen.")
        }

        var outScreens: [BurnJSON] = []
        for planned in plannedScreens {
            let screenPath = burnPath(screensPath, planned.index)
            let sanitized = try sanitizeScreenBody(
                planned.object,
                assignedId: planned.id,
                kind: planned.kind,
                index: planned.index,
                path: screenPath,
                validScreenIds: assignedScreenIds,
                screenIdMap: screenIdMap
            )
            outScreens.append(sanitized)
        }

        out["screens"] = .array(outScreens)
        let firstScreen = outScreens[0].objectValue!["id"]!
        if let requested = object["activeScreenId"]?.stringValue, let mapped = screenIdMap[requested] {
            out["activeScreenId"] = .string(mapped)
        } else {
            out["activeScreenId"] = firstScreen
        }
        return .object(out)
    }

    private mutating func sanitizeScreenBody(
        _ object: [String: BurnJSON],
        assignedId: String,
        kind: String,
        index: Int,
        path: String,
        validScreenIds: Set<String>,
        screenIdMap: [String: String]
    ) throws -> BurnJSON {
        let known: Set<String> = ["id", "name", "kind", "builtInRole", "icon", "themeRef", "grid", "widgets", "groups", "shelf"]
        for key in object.keys.sorted(by: BurnText.utf16Less) where !known.contains(key) {
            log.add(.droppedKey, burnPath(path, key))
        }
        var out: [String: BurnJSON] = ["id": .string(assignedId), "kind": .string(kind)]
        out["name"] = .string(label(object["name"], fallback: "Screen \(index + 1)", path: burnPath(path, "name")))

        if let role = object["builtInRole"] {
            if let raw = role.stringValue, LayoutBuiltInRole(rawValue: raw) != nil {
                out["builtInRole"] = .string(raw)
            } else {
                log.add(.invalidValue, burnPath(path, "builtInRole"))
            }
        }
        if let icon = object["icon"] {
            if let raw = icon.stringValue, BurnText.isSafeIcon(raw) {
                out["icon"] = .string(raw)
            } else {
                log.add(.invalidValue, burnPath(path, "icon"))
            }
        }
        if let themeRef = sanitizeThemeRef(object["themeRef"], path: burnPath(path, "themeRef")) {
            out["themeRef"] = themeRef
        }
        out["grid"] = sanitizeGrid(object["grid"], path: burnPath(path, "grid"))

        let widgetsPath = burnPath(path, "widgets")
        let widgets = object["widgets"]?.arrayValue ?? []
        guard widgets.count <= BurnFileFormat.maxWidgetsPerScreen else {
            throw BurnFileError(.limitExceeded, path: widgetsPath, message: "More than \(BurnFileFormat.maxWidgetsPerScreen) widgets.")
        }
        var screenWidgetMap: [String: String] = [:]
        var outWidgets: [BurnJSON] = []
        for (widgetIndex, widget) in widgets.enumerated() {
            if let sanitized = sanitizeWidget(
                widget,
                path: burnPath(widgetsPath, widgetIndex),
                idMap: &screenWidgetMap,
                validScreenIds: validScreenIds,
                screenIdMap: screenIdMap
            ) {
                outWidgets.append(sanitized)
            }
        }
        out["widgets"] = .array(outWidgets)

        let groupsPath = burnPath(path, "groups")
        let groups = object["groups"]?.arrayValue ?? []
        guard groups.count <= BurnFileFormat.maxGroupsPerScreen else {
            throw BurnFileError(.limitExceeded, path: groupsPath, message: "More than \(BurnFileFormat.maxGroupsPerScreen) groups.")
        }
        var groupIds: Set<String> = []
        var outGroups: [BurnJSON] = []
        for (groupIndex, group) in groups.enumerated() {
            let groupPath = burnPath(groupsPath, groupIndex)
            if let sanitized = try sanitizeGroup(group, index: groupIndex, path: groupPath, assigned: &groupIds, widgetMap: screenWidgetMap) {
                outGroups.append(sanitized)
            }
        }
        out["groups"] = .array(outGroups)

        if let shelf = object["shelf"] {
            if let sanitized = sanitizeShelf(shelf, path: burnPath(path, "shelf")) {
                out["shelf"] = sanitized
            }
        }
        return .object(out)
    }

    private mutating func sanitizeGrid(_ value: BurnJSON?, path: String) -> BurnJSON {
        var out: [String: BurnJSON] = [
            "columns": .number(Double(LayoutSchema.gridColumns)),
            "packing": .string(LayoutPackingMode.vertical.rawValue),
            "rowUnit": .string(LayoutRowUnit.standard.rawValue),
        ]
        guard let value else { return .object(out) }
        guard let object = value.objectValue else {
            log.add(.invalidValue, path)
            return .object(out)
        }
        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let child = object[key]!
            let keyPath = burnPath(path, key)
            switch key {
            case "columns":
                if let columns = integer(child, in: 1...LayoutSchema.gridColumns, path: keyPath) {
                    out[key] = .number(Double(columns))
                }
            case "packing":
                if let raw = child.stringValue, LayoutPackingMode(rawValue: raw) != nil {
                    out[key] = .string(raw)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            case "rowUnit":
                if let raw = child.stringValue, LayoutRowUnit(rawValue: raw) != nil {
                    out[key] = .string(raw)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            default:
                log.add(.droppedKey, keyPath)
            }
        }
        return .object(out)
    }

    /// Only how the Shelf looks travels. Retention and capture stay whatever the receiving machine uses.
    private mutating func sanitizeShelf(_ value: BurnJSON, path: String) -> BurnJSON? {
        guard let object = value.objectValue else {
            log.add(.invalidValue, path)
            return nil
        }
        let standard = ShelfSemantics.standard
        var out: [String: BurnJSON] = [
            "expanded": .bool(standard.expanded),
            "compactColumns": .number(Double(standard.compactColumns)),
            "expandedColumns": .number(Double(standard.expandedColumns)),
            "showFooterActions": .bool(standard.showFooterActions),
        ]
        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let child = object[key]!
            let keyPath = burnPath(path, key)
            switch key {
            case "expanded", "showFooterActions":
                if let flag = child.boolValue {
                    out[key] = .bool(flag)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            case "compactColumns", "expandedColumns":
                if let columns = integer(child, in: 1...8, path: keyPath) {
                    out[key] = .number(Double(columns))
                }
            case "retentionDays", "captureEnabled":
                log.add(.deviceSettings, keyPath)
            default:
                log.add(.droppedKey, keyPath)
            }
        }
        return .object(out)
    }

    // MARK: - Widgets and groups

    private mutating func sanitizeWidget(
        _ value: BurnJSON,
        path: String,
        idMap: inout [String: String],
        validScreenIds: Set<String>,
        screenIdMap: [String: String]
    ) -> BurnJSON? {
        guard let object = value.objectValue,
              let kindRaw = object["kind"]?.stringValue,
              LayoutWidgetKind(rawValue: kindRaw) != nil,
              let sourceObject = object["source"]?.objectValue,
              let domainRaw = sourceObject["domain"]?.stringValue,
              let domain = LayoutSourceDomain(rawValue: domainRaw),
              let targetId = sourceObject["targetId"]?.stringValue,
              !targetId.isEmpty else {
            log.add(.invalidValue, path)
            return nil
        }

        let accountKind: BurnAccountSlot.Kind? = switch domain {
        case .account: .account
        case .accountGroup: .accountGroup
        default: nil
        }

        // Local account/group ids may contain `/`, `@`, `:` or spaces on export and are anonymized
        // into placeholders. All non-account targets and all imported targets must be safe ids.
        if accountKind == nil || mode == .import {
            guard BurnText.isSafeId(targetId) else {
                log.add(.invalidValue, path)
                return nil
            }
        }

        guard let frame = sanitizeFrame(object["frame"], path: burnPath(path, "frame")) else {
            log.add(.invalidValue, path)
            return nil
        }

        let known: Set<String> = ["id", "kind", "title", "source", "frame", "constraints", "hidden", "locked", "themeRef", "options"]
        for key in object.keys.sorted(by: BurnText.utf16Less) where !known.contains(key) {
            log.add(.droppedKey, burnPath(path, key))
        }

        var out: [String: BurnJSON] = ["kind": .string(kindRaw), "frame": frame]
        let originalId = object["id"]?.stringValue
        let forceAnonymousId = mode == .export && (accountKind != nil || (originalId.map(BurnText.isPersonalInstanceKey) ?? false))
        let idPrefix = switch accountKind {
        case .account: "widget-account"
        case .accountGroup: "widget-group"
        case nil: "widget"
        }
        let id = Self.assignId(
            originalId,
            prefix: idPrefix,
            forceGenerate: forceAnonymousId,
            assigned: &assignedWidgetIds,
            reservedIds: reservedIds,
            log: &log,
            path: burnPath(path, "id")
        )
        if let originalId {
            if idMap[originalId] == nil { idMap[originalId] = id }
            if widgetIdMap[originalId] == nil { widgetIdMap[originalId] = id }
            if mode == .export, widgetInstanceOverrideMap[originalId] == nil {
                widgetInstanceOverrideMap[originalId] = id
            }
        }
        out["id"] = .string(id)

        if let title = object["title"] {
            if accountKind == nil, let raw = title.stringValue, BurnText.isShareableLabel(raw) {
                out["title"] = .string(raw)
            } else {
                log.add(.droppedTitle, burnPath(path, "title"))
            }
        }

        let sourcePath = burnPath(path, "source")
        var source: [String: BurnJSON] = ["domain": .string(domainRaw)]
        if let accountKind {
            let slot = BurnAccountSlot(kind: accountKind, id: targetId)
            source["targetId"] = .string(accountTarget(slot, path: burnPath(sourcePath, "targetId")))
        } else {
            source["targetId"] = .string(targetId)
        }

        var localMemberGroupId: String?
        for key in sourceObject.keys.sorted(by: BurnText.utf16Less) where !["domain", "targetId"].contains(key) {
            let keyPath = burnPath(sourcePath, key)
            switch key {
            case "scope":
                if let raw = sourceObject[key]!.stringValue, BurnText.isSafeScope(raw) {
                    source[key] = .string(raw)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            case "qualifier":
                if domain == .account {
                    // Group member tile (`AccountTileID.member(group:account:)`): qualifier holds the group id.
                    if let raw = sourceObject[key]!.stringValue, !raw.isEmpty {
                        if mode == .export {
                            localMemberGroupId = raw
                            let groupSlot = BurnAccountSlot(kind: .accountGroup, id: raw)
                            source[key] = .string(accountTarget(groupSlot, path: keyPath))
                        } else if BurnText.isSafeId(raw) {
                            let groupSlot = BurnAccountSlot(kind: .accountGroup, id: raw)
                            source[key] = .string(accountTarget(groupSlot, path: keyPath))
                        } else {
                            log.add(.invalidValue, keyPath)
                        }
                    } else {
                        log.add(.invalidValue, keyPath)
                    }
                } else if domain == .accountGroup {
                    log.add(.anonymizedAccount, keyPath)
                } else if let raw = sourceObject[key]!.stringValue, BurnText.isSafeId(raw) {
                    source[key] = .string(raw)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            default:
                log.add(.droppedKey, keyPath)
            }
        }
        out["source"] = .object(source)

        if mode == .export, let accountKind {
            switch accountKind {
            case .account:
                if let groupId = localMemberGroupId {
                    let memberKey = "member:\(groupId):\(targetId)"
                    if widgetInstanceOverrideMap[memberKey] == nil { widgetInstanceOverrideMap[memberKey] = id }
                } else {
                    let legacyKey = "account:\(targetId)"
                    if widgetInstanceOverrideMap[legacyKey] == nil { widgetInstanceOverrideMap[legacyKey] = id }
                }
            case .accountGroup:
                let legacyKey = "group:\(targetId)"
                if widgetInstanceOverrideMap[legacyKey] == nil { widgetInstanceOverrideMap[legacyKey] = id }
            }
        }

        if let constraints = object["constraints"] {
            if let sanitized = sanitizeConstraints(constraints, path: burnPath(path, "constraints")) {
                out["constraints"] = sanitized
            }
        }
        for key in ["hidden", "locked"] {
            if let flag = object[key] {
                if let raw = flag.boolValue {
                    out[key] = .bool(raw)
                    continue
                }
                log.add(.invalidValue, burnPath(path, key))
            }
            out[key] = .bool(false)
        }
        if let themeRef = sanitizeThemeRef(object["themeRef"], path: burnPath(path, "themeRef")) {
            out["themeRef"] = themeRef
        }
        if let options = object["options"] {
            if let sanitized = sanitizeOptions(
                options,
                isAccountWidget: accountKind != nil,
                validScreenIds: validScreenIds,
                screenIdMap: screenIdMap,
                path: burnPath(path, "options")
            ) {
                out["options"] = sanitized
            }
        }
        return .object(out)
    }

    private mutating func sanitizeFrame(_ value: BurnJSON?, path: String) -> BurnJSON? {
        guard let object = value?.objectValue else { return nil }
        let bounds: [(String, ClosedRange<Int>)] = [
            ("x", 0...(LayoutSchema.gridColumns - 1)),
            ("y", 0...9999),
            ("w", 1...LayoutSchema.gridColumns),
            ("h", 1...64),
        ]
        var out: [String: BurnJSON] = [:]
        for (key, range) in bounds {
            guard let raw = object[key], let number = integer(raw, in: range, path: burnPath(path, key)) else { return nil }
            out[key] = .number(Double(number))
        }
        for key in object.keys.sorted(by: BurnText.utf16Less) where !["x", "y", "w", "h"].contains(key) {
            log.add(.droppedKey, burnPath(path, key))
        }
        return .object(out)
    }

    private mutating func sanitizeConstraints(_ value: BurnJSON, path: String) -> BurnJSON? {
        guard let object = value.objectValue else {
            log.add(.invalidValue, path)
            return nil
        }
        var out: [String: BurnJSON] = [:]
        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let keyPath = burnPath(path, key)
            let range: ClosedRange<Int>
            switch key {
            case "minW", "maxW": range = 1...LayoutSchema.gridColumns
            case "minH", "maxH": range = 1...64
            default:
                log.add(.droppedKey, keyPath)
                continue
            }
            if let number = integer(object[key]!, in: range, path: keyPath) {
                out[key] = .number(Double(number))
            }
        }
        guard out["minW"] != nil, out["minH"] != nil else {
            log.add(.invalidValue, path)
            return nil
        }
        return .object(out)
    }

    /// Strict allowlist for widget options: safe visual preferences and local navigation actions only.
    /// Arbitrary commands, scripts, URLs, paths, free-form text and secrets are always dropped.
    private mutating func sanitizeOptions(
        _ value: BurnJSON,
        isAccountWidget: Bool,
        validScreenIds: Set<String>,
        screenIdMap: [String: String],
        path: String
    ) -> BurnJSON? {
        guard let object = value.objectValue else {
            log.add(.droppedOption, path)
            return nil
        }
        var out: [String: BurnJSON] = [:]
        var handledWindowsAction = false

        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let keyPath = burnPath(path, key)
            if key == "clickActionType" || key == "clickActionTarget" {
                if !handledWindowsAction {
                    handledWindowsAction = true
                    sanitizeWindowsClickAction(
                        from: object,
                        validScreenIds: validScreenIds,
                        screenIdMap: screenIdMap,
                        path: path,
                        into: &out
                    )
                }
                continue
            }

            guard out.count < BurnFileFormat.maxOptionsPerWidget else {
                log.add(.droppedOption, keyPath)
                continue
            }

            let rawValue = object[key]!
            if key == "click" {
                if let safeClick = sanitizeMacClickAction(
                    rawValue,
                    validScreenIds: validScreenIds,
                    screenIdMap: screenIdMap
                ) {
                    out[key] = .string(safeClick)
                } else {
                    log.add(.droppedOption, keyPath)
                }
            } else if Self.boolOptionKeys.contains(key) {
                if key == "customTitle", isAccountWidget {
                    log.add(.droppedOption, keyPath)
                } else if let flag = rawValue.boolValue {
                    out[key] = .bool(flag)
                } else {
                    log.add(.droppedOption, keyPath)
                }
            } else if let allowedChoices = Self.choiceOptions[key] {
                if let text = rawValue.stringValue, allowedChoices.contains(text) {
                    out[key] = .string(text)
                } else {
                    log.add(.droppedOption, keyPath)
                }
            } else if Self.safeIdOptionKeys.contains(key) {
                if let text = rawValue.stringValue, BurnText.isSafeId(text) {
                    out[key] = .string(text)
                } else {
                    log.add(.droppedOption, keyPath)
                }
            } else if key == "buckets" {
                if let number = integer(rawValue, in: 1...366, path: keyPath) {
                    out[key] = .number(Double(number))
                }
            } else if Self.listOptionKeys.contains(key) {
                if let items = rawValue.arrayValue,
                   items.count <= BurnFileFormat.maxListItems,
                   items.allSatisfy({ $0.stringValue.map(BurnText.isSafeId) ?? false }) {
                    out[key] = .array(items)
                } else {
                    log.add(.droppedOption, keyPath)
                }
            } else {
                log.add(.droppedOption, keyPath)
            }
        }
        return out.isEmpty ? nil : .object(out)
    }

    private func sanitizeMacClickAction(
        _ value: BurnJSON,
        validScreenIds: Set<String>,
        screenIdMap: [String: String]
    ) -> String? {
        guard let raw = value.stringValue else { return nil }
        if Self.simpleMacClickActions.contains(raw) { return raw }
        if raw.hasPrefix("screen:") {
            let requested = String(raw.dropFirst("screen:".count))
            let mapped = screenIdMap[requested] ?? requested
            if BurnText.isSafeId(mapped), validScreenIds.contains(mapped) {
                return "screen:\(mapped)"
            }
        }
        return nil
    }

    private mutating func sanitizeWindowsClickAction(
        from object: [String: BurnJSON],
        validScreenIds: Set<String>,
        screenIdMap: [String: String],
        path: String,
        into out: inout [String: BurnJSON]
    ) {
        let typePath = burnPath(path, "clickActionType")
        let targetPath = burnPath(path, "clickActionTarget")
        guard let rawType = object["clickActionType"]?.stringValue else {
            if object["clickActionType"] != nil { log.add(.droppedOption, typePath) }
            if object["clickActionTarget"] != nil { log.add(.droppedOption, targetPath) }
            return
        }

        if Self.simpleWindowsClickActions.contains(rawType) {
            if out.count < BurnFileFormat.maxOptionsPerWidget {
                out["clickActionType"] = .string(rawType)
            } else {
                log.add(.droppedOption, typePath)
            }
            if object["clickActionTarget"] != nil {
                log.add(.droppedOption, targetPath)
            }
            return
        }

        if rawType == "openSettings" {
            if let target = object["clickActionTarget"]?.stringValue,
               BurnFileFormat.safeSettingsSections.contains(target),
               out.count + 2 <= BurnFileFormat.maxOptionsPerWidget {
                out["clickActionType"] = .string(rawType)
                out["clickActionTarget"] = .string(target)
                return
            }
            log.add(.droppedOption, typePath)
            if object["clickActionTarget"] != nil { log.add(.droppedOption, targetPath) }
            return
        }

        if rawType == "openScreen" {
            if let requested = object["clickActionTarget"]?.stringValue {
                let mapped = screenIdMap[requested] ?? requested
                if BurnText.isSafeId(mapped),
                   validScreenIds.contains(mapped),
                   out.count + 2 <= BurnFileFormat.maxOptionsPerWidget {
                    out["clickActionType"] = .string(rawType)
                    out["clickActionTarget"] = .string(mapped)
                    return
                }
            }
            log.add(.droppedOption, typePath)
            if object["clickActionTarget"] != nil { log.add(.droppedOption, targetPath) }
            return
        }

        // Disallowed action types (openKnownUrl, exec, shell, openUrl, etc.) are always dropped.
        log.add(.droppedOption, typePath)
        if object["clickActionTarget"] != nil { log.add(.droppedOption, targetPath) }
    }

    private mutating func sanitizeGroup(
        _ value: BurnJSON,
        index: Int,
        path: String,
        assigned: inout Set<String>,
        widgetMap: [String: String]
    ) throws -> BurnJSON? {
        guard let object = value.objectValue, let members = object["widgetIds"]?.arrayValue else {
            log.add(.invalidValue, path)
            return nil
        }
        guard members.count <= BurnFileFormat.maxWidgetsPerScreen else {
            throw BurnFileError(.limitExceeded, path: burnPath(path, "widgetIds"), message: "Too many group members.")
        }
        let known: Set<String> = ["id", "name", "widgetIds", "collapsed", "themeRef"]
        for key in object.keys.sorted(by: BurnText.utf16Less) where !known.contains(key) {
            log.add(.droppedKey, burnPath(path, key))
        }
        var memberIds: [BurnJSON] = []
        var seen: Set<String> = []
        for member in members {
            if let raw = member.stringValue, let mapped = widgetMap[raw], seen.insert(mapped).inserted {
                memberIds.append(.string(mapped))
            }
        }
        guard !memberIds.isEmpty else {
            log.add(.invalidValue, burnPath(path, "widgetIds"))
            return nil
        }
        var out: [String: BurnJSON] = ["widgetIds": .array(memberIds)]
        out["id"] = .string(Self.assignId(
            object["id"]?.stringValue,
            prefix: "group",
            forceGenerate: false,
            assigned: &assigned,
            reservedIds: reservedIds,
            log: &log,
            path: burnPath(path, "id")
        ))
        out["name"] = .string(label(object["name"], fallback: "Group \(index + 1)", path: burnPath(path, "name")))
        if let collapsed = object["collapsed"], collapsed.boolValue == nil {
            log.add(.invalidValue, burnPath(path, "collapsed"))
        }
        out["collapsed"] = .bool(object["collapsed"]?.boolValue ?? false)
        if let themeRef = sanitizeThemeRef(object["themeRef"], path: burnPath(path, "themeRef")) {
            out["themeRef"] = themeRef
        }
        return .object(out)
    }

    private mutating func sanitizeThemeRef(_ value: BurnJSON?, path: String) -> BurnJSON? {
        guard let value else { return nil }
        guard let object = value.objectValue else {
            log.add(.invalidValue, path)
            return nil
        }
        var out: [String: BurnJSON] = [:]
        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let keyPath = burnPath(path, key)
            let raw = object[key]!.stringValue
            switch key {
            case "themeId":
                if let raw, BurnText.isSafeId(raw) || (allowsEmbeddedTheme && raw == BurnFileFormat.embeddedThemeId) {
                    out[key] = .string(raw)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            case "appearance":
                if let raw, LayoutThemeAppearance(rawValue: raw) != nil {
                    out[key] = .string(raw)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            case "surfaceToken":
                if let raw, BurnThemeSchema.colorTokens.contains(raw), !BurnThemeSchema.platformTokens.contains(raw) {
                    out[key] = .string(raw)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            default:
                log.add(.droppedKey, keyPath)
            }
        }
        return out.isEmpty ? nil : .object(out)
    }

    // MARK: - Helpers

    private mutating func accountTarget(_ slot: BurnAccountSlot, path: String) -> String {
        switch mode {
        case .import:
            if !accountSlots.contains(slot) { accountSlots.append(slot) }
            accountWidgetCounts[slot, default: 0] += 1
            return slot.id
        case .export:
            log.add(.anonymizedAccount, path)
            let placeholder: String
            let portableSlot: BurnAccountSlot
            if let existing = accountPlaceholders[slot] {
                placeholder = existing
                portableSlot = BurnAccountSlot(kind: slot.kind, id: existing)
            } else {
                let base = slot.kind == .account ? "account" : "account-group"
                let count = accountSlots.filter { $0.kind == slot.kind }.count + 1
                placeholder = "\(base)-\(count)"
                portableSlot = BurnAccountSlot(kind: slot.kind, id: placeholder)
                accountPlaceholders[slot] = placeholder
                accountSlots.append(portableSlot)
                if slot.kind == .account, let provider = inferAllowedProvider(for: slot.id) {
                    accountProviders[portableSlot] = provider
                }
            }
            accountWidgetCounts[portableSlot, default: 0] += 1
            return placeholder
        }
    }

    private func inferAllowedProvider(for localAccountId: String) -> String? {
        if let explicit = localAccountProviders[localAccountId],
           BurnFileFormat.knownProviders.contains(explicit) {
            return explicit
        }
        if let slash = localAccountId.firstIndex(of: "/") {
            let prefix = String(localAccountId[..<slash]).lowercased()
            if BurnFileFormat.knownProviders.contains(prefix) {
                return prefix
            }
        }
        return nil
    }

    private static func assignId(
        _ original: String?,
        prefix: String,
        forceGenerate: Bool,
        assigned: inout Set<String>,
        reservedIds: Set<String>,
        log: inout BurnIssueLog,
        path: String
    ) -> String {
        if !forceGenerate,
           let original,
           BurnText.isSafeId(original),
           !BurnText.looksPersonal(original),
           !assigned.contains(original) {
            assigned.insert(original)
            return original
        }
        log.add(.renamedId, path)
        let generated = BurnText.nextNumberedId(prefix: prefix, existing: assigned.union(reservedIds))
        assigned.insert(generated)
        return generated
    }

    private mutating func label(_ value: BurnJSON?, fallback: String, path: String) -> String {
        if let raw = value?.stringValue, BurnText.isShareableLabel(raw) { return raw }
        log.add(.replacedName, path)
        return fallback
    }

    private mutating func integer(_ value: BurnJSON, in range: ClosedRange<Int>, path: String) -> Int? {
        guard let number = value.numberValue, number == number.rounded(), abs(number) < 1e9 else {
            log.add(.invalidValue, path)
            return nil
        }
        let raw = Int(number)
        let clamped = min(max(raw, range.lowerBound), range.upperBound)
        if clamped != raw { log.add(.clamped, path) }
        return clamped
    }

    /// Every string `id` in the payload, so generated ids never collide with ones the file keeps.
    static func collectIds(_ value: BurnJSON) -> Set<String> {
        var ids: Set<String> = []
        func walk(_ node: BurnJSON) {
            switch node {
            case let .object(object):
                if let id = object["id"]?.stringValue { ids.insert(id) }
                object.values.forEach(walk)
            case let .array(items):
                items.forEach(walk)
            default:
                break
            }
        }
        walk(value)
        return ids
    }
}
