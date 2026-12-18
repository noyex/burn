import AppKit
import Darwin
import Foundation
import Observation
import UniformTypeIdentifiers

// MARK: - Safe Bounded Native File I/O

/// Safe, size-bounded local file I/O for portable `.burn` files on macOS.
/// Never follows remote URLs, rejects non-regular files (directories, FIFOs, devices),
/// bounds reads before loading into memory, and never overwrites newer-version `.burn` files.
enum BurnNativeFileIO {
    static var burnContentType: UTType {
        UTType(BurnFileFormat.uniformTypeIdentifier)
            ?? UTType(filenameExtension: BurnFileFormat.fileExtension)
            ?? .json
    }

    static func isBurnFileURL(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == BurnFileFormat.fileExtension
    }

    /// Reads at most `maxBytes` from a local regular file, checking metadata first and then capping
    /// the handle read to `maxBytes + 1` so a growing file or special node can never exhaust RAM.
    static func readBoundedData(at url: URL, maxBytes: Int = BurnFileFormat.maxBytes) throws -> Data {
        guard url.isFileURL else {
            throw BurnFileError(.invalidEnvelope, path: "", message: "Only local files can be opened.")
        }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW) } ?? -1
        }
        guard descriptor >= 0 else {
            throw BurnFileError(.invalidEnvelope, path: "", message: "Could not open the selected file.")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else {
            throw BurnFileError(.invalidEnvelope, path: "", message: "Selected item is not a regular file.")
        }
        if attributes.st_size > maxBytes {
            throw BurnFileError(.tooLarge, path: "", message: "File is larger than \(maxBytes) bytes.")
        }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else {
            throw BurnFileError(.tooLarge, path: "", message: "File is larger than \(maxBytes) bytes.")
        }
        return data
    }

    /// Inspects an untrusted local `.burn` file purely without mutating any app state or disk files.
    static func inspectFile(at url: URL) throws -> BurnDecodedImport {
        guard isBurnFileURL(url) else {
            throw BurnFileError(.invalidEnvelope, path: "", message: "Choose a local .burn file.")
        }
        let data = try readBoundedData(at: url, maxBytes: BurnFileFormat.maxBytes)
        return try BurnPortableCodec.inspect(data)
    }

    /// Writes an exported `.burn` file atomically, protecting existing files by default and always
    /// refusing to overwrite any `.burn` file written by a newer Burn format version.
    @discardableResult
    static func writeExport(_ result: BurnExportResult, to url: URL, allowOverwrite: Bool = false) throws -> URL {
        guard url.isFileURL else {
            throw BurnFileError(.invalidEnvelope, path: "", message: "Export target must be a local file.")
        }
        let target: URL = url.pathExtension.lowercased() == BurnFileFormat.fileExtension
            ? url
            : url.appendingPathExtension(BurnFileFormat.fileExtension)
        return try BurnPortableFileStore.writeExport(result, to: target, allowOverwrite: allowOverwrite)
    }

    /// Safe filename stem for NSSavePanel default name.
    static func suggestedFileName(from name: String, fallback: String) -> String {
        let slug = name.lowercased()
            .map { ($0.isASCII && ($0.isLetter || $0.isNumber)) ? String($0) : "-" }
            .joined()
            .split(separator: "-")
            .joined(separator: "-")
        let stem = slug.isEmpty ? fallback : String(slug.prefix(48))
        return "\(stem).\(BurnFileFormat.fileExtension)"
    }
}

// MARK: - Human-Readable Omissions & Sanitizer Summaries

/// Summarizes sanitizer diagnostics for export confirmation and import preview UIs.
enum BurnIssueSummary {
    enum Context {
        case export
        case `import`
    }

