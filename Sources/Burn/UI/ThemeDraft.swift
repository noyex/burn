import AppKit
import Observation

/// A theme being edited in Theme Studio. It holds the file's JSON itself, so keys the editor has
/// no control for, and the user's own layout of overrides, survive a save untouched.
@MainActor
@Observable
final class ThemeDraft {
    /// The theme it started from; nil is the built-in look.
    let sourceID: String?
    /// Where pictures the file names live.
    let directory: URL?
    private(set) var name: String
    private(set) var json: [String: Any]
    private(set) var look: ResolvedTheme
    private(set) var issues: [String]
    /// Pictures picked in the editor, copied into the themes folder on save.
    private(set) var images: [String: URL] = [:]

    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    @ObservationIgnored private var lastChange: String?
    private(set) var canUndo = false
    private(set) var canRedo = false
    /// Changed since it was opened.
    private(set) var edited = false

    private struct Snapshot {
        var json: [String: Any]
        var images: [String: URL]
    }

    private static let undoLimit = 200

    private let fallbackName: String

    /// `name` titles the draft from the start, so saving it doesn't list two themes of one name.
    init(sourceID: String?, data: Data?, directory: URL?, fallbackName: String, name: String? = nil) {
        self.sourceID = sourceID
        self.directory = directory
        self.fallbackName = fallbackName
        var object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        if let name { object["name"] = name }
        json = object
        self.name = object["name"] as? String ?? fallbackName
        (look, issues) = Self.parse(object, name: fallbackName, directory: directory, images: [:])
    }

    // MARK: Paths

    /// Where a scope's layer sits in the file. Ids are opaque and may hold dots, so these are
    /// segments, never a dotted string.
    static func prefix(_ scope: ThemeScope) -> [String] {
        switch scope {
        case .global: []
        case let .screen(id): ["overrides", "screens", id.rawValue]
        case let .widgetType(id): ["overrides", "widget-types", id.rawValue]
        case let .widgetInstance(id): ["overrides", "widget-instances", id.rawValue]
        }
    }

    func value(_ path: [String], in scope: ThemeScope) -> Any? {
        var node: Any = json
        for key in Self.prefix(scope) + path {
            guard let object = node as? [String: Any], let next = object[key] else { return nil }
            node = next
        }
        return node
    }

    /// Whether this scope sets the key itself rather than inheriting it.
    func isSet(_ path: [String], in scope: ThemeScope) -> Bool { value(path, in: scope) != nil }

    /// Scopes with any layer in the file, for the scope picker.
    var scopesInFile: [ThemeScope] {
        guard let overrides = json["overrides"] as? [String: Any] else { return [] }
        func keys(_ section: String) -> [String] { ((overrides[section] as? [String: Any])?.keys).map { $0.sorted() } ?? [] }
        return keys("screens").map { .screen(.init($0)) }
            + keys("widget-types").map { .widgetType(.init($0)) }
            + keys("widget-instances").map { .widgetInstance(.init($0)) }
    }

    // MARK: Editing

    /// Sets one key. `continuous` merges a run of changes to the same key, like a slider drag,
    /// into one undo step.
    func set(_ path: [String], to value: Any, in scope: ThemeScope, continuous: Bool = false) {
        let full = Self.prefix(scope) + path
        let key = full.joined(separator: "\u{1F}")
        if !(continuous && lastChange == key) { checkpoint() }
        lastChange = continuous ? key : nil
        json = Self.setting(json, full[...], to: value)
        refresh()
    }

    /// Several keys as one undo step, e.g. a shuffled palette.
    func set(_ values: [([String], Any?)], in scope: ThemeScope) {
        checkpoint()
        lastChange = nil
        for (path, value) in values {
            let full = Self.prefix(scope) + path
            json = value.map { Self.setting(json, full[...], to: $0) } ?? Self.removing(json, full[...])
        }
        refresh()
    }

    /// Drops a key so the scope inherits it again.
    func reset(_ paths: [[String]], in scope: ThemeScope) {
        let present = paths.filter { isSet($0, in: scope) }
        guard !present.isEmpty else { return }
        checkpoint()
        lastChange = nil
        for path in present { json = Self.removing(json, (Self.prefix(scope) + path)[...]) }
        refresh()
    }

    /// Drops a whole scope layer, or every global key but the name.
    func resetScope(_ scope: ThemeScope) {
        checkpoint()
        lastChange = nil
        if scope == .global {
            json = json.filter { $0.key == "name" || $0.key == "overrides" }
        } else {
            json = Self.removing(json, Self.prefix(scope)[...])
        }
        refresh()
    }

