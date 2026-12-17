import Foundation

/// Constants and metadata for the portable Burn 2.0 layout document format.
enum LayoutSchema {
    static let currentVersion = 1
    static let gridColumns = 12
}

/// Top-level versioned layout document shared between macOS (Swift) and Windows (TypeScript).
struct LayoutDocument: Codable, Equatable, Hashable, Sendable {
    var schemaVersion: Int
    var documentId: String
    var activeProfileId: String
    var profiles: [LayoutProfile]

    init(
        schemaVersion: Int = LayoutSchema.currentVersion,
        documentId: String,
        activeProfileId: String,
        profiles: [LayoutProfile]
    ) {
        self.schemaVersion = schemaVersion
        self.documentId = documentId
        self.activeProfileId = activeProfileId
        self.profiles = profiles
    }
}

/// A named workspace profile containing screens and an optional theme reference.
struct LayoutProfile: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var activeScreenId: String
    var themeRef: LayoutThemeReference?
    var screens: [LayoutScreen]

    init(
        id: String,
        name: String,
        activeScreenId: String,
        themeRef: LayoutThemeReference? = nil,
        screens: [LayoutScreen]
    ) {
        self.id = id
        self.name = name
        self.activeScreenId = activeScreenId
        self.themeRef = themeRef
        self.screens = screens
    }
}

/// Screen surface kind. `shelf` preserves Burn's dedicated screenshot gallery semantics.
enum LayoutScreenKind: String, Codable, CaseIterable, Hashable, Sendable {
    case grid
    case shelf
}

/// Optional semantic role for built-in screens; custom user screens leave this `nil`.
enum LayoutBuiltInRole: String, Codable, CaseIterable, Hashable, Sendable {
    case dashboard
    case usage
    case system
    case shelf
}

/// How visible widgets are compacted on a 12-column grid screen.
enum LayoutPackingMode: String, Codable, CaseIterable, Hashable, Sendable {
    case vertical
    case none
}

/// Logical vertical unit density hint for renderers.
enum LayoutRowUnit: String, Codable, CaseIterable, Hashable, Sendable {
    case standard
    case compact
}

/// Grid configuration for a screen.
struct LayoutGridConfig: Codable, Equatable, Hashable, Sendable {
    var columns: Int
    var packing: LayoutPackingMode
    var rowUnit: LayoutRowUnit

    init(
        columns: Int = LayoutSchema.gridColumns,
        packing: LayoutPackingMode = .vertical,
        rowUnit: LayoutRowUnit = .standard
    ) {
        self.columns = columns
        self.packing = packing
        self.rowUnit = rowUnit
    }
}

/// Preserved semantics for Burn's Shelf screenshot screen.
struct ShelfSemantics: Codable, Equatable, Hashable, Sendable {
    var expanded: Bool
    var compactColumns: Int
    var expandedColumns: Int
    /// Days to keep screenshots; 0 keeps them until cleared.
    var retentionDays: Int
    var captureEnabled: Bool
    var showFooterActions: Bool

    static let standard = ShelfSemantics(
        expanded: false,
        compactColumns: 2,
        expandedColumns: 4,
        retentionDays: 7,
        captureEnabled: true,
        showFooterActions: true
    )

    init(
        expanded: Bool = false,
        compactColumns: Int = 2,
        expandedColumns: Int = 4,
        retentionDays: Int = 7,
        captureEnabled: Bool = true,
        showFooterActions: Bool = true
    ) {
        self.expanded = expanded
        self.compactColumns = compactColumns
        self.expandedColumns = expandedColumns
        self.retentionDays = retentionDays
        self.captureEnabled = captureEnabled
        self.showFooterActions = showFooterActions
    }
}

/// Optional appearance hint attached to a theme reference.
enum LayoutThemeAppearance: String, Codable, CaseIterable, Hashable, Sendable {
    case system
    case light
    case dark
}

/// Opaque reference to a theme or themed surface token. Never stores literal colors.
struct LayoutThemeReference: Codable, Equatable, Hashable, Sendable {
    var themeId: String?
    var appearance: LayoutThemeAppearance?
    var surfaceToken: String?

    init(
        themeId: String? = nil,
        appearance: LayoutThemeAppearance? = nil,
        surfaceToken: String? = nil
    ) {
        self.themeId = themeId
        self.appearance = appearance
        self.surfaceToken = surfaceToken
    }

    var isEmpty: Bool {
        themeId == nil && appearance == nil && surfaceToken == nil
    }
}

/// A named screen inside a profile (either a 12-column widget canvas or the Shelf screen).
struct LayoutScreen: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var kind: LayoutScreenKind
    var builtInRole: LayoutBuiltInRole?
    var icon: String?
    var themeRef: LayoutThemeReference?
    var grid: LayoutGridConfig
    var widgets: [LayoutWidget]
    var groups: [LayoutWidgetGroup]
    var shelf: ShelfSemantics?

    init(
        id: String,
        name: String,
        kind: LayoutScreenKind = .grid,
        builtInRole: LayoutBuiltInRole? = nil,
        icon: String? = nil,
        themeRef: LayoutThemeReference? = nil,
        grid: LayoutGridConfig = LayoutGridConfig(),
        widgets: [LayoutWidget] = [],
        groups: [LayoutWidgetGroup] = [],
        shelf: ShelfSemantics? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.builtInRole = builtInRole
        self.icon = icon
        self.themeRef = themeRef
        self.grid = grid
        self.widgets = widgets
        self.groups = groups
        self.shelf = shelf
    }
}

