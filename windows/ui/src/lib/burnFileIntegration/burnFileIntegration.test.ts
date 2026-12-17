import { describe, expect, it } from "vitest";
import themeMidnightRaw from "../../../../../fixtures/burn/theme-midnight.burn?raw";
import layoutStudioRaw from "../../../../../fixtures/burn/layout-studio.burn?raw";
import profileWithThemeRaw from "../../../../../fixtures/burn/profile-with-theme.burn?raw";
import tileStyleCoralRaw from "../../../../../fixtures/burn/tile-style-coral.burn?raw";
import futureVersionRaw from "../../../../../fixtures/burn/invalid-future-version.burn?raw";
import notBurnRaw from "../../../../../fixtures/burn/invalid-not-burn.json?raw";
import expectedMessyProfileExportRaw from "../../../../../fixtures/burn/expected-messy-profile-export.burn?raw";
import crossPlatformScenariosRaw from "../../../../../fixtures/burn/cross-platform-scenarios.json?raw";
import { BUILT_IN_THEME_NAMES, exportThemeBurnFile, inspectBurnFile, materializeThemeImport } from "../burnFile";
import { demoSnapshot } from "../demo";
import { createLayoutEditorController, createMemoryLayoutAdapter } from "../layoutEditor";
import { createInitialPanelDocument } from "../panelHost";
import type { LayoutProfile } from "../layoutEngine";
import { resolveScopedLook } from "../themeScope.svelte";
import { compileDraftToLook, type ThemeDocument } from "../themeStudio";
import type { SavedTheme, Snapshot } from "../types";
import {
  applyPendingBurnImport,
  canApplyBurnImport,
  createPendingBurnImport,
  prepareLayoutBurnExport,
  prepareProfileBurnExport,
  prepareThemeBurnExport,
  prepareTileStyleBurnExport,
  suggestedBurnFileName,
  summarizeBurnIssues,
} from "./controller";

function makeSyntheticSnap(): Snapshot {
  const base = demoSnapshot(null);
  const workId = "codex/demo/work";
  const personalId = "codex/demo/personal";
  const claudeId = "claude/demo/main";
  return {
    ...base,
    accounts: {
      [claudeId]: {
        account: { id: claudeId, sourceID: "demo", provider: "claude", label: "Claude Main" },
        state: { state: "loading" },
      },
      [workId]: {
        account: { id: workId, sourceID: "demo", provider: "codex", label: "Work Codex" },
        state: { state: "loading" },
      },
      [personalId]: {
        account: { id: personalId, sourceID: "demo", provider: "codex", label: "Personal Codex" },
        state: { state: "loading" },
      },
    },
    settings: {
      ...base.settings,
      accountSettings: {
        preferences: {
          [workId]: { label: "Work" },
          [personalId]: { label: "Personal" },
        },
        groups: [
          { id: "team", name: "Codex team", accountIDs: [workId, personalId], layout: "combined" },
        ],
      },
    },
  };
}

