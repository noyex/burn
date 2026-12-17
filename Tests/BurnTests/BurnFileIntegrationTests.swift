import Foundation
import Testing
@testable import Burn

@MainActor
struct BurnFileIntegrationTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var fixturesDir: URL {
        repoRoot.appendingPathComponent("fixtures/burn", isDirectory: true)
    }

    private static var builtInThemesDir: URL {
        repoRoot.appendingPathComponent("assets/Themes", isDirectory: true)
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("burn-integration-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func loadFixture(_ name: String) throws -> Data {
        try Data(contentsOf: Self.fixturesDir.appendingPathComponent(name))
    }

    // MARK: - All 21 Built-In Themes

    @Test func all21BuiltInThemesExportInspectAndMaterializeWithoutCollision() async throws {
        let tempThemesDir = try makeTempDir("all-21-themes")
        defer { try? FileManager.default.removeItem(at: tempThemesDir) }

        let themeURLs = try FileManager.default.contentsOfDirectory(
            at: Self.builtInThemesDir,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }

        #expect(themeURLs.count == 21)

        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }

        for url in themeURLs {
            let builtInId = url.deletingPathExtension().lastPathComponent
            let rawData = try BurnNativeFileIO.readBoundedData(at: url)
            let exported = try BurnFileCoordinator.prepareThemeExport(themeId: nil, rawData: rawData, name: builtInId)

            let coordinator = BurnFileCoordinator()
            coordinator.openData(exported.data, fileName: "\(builtInId).burn")
            let pending = try #require(coordinator.pendingImport)
            #expect(pending.decoded.document.kind == .theme)

            let applied = coordinator.applyPendingImport(
                into: sandbox.model,
                themesDirectory: tempThemesDir
            )
            #expect(applied)
            // Must never overwrite or claim a built-in theme filename.
            let savedFiles = try FileManager.default.contentsOfDirectory(atPath: tempThemesDir.path)
            #expect(!savedFiles.contains("\(builtInId).json"))
        }

        let importedFiles = try FileManager.default.contentsOfDirectory(atPath: tempThemesDir.path)
            .filter { $0.hasSuffix(".json") }
        #expect(importedFiles.count == 21)
    }

    // MARK: - Bounded Native I/O & Untrusted Input Safety

    @Test func boundedNativeIORejectsRemoteURLsDirectoriesOversizedAndProtectsFutureVersion() throws {
        let dir = try makeTempDir("bounded-io")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Remote URL rejected
        let remoteURL = try #require(URL(string: "https://example.com/evil.burn"))
        #expect(throws: BurnFileError.self) {
            _ = try BurnNativeFileIO.readBoundedData(at: remoteURL)
        }

        // Directory rejected
        #expect(throws: BurnFileError.self) {
            _ = try BurnNativeFileIO.readBoundedData(at: dir)
        }

        // Oversized file rejected before loading
        let oversized = dir.appendingPathComponent("huge.burn")
        try Data(repeating: 0x61, count: BurnFileFormat.maxBytes + 1).write(to: oversized)
        do {
            _ = try BurnNativeFileIO.inspectFile(at: oversized)
            Issue.record("Expected tooLarge error")
        } catch let error as BurnFileError {
            #expect(error.code == .tooLarge)
        }

        // Future version on disk is never overwritten even when allowOverwrite is true
        let futureURL = dir.appendingPathComponent("future.burn")
        let futureData = try loadFixture("invalid-future-version.burn")
        try futureData.write(to: futureURL)

        let themeData = try Data(contentsOf: Self.builtInThemesDir.appendingPathComponent("aurora.json"))
        let export = try BurnPortableCodec.exportTheme(themeData)
        do {
            _ = try BurnNativeFileIO.writeExport(export, to: futureURL, allowOverwrite: true)
            Issue.record("Expected unsupportedVersion protection error")
        } catch let error as BurnFileError {
            #expect(error.code == .unsupportedVersion)
        }
        #expect(try Data(contentsOf: futureURL) == futureData)

        // Non-colliding sibling write when allowOverwrite is false
        let normalURL = dir.appendingPathComponent("aurora.burn")
        let first = try BurnNativeFileIO.writeExport(export, to: normalURL, allowOverwrite: false)
        let second = try BurnNativeFileIO.writeExport(export, to: normalURL, allowOverwrite: false)
        #expect(first.lastPathComponent == "aurora.burn")
        #expect(second.lastPathComponent == "aurora-2.burn")
    }

    // MARK: - Preview, Cancel, Reopen, Invalid Files & OS Double-Click

    @Test func openPreviewCancelReopenAndInvalidFilesNeverMutateStateUnsolicited() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()
        let beforeDoc = try #require(sandbox.model.layout?.documentForSaving)

        let coordinator = BurnFileCoordinator()
        var presentationRequests = 0
        coordinator.onRequestPresentation = { presentationRequests += 1 }

        // OS double-click ignores non-.burn URLs and remote URLs
        let remoteURL = try #require(URL(string: "https://example.com/theme.burn"))
        coordinator.receiveOpenedURLs([remoteURL, Self.builtInThemesDir.appendingPathComponent("aurora.json")])
        #expect(!coordinator.hasActivePresentation)
        #expect(presentationRequests == 0)

        // Valid profile file opens into preview without mutating layout
        let profileURL = Self.fixturesDir.appendingPathComponent("profile-with-theme.burn")
        coordinator.receiveOpenedURLs([profileURL])
        #expect(presentationRequests == 1)
        #expect(coordinator.pendingImport != nil)
        #expect(coordinator.importFailure == nil)
        #expect(sandbox.model.layout?.documentForSaving == beforeDoc)

        // Cancel clears pending state and leaves everything untouched
        coordinator.cancelImport()
        #expect(!coordinator.hasActivePresentation)
        #expect(sandbox.model.layout?.documentForSaving == beforeDoc)

        // Invalid / future version files show failure without mutating anything
        coordinator.openFile(at: Self.fixturesDir.appendingPathComponent("invalid-future-version.burn"))
        #expect(coordinator.pendingImport == nil)
        #expect(coordinator.importFailure != nil)
        #expect(sandbox.model.layout?.documentForSaving == beforeDoc)

        coordinator.openFile(at: Self.fixturesDir.appendingPathComponent("invalid-not-burn.json"))
        #expect(coordinator.pendingImport == nil)
        #expect(coordinator.importFailure != nil)

        // Reopen valid file after cancel/failure works cleanly with fresh state
        coordinator.openFile(at: profileURL)
        #expect(coordinator.importFailure == nil)
        #expect(coordinator.pendingImport?.accountMapping == .empty)
    }

    // MARK: - Explicit Account/Group Remapping & Non-Destructive Profile+Theme Apply

    @Test func profileWithThemeRequiresExplicitAccountAndGroupMappingAndPreservesPriorProfiles() async throws {
        let tempThemesDir = try makeTempDir("profile-remap")
        defer { try? FileManager.default.removeItem(at: tempThemesDir) }

        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()

        let initialProfileIds = Set((sandbox.model.layout?.document.profiles ?? []).map(\.id))
        let messyExport = try loadFixture("expected-messy-profile-export.burn")

        let coordinator = BurnFileCoordinator()
        coordinator.openData(messyExport, fileName: "messy-profile.burn")

        let pending = try #require(coordinator.pendingImport)
        #expect(pending.decoded.preview.requiresAccountMapping)
        #expect(pending.decoded.preview.includesEmbeddedTheme)
        // Must NOT allow apply before explicit remapping!
        #expect(!coordinator.canApplyPendingImport(in: sandbox.model))
        #expect(!coordinator.applyPendingImport(into: sandbox.model, themesDirectory: tempThemesDir))

        // Map only account-1 (group still unmapped) -> still blocked!
        coordinator.setAccountMapping(
            slot: BurnAccountSlot(kind: .account, id: "account-1"),
            localId: PanelLayoutDemo.work
        )
        #expect(!coordinator.canApplyPendingImport(in: sandbox.model))

        // Map account-group-1 -> now allowed!
        coordinator.setAccountMapping(
            slot: BurnAccountSlot(kind: .accountGroup, id: "account-group-1"),
            localId: "team"
        )
        #expect(coordinator.canApplyPendingImport(in: sandbox.model))

        let applied = coordinator.applyPendingImport(into: sandbox.model, themesDirectory: tempThemesDir)
        #expect(applied)
        #expect(coordinator.pendingImport == nil)

        // Prior profiles are preserved and imported profile is added + activated
        let updatedDoc = try #require(sandbox.model.layout?.documentForSaving)
        let updatedProfileIds = Set(updatedDoc.profiles.map(\.id))
        #expect(initialProfileIds.isSubset(of: updatedProfileIds))
        #expect(updatedDoc.profiles.count == initialProfileIds.count + 1)

        // Embedded theme saved safely in temp themes directory
        let savedThemes = try FileManager.default.contentsOfDirectory(atPath: tempThemesDir.path)
            .filter { $0.hasSuffix(".json") }
        #expect(savedThemes.count == 1)

        // Verify remapped account & group member qualifier in materialized profile
        let importedProfile = try #require(updatedDoc.profiles.first { !initialProfileIds.contains($0.id) })
        let allWidgets = importedProfile.screens.flatMap(\.widgets)
        let remappedMember = try #require(allWidgets.first { $0.source.domain == .account })
        #expect(remappedMember.source.targetId == PanelLayoutDemo.work)
        #expect(remappedMember.source.qualifier == "team")
        let remappedGroup = try #require(allWidgets.first { $0.source.domain == .accountGroup })
        #expect(remappedGroup.source.targetId == "team")
    }

    // MARK: - Stale Autosave Race Prevention

    @Test func importKeepsEffectiveShelfPolicyAndAnOldScreenshot() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()
        var existing = sandbox.model.portableLayoutDocument
        let first = try #require(existing.profiles.first)
        var active = first
        active.id = "keep-shelf"
        let shelfIndex = try #require(active.screens.firstIndex { $0.kind == .shelf })
        existing.profiles[0].screens[shelfIndex].shelf?.retentionDays = 7
        active.screens[shelfIndex].shelf?.retentionDays = 0
        active.screens[shelfIndex].shelf?.captureEnabled = false
        existing.activeProfileId = active.id
        existing.profiles.append(active)
        try sandbox.model.applyImportedLayout(existing)

        let sentinel = sandbox.model.shelf.directory.appendingPathComponent("Synthetic old screenshot.png")
        try Data([0]).write(to: sentinel)
        try FileManager.default.setAttributes([.creationDate: Date.now.addingTimeInterval(-30 * 86400)], ofItemAtPath: sentinel.path)
        sandbox.model.shelf.start(capturing: false)
        #expect(sandbox.model.shelf.items.contains { $0.url.resolvingSymlinksInPath() == sentinel.resolvingSymlinksInPath() })

        let data = try loadFixture("layout-studio.burn")
        func stageLayout() {
            sandbox.model.burnFiles.openData(data, fileName: "shelf.burn")
            sandbox.model.burnFiles.setAccountMapping(slot: .init(kind: .account, id: "account-1"), localId: PanelLayoutDemo.work)
            sandbox.model.burnFiles.setAccountMapping(slot: .init(kind: .accountGroup, id: "account-group-1"), localId: "team")
        }
        stageLayout()
        #expect(sandbox.model.burnFiles.applyPendingImport(into: sandbox.model))
        #expect(sandbox.model.activeShelfSemantics?.retentionDays == 0)
        #expect(sandbox.model.activeShelfSemantics?.captureEnabled == false)
        sandbox.model.shelf.prune()
        #expect(FileManager.default.fileExists(atPath: sentinel.path))

        sandbox.model.settings.shelfRetentionDays = 0
        sandbox.model.useClassicPanel()
        stageLayout()
        #expect(sandbox.model.burnFiles.applyPendingImport(into: sandbox.model))
        #expect(sandbox.model.activeShelfSemantics?.retentionDays == 0)
        #expect(sandbox.model.activeShelfSemantics?.captureEnabled == true)
    }

    @Test func portableLayoutReadsSavedProfilesWhileClassicPanelIsActive() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()
        let editor = try #require(sandbox.model.layout)
        editor.renameProfile(editor.currentProfileId, to: "Saved in layout mode")
        editor.flush()
        sandbox.model.useClassicPanel()

        #expect(sandbox.model.layout == nil)
        let export = try BurnFileCoordinator.prepareLayoutExport(from: sandbox.model)
        let preview = try BurnPortableCodec.inspect(export.data)
        #expect(preview.document.canonicalText().contains("Saved in layout mode"))
    }

    @Test func layoutImportCancelsPendingDebouncedAutosaveSoStaleEditsNeverOverwriteDisk() async throws {
        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()

        // Trigger a debounced 400ms autosave by renaming the active profile in the live editor.
        let activeId = try #require(sandbox.model.layout?.currentProfileId)
        sandbox.model.layout?.renameProfile(activeId, to: "Stale Unsaved Name")

        // Immediately import a layout file before the 400ms debounce timer fires!
        let layoutData = try loadFixture("layout-studio.burn")
        let coordinator = BurnFileCoordinator()
        coordinator.openData(layoutData, fileName: "layout-studio.burn")
        coordinator.setAccountMapping(
            slot: BurnAccountSlot(kind: .account, id: "account-1"),
            localId: PanelLayoutDemo.work
        )
        coordinator.setAccountMapping(
            slot: BurnAccountSlot(kind: .accountGroup, id: "account-group-1"),
            localId: "team"
        )
        #expect(coordinator.applyPendingImport(into: sandbox.model))

        let importedCount = sandbox.model.layout?.document.profiles.count ?? 0
        #expect(importedCount >= 2)

        // Wait past the old 400ms debounce window to confirm stale autosave did NOT clobber layout.json!
        try await Task.sleep(for: .milliseconds(550))

        let persistence = LayoutPersistence(directory: sandbox.directory)
        let reloaded = persistence.load(legacy: { LegacyLayoutConverter.defaultDocument(platform: .macos) })
        #expect(reloaded.origin == .stored)
        #expect(reloaded.document.profiles.count == importedCount)
        #expect(sandbox.model.layout?.document.profiles.first { $0.id == activeId }?.name == "Stale Unsaved Name")
        #expect(reloaded.document.profiles.first { $0.id == activeId }?.name == "Stale Unsaved Name")
        // Backup of prior layout exists too
        #expect(FileManager.default.fileExists(atPath: persistence.backupURL.path))
    }

    // MARK: - Tile Style Export/Import & Omissions Surfacing

    @Test func tileInspectorExportKeepsPersonalNamesOutOfPayloadAndFilename() throws {
        for domain in [LayoutSourceDomain.account, .accountGroup] {
            for qualifier in [nil, "group-local"] as [String?] {
                let widget = LayoutWidget(id: "personal-tile", kind: .accountCard,
                                          title: "Alice Example", source: .init(domain: domain, targetId: "local", qualifier: qualifier),
                                          frame: .init(x: 0, y: 0, w: 4, h: 2))
                let result = try BurnFileCoordinator.prepareTileStyleExport(widget: widget)
                #expect(!result.document.canonicalText().contains("Alice Example"))
                #expect(BurnNativeFileIO.suggestedFileName(from: result.document.name, fallback: "tile-style") == "tile-style.burn")
            }
        }
    }

    @Test func tileStyleExportAndImportPreservesUserThemeAndSurfacesOmissions() async throws {
        let tempThemesDir = try makeTempDir("tile-style")
        defer { try? FileManager.default.removeItem(at: tempThemesDir) }

        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()

        let doc = try #require(sandbox.model.layout?.documentForSaving)
        let profile = doc.profiles[0]
        let screen = try #require(profile.screens.first { $0.kind == .grid && !$0.widgets.isEmpty })
        let widget = screen.widgets[0]

        let sourceThemeJSON = """
        {
          "name": "Studio Base",
          "colors": { "accent": "#7C5CFF" },
          "backgrounds": {
            "surface": { "image": { "file": "paper.png", "opacity": 0.4 } }
          },
          "overrides": {
            "widget-instances": {
              "\(widget.id)": {
                "shape": { "radius": 20 },
                "backgrounds": {
                  "coral": { "image": { "file": "tile-bg.png", "opacity": 0.5 }, "pattern": { "type": "dots" } }
                }
              }
            }
          }
        }
        """
        let sourceThemeData = Data(sourceThemeJSON.utf8)

        // Export tile style -> image omitted, pattern & shape preserved!
        let exported = try BurnFileCoordinator.prepareTileStyleExport(
            widget: widget,
            themeData: sourceThemeData
        )
        let omissionLines = BurnIssueSummary.summarize(exported.issues, context: .export)
        #expect(omissionLines.contains { $0.contains("background image") })

        // Import tile style back onto the widget -> creates non-colliding theme copy, never mutates original
        let coordinator = BurnFileCoordinator()
        coordinator.openData(
            exported.data,
            fileName: "tile.burn",
            targetTile: BurnTileTarget(profileId: profile.id, screenId: screen.id, widgetId: widget.id)
        )
        #expect(coordinator.canApplyPendingImport(in: sandbox.model))
        #expect(coordinator.applyPendingImport(into: sandbox.model, themesDirectory: tempThemesDir))

        let savedFiles = try FileManager.default.contentsOfDirectory(atPath: tempThemesDir.path)
            .filter { $0.hasSuffix(".json") }
        #expect(savedFiles.count == 1)
        let savedJSON = try String(contentsOf: tempThemesDir.appendingPathComponent(savedFiles[0]), encoding: .utf8)
        #expect(savedJSON.contains(widget.id))
        #expect(savedJSON.contains("\"radius\": 20"))
    }

    @Test func omissionSummarySurfacesImagesAndExternalLinksOnMessyExport() throws {
        let scenarioData = try loadFixture("cross-platform-scenarios.json")
        let root = try BurnJSON.parse(scenarioData, maxBytes: BurnFileFormat.maxBytes, maxDepth: BurnFileFormat.maxDepth)
        let scenario = try #require(root.objectValue)
        let profile = try JSONDecoder().decode(LayoutProfile.self, from: try #require(scenario["messyProfile"]).canonicalData())
        let theme = try #require(scenario["messyTheme"])

        let exported = try BurnPortableCodec.exportProfile(profile, themeJSON: theme)
        let lines = BurnIssueSummary.summarize(exported.issues, context: .export)
        #expect(lines.contains { $0.localizedCaseInsensitiveContains("background image") })
        #expect(lines.contains { $0.localizedCaseInsensitiveContains("external link") })
        #expect(lines.contains { $0.localizedCaseInsensitiveContains("anonymous placeholder") })
        #expect(lines.contains { $0.localizedCaseInsensitiveContains("Shelf") })
    }

    @Test func importingSameProfileTwiceRemapsEmbeddedThemeScopesAndRendersBothAfterReload() async throws {
        let tempThemesDir = try makeTempDir("duplicate-profile-themes")
        defer { try? FileManager.default.removeItem(at: tempThemesDir) }

        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()

        let baseIds = Set(sandbox.model.portableLayoutDocument.profiles.map(\.id))
        var rawProfile = try #require(
            JSONSerialization.jsonObject(with: try loadFixture("profile-with-theme.burn")) as? [String: Any]
        )
        var rawTheme = try #require(rawProfile["theme"] as? [String: Any])
        var rawOverrides = try #require(rawTheme["overrides"] as? [String: Any])
        rawOverrides["screens"] = ["screen-focus": ["shape": ["gap": 9]]]
        rawTheme["overrides"] = rawOverrides
        rawProfile["theme"] = rawTheme
        let profileData = try JSONSerialization.data(withJSONObject: rawProfile, options: [.sortedKeys])
        let coordinator = BurnFileCoordinator()

        for _ in 0..<2 {
            coordinator.openData(profileData, fileName: "profile-with-theme.burn")
            coordinator.setAccountMapping(
                slot: BurnAccountSlot(kind: .account, id: "account-1"),
                localId: PanelLayoutDemo.work
            )
            #expect(coordinator.applyPendingImport(into: sandbox.model, themesDirectory: tempThemesDir))
        }

        // Reload persisted layout document from disk and parse each profile's saved embedded theme.
        let persistence = LayoutPersistence(directory: sandbox.directory)
        let reloaded = persistence.load(legacy: { LegacyLayoutConverter.defaultDocument(platform: .macos) })
        #expect(reloaded.origin == .stored)

        let importedProfiles = reloaded.document.profiles.filter { !baseIds.contains($0.id) }
        #expect(importedProfiles.count == 2)

        let widgetIds = importedProfiles.compactMap { $0.screens.first?.widgets.first?.id }
        #expect(widgetIds.count == 2)
        #expect(Set(widgetIds).count == 2)

        for profile in importedProfiles {
            let themeId = try #require(profile.themeRef?.themeId)
            let themeURL = tempThemesDir.appendingPathComponent("\(themeId).json")
            let themeData = try Data(contentsOf: themeURL)
            let (resolved, issues) = ResolvedTheme.parse(themeData, name: themeId)
            #expect(issues.isEmpty)

            let screen = try #require(profile.screens.first)
            let widget = try #require(screen.widgets.first)
            let resolution = resolved.resolution(for: widget.themeScope(on: screen))
            // Embedded theme defines shape.radius = 12 and gap = 6 globally; screen overrides gap to 9
            // and widget-instance overrides radius to 10 and border width to 1.
            #expect(resolution.theme.gap == 9)
            #expect(resolution.theme.radius == 10)
            #expect(resolution.theme.borders.width == 1)
        }
    }

    @Test func memberAccountMappingMustBelongToMappedGroupAtPreviewAndApply() async throws {
        let tempThemesDir = try makeTempDir("member-group-check")
        defer { try? FileManager.default.removeItem(at: tempThemesDir) }

        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()

        // Both profile and layout fixtures contain a group-member tile (`account-1` in `account-group-1`).
        // In PanelLayoutDemo, group "team" contains only [work, personal], NOT research; "everyone" contains research.
        for fixtureName in ["expected-messy-profile-export.burn", "layout-studio.burn"] {
            let countBefore = sandbox.model.portableLayoutDocument.profiles.count
            let themesBefore = try FileManager.default.contentsOfDirectory(atPath: tempThemesDir.path)
                .filter { $0.hasSuffix(".json") }.count
            let data = try loadFixture(fixtureName)
            let coordinator = BurnFileCoordinator()
            coordinator.openData(data, fileName: fixtureName)

            // Map account-1 to research (NOT a member of "team") and account-group-1 to "team".
            coordinator.setAccountMapping(
                slot: BurnAccountSlot(kind: .account, id: "account-1"),
                localId: PanelLayoutDemo.research
            )
            coordinator.setAccountMapping(
                slot: BurnAccountSlot(kind: .accountGroup, id: "account-group-1"),
                localId: "team"
            )

            // Blocked at preview AND rejected at apply without mutating layout or writing themes.
            #expect(!coordinator.canApplyPendingImport(in: sandbox.model))
            let previewPending = try #require(coordinator.pendingImport)
            #expect(BurnFileCoordinator.memberGroupMappingError(for: previewPending, in: sandbox.model) != nil)
            #expect(!coordinator.applyPendingImport(into: sandbox.model, themesDirectory: tempThemesDir))
            #expect(coordinator.pendingImport?.applyError != nil)
            #expect(sandbox.model.portableLayoutDocument.profiles.count == countBefore)
            let themesAfterRejected = try FileManager.default.contentsOfDirectory(atPath: tempThemesDir.path)
                .filter { $0.hasSuffix(".json") }.count
            #expect(themesAfterRejected == themesBefore)

            // Remapping group to "everyone" (which contains research) unblocks preview and apply.
            coordinator.setAccountMapping(
                slot: BurnAccountSlot(kind: .accountGroup, id: "account-group-1"),
                localId: "everyone"
            )
            #expect(coordinator.canApplyPendingImport(in: sandbox.model))
            let validPending = try #require(coordinator.pendingImport)
            #expect(BurnFileCoordinator.memberGroupMappingError(for: validPending, in: sandbox.model) == nil)
            #expect(coordinator.applyPendingImport(into: sandbox.model, themesDirectory: tempThemesDir))
            #expect(sandbox.model.portableLayoutDocument.profiles.count > countBefore)
        }
    }

    @Test func queuesMultipleIncomingURLsPreservingMappingUntilConfirmOrCancel() async throws {
        let tempDir = try makeTempDir("incoming-queue")
        let tempThemesDir = try makeTempDir("incoming-queue-themes")
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            try? FileManager.default.removeItem(at: tempThemesDir)
        }

        let file1 = tempDir.appendingPathComponent("first-profile.burn")
        let file2 = tempDir.appendingPathComponent("second-layout.burn")
        let file3 = tempDir.appendingPathComponent("third-theme.burn")
        try loadFixture("profile-with-theme.burn").write(to: file1)
        try loadFixture("layout-studio.burn").write(to: file2)
        try loadFixture("theme-midnight.burn").write(to: file3)

        let sandbox = await PanelLayoutDemo.makeSandbox()
        defer { sandbox.discard() }
        sandbox.model.loadLayout()
        let initialProfiles = sandbox.model.portableLayoutDocument.profiles.count

        let coordinator = BurnFileCoordinator()
        coordinator.receiveOpenedURLs([file1, file2])
        #expect(coordinator.pendingImport?.sourceFileName == "first-profile.burn")
        #expect(coordinator.queuedURLs.count == 1)

        // User starts mapping file 1; a 3rd incoming URL arrives meanwhile and must NOT clobber mapping.
        coordinator.setAccountMapping(
            slot: BurnAccountSlot(kind: .account, id: "account-1"),
            localId: PanelLayoutDemo.work
        )
        coordinator.receiveOpenedURLs([file3])
        #expect(coordinator.pendingImport?.sourceFileName == "first-profile.burn")
        #expect(coordinator.pendingImport?.accountMapping.accounts["account-1"] == PanelLayoutDemo.work)
        #expect(coordinator.queuedURLs.count == 2)

        // Confirm file 1 -> applies profile + theme and automatically advances to file 2.
        #expect(coordinator.applyPendingImport(into: sandbox.model, themesDirectory: tempThemesDir))
        let countAfterFirst = sandbox.model.portableLayoutDocument.profiles.count
        #expect(countAfterFirst == initialProfiles + 1)
        #expect(coordinator.pendingImport?.sourceFileName == "second-layout.burn")
        #expect(coordinator.pendingImport?.accountMapping == .empty)
        #expect(coordinator.queuedURLs.count == 1)

        // Cancel file 2 -> leaves layout unchanged and automatically advances to file 3.
        coordinator.cancelImport()
        #expect(sandbox.model.portableLayoutDocument.profiles.count == countAfterFirst)
        #expect(coordinator.pendingImport?.sourceFileName == "third-theme.burn")
        #expect(coordinator.queuedURLs.isEmpty)

        // Confirm file 3 -> saves theme and completes the queue cleanly.
        #expect(coordinator.applyPendingImport(into: sandbox.model, themesDirectory: tempThemesDir))
        #expect(coordinator.pendingImport == nil)
        #expect(coordinator.importFailure == nil)
        #expect(coordinator.queuedURLs.isEmpty)

        let savedThemes = try FileManager.default.contentsOfDirectory(atPath: tempThemesDir.path)
            .filter { $0.hasSuffix(".json") }
        #expect(savedThemes.count == 2)
    }
}
