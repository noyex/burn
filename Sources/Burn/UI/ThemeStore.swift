import AppKit
import CoreServices
import ImageIO
import Observation
import SwiftUI

/// Loads the user's theme from the themes folder and reloads it as files change.
///
/// Everything a user or their agent touches lives in that one folder, outside the app bundle,
/// so an update never overwrites it: `<name>.json` themes, `active.txt` naming the one in use,
/// and `README.md`, the guide Burn rewrites on launch.
@MainActor
@Observable
final class ThemeStore {
    static let shared = ThemeStore()

    nonisolated static var defaultDirectory: URL {
        URL(fileURLWithPath: UsageStore.supportDir + "/themes", isDirectory: true)
    }

    /// Active themes directory; in isolated previews points to the temporary sandbox folder.
    static var directory: URL { shared.directory }

    private(set) var directory: URL
    private(set) var isIsolated: Bool
    private var activeFile: URL { directory.appendingPathComponent("active.txt") }
    private var guideFile: URL { directory.appendingPathComponent("README.md") }
    /// True when theme preferences are isolated from `UserDefaults.standard`.
    var isIsolatedDefaults: Bool { defaults == nil || defaults !== UserDefaults.standard }
    /// Explicit `--theme-file` loaded in isolated preview mode (read-only).
    @ObservationIgnored private var previewThemeFile: URL?

    private(set) var theme = ResolvedTheme.standard
    struct Entry: Equatable, Identifiable {
        /// File name without `.json`; what `active.txt` holds.
        let id: String
        /// The theme's own `name`, or the file name.
        let title: String
        /// Ships inside the app rather than living in the user's folder.
        var builtIn = false
        /// The parsed theme, for its preview in Settings.
        var look = ResolvedTheme.standard
    }

    /// Ready-made themes inside the app. A file of the same name in the user's folder wins.
    nonisolated static let builtInDirectory = Bundle.main.resourceURL?.appendingPathComponent("Themes", isDirectory: true)

    /// The file a theme name stands for: the user's own, else the built-in one.
    nonisolated static func file(for name: String, in directory: URL) -> URL {
        let own = directory.appendingPathComponent(name + ".json")
        if !FileManager.default.fileExists(atPath: own.path),
           let builtIn = builtInDirectory?.appendingPathComponent(name + ".json"),
           FileManager.default.fileExists(atPath: builtIn.path) { return builtIn }
        return own
    }

    func file(for name: String) -> URL {
        Self.file(for: name, in: directory)
    }

    private(set) var available: [Entry] = []
    /// Name in `active.txt`; nil is the built-in look.
    private(set) var selected: String?
    /// What's wrong with the selected theme, for Settings.
    private(set) var issues: [String] = []
    private(set) var appearance: ThemeAppearance
    private(set) var favorites: Set<String>
    private(set) var hover: ThemePresentation?
    /// The theme open in Theme Studio. It outlives a closed panel, so a stray click doesn't
    /// throw the work away; only Cancel or Save end it.
    var studio: ThemeDraft?
    /// Day or night for the preview panel only, while Theme Studio is open.
    var previewAppearance: ThemeAppearance?
    /// The screen the preview panel shows while Studio edits that screen's scope.
    var previewScreen: ThemeScreenID?
    /// Everything Studio edits, so a layout preview can show the screen it lives on.
    var previewScope: ThemeScope?
    /// What the preview panel next to Settings shows: the theme under the pointer, else the draft.
    var preview: ThemePresentation? { hover ?? studio?.presentation }
    /// Scopes other parts of Burn offer to Theme Studio, by who registered them.
    private(set) var registeredScopes: [String: [ThemeStudioScope]] = [:]
    @ObservationIgnored private var hoverID: String?
    @ObservationIgnored private var currentDirectory: URL?
    @ObservationIgnored private var defaults: UserDefaults?