/// Opaque data source domain bound to a widget instance.
enum LayoutSourceDomain: String, Codable, CaseIterable, Hashable, Sendable {
    case provider
    case account
    case accountGroup
    case usage
    case spend
    case proxy
    case system
    case tools
}

/// Opaque reference to the backing data source of a widget. Keeps layout decoupled from feature stores.
struct LayoutSourceRef: Codable, Equatable, Hashable, Sendable {
    var domain: LayoutSourceDomain
    var targetId: String
    var scope: String?
    var qualifier: String?

    init(
        domain: LayoutSourceDomain,
        targetId: String,
        scope: String? = nil,
        qualifier: String? = nil
    ) {
        self.domain = domain
        self.targetId = targetId
        self.scope = scope
        self.qualifier = qualifier
    }
}

/// Supported widget kinds with built-in minimum and default tile footprints.
enum LayoutWidgetKind: String, Codable, CaseIterable, Hashable, Sendable {
    case providerCard
    case providerTile
    case accountCard
    case accountGroupSummary
    case usageBreakdown
    case spendSummary
    case proxyStatus
    case resourceMetric
    case resourceOverview
    case toolLauncher
    case shelfPreview
    case custom

    var defaultConstraints: LayoutSizeConstraints {
        switch self {
        case .providerCard: LayoutSizeConstraints(minW: 3, minH: 1)
        case .providerTile: LayoutSizeConstraints(minW: 3, minH: 2)
        case .accountCard: LayoutSizeConstraints(minW: 3, minH: 1)
        case .accountGroupSummary: LayoutSizeConstraints(minW: 4, minH: 2)
        case .usageBreakdown: LayoutSizeConstraints(minW: 4, minH: 2)
        case .spendSummary: LayoutSizeConstraints(minW: 4, minH: 2)
        case .proxyStatus: LayoutSizeConstraints(minW: 3, minH: 1)
        case .resourceMetric: LayoutSizeConstraints(minW: 2, minH: 1)
        case .resourceOverview: LayoutSizeConstraints(minW: 6, minH: 1)
        case .toolLauncher: LayoutSizeConstraints(minW: 2, minH: 1)
        case .shelfPreview: LayoutSizeConstraints(minW: 4, minH: 2)
        case .custom: LayoutSizeConstraints(minW: 2, minH: 1)
        }
    }

    var defaultSize: (w: Int, h: Int) {
        switch self {
        case .providerCard: (6, 2)
        case .providerTile: (6, 2)
        case .accountCard: (6, 2)
        case .accountGroupSummary: (6, 2)
        case .usageBreakdown: (12, 3)
        case .spendSummary: (12, 2)
        case .proxyStatus: (6, 2)
        case .resourceMetric: (4, 2)
        case .resourceOverview: (12, 2)
        case .toolLauncher: (4, 1)
        case .shelfPreview: (6, 3)
        case .custom: (4, 2)
        }
    }
}

/// Canonical 12-column grid rectangle.
struct LayoutFrame: Codable, Equatable, Hashable, Sendable {
    var x: Int
    var y: Int
    var w: Int
    var h: Int

    init(x: Int, y: Int, w: Int, h: Int) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    var right: Int { x + w }
    var bottom: Int { y + h }

    func intersects(_ other: LayoutFrame) -> Bool {
        x < other.right && right > other.x && y < other.bottom && bottom > other.y
    }
}

/// Minimum and optional maximum tile dimensions in grid units.
struct LayoutSizeConstraints: Codable, Equatable, Hashable, Sendable {
    var minW: Int
    var minH: Int
    var maxW: Int?
    var maxH: Int?

    init(minW: Int, minH: Int, maxW: Int? = nil, maxH: Int? = nil) {
        self.minW = minW
        self.minH = minH
        self.maxW = maxW
        self.maxH = maxH
    }
}

/// Typed, JSON-safe per-widget option value.
enum LayoutOptionValue: Codable, Equatable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case stringList([String])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String].self) {
            self = .stringList(value)
        } else {
            throw DecodingError.typeMismatch(
                LayoutOptionValue.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unsupported layout option value; expected string, number, bool, or string array."
                )
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case let .stringList(value): try container.encode(value)
        }
    }
}

