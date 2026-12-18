import Foundation
import Testing
@testable import Burn

// MARK: - Persistence

struct LayoutPersistenceTests {
    private func tempStore() throws -> LayoutPersistence {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("burn-layout-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return LayoutPersistence(directory: dir)
    }

    private var macDefault: LayoutDocument { LegacyLayoutConverter.defaultDocument(platform: .macos) }

    @Test func missingFileMigratesFromLegacyWithoutWriting() throws {
        let store = try tempStore()
        var calls = 0
        let loaded = store.load { calls += 1; return macDefault }
        #expect(calls == 1)
        #expect(loaded.origin == .migrated)
        #expect(loaded.canSave)
        #expect(loaded.document == macDefault)
        #expect(!FileManager.default.fileExists(atPath: store.documentURL.path))
    }

    @Test func saveRoundTripsAndKeepsBackupOfPreviousVersion() throws {
        let store = try tempStore()
        var prefs = LayoutEditorPreferences()
        prefs.setHidden(true, screenId: "screen-system", profileId: "profile-default")
        try store.save(macDefault, preferences: prefs)

        let loaded = store.load { Issue.record("legacy should not be used"); return macDefault }
        #expect(loaded.origin == .stored)
        #expect(loaded.document == macDefault)
        #expect(loaded.preferences.isHidden(screenId: "screen-system", profileId: "profile-default"))
        #expect(!FileManager.default.fileExists(atPath: store.backupURL.path))

        let edited = try LayoutEngine.renameScreen(in: macDefault, profileId: "profile-default",
                                                   screenId: "screen-usage", name: "Limits")
        try store.save(edited, preferences: prefs)
        let backup = try LayoutCodec.decode(Data(contentsOf: store.backupURL))
        #expect(backup == macDefault)
        #expect(store.load { macDefault }.document == edited)
    }

    @Test func unchangedSaveDoesNotTouchBackup() throws {
        let store = try tempStore()
        try store.save(macDefault, preferences: .init())
        try store.save(macDefault, preferences: .init())
        #expect(!FileManager.default.fileExists(atPath: store.backupURL.path))
    }

    @Test func corruptFileFallsBackToBackupThenLegacyAndIsQuarantinedOnSave() throws {
        let store = try tempStore()
        try store.save(macDefault, preferences: .init())
        let edited = try LayoutEngine.renameScreen(in: macDefault, profileId: "profile-default",
                                                   screenId: "screen-usage", name: "Limits")
        try store.save(edited, preferences: .init())
        try Data("{ not json".utf8).write(to: store.documentURL)

        let restored = store.load { macDefault }
        #expect(restored.origin == .restoredFromBackup)
        #expect(restored.document == macDefault)

        try FileManager.default.removeItem(at: store.backupURL)
        let recovered = store.load { macDefault }
        #expect(recovered.origin == .recoveredFromLegacy)

        try store.save(edited, preferences: .init())
        let files = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
        let quarantined = files.filter { $0.hasPrefix("layout.unreadable-") }
        #expect(quarantined.count == 1)
        let kept = try Data(contentsOf: store.directory.appendingPathComponent(quarantined[0]))
        #expect(String(decoding: kept, as: UTF8.self) == "{ not json")
        #expect(store.load { macDefault }.document == edited)
    }

    @Test func newerFormatIsNeverOverwritten() throws {
        let store = try tempStore()
        let future = Data(#"{"schemaVersion": 99, "documentId": "x", "activeProfileId": "p", "profiles": []}"#.utf8)
        try future.write(to: store.documentURL)

        let loaded = store.load { macDefault }
        #expect(loaded.origin == .newerVersion(99))
        #expect(!loaded.canSave)
        #expect(throws: LayoutPersistence.SaveError.newerVersionOnDisk(99)) {
            try store.save(macDefault, preferences: .init())
        }
        #expect(try Data(contentsOf: store.documentURL) == future)
    }

    @Test func preferencesPruneStaleEntriesAndNeverHideEveryScreen() {
        let doc = macDefault
        var prefs = LayoutEditorPreferences(
            defaultScreens: ["profile-default": "screen-gone", "profile-gone": "screen-usage"],
            defaultProfileId: "profile-gone",
            panelWidths: ["profile-gone": 500, "profile-default": 9999]
        )
        for screen in doc.profiles[0].screens {
            prefs.setHidden(true, screenId: screen.id, profileId: "profile-default")
        }
        let pruned = prefs.pruned(for: doc)
        #expect(pruned.defaultScreens.isEmpty)
        #expect(pruned.defaultProfileId == nil)
        #expect(pruned.panelWidths.keys.sorted() == ["profile-default"])
        #expect(pruned.panelWidth(for: "profile-default") == LayoutPanelWidth.maximum)
        let hidden = pruned.hiddenScreens["profile-default"] ?? []
        #expect(hidden.count == doc.profiles[0].screens.count - 1)
        #expect(!hidden.contains(doc.profiles[0].screens[0].id))
    }

    @Test func preferencesDecodeWithMissingKeys() throws {
        let prefs = try JSONDecoder().decode(LayoutEditorPreferences.self, from: Data(#"{"defaultProfileId":"a"}"#.utf8))
        #expect(prefs.defaultProfileId == "a")
        #expect(prefs.hiddenScreens.isEmpty)
        #expect(prefs.version == LayoutEditorPreferences.currentVersion)
    }
}