    /// `continuous` makes typing a name one undo step.
    func rename(_ name: String, continuous: Bool = false) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != self.name else { return }
        let key = "\u{1F}name"
        if !(continuous && lastChange == key) { checkpoint() }
        lastChange = continuous ? key : nil
        self.name = trimmed
        json["name"] = trimmed.isEmpty ? nil : trimmed
        refresh()
    }

    /// Ends a run of continuous changes, e.g. when a slider is let go.
    func commit() { lastChange = nil }

    /// A picture to use as a background, named as it will be in the themes folder.
    func addImage(_ url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var file = (base.hasPrefix(".") ? "image" + base : base) + "." + url.pathExtension.lowercased()
        var n = 2
        while images[file] != nil && images[file] != url {
            file = "\(base)-\(n).\(url.pathExtension.lowercased())"
            n += 1
        }
        images[file] = url
        return file
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(Snapshot(json: json, images: images))
        restore(last)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(json: json, images: images))
        restore(next)
    }

    private func restore(_ snapshot: Snapshot) {
        json = snapshot.json
        images = snapshot.images
        name = json["name"] as? String ?? fallbackName
        lastChange = nil
        refresh()
    }

    private func checkpoint() {
        undoStack.append(Snapshot(json: json, images: images))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func refresh() {
        (look, issues) = Self.parse(json, name: name, directory: directory, images: images)
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        edited = true
    }

    // MARK: Colors

    private static func side(_ dark: Bool) -> String { dark ? "dark" : "light" }

    /// The color a scope shows in one appearance, wherever it comes from.
    func color(_ token: ThemeToken, dark: Bool, in scope: ThemeScope) -> RGBA? {
        look.resolved(for: scope.context).color(token, dark: dark)
    }

    /// Whether this scope sets the color for that appearance, in `light`/`dark` or `colors`.
    func isColorSet(_ token: ThemeToken, dark: Bool, in scope: ThemeScope) -> Bool {
        isSet([Self.side(dark), token.rawValue], in: scope) || isSet(["colors", token.rawValue], in: scope)
    }

    /// Sets a color for one appearance only; the other keeps what it had.
    func setColor(_ token: ThemeToken, _ color: RGBA, dark: Bool, in scope: ThemeScope, continuous: Bool = false) {
        set([Self.side(dark), token.rawValue], to: color.hex, in: scope, continuous: continuous)
    }

    /// Drops a color for one appearance. A shared `colors` value is split so the other
    /// appearance keeps it.
    func resetColor(_ token: ThemeToken, dark: Bool, in scope: ThemeScope) {
        let key = token.rawValue
        var changes: [([String], Any?)] = [([Self.side(dark), key], nil)]
        if let shared = value(["colors", key], in: scope) {
            changes.append((["colors", key], nil))
            if !isSet([Self.side(!dark), key], in: scope) { changes.append(([Self.side(!dark), key], shared)) }
        }
        guard changes.contains(where: { isSet($0.0, in: scope) }) else { return }
        set(changes, in: scope)
    }

    /// Paints fills the same in day and night, and lets each one's ink be derived again so text
    /// on it stays readable.
    func applyFills(_ fills: [ThemeToken: RGBA], in scope: ThemeScope) {
        guard !fills.isEmpty else { return }
        var changes: [([String], Any?)] = []
        for (token, color) in fills.sorted(by: { $0.key < $1.key }) {
            changes.append((["colors", token.rawValue], color.hex))
            changes.append((["light", token.rawValue], nil))
            changes.append((["dark", token.rawValue], nil))
            if let ink = ThemeToken.inkPairs.first(where: { $0.fill == token })?.ink {
                for section in ["colors", "light", "dark"] { changes.append(([section, ink.rawValue], nil)) }
            }
        }
        set(changes, in: scope)
    }

    /// Tokens a generated day or night variant writes.
    static let variantTokens: [ThemeToken] = [
        .base, .neutral, .neutralHover, .raised, .text, ThemeToken.secondary, .surface, .switcher,
        .accent, .coral, .mono, .lavender, .sky,
    ]

    /// Builds one appearance from the other: night from day or day from night.
    func applyVariant(toDark: Bool, in scope: ThemeScope) {
        let resolved = look.resolved(for: scope.context)
        var source: [ThemeToken: RGBA] = [:]
        for token in Self.variantTokens { source[token] = resolved.color(token, dark: !toDark) }
        let variant = ThemePalette.variant(of: source, toDark: toDark)
        var changes: [([String], Any?)] = variant.sorted(by: { $0.key < $1.key }).map { ([Self.side(toDark), $0.key.rawValue], $0.value.hex) }
        for pair in ThemeToken.inkPairs where variant[pair.fill] != nil {
            changes.append(([Self.side(toDark), pair.ink.rawValue], nil))
        }
        set(changes, in: scope)
    }

    /// Makes the text in a warning readable: the ink keeps its hue and moves toward black or white.
    func fix(_ warning: ThemePalette.Warning, in scope: ThemeScope) {
        guard let fixed = readableInk(warning.ink, dark: warning.dark, in: scope) else { return }
        setColor(warning.ink, fixed, dark: warning.dark, in: scope)
    }

    /// The ink adjusted to read on every fill it sits on in that appearance.
    private func readableInk(_ ink: ThemeToken, dark: Bool, in scope: ThemeScope) -> RGBA? {
        guard let current = color(ink, dark: dark, in: scope) else { return nil }
        let fills = ThemePalette.fills(under: ink).compactMap { color($0, dark: dark, in: scope) }
        return ThemePalette.readable(current, on: fills, floor: ThemePalette.floor(for: ink))
    }

    /// Fixes every warning as one undo step, each ink once against all the fills under it.
    func fixAll(in scope: ThemeScope) {
        let warnings = ThemePalette.warnings(look.resolved(for: scope.context))
        guard !warnings.isEmpty else { return }
        checkpoint()
        lastChange = nil
        var done = Set<String>()
        for warning in warnings where done.insert("\(warning.ink.rawValue)/\(warning.dark)").inserted {
            guard let fixed = readableInk(warning.ink, dark: warning.dark, in: scope) else { continue }
            let path = Self.prefix(scope) + [Self.side(warning.dark), warning.ink.rawValue]
            json = Self.setting(json, path[...], to: fixed.hex)
            refresh()
        }
    }

    /// Whether the scope has anything of its own to reset.
    func hasLayer(_ scope: ThemeScope) -> Bool {
        scope == .global ? json.keys.contains { $0 != "name" && $0 != "overrides" } : value([], in: scope) != nil
    }

    /// Back to the built-in look, keeping only the name.
    func resetAll() {
        guard json.keys.contains(where: { $0 != "name" }) else { return }
        checkpoint()
        lastChange = nil
        json = json.filter { $0.key == "name" }
        refresh()
    }

    /// Turns off something the scope may only inherit, like a parent's gradient: drops the
    /// scope's own value and, below the top level, resets what it would inherit.
    func turnOff(_ path: [String], resetTarget: String, in scope: ThemeScope, stillOn: (ResolvedTheme) -> Bool) {
        var changes: [([String], Any?)] = [(path, nil)]
        if scope != .global {
            var without = json
            without = Self.removing(without, (Self.prefix(scope) + path)[...])
            let (inherited, _) = Self.parse(without, name: name, directory: directory, images: images)
            if stillOn(inherited.resolved(for: scope.context)) {
                var targets: [String] = switch value(["reset"], in: scope) {
                case let list as [String]: list
                case let one as String: [one]
                default: []
                }
                if !targets.contains(resetTarget) { targets.append(resetTarget) }
                changes.append((["reset"], targets))
            }
        }
        set(changes, in: scope)
    }

    // MARK: Output

    /// The file as it will be saved: sorted keys, so a diff of two saves is readable.
    var data: Data {
        (try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    var presentation: ThemePresentation {
        ThemePresentation(look: look, directory: directory, images: images)
    }

    // MARK: JSON helpers

    /// Whole numbers stay whole and fractions keep two places, so a saved file reads `0.85`.
    static func number(_ value: Double) -> NSNumber {
        if value == value.rounded() { return NSNumber(value: Int(value)) }
        return NSDecimalNumber(string: String(format: "%.2f", value))
    }

    private static func parse(_ json: [String: Any], name: String, directory: URL?, images: [String: URL]) -> (ResolvedTheme, [String]) {
        let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        return ResolvedTheme.parse(data, name: name, fontExists: { fontFamilies.contains($0) }, imageExists: { file in
            images[file] != nil || directory.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(file).path) } == true
        })
    }

    private static let fontFamilies = Set(NSFontManager.shared.availableFontFamilies)

    static func setting(_ object: [String: Any], _ path: ArraySlice<String>, to value: Any) -> [String: Any] {
        guard let key = path.first else { return object }
        var copy = object
        if path.count == 1 {
            copy[key] = value
        } else {
            copy[key] = setting(copy[key] as? [String: Any] ?? [:], path.dropFirst(), to: value)
        }
        return copy
    }

    /// Removes a key and any objects it leaves empty on the way up.
    static func removing(_ object: [String: Any], _ path: ArraySlice<String>) -> [String: Any] {
        guard let key = path.first else { return object }
        var copy = object
        if path.count == 1 {
            copy[key] = nil
        } else if let child = copy[key] as? [String: Any] {
            let next = removing(child, path.dropFirst())
            copy[key] = next.isEmpty ? nil : next
        }
        return copy
    }
}
