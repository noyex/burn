import { describe, expect, it } from "vitest";
import { defaultBar } from "../bar";
import { createDefaultLayoutDocument, encodeLayoutDocument } from "../layoutEngine";
import type { Settings } from "../types";
import {
  createLocalStorageLayoutAdapter,
  createMemoryLayoutAdapter,
  loadLayoutState,
  normalizeWorkspacePreferences,
} from "./persistence";

const legacySettings: Settings = {
  widgetHidden: [],
  widgetWindows: {},
  panelHidden: ["antigravity"],
  cardSizes: { claude: "l", codex: "m", cursor: "m" },
  cardColors: { claude: "coral", codex: "mono", cursor: "lavender" },
  cardWindows: { claude: "5h", codex: "highest", cursor: "total" },
  hiddenCardWindows: { claude: ["week_fable"] },
  providerOrder: ["claude", "codex", "cursor", "antigravity"],
  panelLayout: "custom",
  panelOrder: "manual",
  showsSpending: true,
  tab: "usage",
  shelfExpanded: false,
  shelfRetentionDays: 14,
  trayOnly: false,
  appearance: "system",
  favoriteThemes: [],
  accountSettings: { preferences: {}, groups: [] },
  bar: defaultBar(),
};

describe("layout editor persistence and legacy conversion", () => {
  it("converts legacy Windows Settings when storage is empty and preserves Shelf semantics", () => {
    const adapter = createMemoryLayoutAdapter();
    const loaded = loadLayoutState({
      adapter,
      legacySettings,
      legacyConnectedProviders: ["claude", "codex", "cursor", "antigravity"],
      legacyTheme: { selected: "aurora" },
    });

    expect(loaded.diagnostics.source).toBe("legacy");
    expect(loaded.diagnostics.warnings).toHaveLength(0);

    const profile = loaded.document.profiles[0];
    expect(profile.themeRef?.themeId).toBe("aurora");

    const usage = profile.screens.find((s) => s.id === "screen-usage");
    const shelf = profile.screens.find((s) => s.kind === "shelf");
    expect(usage).toBeDefined();
    expect(usage?.widgets.find((w) => w.source.targetId === "antigravity")?.hidden).toBe(true);
    expect(usage?.widgets.find((w) => w.source.targetId === "claude")?.frame.w).toBe(12);
    expect(shelf?.shelf?.retentionDays).toBe(14);
  });

  it("round-trips persisted document and preferences through localStorage adapter", () => {
    const map = new Map<string, string>();
    const fakeStorage = {
      getItem: (k: string) => map.get(k) ?? null,
      setItem: (k: string, v: string) => {
        map.set(k, v);
      },
      removeItem: (k: string) => {
        map.delete(k);
      },
    };
    const adapter = createLocalStorageLayoutAdapter("test.key", fakeStorage);
    const doc = createDefaultLayoutDocument("windows");

    adapter.save(doc, {
      panelWidth: 512,
      hiddenScreenIdsByProfile: { "profile-default": ["screen-shelf"] },
      defaultScreenIdByProfile: { "profile-default": "screen-usage" },
      defaultProfileId: "profile-default",
    });

    const loaded = loadLayoutState({ adapter });
    expect(loaded.diagnostics.source).toBe("persisted");
    expect(loaded.preferences.panelWidth).toBe(512);
    expect(loaded.preferences.hiddenScreenIdsByProfile["profile-default"]).toEqual(["screen-shelf"]);
  });

  it("accepts raw portable LayoutDocument JSON directly", () => {
    const rawDoc = encodeLayoutDocument(createDefaultLayoutDocument("macos"));
    const adapter = createMemoryLayoutAdapter(rawDoc);
    const loaded = loadLayoutState({ adapter });
    expect(loaded.diagnostics.source).toBe("persisted");
    expect(loaded.document.profiles[0].screens.some((s) => s.builtInRole === "dashboard")).toBe(true);
  });

  it("recovers safely from corrupted JSON and unsupported schema versions without throwing", () => {
    const corruptAdapter = createMemoryLayoutAdapter("{not-valid-json");
    const recoveredLegacy = loadLayoutState({ adapter: corruptAdapter, legacySettings });
    expect(recoveredLegacy.diagnostics.source).toBe("legacy");
    expect(recoveredLegacy.diagnostics.recoveredFromError).toBeTruthy();

    const futureSchemaAdapter = createMemoryLayoutAdapter(
      JSON.stringify({ schemaVersion: 99, documentId: "future", activeProfileId: "p1", profiles: [] }),
    );
    const recoveredDefault = loadLayoutState({ adapter: futureSchemaAdapter });
    expect(recoveredDefault.diagnostics.source).toBe("default");
    expect(recoveredDefault.diagnostics.recoveredFromError).toContain("Unsupported layout schema version");
  });

  it("guarantees at least one visible screen per profile in preferences", () => {
    const doc = createDefaultLayoutDocument("windows");
    const allScreenIds = doc.profiles[0].screens.map((s) => s.id);
    const prefs = normalizeWorkspacePreferences(
      {
        panelWidth: 9999,
        hiddenScreenIdsByProfile: { "profile-default": allScreenIds },
        defaultScreenIdByProfile: { "profile-default": "screen-usage" },
      },
      doc,
    );

    expect(prefs.panelWidth).toBe(760);
    expect(prefs.hiddenScreenIdsByProfile["profile-default"]).not.toContain("screen-usage");
    expect(prefs.hiddenScreenIdsByProfile["profile-default"].length).toBeLessThan(allScreenIds.length);
  });
});