    static func summarize(_ issues: [BurnFileIssue], context: Context) -> [String] {
        guard !issues.isEmpty else { return [] }
        var counts: [BurnFileIssue.Code: Int] = [:]
        for issue in issues {
            counts[issue.code, default: 0] += 1
        }

        var lines: [String] = []
        if let n = counts[.droppedImage] {
            let noun = n == 1 ? "Local background image was" : "\(n) local background images were"
            lines.append("\(noun) omitted (.burn files do not bundle image files).")
        }
        if let n = counts[.droppedOption] {
            let noun = n == 1 ? "An external link or unsupported widget option was" : "\(n) external links or unsupported widget options were"
            lines.append("\(noun) omitted for safety and portability.")
        }
        if let n = counts[.anonymizedAccount] {
            let noun = n == 1 ? "1 account or group reference was" : "\(n) account or group references were"
            lines.append("\(noun) replaced with anonymous placeholders.")
        }
        if let n = counts[.droppedTitle] {
            let noun = n == 1 ? "1 personal account title was" : "\(n) personal account titles were"
            lines.append("\(noun) stripped.")
        }
        if counts[.deviceSettings] != nil {
            switch context {
            case .export:
                lines.append("Device Shelf settings (capture and retention) were omitted.")
            case .import:
                lines.append("Your local Shelf capture and retention settings will be kept.")
            }
        }
        if let n = counts[.droppedKey] {
            let noun = n == 1 ? "1 unrecognized or personal key was" : "\(n) unrecognized or personal keys were"
            lines.append("\(noun) skipped.")
        }
        let adjustmentCodes: [BurnFileIssue.Code] = [.invalidValue, .clamped, .replacedName, .renamedId, .unusedAccount]
        let adjustments = adjustmentCodes.reduce(0) { total, code in total + counts[code, default: 0] }
        if adjustments > 0 {
            let noun = adjustments == 1 ? "1 value was" : "\(adjustments) values were"
            lines.append("\(noun) sanitized to fit portable limits.")
        }
        return lines
    }
}

// MARK: - Native Open / Save Panels

/// Open and save dialogs for `.burn` files, raised over Burn's floating menu-level panel.
@MainActor
enum BurnFileDialogs {
    static func chooseBurnFile() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [BurnNativeFileIO.burnContentType]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a portable .burn file to preview before importing"
        return run(panel) ? panel.url : nil
    }

    static func chooseExportDestination(suggestedFileName: String, message: String) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [BurnNativeFileIO.burnContentType]
        panel.nameFieldStringValue = suggestedFileName
        panel.canCreateDirectories = true
        panel.message = message
        return run(panel) ? panel.url : nil
    }

    private static func run(_ panel: NSSavePanel) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        panel.level = .popUpMenu + 1
        return panel.runModal() == .OK
    }
}

// MARK: - Local Account Inventory & Theme Helpers

/// Local account or account group option presented in the explicit import remapping UI.
struct BurnLocalAccountChoice: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let kind: BurnAccountSlot.Kind
    let provider: String?
    let title: String
    let subtitle: String?

    var asLocalAccount: BurnLocalAccount {
        BurnLocalAccount(id: id, kind: kind, provider: provider)
    }
}

/// Target tile coordinates for `tileStyle` imports.
struct BurnTileTarget: Equatable, Hashable, Sendable {
    var profileId: String
    var screenId: String
    var widgetId: String
}

/// Optional callbacks passed into the layout editor for `.burn` export and import actions.
@MainActor
struct BurnLayoutEditorActions {
    var exportLayout: () -> Void
    var exportProfile: (LayoutProfile, Bool) -> Void
    var exportTileStyle: (LayoutWidget) -> Void
    var importBurnFile: (BurnTileTarget?) -> Void
}

// MARK: - Coordinator

/// Manages portable `.burn` export, OS double-click intake, pure preview, explicit account/group
/// remapping, and non-destructive apply without stale autosave races.
@MainActor
@Observable
final class BurnFileCoordinator {
    struct PendingImport: Equatable {
        let id = UUID()
        let sourceFileName: String
        let decoded: BurnDecodedImport
        var accountMapping: BurnAccountMapping = .empty
        var activateImported: Bool = true
        var targetTile: BurnTileTarget?
        var applyError: String?
    }

    struct ImportFailure: Equatable {
        let id = UUID()
        let sourceFileName: String
        let message: String
    }

    struct OutcomeNotice: Equatable {
        let id = UUID()
        let title: String
        let omissions: [String]
    }

    private(set) var pendingImport: PendingImport?
    private(set) var importFailure: ImportFailure?
    private(set) var queuedURLs: [URL] = []
    private(set) var lastNotice: OutcomeNotice?
    private(set) var lastError: String?

    /// Invoked when an OS double-click or file open requests the panel to display the import preview.
    @ObservationIgnored var onRequestPresentation: (() -> Void)?

    var hasActivePresentation: Bool { pendingImport != nil || importFailure != nil }

