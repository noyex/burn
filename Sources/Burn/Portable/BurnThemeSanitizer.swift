import Foundation

/// The theme keys a `.burn` file may carry: exactly what `docs/themes.md` documents, nothing else.
/// Mirrors `windows/ui/src/lib/burnFile/themeSchema.ts`.
enum BurnThemeSchema {
    enum Field: Sendable {
        case number(ClosedRange<Double>)
        case choice(Set<String>)
        case flag
        /// `#RRGGBB`, `#RRGGBBAA` or the name of a non-system color token.
        case paint
    }

    static let colorTokens: Set<String> = [
        "base", "neutral", "neutral-hover", "raised", "text", "secondary", "surface", "switcher",
        "switcher-ink", "hairline", "shadow", "accent", "accent-ink", "coral", "coral-ink", "mono",
        "mono-ink", "lavender", "lavender-ink", "sky", "sky-ink", "warn-on-light", "full-on-light",
        "warn-on-dark", "full-on-dark", "danger", "menubar-warn", "menubar-full", "selection",
    ]

    /// Tokens whose value may be `system`; they can't be used as a paint.
    static let platformTokens: Set<String> = ["menubar-warn", "menubar-full", "selection"]

    static let backgroundSlots: Set<String> = ["accent", "coral", "mono", "lavender", "sky", "neutral", "surface"]

    static let colorSections: Set<String> = ["colors", "light", "dark"]

    /// Sections whose keys are plain fields.
    static let fieldSections: [String: [String: Field]] = [
        "shape": [
            "radius": .number(0...24),
            "gap": .number(2...12),
            "pill": .number(0...999),
        ],
        "typography": [
            "scale": .number(0.75...1.5),
            "display-scale": .number(0.75...1.6),
            "weight": .choice(["regular", "medium", "semibold", "bold"]),
            "display-weight": .choice(["medium", "semibold", "bold", "heavy"]),
            "tabular-numbers": .flag,
        ],
        "spacing": [
            "density": .choice(["compact", "comfortable", "spacious"]),
            "padding": .number(4...28),
            "item-gap": .number(2...20),
        ],
        "borders": [
            "width": .number(0...4),
            "style": .choice(["none", "solid", "dashed"]),
            "color": .paint,
            "opacity": .number(0...1),
        ],
        "effects": [
            "shadow": .choice(["none", "subtle", "medium", "strong"]),
            "shadow-radius": .number(0...48),
            "shadow-y": .number(-16...24),
            "shadow-opacity": .number(0...1),
            "material": .choice(["solid", "translucent", "glass"]),
            "blur": .number(0...40),
            "opacity": .number(0.2...1),
        ],
        "motion": [
            "preset": .choice(["none", "subtle", "standard", "snappy"]),
            "duration-scale": .number(0...2),
            "animated-patterns": .flag,
            "respect-reduce-motion": .flag,
        ],
        "meters": [
            "style": .choice(["bar", "segmented", "ring", "minimal"]),
            "chart-style": .choice(["bar", "line", "area", "spark"]),
            "thickness": .number(2...20),
            "radius": .number(0...999),
            "track-opacity": .number(0...1),
            "show-labels": .flag,
            "fill": .paint,
            "track": .paint,
        ],
    ]

    static let gradientFields: [String: Field] = ["angle": .number(-360...360)]

    static let patternFields: [String: Field] = [
        "type": .choice(["dots", "grid", "lines", "wave", "level", "halftone", "rain"]),
        "color": .paint,
        "highlight": .paint,
        "opacity": .number(0...1),
        "spacing": .number(3...64),
        "size": .number(0.5...16),
        "fade": .choice(["top", "bottom"]),
    ]

    static let fontKeys: Set<String> = ["text", "display"]
    static let overrideScopes: Set<String> = ["screens", "widget-types", "widget-instances"]

    /// Every section a theme or scope layer may contain.
    static var styleSections: Set<String> {
        colorSections.union(fieldSections.keys).union(["fonts", "backgrounds"])
    }

    static func isPaint(_ value: String) -> Bool {
        BurnText.isHexColor(value) || (colorTokens.contains(value) && !platformTokens.contains(value))
    }