/// An independent widget instance placed on a grid screen.
struct LayoutWidget: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// Independent stable instance ID; multiple widgets may reference the same `source`.
    var id: String
    var kind: LayoutWidgetKind
    var title: String?
    var source: LayoutSourceRef
    var frame: LayoutFrame
    var constraints: LayoutSizeConstraints?
    var hidden: Bool
    var locked: Bool
    var themeRef: LayoutThemeReference?
    var options: [String: LayoutOptionValue]?

    init(
        id: String,
        kind: LayoutWidgetKind,
        title: String? = nil,
        source: LayoutSourceRef,
        frame: LayoutFrame,
        constraints: LayoutSizeConstraints? = nil,
        hidden: Bool = false,
        locked: Bool = false,
        themeRef: LayoutThemeReference? = nil,
        options: [String: LayoutOptionValue]? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.source = source
        self.frame = frame
        self.constraints = constraints
        self.hidden = hidden
        self.locked = locked
        self.themeRef = themeRef
        self.options = options
    }
}

/// A named logical group of widgets on a single screen.
struct LayoutWidgetGroup: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var widgetIds: [String]
    var collapsed: Bool
    var themeRef: LayoutThemeReference?

    init(
        id: String,
        name: String,
        widgetIds: [String],
        collapsed: Bool = false,
        themeRef: LayoutThemeReference? = nil
    ) {
        self.id = id
        self.name = name
        self.widgetIds = widgetIds
        self.collapsed = collapsed
        self.themeRef = themeRef
    }
}

/// Common responsive column presets projected from the canonical 12-column grid.
enum LayoutViewportPreset: Int, CaseIterable, Hashable, Sendable {
    case compact = 4
    case regular = 6
    case wide = 12
}

/// A widget placement resolved for a target responsive column count.
struct LayoutPlacement: Codable, Equatable, Hashable, Sendable {
    var widgetId: String
    var frame: LayoutFrame
}

/// Result of projecting a grid screen onto a target column count.
struct LayoutResponsiveResult: Codable, Equatable, Hashable, Sendable {
    var columns: Int
    var totalRows: Int
    var placements: [LayoutPlacement]
    var hiddenWidgetIds: [String]
}

/// Validation diagnostic produced by `LayoutEngine.validate(_:)`.
struct LayoutValidationIssue: Equatable, Hashable, Sendable {
    var code: String
    var path: String
    var message: String
}

/// Typed errors thrown by layout engine operations and codec decoding.
enum LayoutError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedSchemaVersion(Int)
    case invalidJSON(String)
    case profileNotFound(String)
    case screenNotFound(String)
    case widgetNotFound(String)
    case groupNotFound(String)
    case duplicateId(String)
    case emptyProfiles
    case emptyScreens(String)
    case incompatibleScreenKind(screenId: String, expected: LayoutScreenKind, actual: LayoutScreenKind)
    case widgetLocked(String)
    case invalidGroupMembers(String)
    case invalidName(String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedSchemaVersion(v): "Unsupported layout schema version: \(v)."
        case let .invalidJSON(reason): "Invalid layout JSON: \(reason)."
        case let .profileNotFound(id): "Layout profile not found: \(id)."
        case let .screenNotFound(id): "Layout screen not found: \(id)."
        case let .widgetNotFound(id): "Layout widget not found: \(id)."
        case let .groupNotFound(id): "Layout group not found: \(id)."
        case let .duplicateId(id): "Duplicate layout identifier: \(id)."
        case .emptyProfiles: "A layout document must keep at least one profile."
        case let .emptyScreens(id): "Profile \(id) must keep at least one screen."
        case let .incompatibleScreenKind(screenId, expected, actual):
            "Screen \(screenId) has kind \(actual.rawValue), expected \(expected.rawValue)."
        case let .widgetLocked(id): "Widget \(id) is locked and cannot be moved or resized."
        case let .invalidGroupMembers(reason): "Invalid group members: \(reason)."
        case let .invalidName(reason): "Invalid name: \(reason)."
        }
    }
}

/// Deterministic JSON encoder and version-checked decoder for `LayoutDocument`.
enum LayoutCodec {
    private struct SchemaHeader: Decodable {
        let schemaVersion: Int
    }

    static func encode(_ document: LayoutDocument, pretty: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        var format: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { format.insert(.prettyPrinted) }
        encoder.outputFormatting = format
        return try encoder.encode(document)
    }

    static func encodeString(_ document: LayoutDocument, pretty: Bool = true) throws -> String {
        let data = try encode(document, pretty: pretty)
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ data: Data) throws -> LayoutDocument {
        let header: SchemaHeader
        do {
            header = try JSONDecoder().decode(SchemaHeader.self, from: data)
        } catch {
            throw LayoutError.invalidJSON(error.localizedDescription)
        }
        guard header.schemaVersion == LayoutSchema.currentVersion else {
            throw LayoutError.unsupportedSchemaVersion(header.schemaVersion)
        }
        do {
            return try JSONDecoder().decode(LayoutDocument.self, from: data)
        } catch {
            throw LayoutError.invalidJSON(error.localizedDescription)
        }
    }

    static func decode(_ json: String) throws -> LayoutDocument {
        try decode(Data(json.utf8))
    }

    /// Decodes a document and applies canonical normalization (clamping, overlap resolution, shelf invariants).
    static func decodeNormalized(_ data: Data) throws -> LayoutDocument {
        LayoutEngine.normalize(try decode(data))
    }

    static func decodeNormalized(_ json: String) throws -> LayoutDocument {
        LayoutEngine.normalize(try decode(json))
    }
}