    // MARK: Intake & Preview (Pure, Never Mutates Local State)

    /// Handles URLs delivered by macOS Finder double-click (`application(_:open:)`).
    /// Only inspects local `.burn` files; queues additional files when a preview is active so
    /// in-progress account mappings are never overwritten, and never applies without user confirmation.
    func receiveOpenedURLs(_ urls: [URL]) {
        let burnURLs = urls.filter(BurnNativeFileIO.isBurnFileURL)
        guard !burnURLs.isEmpty else { return }
        queuedURLs.append(contentsOf: burnURLs)
        if hasActivePresentation {
            onRequestPresentation?()
        } else {
            advanceQueueIfNeeded()
        }
    }

    private func advanceQueueIfNeeded() {
        guard !hasActivePresentation, !queuedURLs.isEmpty else { return }
        let nextURL = queuedURLs.removeFirst()
        openFile(at: nextURL)
    }

    /// Inspects a local `.burn` file purely and stages a preview sheet.
    /// Does not modify layouts, themes, settings, or disk files.
    func openFile(at url: URL, targetTile: BurnTileTarget? = nil) {
        let fileName = url.lastPathComponent
        lastError = nil
        do {
            let decoded = try BurnNativeFileIO.inspectFile(at: url)
            importFailure = nil
            pendingImport = PendingImport(
                sourceFileName: fileName,
                decoded: decoded,
                accountMapping: .empty,
                activateImported: true,
                targetTile: targetTile,
                applyError: nil
            )
            onRequestPresentation?()
        } catch {
            pendingImport = nil
            importFailure = ImportFailure(
                sourceFileName: fileName,
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
            onRequestPresentation?()
        }
    }

    /// Stages an import preview directly from raw `.burn` bytes (used by tests and isolated previews).
    func openData(_ data: Data, fileName: String, targetTile: BurnTileTarget? = nil) {
        lastError = nil
        do {
            let decoded = try BurnPortableCodec.inspect(data)
            importFailure = nil
            pendingImport = PendingImport(
                sourceFileName: fileName,
                decoded: decoded,
                accountMapping: .empty,
                activateImported: true,
                targetTile: targetTile,
                applyError: nil
            )
            onRequestPresentation?()
        } catch {
            pendingImport = nil
            importFailure = ImportFailure(
                sourceFileName: fileName,
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
            onRequestPresentation?()
        }
    }

    /// Dismisses the preview or error without changing any local state or files, then advances to
    /// the next queued incoming `.burn` file if any.
    func cancelImport() {
        pendingImport = nil
        importFailure = nil
        advanceQueueIfNeeded()
    }

    func clearNotice() {
        lastNotice = nil
        lastError = nil
    }

    // MARK: Remapping & Options

    func setAccountMapping(slot: BurnAccountSlot, localId: String?) {
        guard var pending = pendingImport else { return }
        switch slot.kind {
        case .account:
            if let localId, !localId.isEmpty {
                pending.accountMapping.accounts[slot.id] = localId
            } else {
                pending.accountMapping.accounts.removeValue(forKey: slot.id)
            }
        case .accountGroup:
            if let localId, !localId.isEmpty {
                pending.accountMapping.accountGroups[slot.id] = localId
            } else {
                pending.accountMapping.accountGroups.removeValue(forKey: slot.id)
            }
        }
        pending.applyError = nil
        pendingImport = pending
    }

    func setActivateImported(_ activate: Bool) {
        guard var pending = pendingImport else { return }
        pending.activateImported = activate
        pendingImport = pending
    }

    func setTargetTile(_ target: BurnTileTarget?) {
        guard var pending = pendingImport else { return }
        pending.targetTile = target
        pending.applyError = nil
        pendingImport = pending
    }

    // MARK: Validation

    /// Returns `(accountId, groupId)` placeholder pairs for every group-member widget in a decoded import.
    static func memberGroupRequirements(in decoded: BurnDecodedImport) -> [(accountId: String, groupId: String)] {
        let profiles: [BurnJSON]
        if let layoutProfiles = decoded.document.layout?.objectValue?["profiles"]?.arrayValue {
            profiles = layoutProfiles
        } else if let profile = decoded.document.profile {
            profiles = [profile]
        } else {
            return []
        }

        var pairs: [(accountId: String, groupId: String)] = []
        var seen = Set<String>()
        for profile in profiles {
            for screen in profile.objectValue?["screens"]?.arrayValue ?? [] {
                for widget in screen.objectValue?["widgets"]?.arrayValue ?? [] {
                    guard let source = widget.objectValue?["source"]?.objectValue,
                          source["domain"]?.stringValue == LayoutSourceDomain.account.rawValue,
                          let accountId = source["targetId"]?.stringValue, !accountId.isEmpty,
                          let groupId = source["qualifier"]?.stringValue, !groupId.isEmpty else {
                        continue
                    }
                    let key = "\(accountId)\u{0}\(groupId)"
                    if seen.insert(key).inserted {
                        pairs.append((accountId: accountId, groupId: groupId))
                    }
                }
            }
        }
        return pairs
    }

    /// Returns a validation error when any mapped member account does not belong to its mapped local group.
    static func memberGroupMappingError(
        for pending: PendingImport,
        in model: AppModel
    ) -> String? {
        let requirements = memberGroupRequirements(in: pending.decoded)
        guard !requirements.isEmpty else { return nil }
        let groupsById = Dictionary(
            uniqueKeysWithValues: model.settings.accountSettings.groups.map { ($0.id, $0) }
        )
        for req in requirements {
            guard let localAccountId = pending.accountMapping.localId(for: BurnAccountSlot(kind: .account, id: req.accountId)),
                  let localGroupId = pending.accountMapping.localId(for: BurnAccountSlot(kind: .accountGroup, id: req.groupId)) else {
                continue
            }
            guard let group = groupsById[localGroupId],
                  group.accountIDs.contains(localAccountId) else {
                let groupName = groupsById[localGroupId]?.name ?? localGroupId
                return "Selected account for \(req.accountId) must belong to group \"\(groupName)\" (\(req.groupId))."
            }
        }
        return nil
    }

    func canApplyPendingImport(in model: AppModel) -> Bool {
        guard let pending = pendingImport else { return false }
        let choices = Self.localAccountChoices(from: model)
        let localSlots = Set(choices.map { BurnAccountSlot(kind: $0.kind, id: $0.id) })
        for descriptor in pending.decoded.preview.requiredAccountMappings {
            guard let localId = pending.accountMapping.localId(for: descriptor.slot),
                  localSlots.contains(BurnAccountSlot(kind: descriptor.kind, id: localId)) else {
                return false
            }
        }
        if Self.memberGroupMappingError(for: pending, in: model) != nil {
            return false
        }
        if pending.decoded.document.kind == .tileStyle {
            guard let target = pending.targetTile else { return false }
            let doc = Self.currentDocument(from: model)
            return doc.profiles.contains { profile in
                profile.id == target.profileId && profile.screens.contains { screen in
                    screen.id == target.screenId && screen.widgets.contains { $0.id == target.widgetId }
                }
            }
        }
        return true
    }

    // MARK: Apply (Explicit Confirmation Only)

    /// Materializes and applies the confirmed preview without overwriting existing themes or racing
    /// with pending layout autosaves.
    @discardableResult
    func applyPendingImport(
        into model: AppModel,
        themeStore: ThemeStore = .shared,
        themesDirectory: URL? = nil
    ) -> Bool {
        guard var pending = pendingImport else { return false }
        let themesDirectory = themesDirectory ?? themeStore.directory
        let installedThemeIds = Self.installedThemeIds(themeStore: themeStore, themesDirectory: themesDirectory)
        let localChoices = Self.localAccountChoices(from: model)
        let localAccounts = localChoices.map(\.asLocalAccount)
        let localShelf = model.activeShelfSemantics ?? ShelfSemantics(
            retentionDays: model.shelfRetentionDays,
            captureEnabled: model.settings.shelfCaptureEnabled
        )

        do {
            switch pending.decoded.document.kind {
            case .theme:
                let plan = try BurnPortableImporter.materializeTheme(
                    pending.decoded,
                    existingThemeIds: installedThemeIds
                )
                let savedURL = try BurnPortableFileStore.saveThemeSafely(plan, in: themesDirectory)
                let savedId = savedURL.deletingPathExtension().lastPathComponent
                if themesDirectory.standardizedFileURL == themeStore.directory.standardizedFileURL {
                    themeStore.reload()
                    if pending.activateImported {
                        themeStore.select(savedId)
                    }
                }
                lastNotice = OutcomeNotice(
                    title: "Imported theme \"\(pending.decoded.document.name)\" as \(savedId).json",
                    omissions: BurnIssueSummary.summarize(pending.decoded.preview.issues, context: .import)
                )

            case .layout:
                if let membershipError = Self.memberGroupMappingError(for: pending, in: model) {
                    throw BurnFileError(.unknownLocalAccount, path: "accounts", message: membershipError)
                }
                let baseDoc = Self.currentDocument(from: model)
                let plan = try BurnPortableImporter.materializeLayout(
                    pending.decoded,
                    into: baseDoc,
                    strategy: .appendProfiles,
                    accountMapping: pending.accountMapping,
                    availableLocalAccounts: localAccounts,
                    localShelfPolicy: localShelf
                )
                var nextDoc = plan.document
                if pending.activateImported,
                   let firstAdded = plan.importedProfileIds.first {
                    nextDoc.activeProfileId = firstAdded
                }
                try model.applyImportedLayout(nextDoc, localShelfPolicy: localShelf)
                let profileCount = plan.importedProfileIds.count
                lastNotice = OutcomeNotice(
                    title: "Added \(profileCount) \(profileCount == 1 ? "profile" : "profiles") from \"\(pending.decoded.document.name)\"",
                    omissions: BurnIssueSummary.summarize(pending.decoded.preview.issues, context: .import)
                )

            case .profile:
                if let membershipError = Self.memberGroupMappingError(for: pending, in: model) {
                    throw BurnFileError(.unknownLocalAccount, path: "accounts", message: membershipError)
                }
                let baseDoc = Self.currentDocument(from: model)
                let plan = try BurnPortableImporter.materializeProfile(
                    pending.decoded,
                    into: baseDoc,
                    existingThemeIds: installedThemeIds,
                    accountMapping: pending.accountMapping,
                    availableLocalAccounts: localAccounts,
                    localShelfPolicy: localShelf,
                    activate: pending.activateImported
                )
                var nextDocument = plan.document
                var savedThemeURL: URL?
                if let themePlan = plan.embeddedTheme {
                    let savedURL = try BurnPortableFileStore.saveThemeSafely(themePlan, in: themesDirectory)
                    savedThemeURL = savedURL
                    Self.linkTheme(savedURL, to: plan.importedProfileId, in: &nextDocument)
                }
                do {
                    try model.applyImportedLayout(
                        nextDocument,
                        localShelfPolicy: localShelf
                    )
                } catch {
                    if let savedThemeURL { try? FileManager.default.removeItem(at: savedThemeURL) }
                    throw error
                }
                if savedThemeURL != nil, themesDirectory.standardizedFileURL == themeStore.directory.standardizedFileURL {
                    themeStore.reload()
                }
                let suffix = savedThemeURL.map { " and theme \($0.lastPathComponent)" } ?? ""
                lastNotice = OutcomeNotice(
                    title: "Imported profile \"\(pending.decoded.document.name)\"\(suffix)",
                    omissions: BurnIssueSummary.summarize(pending.decoded.preview.issues, context: .import)
                )

            case .tileStyle:
                guard let target = pending.targetTile else {
                    throw BurnFileError(.invalidPayload, path: "tileStyle", message: "Choose a tile to style before importing.")
                }
                let baseDoc = Self.currentDocument(from: model)
                let plan = try BurnPortableImporter.materializeTileStyle(
                    pending.decoded,
                    targetProfileId: target.profileId,
                    targetScreenId: target.screenId,
                    targetWidgetId: target.widgetId,
                    into: baseDoc
                )
                var nextDocument = plan.document
                var savedThemeURL: URL?
                if let overrideLayer = plan.widgetInstanceOverride {
                    let baseThemeId = baseDoc.profiles.first { $0.id == target.profileId }?.themeRef?.themeId
                        ?? themeStore.selected
                    let baseData = Self.readThemeData(id: baseThemeId, themeStore: themeStore)
                    let themePlan = try Self.makeMergedTileStyleThemePlan(
                        baseThemeData: baseData,
                        baseTitle: themeStore.available.first { $0.id == baseThemeId }?.title ?? themeStore.selectedTitle,
                        widgetId: plan.targetWidgetId,
                        layer: overrideLayer,
                        existingThemeIds: installedThemeIds
                    )
                    let savedURL = try BurnPortableFileStore.saveThemeSafely(themePlan, in: themesDirectory)
                    savedThemeURL = savedURL
                    Self.linkTheme(savedURL, to: target.profileId, in: &nextDocument)
                }
                do {
                    try model.applyImportedLayout(nextDocument)
                } catch {
                    if let savedThemeURL { try? FileManager.default.removeItem(at: savedThemeURL) }
                    throw error
                }
                if savedThemeURL != nil, themesDirectory.standardizedFileURL == themeStore.directory.standardizedFileURL {
                    themeStore.reload()
                }
                let suffix = savedThemeURL.map { " (saved theme copy \($0.lastPathComponent))" } ?? ""
                lastNotice = OutcomeNotice(
                    title: "Applied tile style \"\(pending.decoded.document.name)\"\(suffix)",
                    omissions: BurnIssueSummary.summarize(pending.decoded.preview.issues, context: .import)
                )
            }
            pendingImport = nil
            importFailure = nil
            advanceQueueIfNeeded()
            return true
        } catch {
            pending.applyError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            pendingImport = pending
            return false
        }
    }

    private static func linkTheme(_ url: URL, to profileId: String, in document: inout LayoutDocument) {
        guard let index = document.profiles.firstIndex(where: { $0.id == profileId }) else { return }
        var reference = document.profiles[index].themeRef ?? LayoutThemeReference()
        reference.themeId = url.deletingPathExtension().lastPathComponent
        document.profiles[index].themeRef = reference
    }

    // MARK: Export Preparation (Pure)

    static func prepareThemeExport(
        themeId: String?,
        rawData: Data? = nil,
        name: String? = nil,
        themeStore: ThemeStore = .shared
    ) throws -> BurnExportResult {
        let data: Data
        if let rawData {
            data = rawData
        } else if let themeId {
            let url = themeStore.file(for: themeId)
            data = try BurnNativeFileIO.readBoundedData(at: url)
        } else {
            throw BurnFileError(
                .emptyPayload,
                path: "theme",
                message: "The built-in Default look has no overrides to export. Pick or customize a theme first."
            )
        }
        let fallbackName = name ?? themeId.flatMap { id in themeStore.available.first { $0.id == id }?.title }
        return try BurnPortableCodec.exportTheme(data, name: fallbackName)
    }

    static func prepareLayoutExport(from model: AppModel, name: String? = nil) throws -> BurnExportResult {
        let document = currentDocument(from: model)
        let providers = localAccountProviders(from: model)
        return try BurnPortableCodec.exportLayout(document, name: name ?? "Burn Layout", localAccountProviders: providers)
    }

    static func prepareProfileExport(
        _ profile: LayoutProfile,
        includeTheme: Bool,
        themeId: String? = nil,
        from model: AppModel,
        themeStore: ThemeStore = .shared
    ) throws -> BurnExportResult {
        let providers = localAccountProviders(from: model)
        var themeData: Data?
        if includeTheme {
            let resolvedThemeId = themeId ?? profile.themeRef?.themeId ?? themeStore.selected
            if let resolvedThemeId, !resolvedThemeId.isEmpty, resolvedThemeId != "default" {
                let candidate = readThemeData(id: resolvedThemeId, themeStore: themeStore)
                if let candidate, hasExportableThemeContent(candidate) {
                    themeData = candidate
                }
            }
        }
        return try BurnPortableCodec.exportProfile(
            profile,
            themeData: themeData,
            name: profile.name,
            localAccountProviders: providers
        )
    }

    static func prepareTileStyleExport(
        widget: LayoutWidget,
        themeId: String? = nil,
        themeData: Data? = nil,
        themeStore: ThemeStore = .shared
    ) throws -> BurnExportResult {
        let rawTheme = themeData ?? readThemeData(id: themeId ?? themeStore.selected, themeStore: themeStore)
        let layer = extractWidgetInstanceLayer(from: rawTheme, widgetId: widget.id)
        let surfaceToken = widget.themeRef?.surfaceToken ?? widget.style.rawValue
        let appearance = widget.themeRef?.appearance
        return try BurnPortableCodec.exportTileStyle(
            surfaceToken: surfaceToken,
            appearance: appearance,
            layerJSON: layer,
            name: widget.source.domain == .account || widget.source.domain == .accountGroup
                ? "Tile Style" : widget.title ?? "Tile Style"
        )
    }

    // MARK: Interactive Export / Import Actions

    func promptAndImport(targetTile: BurnTileTarget? = nil) {
        guard let url = BurnFileDialogs.chooseBurnFile() else { return }
        openFile(at: url, targetTile: targetTile)
    }

    @discardableResult
    func exportThemeInteractive(themeId: String?, rawData: Data? = nil, name: String? = nil, themeStore: ThemeStore = .shared) -> Bool {
        runExport(fallbackStem: themeId ?? "burn-theme", message: "Export a portable .burn theme file") {
            try Self.prepareThemeExport(themeId: themeId, rawData: rawData, name: name, themeStore: themeStore)
        }
    }

    @discardableResult
    func exportLayoutInteractive(from model: AppModel) -> Bool {
        runExport(fallbackStem: "burn-layout", message: "Export all profiles as a portable .burn layout") {
            try Self.prepareLayoutExport(from: model)
        }
    }

    @discardableResult
    func exportProfileInteractive(
        _ profile: LayoutProfile,
        includeTheme: Bool,
        themeId: String? = nil,
        from model: AppModel,
        themeStore: ThemeStore = .shared
    ) -> Bool {
        runExport(fallbackStem: profile.name, message: "Export profile as a portable .burn file") {
            try Self.prepareProfileExport(profile, includeTheme: includeTheme, themeId: themeId, from: model, themeStore: themeStore)
        }
    }

    @discardableResult
    func exportTileStyleInteractive(widget: LayoutWidget, themeId: String? = nil, themeStore: ThemeStore = .shared) -> Bool {
        runExport(fallbackStem: "tile-style", message: "Export tile styling as a portable .burn file") {
            try Self.prepareTileStyleExport(widget: widget, themeId: themeId, themeStore: themeStore)
        }
    }

    private func runExport(
        fallbackStem: String,
        message: String,
        build: () throws -> BurnExportResult
    ) -> Bool {
        lastError = nil
        do {
            let result = try build()
            let fileName = BurnNativeFileIO.suggestedFileName(from: result.document.name, fallback: fallbackStem)
            let omissions = BurnIssueSummary.summarize(result.issues, context: .export)
            let explanation = ([message] + omissions).joined(separator: "\n")
            guard let destination = BurnFileDialogs.chooseExportDestination(suggestedFileName: fileName, message: explanation) else {
                return false
            }
            let writtenURL = try BurnNativeFileIO.writeExport(result, to: destination)
            lastNotice = OutcomeNotice(
                title: "Exported \(writtenURL.lastPathComponent)",
                omissions: omissions
            )
            return true
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return false
        }
    }

    // MARK: Inventory & Theme Internals

    static func currentDocument(from model: AppModel) -> LayoutDocument {
        model.portableLayoutDocument
    }

    static func localAccountProviders(from model: AppModel) -> [String: String] {
        var result: [String: String] = [:]
        for (id, snapshot) in model.accounts.snapshots {
            result[id] = snapshot.account.provider.rawValue
        }
        let accountSettings = model.settings.accountSettings
        for id in accountSettings.preferences.keys where result[id] == nil {
            if let prefix = id.split(separator: "/").first.map(String.init),
               BurnFileFormat.knownProviders.contains(prefix) {
                result[id] = prefix
            }
        }
        for group in accountSettings.groups {
            for id in group.accountIDs where result[id] == nil {
                if let prefix = id.split(separator: "/").first.map(String.init),
                   BurnFileFormat.knownProviders.contains(prefix) {
                    result[id] = prefix
                }
            }
        }
        return result
    }

    static func localAccountChoices(from model: AppModel) -> [BurnLocalAccountChoice] {
        var choices: [BurnLocalAccountChoice] = []
        let prefs = model.settings.accountSettings
        var seenAccountIds = Set<String>()

        let snapshotEntries = model.accounts.snapshots.values.sorted { lhs, rhs in
            if lhs.account.provider.rawValue != rhs.account.provider.rawValue {
                return lhs.account.provider.rawValue < rhs.account.provider.rawValue
            }
            return lhs.account.id < rhs.account.id
        }
        for snapshot in snapshotEntries {
            let id = snapshot.account.id
            seenAccountIds.insert(id)
            let customLabel = prefs.preferences[id]?.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawLabel = (customLabel?.isEmpty == false ? customLabel : nil)
                ?? snapshot.account.label
                ?? snapshot.account.provider.name
            let subtitle = snapshot.account.provider.name
            choices.append(BurnLocalAccountChoice(
                id: id,
                kind: .account,
                provider: snapshot.account.provider.rawValue,
                title: rawLabel,
                subtitle: subtitle
            ))
        }

        let rememberedIds = Set(prefs.preferences.keys)
            .union(prefs.groups.flatMap(\.accountIDs))
            .subtracting(seenAccountIds)
            .sorted()
        for id in rememberedIds {
            let provider = id.split(separator: "/").first.map(String.init)
            let validProvider = provider.flatMap { BurnFileFormat.knownProviders.contains($0) ? $0 : nil }
            let label = prefs.preferences[id]?.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (label?.isEmpty == false ? label : nil) ?? validProvider?.capitalized ?? id
            choices.append(BurnLocalAccountChoice(
                id: id,
                kind: .account,
                provider: validProvider,
                title: title,
                subtitle: validProvider?.capitalized
            ))
        }

        for group in prefs.groups {
            let count = group.accountIDs.count
            choices.append(BurnLocalAccountChoice(
                id: group.id,
                kind: .accountGroup,
                provider: nil,
                title: group.name,
                subtitle: "\(count) \(count == 1 ? "account" : "accounts")"
            ))
        }
        return choices
    }

    static func installedThemeIds(themeStore: ThemeStore, themesDirectory: URL) -> Set<String> {
        var ids = Set(themeStore.available.map { $0.id.lowercased() })
        ids.formUnion(BurnFileFormat.builtInThemeNames)
        if let files = try? FileManager.default.contentsOfDirectory(atPath: themesDirectory.path) {
            for file in files where file.lowercased().hasSuffix(".json") {
                ids.insert(String(file.dropLast(5)).lowercased())
            }
        }
        return ids
    }

    static func readThemeData(id: String?, themeStore: ThemeStore) -> Data? {
        guard let id, themeStore.available.contains(where: { $0.id == id }) else { return nil }
        let url = themeStore.file(for: id)
        return try? BurnNativeFileIO.readBoundedData(at: url)
    }

    static func hasExportableThemeContent(_ data: Data) -> Bool {
        guard let parsed = try? BurnJSON.parse(data, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth),
              let obj = parsed.objectValue else {
            return false
        }
        return obj.keys.contains { $0 != "name" }
    }

    static func extractWidgetInstanceLayer(from themeData: Data?, widgetId: String) -> BurnJSON? {
        guard let themeData,
              let parsed = try? BurnJSON.parse(themeData, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth),
              let overrides = parsed.objectValue?["overrides"]?.objectValue,
              let instances = overrides["widget-instances"]?.objectValue,
              let layer = instances[widgetId],
              let layerObj = layer.objectValue,
              !layerObj.isEmpty else {
            return nil
        }
        return layer
    }

    static func makeMergedTileStyleThemePlan(
        baseThemeData: Data?,
        baseTitle: String,
        widgetId: String,
        layer: BurnJSON,
        existingThemeIds: Set<String>
    ) throws -> BurnThemeImportPlan {
        var rootObj: [String: BurnJSON]
        if let baseThemeData {
            let parsed = try BurnJSON.parse(baseThemeData, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth)
            rootObj = parsed.objectValue ?? [:]
        } else {
            rootObj = [:]
        }
        var overridesObj = rootObj["overrides"]?.objectValue ?? [:]
        var instancesObj = overridesObj["widget-instances"]?.objectValue ?? [:]
        instancesObj[widgetId] = layer
        overridesObj["widget-instances"] = .object(instancesObj)
        rootObj["overrides"] = .object(overridesObj)

        let cleanBase = baseTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextTitle = cleanBase.isEmpty || cleanBase == "Default" ? "Tile Style Theme" : "\(cleanBase) Styled"
        rootObj["name"] = .string(nextTitle)

        let merged = BurnJSON.object(rootObj)
        let themeId = BurnText.slugifyThemeId(nextTitle, existing: existingThemeIds)
        return BurnThemeImportPlan(
            suggestedThemeId: themeId,
            themeJSON: merged,
            themeData: merged.canonicalData()
        )
    }
}