    static func isResetTarget(_ target: String) -> Bool {
        if target == "all" || styleSections.contains(target) { return true }
        let parts = target.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return false }
        let section = parts[0]
        if colorSections.contains(section) {
            return parts.count == 2 && colorTokens.contains(parts[1])
        }
        if section == "fonts" {
            return parts.count == 2 && fontKeys.contains(parts[1])
        }
        if section == "backgrounds" {
            guard backgroundSlots.contains(parts[1]) else { return false }
            return parts.count == 2 || (parts.count == 3 && ["gradient", "image", "pattern"].contains(parts[2]))
        }
        if let fields = fieldSections[section] {
            return parts.count == 2 && fields[parts[1]] != nil
        }
        return false
    }
}

/// Options controlling theme sanitization during export or import.
struct BurnThemeSanitizeOptions: Sendable {
    /// Maps local widget ids or legacy instance keys (`account:<id>`, `group:<id>`, `member:<g>:<a>`,
    /// canonical account/group widget ids) to sanitized anonymous widget ids when exporting a profile
    /// together with its embedded theme. Empty for standalone themes and imports.
    var widgetInstanceMap: [String: String] = [:]

    static let standard = BurnThemeSanitizeOptions()
}

/// Reduces a theme object to the documented keys and ranges. Unknown keys and bad values are dropped
/// (as Burn's theme loader does), out-of-range numbers are clamped, background pictures are removed,
/// and legacy/personal instance override keys are stripped or remapped.
enum BurnThemeSanitizer {
    static func sanitizeTheme(
        _ value: BurnJSON,
        path: String,
        options: BurnThemeSanitizeOptions = .standard,
        log: inout BurnIssueLog
    ) throws -> BurnJSON {
        guard let object = value.objectValue else {
            throw BurnFileError(.invalidPayload, path: path, message: "Theme must be an object.")
        }
        var out: [String: BurnJSON] = [:]
        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let child = object[key]!
            let childPath = burnPath(path, key)
            switch key {
            case "name":
                if let name = child.stringValue, BurnText.isShareableLabel(name) {
                    out[key] = .string(name)
                } else {
                    log.add(.invalidValue, childPath)
                }
            case "overrides":
                if let overrides = try sanitizeOverrides(child, path: childPath, options: options, log: &log) {
                    out[key] = overrides
                }
            default:
                if BurnThemeSchema.styleSections.contains(key) {
                    if let section = sanitizeSection(key, child, path: childPath, log: &log) {
                        out[key] = section
                    }
                } else {
                    log.add(.droppedKey, childPath)
                }
            }
        }
        return .object(out)
    }

    /// Sanitizes a portable `tileStyle` payload: `{ surfaceToken?, appearance?, layer? }`.
    static func sanitizeTileStyle(_ value: BurnJSON, path: String, log: inout BurnIssueLog) throws -> BurnJSON {
        guard let object = value.objectValue else {
            throw BurnFileError(.invalidPayload, path: path, message: "Tile style must be an object.")
        }
        var out: [String: BurnJSON] = [:]
        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let child = object[key]!
            let childPath = burnPath(path, key)
            switch key {
            case "surfaceToken":
                if let raw = child.stringValue,
                   BurnThemeSchema.colorTokens.contains(raw),
                   !BurnThemeSchema.platformTokens.contains(raw) {
                    out[key] = .string(raw)
                } else {
                    log.add(.invalidValue, childPath)
                }
            case "appearance":
                if let raw = child.stringValue, LayoutThemeAppearance(rawValue: raw) != nil {
                    out[key] = .string(raw)
                } else {
                    log.add(.invalidValue, childPath)
                }
            case "layer":
                if let layer = sanitizeLayer(child, path: childPath, log: &log) {
                    out[key] = layer
                }
            default:
                log.add(.droppedKey, childPath)
            }
        }
        guard !out.isEmpty else {
            throw BurnFileError(.emptyPayload, path: path, message: "Tile style has no usable styling.")
        }
        return .object(out)
    }

    /// A scope layer: the style sections plus `reset`. Used by `overrides` entries and tile styles.
    static func sanitizeLayer(_ value: BurnJSON, path: String, log: inout BurnIssueLog) -> BurnJSON? {
        guard let object = value.objectValue else {
            log.add(.invalidValue, path)
            return nil
        }
        var out: [String: BurnJSON] = [:]
        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let child = object[key]!
            let childPath = burnPath(path, key)
            if key == "reset" {
                if let reset = sanitizeReset(child, path: childPath, log: &log) {
                    out[key] = reset
                }
            } else if BurnThemeSchema.styleSections.contains(key) {
                if let section = sanitizeSection(key, child, path: childPath, log: &log) {
                    out[key] = section
                }
            } else {
                log.add(.droppedKey, childPath)
            }
        }
        return out.isEmpty ? nil : .object(out)
    }

    private static func sanitizeOverrides(
        _ value: BurnJSON,
        path: String,
        options: BurnThemeSanitizeOptions,
        log: inout BurnIssueLog
    ) throws -> BurnJSON? {
        guard let object = value.objectValue else {
            log.add(.invalidValue, path)
            return nil
        }
        var out: [String: BurnJSON] = [:]
        for scope in object.keys.sorted(by: BurnText.utf16Less) {
            let scopePath = burnPath(path, scope)
            guard BurnThemeSchema.overrideScopes.contains(scope) else {
                log.add(.droppedKey, scopePath)
                continue
            }
            guard let entries = object[scope]!.objectValue else {
                log.add(.invalidValue, scopePath)
                continue
            }
            guard entries.count <= BurnFileFormat.maxOverrideEntries else {
                throw BurnFileError(
                    .limitExceeded,
                    path: scopePath,
                    message: "More than \(BurnFileFormat.maxOverrideEntries) override entries."
                )
            }
            var kept: [String: BurnJSON] = [:]
            for id in entries.keys.sorted(by: BurnText.utf16Less) {
                let entryPath = burnPath(scopePath, id)
                let targetId: String
                if scope == "widget-instances" {
                    if let mapped = options.widgetInstanceMap[id], BurnText.isSafeId(mapped) {
                        if mapped != id { log.add(.anonymizedAccount, entryPath) }
                        if kept[mapped] != nil { continue }
                        targetId = mapped
                    } else if BurnText.isPersonalInstanceKey(id) {
                        log.add(.anonymizedAccount, entryPath)
                        continue
                    } else if BurnText.isSafeId(id) && !BurnText.looksPersonal(id) {
                        targetId = id
                    } else {
                        log.add(.invalidValue, entryPath)
                        continue
                    }
                } else {
                    guard BurnText.isSafeId(id), !BurnText.looksPersonal(id) else {
                        log.add(.invalidValue, entryPath)
                        continue
                    }
                    targetId = id
                }
                if let layer = sanitizeLayer(entries[id]!, path: entryPath, log: &log) {
                    kept[targetId] = layer
                }
            }
            if !kept.isEmpty { out[scope] = .object(kept) }
        }
        return out.isEmpty ? nil : .object(out)
    }

    private static func sanitizeReset(_ value: BurnJSON, path: String, log: inout BurnIssueLog) -> BurnJSON? {
        if let single = value.stringValue {
            if BurnThemeSchema.isResetTarget(single) { return .string(single) }
            log.add(.invalidValue, path)
            return nil
        }
        guard let list = value.arrayValue, list.count <= BurnFileFormat.maxListItems else {
            log.add(.invalidValue, path)
            return nil
        }
        var kept: [BurnJSON] = []
        for (index, item) in list.enumerated() {
            if let target = item.stringValue, BurnThemeSchema.isResetTarget(target) {
                kept.append(.string(target))
            } else {
                log.add(.invalidValue, burnPath(path, index))
            }
        }
        return kept.isEmpty ? nil : .array(kept)
    }

    private static func sanitizeSection(_ section: String, _ value: BurnJSON, path: String, log: inout BurnIssueLog) -> BurnJSON? {
        guard let object = value.objectValue else {
            log.add(.invalidValue, path)
            return nil
        }
        var out: [String: BurnJSON] = [:]
        if BurnThemeSchema.colorSections.contains(section) {
            for token in object.keys.sorted(by: BurnText.utf16Less) {
                let tokenPath = burnPath(path, token)
                guard BurnThemeSchema.colorTokens.contains(token) else {
                    log.add(.droppedKey, tokenPath)
                    continue
                }
                if let color = object[token]!.stringValue,
                   BurnText.isHexColor(color) || (color == "system" && BurnThemeSchema.platformTokens.contains(token)) {
                    out[token] = .string(color)
                } else {
                    log.add(.invalidValue, tokenPath)
                }
            }
        } else if section == "fonts" {
            for key in object.keys.sorted(by: BurnText.utf16Less) {
                let keyPath = burnPath(path, key)
                guard BurnThemeSchema.fontKeys.contains(key) else {
                    log.add(.droppedKey, keyPath)
                    continue
                }
                if let font = sanitizeFont(object[key]!, path: keyPath, log: &log) {
                    out[key] = font
                }
            }
        } else if section == "backgrounds" {
            for slot in object.keys.sorted(by: BurnText.utf16Less) {
                let slotPath = burnPath(path, slot)
                guard BurnThemeSchema.backgroundSlots.contains(slot) else {
                    log.add(.droppedKey, slotPath)
                    continue
                }
                if let background = sanitizeBackground(object[slot]!, path: slotPath, log: &log) {
                    out[slot] = background
                }
            }
        } else if let fields = BurnThemeSchema.fieldSections[section] {
            out = sanitizeFields(object, fields: fields, path: path, log: &log)
        }
        return out.isEmpty ? nil : .object(out)
    }

    private static func sanitizeFont(_ value: BurnJSON, path: String, log: inout BurnIssueLog) -> BurnJSON? {
        if let name = value.stringValue {
            if BurnText.isShareableLabel(name) { return .string(name) }
            log.add(.invalidValue, path)
            return nil
        }
        guard let list = value.arrayValue, list.count <= BurnFileFormat.maxFonts else {
            log.add(.invalidValue, path)
            return nil
        }
        var kept: [BurnJSON] = []
        for (index, item) in list.enumerated() {
            if let name = item.stringValue, BurnText.isShareableLabel(name) {
                kept.append(.string(name))
            } else {
                log.add(.invalidValue, burnPath(path, index))
            }
        }
        return kept.isEmpty ? nil : .array(kept)
    }

    private static func sanitizeBackground(_ value: BurnJSON, path: String, log: inout BurnIssueLog) -> BurnJSON? {
        guard let object = value.objectValue else {
            log.add(.invalidValue, path)
            return nil
        }
        var out: [String: BurnJSON] = [:]
        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let child = object[key]!
            let keyPath = burnPath(path, key)
            switch key {
            case "image":
                log.add(.droppedImage, keyPath)
            case "gradient":
                guard let gradient = child.objectValue else {
                    log.add(.invalidValue, keyPath)
                    continue
                }
                var kept = sanitizeFields(
                    gradient.filter { $0.key != "colors" },
                    fields: BurnThemeSchema.gradientFields,
                    path: keyPath,
                    log: &log
                )
                let colorsPath = burnPath(keyPath, "colors")
                if let colors = gradient["colors"]?.arrayValue,
                   colors.count >= 2, colors.count <= BurnFileFormat.maxGradientColors,
                   colors.allSatisfy({ $0.stringValue.map(BurnThemeSchema.isPaint) ?? false }) {
                    kept["colors"] = .array(colors)
                    out[key] = .object(kept)
                } else {
                    log.add(.invalidValue, colorsPath)
                }
            case "pattern":
                guard let pattern = child.objectValue else {
                    log.add(.invalidValue, keyPath)
                    continue
                }
                let kept = sanitizeFields(pattern, fields: BurnThemeSchema.patternFields, path: keyPath, log: &log)
                if kept["type"] != nil {
                    out[key] = .object(kept)
                } else {
                    log.add(.invalidValue, burnPath(keyPath, "type"))
                }
            default:
                log.add(.droppedKey, keyPath)
            }
        }
        return out.isEmpty ? nil : .object(out)
    }

    private static func sanitizeFields(
        _ object: [String: BurnJSON],
        fields: [String: BurnThemeSchema.Field],
        path: String,
        log: inout BurnIssueLog
    ) -> [String: BurnJSON] {
        var out: [String: BurnJSON] = [:]
        for key in object.keys.sorted(by: BurnText.utf16Less) {
            let keyPath = burnPath(path, key)
            guard let field = fields[key] else {
                log.add(.droppedKey, keyPath)
                continue
            }
            let value = object[key]!
            switch field {
            case let .number(range):
                guard let number = value.numberValue else {
                    log.add(.invalidValue, keyPath)
                    continue
                }
                let clamped = min(max(number, range.lowerBound), range.upperBound)
                if clamped != number { log.add(.clamped, keyPath) }
                out[key] = .number(BurnText.round4(clamped))
            case let .choice(options):
                if let choice = value.stringValue, options.contains(choice) {
                    out[key] = .string(choice)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            case .flag:
                if let flag = value.boolValue {
                    out[key] = .bool(flag)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            case .paint:
                if let paint = value.stringValue, BurnThemeSchema.isPaint(paint) {
                    out[key] = .string(paint)
                } else {
                    log.add(.invalidValue, keyPath)
                }
            }
        }
        return out
    }
}
