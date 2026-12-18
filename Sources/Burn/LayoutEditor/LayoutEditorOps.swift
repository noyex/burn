import Foundation

/// Document edits the editor needs on top of `LayoutEngine`. Pure functions, so they are tested
/// without any UI and keep every invariant the engine guarantees (via `normalize`).
enum LayoutEditorOps {
    /// Turns a display name into an id fragment: "My Work!" becomes "my-work".
    static func slug(_ name: String) -> String {
        let lowered = name.lowercased()
        var out = ""
        var lastDash = false
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                out.unicodeScalars.append(scalar)
                lastDash = false
            } else if !lastDash, !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "item" : String(out.prefix(32))
    }

    /// A name not used by any of `existing`: "Screen", "Screen 2", "Screen 3" and so on.
    static func uniqueName(_ base: String, existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    static func newWidgetId(for kind: LayoutWidgetKind, in document: LayoutDocument) -> String {
        LayoutEngine.nextStableId(base: "w-\(slug(kind.rawValue))", existingIds: LayoutEngine.allWidgetIds(in: document))
    }

    // MARK: Widgets

    /// Adds a library entry to a grid screen in the first free slot and returns the new widget's id.
    static func addItem(
        _ item: LayoutCatalogItem,
        to document: LayoutDocument,
        profileId: String,
        screenId: String,
        at position: (x: Int, y: Int)? = nil
    ) throws -> (document: LayoutDocument, widgetId: String) {
        let id = newWidgetId(for: item.kind, in: document)
        var widget = item.makeWidget(id: id)
        if let position {
            widget.frame.x = position.x
            widget.frame.y = position.y
        }
        let next = try LayoutEngine.addWidget(to: document, profileId: profileId, screenId: screenId,
                                              widget: widget, autoPlace: position == nil)
        return (next, id)
    }

    /// Ids of the hidden widgets on a screen, in the order they were added.
    static func hiddenWidgets(on screen: LayoutScreen) -> [LayoutWidget] {
        screen.widgets.filter(\.hidden)
    }

    // MARK: Screens

    /// A new, empty grid screen with a unique id and name.
    static func makeScreen(named name: String?, in profile: LayoutProfile, icon: String? = "square.grid.2x2") -> LayoutScreen {
        let base = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Screen"
        let title = name == nil ? uniqueName(base, existing: profile.screens.map(\.name)) : base
        let id = LayoutEngine.nextStableId(base: "screen-\(slug(title))", existingIds: LayoutEngine.allScreenIds(in: profile))
        return LayoutScreen(id: id, name: title, kind: .grid, icon: icon,
                            grid: LayoutGridConfig(columns: LayoutSchema.gridColumns, packing: .vertical, rowUnit: .standard))
    }

    /// Moves a screen `offset` places within its profile, clamped at both ends.
    static func moveScreen(in document: LayoutDocument, profileId: String, screenId: String, by offset: Int) throws -> LayoutDocument {
        guard let profile = document.profiles.first(where: { $0.id == profileId }) else {
            throw LayoutError.profileNotFound(profileId)
        }
        var ids = profile.screens.map(\.id)
        guard let from = ids.firstIndex(of: screenId) else { throw LayoutError.screenNotFound(screenId) }
        let to = min(max(from + offset, 0), ids.count - 1)
        guard to != from else { return document }
        ids.remove(at: from)
        ids.insert(screenId, at: to)
        return try LayoutEngine.reorderScreens(in: document, profileId: profileId, screenIds: ids)
    }

    static func setScreenIcon(in document: LayoutDocument, profileId: String, screenId: String, icon: String?) throws -> LayoutDocument {
        try mutateScreen(document, profileId: profileId, screenId: screenId) { $0.icon = icon?.nilIfEmpty }
    }

    // MARK: Profiles

    enum ProfileTemplate: String, CaseIterable, Identifiable, Sendable {
        /// One empty screen plus the Shelf.
        case blank
        /// Copy of the profile being edited.
        case duplicate
        /// Burn's built-in screens.
        case standard

        var id: String { rawValue }
        var title: String {
            switch self {
            case .blank: "Empty"
            case .duplicate: "Copy of this one"
            case .standard: "Burn's default"
            }
        }
    }

    /// Adds a profile and makes it active. Every new profile keeps a Shelf screen, so screenshots
    /// stay one click away whichever profile is in use.
    static func addProfile(
        to document: LayoutDocument,
        name: String?,
        template: ProfileTemplate,
        basedOn profileId: String,
        standard: LayoutDocument = LegacyLayoutConverter.defaultDocument(platform: .macos)
    ) throws -> (document: LayoutDocument, profileId: String) {
        let title = (name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)
            ?? uniqueName("Profile", existing: document.profiles.map(\.name))
        let id = LayoutEngine.nextStableId(base: "profile-\(slug(title))", existingIds: LayoutEngine.allProfileIds(in: document))

        switch template {
        case .duplicate:
            let result = try LayoutEngine.duplicateProfile(in: document, profileId: profileId, newName: title,
                                                           newProfileId: id, activate: true)
            return (result.document, result.profileId)
        case .blank:
            var shelf = standard.profiles.first?.screens.first(where: { $0.kind == .shelf })
                ?? LayoutScreen(id: "screen-shelf", name: "Shelf", kind: .shelf, builtInRole: .shelf,
                                icon: "photo.stack", shelf: .standard)
            shelf.id = "screen-shelf"
            let home = LayoutScreen(id: "screen-home", name: "Home", kind: .grid, icon: "square.grid.2x2")
            let profile = LayoutProfile(id: id, name: title, activeScreenId: home.id, screens: [home, shelf])
            return (try LayoutEngine.addProfile(to: document, profile: profile, activate: true), id)
        case .standard:
            guard var profile = standard.profiles.first else { throw LayoutError.emptyProfiles }
            var used = LayoutEngine.allWidgetIds(in: document)
            profile.id = id
            profile.name = title
            profile.screens = profile.screens.map { screen in
                var screen = screen
                var remap: [String: String] = [:]
                screen.widgets = screen.widgets.map { widget in
                    var widget = widget
                    let newId = LayoutEngine.nextStableId(base: widget.id, existingIds: used)
                    used.insert(newId)
                    remap[widget.id] = newId
                    widget.id = newId
                    return widget
                }
                screen.groups = screen.groups.map { group in
                    var group = group
                    group.widgetIds = group.widgetIds.compactMap { remap[$0] }
                    return group
                }
                return screen
            }
            return (try LayoutEngine.addProfile(to: document, profile: profile, activate: true), id)
        }
    }

    static func moveProfile(in document: LayoutDocument, profileId: String, by offset: Int) throws -> LayoutDocument {
        guard let from = document.profiles.firstIndex(where: { $0.id == profileId }) else {
            throw LayoutError.profileNotFound(profileId)
        }
        let to = min(max(from + offset, 0), document.profiles.count - 1)
        guard to != from else { return document }
        var next = document
        let profile = next.profiles.remove(at: from)
        next.profiles.insert(profile, at: to)
        return next
    }

    // MARK: Helpers

    private static func mutateScreen(
        _ document: LayoutDocument,
        profileId: String,
        screenId: String,
        _ body: (inout LayoutScreen) -> Void
    ) throws -> LayoutDocument {
        guard let p = document.profiles.firstIndex(where: { $0.id == profileId }) else {
            throw LayoutError.profileNotFound(profileId)
        }
        guard let s = document.profiles[p].screens.firstIndex(where: { $0.id == screenId }) else {
            throw LayoutError.screenNotFound(screenId)
        }
        var next = document
        body(&next.profiles[p].screens[s])
        return next
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