    init(isolated preview: Bool = PreviewRuntime.isIsolated) {
        self.isIsolated = preview
        self.directory = preview
            ? FileManager.default.temporaryDirectory.appendingPathComponent("burn-themes-unconfigured", isDirectory: true)
            : Self.defaultDirectory
        let defaults: UserDefaults? = preview ? nil : .standard
        self.defaults = defaults
        appearance = ThemeAppearance(rawValue: defaults?.string(forKey: "themeAppearance") ?? "") ?? .system
        favorites = Set(defaults?.stringArray(forKey: "themeFavorites") ?? [])
    }

    /// Routes this store through a throwaway themes directory and defaults suite, with no FSEvent
    /// watcher and no external folder open. When `themeFile` is set, validates and reads it
    /// explicitly (failing closed if unreadable).
    func configureIsolated(directory: URL, defaults: UserDefaults, themeFile: URL? = nil) throws {
        precondition(defaults !== UserDefaults.standard, "Isolated ThemeStore must never use UserDefaults.standard")
        precondition(
            directory.resolvingSymlinksInPath().standardizedFileURL != Self.defaultDirectory.resolvingSymlinksInPath().standardizedFileURL,
            "Isolated ThemeStore must never use the default user themes directory"
        )
        stopWatching()
        isIsolated = true
        self.directory = directory
        self.defaults = defaults
        previewThemeFile = themeFile
        clearHover()
        closeStudio()
        clearImageCache()
        imageVersion += 1
        appearance = ThemeAppearance(rawValue: defaults.string(forKey: "themeAppearance") ?? "") ?? .system
        favorites = Set(defaults.stringArray(forKey: "themeFavorites") ?? [])
        if let themeFile {
            guard Self.loadFile(themeFile) != nil else {
                throw FileError.unreadable(themeFile.lastPathComponent)
            }
        }
        reload()
    }

    func setAppearance(_ value: ThemeAppearance) {
        appearance = value
        defaults?.set(value.rawValue, forKey: "themeAppearance")
    }

    func toggleFavorite(_ id: String) {
        if favorites.remove(id) == nil { favorites.insert(id) }
        defaults?.set(favorites.sorted(), forKey: "themeFavorites")
    }

    func previewHover(id: String?, look: ResolvedTheme, active: Bool) {
        let key = id ?? ""
        if active {
            hoverID = key
            hover = ThemePresentation(look: look, directory: id.map { file(for: $0).deletingLastPathComponent() })
        } else if hoverID == key {
            clearHover()
        }
    }

    /// Opens Theme Studio on a theme; nil starts from the built-in look.
    func edit(_ id: String?) {
        clearHover()
        let source = id.map(file(for:))
        let data = source.flatMap { try? Data(contentsOf: $0) }
        let title = id.flatMap { id in available.first { $0.id == id }?.title }
        studio = ThemeDraft(sourceID: id, data: data, directory: source?.deletingLastPathComponent(),
                            fallbackName: title ?? "Default", name: title.map { "\($0) custom" } ?? "My theme")
    }

    /// Leaves Theme Studio without saving.
    func closeStudio() {
        studio = nil
        previewAppearance = nil
        previewScreen = nil
        previewScope = nil
        clearHover()
    }

    /// Lets a part of Burn that draws its own blocks, like a layout grid, offer them to
    /// Theme Studio's scope picker. A new list from the same `source` replaces its old one.
    func registerScopes(_ scopes: [ThemeStudioScope], from source: String) {
        registeredScopes[source] = scopes.isEmpty ? nil : scopes
    }

    func clearHover() {
        hoverID = nil
        hover = nil
    }