describe("Windows .burn UI & native file integration", () => {
  it("exports, inspects, and materializes all 21 built-in themes without built-in collision", () => {
    const themeModules = import.meta.glob("../../../../../assets/Themes/*.json", {
      query: "?raw",
      import: "default",
      eager: true,
    }) as Record<string, string>;
    const entries = Object.entries(themeModules).sort(([a], [b]) => a.localeCompare(b));
    expect(entries.length).toBe(21);
    expect(BUILT_IN_THEME_NAMES.size).toBe(21);

    const existingIds = new Set<string>(BUILT_IN_THEME_NAMES);
    for (const [filePath, rawText] of entries) {
      const file = filePath.split("/").pop() ?? "";
      const builtInId = file.replace(/\.json$/, "");
      expect(BUILT_IN_THEME_NAMES.has(builtInId)).toBe(true);
      const raw = JSON.parse(rawText) as ThemeDocument;
      const exported = exportThemeBurnFile(raw as unknown as Record<string, never>, { name: builtInId });
      const reimported = inspectBurnFile(exported.text);
      expect(reimported.document.kind).toBe("theme");
      expect(reimported.document.canonicalJSON).toEqual(exported.document.canonicalJSON);

      const plan = materializeThemeImport(reimported, { existingThemeIds: existingIds });
      expect(BUILT_IN_THEME_NAMES.has(plan.suggestedThemeId)).toBe(false);
      expect(existingIds.has(plan.suggestedThemeId)).toBe(false);
      existingIds.add(plan.suggestedThemeId);
    }
  });

  it("handles valid and invalid files, cancel, and reopen without mutating state", () => {
    const snap = makeSyntheticSnap();
    const adapter = createMemoryLayoutAdapter();
    const initialDoc = createInitialPanelDocument(snap);
    const controller = createLayoutEditorController({
      initialDocument: initialDoc,
      persistence: adapter,
    });
    const beforeRaw = controller.exportLayoutJson(false);

    // Invalid files fail cleanly without side effects
    const futureRes = createPendingBurnImport(futureVersionRaw, "future.burn");
    expect(futureRes.pending).toBeUndefined();
    expect(futureRes.failure?.message).toContain("Unsupported .burn file version");

    const notBurnRes = createPendingBurnImport(notBurnRaw, "bad.json");
    expect(notBurnRes.pending).toBeUndefined();
    expect(notBurnRes.failure?.message).toContain("Not a Burn portable file");

    // Valid profile opens into preview, cancel drops it, reopen yields fresh empty mapping
    const opened = createPendingBurnImport(profileWithThemeRaw, "profile.burn");
    expect(opened.pending).toBeDefined();
    expect(opened.failure).toBeUndefined();
    expect(controller.exportLayoutJson(false)).toBe(beforeRaw);

    const reopened = createPendingBurnImport(themeMidnightRaw, "midnight.burn");
    expect(reopened.pending?.decoded.document.kind).toBe("theme");
    expect(reopened.pending?.accountMapping).toEqual({ accounts: {}, accountGroups: {} });
    expect(controller.exportLayoutJson(false)).toBe(beforeRaw);
  });

  it("enforces explicit account and group remapping and preserves prior layout and user themes", async () => {
    const snap = makeSyntheticSnap();
    const adapter = createMemoryLayoutAdapter();
    const initialDoc = createInitialPanelDocument(snap);
    const controller = createLayoutEditorController({
      initialDocument: initialDoc,
      persistence: adapter,
    });
    const initialProfileIds = new Set(controller.profiles.map((p) => p.id));

    const opened = createPendingBurnImport(expectedMessyProfileExportRaw, "messy-profile.burn");
    const pending = opened.pending!;
    expect(pending.decoded.preview.requiresAccountMapping).toBe(true);
    expect(pending.decoded.preview.includesEmbeddedTheme).toBe(true);

    // Blocked until BOTH account-1 and account-group-1 are explicitly mapped
    expect(canApplyBurnImport(pending, controller.document, snap)).toBe(false);

    pending.accountMapping = {
      accounts: { "account-1": "claude/demo/main" },
      accountGroups: {},
    };
    expect(canApplyBurnImport(pending, controller.document, snap)).toBe(false);

    pending.accountMapping = {
      accounts: { "account-1": "claude/demo/main" },
      accountGroups: { "account-group-1": "team" },
    };
    expect(canApplyBurnImport(pending, controller.document, snap)).toBe(true);

    const savedThemes: { id: string; doc: ThemeDocument }[] = [];
    const notice = await applyPendingBurnImport(pending, {
      controller,
      snap,
      selectedThemeId: "aurora",
      readThemeJson: async () => ({ name: "Aurora", colors: { accent: "#DFF26B" } }),
      saveThemeNew: async (desiredId, doc): Promise<SavedTheme> => {
        savedThemes.push({ id: desiredId, doc });
        return { id: desiredId, path: `/themes/${desiredId}.json`, title: doc.name ?? desiredId };
      },
      onThemeSaved: () => {},
    });

    expect(notice.title).toContain("Imported profile");
    expect(savedThemes.length).toBe(1);
    expect(BUILT_IN_THEME_NAMES.has(savedThemes[0].id)).toBe(false);

    // Prior profiles preserved, new profile appended and persisted atomically
    expect(controller.profiles.length).toBe(initialProfileIds.size + 1);
    for (const id of initialProfileIds) {
      expect(controller.profiles.some((p) => p.id === id)).toBe(true);
    }
    expect(adapter.readRaw()).not.toBeNull();

    // Verify remapped account and group member qualifier
    const importedProfile = controller.profiles.find((p) => !initialProfileIds.has(p.id))!;
    const widgets = importedProfile.screens.flatMap((s) => s.widgets);
    const memberWidget = widgets.find((w) => w.source.domain === "account")!;
    expect(memberWidget.source.targetId).toBe("claude/demo/main");
    expect(memberWidget.source.qualifier).toBe("team");
    const groupWidget = widgets.find((w) => w.source.domain === "accountGroup")!;
    expect(groupWidget.source.targetId).toBe("team");
  });

  it("exports layout, profile+theme, theme, and tileStyle and surfaces image/link omissions", async () => {
    const snap = makeSyntheticSnap();
    const adapter = createMemoryLayoutAdapter();
    const initialDoc = createInitialPanelDocument(snap);
    const controller = createLayoutEditorController({
      initialDocument: initialDoc,
      persistence: adapter,
    });

    // Layout export
    const layoutExport = prepareLayoutBurnExport(controller.document, snap, "Desk Layout");
    expect(inspectBurnFile(layoutExport.text).document.kind).toBe("layout");

    // Theme export rejects empty Default theme cleanly
    expect(() => prepareThemeBurnExport({})).toThrow(/Default/);

    // Messy profile + theme surfaces dropped image and dropped external link omissions
    const scenarios = JSON.parse(crossPlatformScenariosRaw) as {
      messyProfile: LayoutProfile;
      messyTheme: ThemeDocument;
    };
    const profileExport = prepareProfileBurnExport(scenarios.messyProfile, scenarios.messyTheme, snap);
    const omissions = summarizeBurnIssues(profileExport.issues, "export");
    expect(omissions.some((line) => line.toLowerCase().includes("background image"))).toBe(true);
    expect(omissions.some((line) => line.toLowerCase().includes("external link"))).toBe(true);
    expect(omissions.some((line) => line.toLowerCase().includes("anonymous placeholder"))).toBe(true);
    expect(omissions.some((line) => line.toLowerCase().includes("shelf"))).toBe(true);

    // Individual tile style export & non-destructive import
    const screen = controller.activeProfile.screens.find((s) => s.kind === "grid" && s.widgets.length > 0)!;
    const widget = screen.widgets[0];
    const activeThemeDoc: ThemeDocument = {
      name: "My Custom Theme",
      colors: { accent: "#7C5CFF" },
      overrides: {
        "widget-instances": {
          [widget.id]: {
            shape: { radius: 22 },
            backgrounds: {
              coral: {
                image: { file: "local-photo.png", opacity: 0.6 },
                pattern: { type: "dots", spacing: 6 },
              },
            },
          },
        },
      },
    };
    const tileExport = prepareTileStyleBurnExport(widget, activeThemeDoc, "coral");
    const tileOmissions = summarizeBurnIssues(tileExport.issues, "export");
    expect(tileOmissions.some((line) => line.toLowerCase().includes("background image"))).toBe(true);

    const tileOpened = createPendingBurnImport(tileStyleCoralRaw, "tile.burn", {
      profileId: controller.activeProfile.id,
      screenId: screen.id,
      widgetId: widget.id,
    });
    const tilePending = tileOpened.pending!;
    expect(canApplyBurnImport(tilePending, controller.document, snap)).toBe(true);

    const beforeTileImport = controller.exportLayoutJson(false);
    await expect(applyPendingBurnImport(tilePending, {
      controller,
      snap,
      selectedThemeId: "my-custom-theme",
      readThemeJson: async () => activeThemeDoc,
      saveThemeNew: async () => { throw new Error("Cannot write theme"); },
      onThemeSaved: () => {},
    })).rejects.toThrow("Cannot write theme");
    expect(controller.exportLayoutJson(false)).toBe(beforeTileImport);

    const savedCopies: { id: string; doc: ThemeDocument }[] = [];
    await applyPendingBurnImport(tilePending, {
      controller,
      snap,
      selectedThemeId: "my-custom-theme",
      readThemeJson: async () => activeThemeDoc,
      saveThemeNew: async (desiredId, doc): Promise<SavedTheme> => {
        savedCopies.push({ id: desiredId, doc });
        return { id: desiredId, path: `/themes/${desiredId}.json`, title: doc.name ?? desiredId };
      },
      onThemeSaved: () => {},
    });

    // Target tile updated + new theme copy saved without mutating original object
    const updatedWidget = controller.activeProfile.screens
      .find((s) => s.id === screen.id)!
      .widgets.find((w) => w.id === widget.id)!;
    expect(updatedWidget.themeRef?.surfaceToken).toBe("coral");
    expect(savedCopies.length).toBe(1);
    expect(savedCopies[0].doc.overrides?.["widget-instances"]?.[widget.id]).toBeDefined();
    expect(activeThemeDoc.name).toBe("My Custom Theme");
  });

  it("uses a neutral inspector export name for account, member, and group tiles", () => {
    const widget = createInitialPanelDocument(makeSyntheticSnap()).profiles[0].screens
      .flatMap((screen) => screen.widgets)[0];
    for (const source of [
      { domain: "account", targetId: "local" },
      { domain: "account", targetId: "local", qualifier: "local-group" },
      { domain: "accountGroup", targetId: "local-group" },
    ] as const) {
      const exported = prepareTileStyleBurnExport({ ...widget, source, title: "Alice Example" }, null, "neutral");
      expect(exported.text).not.toContain("Alice Example");
      expect(suggestedBurnFileName(exported.document.name, "tile-style")).toBe("tile-style.burn");
    }
  });

  it("appends profiles and keeps the import undoable", async () => {
    const snap = makeSyntheticSnap();
    const adapter = createMemoryLayoutAdapter();
    const initialDoc = createInitialPanelDocument(snap);
    const controller = createLayoutEditorController({
      initialDocument: initialDoc,
      persistence: adapter,
    });
    const originalCount = controller.profiles.length;
    const originalFirstId = controller.profiles[0].id;

    // Default appendProfiles preserves existing profiles
    const opened = createPendingBurnImport(layoutStudioRaw, "layout-studio.burn");
    const pending = opened.pending!;
    pending.accountMapping = {
      accounts: { "account-1": "codex/demo/work" },
      accountGroups: { "account-group-1": "team" },
    };

    await applyPendingBurnImport(pending, {
      controller,
      snap,
      selectedThemeId: null,
      readThemeJson: async () => ({}),
      saveThemeNew: async (id, doc) => ({ id, path: `${id}.json`, title: doc.name ?? id }),
      onThemeSaved: () => {},
    });
    expect(controller.profiles.length).toBeGreaterThan(originalCount);
    expect(controller.profiles.some((p) => p.id === originalFirstId)).toBe(true);

    // Undo restores prior layout cleanly
    expect(controller.canUndo).toBe(true);
    controller.undo();
    expect(controller.profiles.length).toBe(originalCount);
  });

  it("remaps embedded theme scopes on widget collision when importing the same profile twice", async () => {
    const snap = makeSyntheticSnap();
    const adapter = createMemoryLayoutAdapter();
    const initialDoc = createInitialPanelDocument(snap);
    const controller = createLayoutEditorController({
      initialDocument: initialDoc,
      persistence: adapter,
    });
    const baseProfileIds = new Set(controller.profiles.map((p) => p.id));
    const savedThemes = new Map<string, ThemeDocument>();
    const parsedFixture = JSON.parse(profileWithThemeRaw) as {
      theme: { overrides: Record<string, unknown> };
    };
    parsedFixture.theme.overrides.screens = { "screen-focus": { shape: { gap: 9 } } };
    const profileBurnText = JSON.stringify(parsedFixture);

    for (let i = 0; i < 2; i++) {
      const opened = createPendingBurnImport(profileBurnText, "profile-with-theme.burn");
      const pending = opened.pending!;
      pending.accountMapping = {
        accounts: { "account-1": "codex/demo/work" },
        accountGroups: {},
      };
      const existingSnap: Snapshot = {
        ...snap,
        theme: {
          ...snap.theme,
          available: [
            ...snap.theme.available,
            ...Array.from(savedThemes.keys()).map((id) => ({
              id,
              title: savedThemes.get(id)?.name ?? id,
              builtIn: false,
            })),
          ],
        },
      };
      await applyPendingBurnImport(pending, {
        controller,
        snap: existingSnap,
        selectedThemeId: null,
        readThemeJson: async () => ({}),
        saveThemeNew: async (desiredId, doc): Promise<SavedTheme> => {
          let finalId = desiredId;
          let suffix = 2;
          while (savedThemes.has(finalId)) {
            finalId = `${desiredId}-${suffix++}`;
          }
          savedThemes.set(finalId, structuredClone(doc));
          return { id: finalId, path: `/themes/${finalId}.json`, title: doc.name ?? finalId };
        },
        onThemeSaved: () => {},
      });
    }

    // Reload persisted layout from storage and render/resolve both imported profiles' themes.
    const reloaded = adapter.load()!.document;
    const importedProfiles = reloaded.profiles.filter((p) => !baseProfileIds.has(p.id));
    expect(importedProfiles).toHaveLength(2);

    const widgetIds = importedProfiles.map((p) => p.screens[0].widgets[0].id);
    expect(new Set(widgetIds).size).toBe(2);

    for (const profile of importedProfiles) {
      const themeId = profile.themeRef?.themeId;
      expect(themeId).toBeDefined();
      const themeDoc = savedThemes.get(themeId!);
      expect(themeDoc).toBeDefined();

      const screen = profile.screens[0];
      const widget = screen.widgets[0];
      const look = compileDraftToLook(themeDoc!);
      const resolved = resolveScopedLook(look, {
        screen: screen.id,
        widgetInstance: widget.id,
      });
      // Embedded theme defines shape.radius = 12 and gap = 6 globally; screen overrides gap to 9
      // and widget-instance overrides radius to 10 and borders.width to 1.
      expect(resolved.look.gap).toBe(9);
      expect(resolved.look.radius).toBe(10);
      expect(resolved.look.borders.width).toBe(1);
    }
  });
});