    /// The menu bar is drawn outside SwiftUI and has to be told.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Incremented whenever the active `theme` changes, for O(1) cache validation.
    @ObservationIgnored private(set) var themeRevision: UInt64 = 0
    @ObservationIgnored private var stream: FSEventStreamRef?
    /// Bounded cache for decoded theme background pictures, plus a negative-cache set for unreadable files.
    @ObservationIgnored private let imageCache: NSCache<NSURL, NSImage> = {
        let c = NSCache<NSURL, NSImage>()
        c.countLimit = 16
        c.totalCostLimit = 24 * 1024 * 1024
        return c
    }()
    @ObservationIgnored private var missingImages: Set<URL> = []
    @ObservationIgnored private var hasCachedImages = false
    /// Cached parsed theme files keyed by URL and (size, mtime) so FSEvents skips unchanged files.
    @ObservationIgnored private var parsedEntries: [URL: (stamp: String, entry: Entry)] = [:]
    /// Bumped when the pictures may have changed on disk, so blocks showing one redraw.
    private var imageVersion = 0

    private func clearImageCache() {
        imageCache.removeAllObjects()
        missingImages.removeAll()
        hasCachedImages = false
    }

    /// Drops decoded theme background images while the panel sits idle in the menu bar.
    func trimImageCache() {
        imageCache.removeAllObjects()
        hasCachedImages = false
    }

    func start() {
        if isIsolated {
            reload()
            return
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        writeGuide()
        reload()
        watch()
    }

    func select(_ name: String?) {
        clearHover()
        previewThemeFile = nil
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data((name ?? "").utf8).write(to: activeFile, options: .atomic)
        reload()
    }

    /// A background picture from the themes folder.
    func image(_ file: String, presentation: ThemePresentation? = nil) -> NSImage? {
        _ = imageVersion
        let dir = presentation == nil ? currentDirectory : presentation?.directory
        let url = presentation?.images[file] ?? (dir ?? directory).appendingPathComponent(file)
        if let cached = imageCache.object(forKey: url as NSURL) { return cached }
        if missingImages.contains(url) { return nil }
        if let loaded = Self.picture(at: url) {
            let cost = Int(loaded.size.width * loaded.size.height) * 4
            imageCache.setObject(loaded, forKey: url as NSURL, cost: max(cost, 1))
            hasCachedImages = true
            return loaded
        }
        missingImages.insert(url)
        return nil
    }

    /// Name of the theme in use, for Settings.
    var selectedTitle: String {
        guard let selected else { return "Default" }
        return available.first { $0.id == selected }?.title ?? selected
    }

    /// Scaled down on load: a block is never wider than the panel, and the share card at 2x needs
    /// 1200 px. Only plain files up to 25 MB, so a huge photo or a symlink to a device can't stall
    /// the main thread.
    static func picture(at url: URL, maxPixels: Int = 1400) -> NSImage? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 25_000_000,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    func openFolder() {
        guard !isIsolated else { return }
        NSWorkspace.shared.open(directory)
    }

    /// What a user pastes to their coding agent to have a theme made.
    static var agentPrompt: String {
        "Make me a theme for Burn, my menu bar app. First read \"\(shared.guideFile.path)\": it explains the "
            + "format, how to turn the theme on and how to check it. What I want: "
    }

    /// For a user with no idea yet: the agent comes up with a few designs to pick from.
    static var ideasPrompt: String {
        "Design 4 themes for Burn, my menu bar app, each in a clearly different style. First read "
            + "\"\(shared.guideFile.path)\": it explains the format and how to check a theme. Write each one as a new "
            + "file in the themes folder, never over an existing one. Use colors, block backgrounds, shape and "
            + "fonts, and check every file. "
            + "Then describe each theme in one line and turn on the one you like best. I'll try the rest in "
            + "Burn → Settings → Theme."
    }

    /// `families` saves asking AppKit for the font list once per file when loading many.
    static func loadFile(_ url: URL, families: Set<String>? = nil) -> (theme: ResolvedTheme, issues: [String])? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let families = families ?? Set(NSFontManager.shared.availableFontFamilies)
        return ResolvedTheme.parse(data, name: url.deletingPathExtension().lastPathComponent,
                                   fontExists: { families.contains($0) || NSFont(name: $0, size: 12) != nil },
                                   imageExists: { FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent($0).path) })
    }

    private static func fileStamp(_ url: URL) -> String? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return "\(st.st_size)|\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var cachedFamilies: Set<String>?
        func families() -> Set<String> {
            if let cachedFamilies { return cachedFamilies }
            let f = Set(NSFontManager.shared.availableFontFamilies)
            cachedFamilies = f
            return f
        }
        var seenURLs = Set<URL>()
        func list(_ urls: [URL], builtIn: Bool) -> [Entry] {
            urls.filter { $0.pathExtension == "json" }
                .map { url -> Entry in
                    seenURLs.insert(url)
                    let id = url.deletingPathExtension().lastPathComponent
                    let preStamp = Self.fileStamp(url)
                    if let preStamp,
                       let hit = parsedEntries[url],
                       hit.stamp == preStamp,
                       hit.entry.builtIn == builtIn {
                        return hit.entry
                    }
                    let loaded = Self.loadFile(url, families: families())
                    let look = loaded?.theme
                    let entry = Entry(id: id, title: look?.name ?? id, builtIn: builtIn, look: look ?? .standard)
                    // Skip caching themes that parsed with issues (e.g. a referenced image not yet written on disk).
                    if let preStamp, let loaded, loaded.issues.isEmpty {
                        parsedEntries[url] = (preStamp, entry)
                    } else {
                        parsedEntries.removeValue(forKey: url)
                    }
                    return entry
                }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        let own = list(files, builtIn: false)
        let shipped = Self.builtInDirectory.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        let entries = list(shipped, builtIn: true).filter { theme in
            !own.contains { $0.id.caseInsensitiveCompare(theme.id) == .orderedSame }
        } + own
        parsedEntries = parsedEntries.filter { seenURLs.contains($0.key) }
        var name = (try? String(contentsOf: activeFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name?.hasSuffix(".json") == true { name = name.map { String($0.dropLast(5)) } }
        if name == "" { name = nil }
        // The file system ignores case; show the name the way the file spells it.
        if let match = entries.first(where: { $0.id.caseInsensitiveCompare(name ?? "") == .orderedSame }) { name = match.id }

        var next = ResolvedTheme.standard
        var problems: [String] = []
        var source: URL?
        if let themeFile = previewThemeFile,
           let loaded = Self.loadFile(themeFile, families: families()) {
            // Explicit read-only theme file for isolated preview runs.
            (next, problems) = loaded
            source = themeFile
        } else if let name {
            // A name, never a path out of the themes folder.
            if name.contains("/") || name.hasPrefix(".") {
                problems = ["active.txt must hold a theme's file name, not a path."]
            } else if let loaded = Self.loadFile(file(for: name), families: families()) {
                (next, problems) = loaded
                source = file(for: name)
            } else {
                problems = ["Theme \"\(name)\" isn't in the themes folder."]
            }
        }
        if available != entries { available = entries }
        if selected != name { selected = name }
        if issues != problems { issues = problems }
        currentDirectory = source?.deletingLastPathComponent()
        // A picture can change under the same name.
        if hasCachedImages || !missingImages.isEmpty {
            clearImageCache()
            imageVersion += 1
        }
        guard next != theme else { return }
        themeRevision &+= 1
        // A changed file crossfades in, unless the theme or the system turned motion off.
        let calm = next.motion.preset == .none || next.motion.durationScale == 0
            || (next.motion.respectReduceMotion && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        withAnimation(calm ? nil : .easeOut(duration: 0.2 * next.motion.durationScale)) { theme = next }
        onChange?()
    }

    // MARK: Theme Studio files

    enum FileError: LocalizedError {
        case unreadable(String)
        var errorDescription: String? {
            switch self { case let .unreadable(name): "\(name) isn't a theme file Burn can read." }
        }
    }

    /// A file name for `title` that no file in the themes folder has yet: lowercase, no spaces.
    nonisolated static func freeName(for title: String, in directory: URL) -> String {
        let slug = title.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        let base = slug.isEmpty ? "theme" : String(slug.prefix(40))
        var name = base
        var n = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name + ".json").path)
            || builtInDirectory.map({ FileManager.default.fileExists(atPath: $0.appendingPathComponent(name + ".json").path) }) == true {
            name = "\(base)-\(n)"
            n += 1
        }
        return name
    }

    func freeName(for title: String) -> String {
        Self.freeName(for: title, in: directory)
    }

    /// Writes a new file and never replaces one: a taken name gets a number.
    private static func create(_ data: Data, title: String, in directory: URL) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        while true {
            let name = freeName(for: title, in: directory)
            do {
                try data.write(to: directory.appendingPathComponent(name + ".json"), options: .withoutOverwriting)
                return name
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
    }

    /// Copies pictures next to a new theme. One already in the folder under that name is left
    /// alone and the theme points at a free name instead.
    private static func copyImages(_ images: [String: URL], into json: inout [String: Any], directory: URL) {
        for (file, source) in images.sorted(by: { $0.key < $1.key }) where isPlainFileName(file) {
            let ext = (file as NSString).pathExtension
            let stem = (file as NSString).deletingPathExtension
            var target = file
            var n = 2
            while FileManager.default.fileExists(atPath: directory.appendingPathComponent(target).path) {
                // The very picture already there: nothing to copy.
                if source.standardizedFileURL == directory.appendingPathComponent(target).standardizedFileURL { break }
                target = ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
                n += 1
            }
            let destination = directory.appendingPathComponent(target)
            if source.standardizedFileURL != destination.standardizedFileURL {
                guard (try? FileManager.default.copyItem(at: source, to: destination)) != nil else { continue }
            }
            if target != file { json = renamingImage(json, from: file, to: target) }
        }
    }

    private static func renamingImage(_ value: [String: Any], from: String, to: String) -> [String: Any] {
        value.mapValues { child in
            if let object = child as? [String: Any] {
                if object["file"] as? String == from {
                    var copy = renamingImage(object, from: from, to: to)
                    copy["file"] = to
                    return copy
                }
                return renamingImage(object, from: from, to: to)
            }
            return child
        }
    }

    /// Writes the draft as a new theme file in `directory`, with the pictures it uses, and
    /// returns its name. Never replaces a file that is already there.
    static func write(_ draft: ThemeDraft, into directory: URL) throws -> String {
        var json = (try? JSONSerialization.jsonObject(with: draft.data) as? [String: Any]) ?? [:]
        // Pictures picked in Studio, else the ones next to the theme it came from.
        var images: [String: URL] = [:]
        for file in Set(imageFiles(in: json)) where isPlainFileName(file) {
            if let picked = draft.images[file] {
                images[file] = picked
            } else if let source = draft.directory?.appendingPathComponent(file),
                      FileManager.default.fileExists(atPath: source.path) {
                images[file] = source
            }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        copyImages(images, into: &json, directory: directory)
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return try create(data, title: draft.name, in: directory)
    }

    /// Saves the draft as a new theme and selects it. Returns its name.
    @discardableResult
    func saveNew(_ draft: ThemeDraft) throws -> String {
        let name = try Self.write(draft, into: directory)
        select(name)
        return name
    }

    /// Saves what Theme Studio holds as a new theme, turns it on and closes Studio.
    func saveStudio() throws {
        guard let studio else { return }
        try saveNew(studio)
        closeStudio()
    }

    /// Writes a theme somewhere outside the themes folder, with the pictures it uses next to it.
    /// A picture already at the destination is left alone.
    func export(_ draft: ThemeDraft, to url: URL) throws {
        try draft.data.write(to: url, options: .atomic)
        let target = url.deletingLastPathComponent()
        let json = (try? JSONSerialization.jsonObject(with: draft.data)) ?? [:]
        for file in Set(Self.imageFiles(in: json)) where Self.isPlainFileName(file) {
            let source = draft.images[file] ?? draft.directory?.appendingPathComponent(file)
            let destination = target.appendingPathComponent(file)
            guard let source, source.standardizedFileURL != destination.standardizedFileURL,
                  !FileManager.default.fileExists(atPath: destination.path) else { continue }
            try? FileManager.default.copyItem(at: source, to: destination)
        }
    }

    /// The theme as Studio would open it, for exporting or duplicating without editing.
    func draft(of id: String?) -> ThemeDraft {
        let source = id.map(file(for:))
        let title = id.flatMap { id in available.first { $0.id == id }?.title } ?? "Default"
        return ThemeDraft(sourceID: id, data: source.flatMap { try? Data(contentsOf: $0) },
                          directory: source?.deletingLastPathComponent(), fallbackName: title)
    }

    /// A copy of a theme under a new name, its own to change.
    @discardableResult
    func duplicate(_ id: String?) throws -> String {
        let draft = draft(of: id)
        draft.rename(draft.name + " copy")
        return try saveNew(draft)
    }

    /// Brings a theme file from anywhere into the themes folder, with the pictures next to it.
    @discardableResult
    func importTheme(from url: URL) throws -> String {
        guard let data = try? Data(contentsOf: url),
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            throw FileError.unreadable(url.lastPathComponent)
        }
        let draft = ThemeDraft(sourceID: nil, data: data, directory: url.deletingLastPathComponent(),
                               fallbackName: url.deletingPathExtension().lastPathComponent)
        return try saveNew(draft)
    }

    /// A name inside the themes folder, never a path out of it.
    nonisolated static func isPlainFileName(_ file: String) -> Bool {
        !file.isEmpty && !file.contains("/") && !file.contains("\\") && !file.contains(":") && !file.hasPrefix(".")
    }

    nonisolated static func imageFiles(in value: Any) -> [String] {
        if let object = value as? [String: Any] {
            let own = (object["image"] as? [String: Any])?["file"] as? String
            return (own.map { [$0] } ?? []) + object.values.flatMap { imageFiles(in: $0) }
        }
        return []
    }

    /// The guide ships in the app, so it always describes the tokens of the version installed.
    private func writeGuide() {
        guard !isIsolated else { return }
        guard let source = Bundle.main.url(forResource: "themes", withExtension: "md"),
              let guide = try? Data(contentsOf: source) else { return }
        let note = "<!-- Burn rewrites this file on every launch. Your themes are the .json files next to it. -->\n\n"
        let data = Data(note.utf8) + guide
        if (try? Data(contentsOf: guideFile)) != data { try? data.write(to: guideFile, options: .atomic) }
    }

    private func stopWatching() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func watch() {
        guard !isIsolated else { return }
        stopWatching()
        let callback: FSEventStreamCallback = { _, _, _, _, _, _ in
            // Scheduled on the main queue below.
            MainActor.assumeIsolated { ThemeStore.shared.reload() }
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, nil, [directory.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.15, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }
}

/// `Burn --check-theme <name or path>`: prints what's wrong with a theme, for agents writing one.
@MainActor
func runCheckTheme(_ argument: String?) -> Int32 {
    guard let argument else {
        print("Usage: Burn --check-theme <theme name or path to .json>")
        return 2
    }
    var url = argument.contains("/") || argument.hasSuffix(".json")
        ? URL(fileURLWithPath: argument)
        : ThemeStore.file(for: argument, in: ThemeStore.defaultDirectory)
    // `midnight.json` is a file here, or else the theme of that name, as in `active.txt`.
    if !argument.contains("/"), argument.hasSuffix(".json"), !FileManager.default.fileExists(atPath: url.path) {
        url = ThemeStore.file(for: String(argument.dropLast(5)), in: ThemeStore.defaultDirectory)
    }
    guard let (theme, issues) = ThemeStore.loadFile(url) else {
        print("Can't read \(url.path)")
        return 2
    }
    if issues.isEmpty {
        print("OK: \"\(theme.name)\" has no problems.")
        return 0
    }
    print("\"\(theme.name)\" has \(issues.count) problem\(issues.count == 1 ? "" : "s"):")
    for issue in issues { print("- \(issue)") }
    return 1
}
