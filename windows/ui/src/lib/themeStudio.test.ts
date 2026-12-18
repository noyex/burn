import { describe, expect, it } from "vitest";
import { demoDuplicateTheme, demoSaveThemeNew } from "./demo";
import { DEFAULT_LOOK, lookToCssVars } from "./theme.svelte";
import {
  auditContrast,
  builtinTokenHex,
  contrastRatio,
  extractPaletteFromRgba,
  generateOppositeAppearance,
  readableInk,
  shufflePalette,
} from "./themeColor";
import { resolveScopedLook, scopedCssVars } from "./themeScope.svelte";
import {
  clearScopeOverrides,
  compileDraftToLook,
  countScopeEntries,
  createDraftHistory,
  isDraftDirty,
  parseImportedThemeJson,
  pushDraft,
  redoDraft,
  setScopeResetTarget,
  slugifyId,
  undoDraft,
  updateScopeLayer,
  type ThemeDocument,
} from "./themeStudio";

describe("themeColor", () => {
  it("computes WCAG contrast ratios and detects failing pairs", () => {
    expect(contrastRatio("#000000", "#FFFFFF")).toBeCloseTo(21, 1);
    expect(contrastRatio("#777777", "#777777")).toBeCloseTo(1, 2);
    expect(readableInk("#FFFFFF")).toBe("#141414");
    expect(readableInk("#101010")).toBe("#FFFFFF");

    // Built-in defaults have readable primary fills/inks.
    const defaultWarnings = auditContrast({}, false);
    expect(defaultWarnings.filter((w) => w.fillToken === "accent")).toHaveLength(0);

    // Low-contrast accent override triggers an actionable warning.
    const lowContrast = auditContrast({ accent: "#EEEEEE", "accent-ink": "#DDDDDD" }, false);
    const accentWarn = lowContrast.find((w) => w.fillToken === "accent");
    expect(accentWarn).toBeDefined();
    expect(accentWarn!.ratio).toBeLessThan(2);
    expect(accentWarn!.suggestedInk).toBe("#141414");
  });

  it("shuffles palettes while preserving locked tokens and readable inks", () => {
    const locked = new Set(["accent", "coral"]);
    const current = { accent: "#123456", coral: "#ABCDEF" };
    const shuffled = shufflePalette(current, false, locked, 42);
    expect(shuffled["accent"]).toBe("#123456");
    expect(shuffled["coral"]).toBe("#ABCDEF");
    expect(shuffled["lavender"]).not.toBeUndefined();
    expect(contrastRatio(shuffled["accent-ink"], shuffled["accent"])).toBeGreaterThanOrEqual(4.5);
    expect(contrastRatio(shuffled["text"], shuffled["surface"])).toBeGreaterThanOrEqual(4.5);
  });

  it("generates readable opposite appearance variants (light <-> dark)", () => {
    const lightSrc = {
      surface: "#FAF7F2",
      neutral: "#EFEAE2",
      text: "#181512",
      accent: "#3B82F6",
      coral: "#D97757",
      mono: "#141414",
      lavender: "#A78BFA",
      sky: "#38BDF8",
    };
    const darkVariant = generateOppositeAppearance(lightSrc, false);
    expect(contrastRatio(darkVariant["text"], darkVariant["surface"])).toBeGreaterThanOrEqual(7);
    expect(contrastRatio(darkVariant["accent-ink"], darkVariant["accent"])).toBeGreaterThanOrEqual(4.5);
    expect(contrastRatio(darkVariant["mono-ink"], darkVariant["mono"])).toBeGreaterThanOrEqual(7);

    const lightBack = generateOppositeAppearance(darkVariant, true);
    expect(contrastRatio(lightBack["text"], lightBack["surface"])).toBeGreaterThanOrEqual(7);
    expect(contrastRatio(lightBack["accent-ink"], lightBack["accent"])).toBeGreaterThanOrEqual(4.5);
  });

  it("extracts distinct dominant swatches from local RGBA pixels", () => {
    const width = 16;
    const height = 16;
    const pixels = new Uint8ClampedArray(width * height * 4);
    for (let i = 0; i < width * height; i++) {
      const idx = i * 4;
      if (i < 96) {
        pixels[idx] = 230;
        pixels[idx + 1] = 65;
        pixels[idx + 2] = 45;
      } else if (i < 176) {
        pixels[idx] = 35;
        pixels[idx + 1] = 160;
        pixels[idx + 2] = 220;
      } else {
        pixels[idx] = 25;
        pixels[idx + 1] = 28;
        pixels[idx + 2] = 38;
      }
      pixels[idx + 3] = 255;
    }
    const result = extractPaletteFromRgba(pixels, width, height);
    expect(result.swatches.length).toBeGreaterThanOrEqual(3);
    expect(contrastRatio(result.light["text"], result.light["surface"])).toBeGreaterThanOrEqual(4.5);
    expect(contrastRatio(result.dark["text"], result.dark["surface"])).toBeGreaterThanOrEqual(4.5);
  });
});

describe("themeStudio and scoped resolution", () => {
  it("compiles extended styling sections into CSS custom properties and preserves defaults", () => {
    const defaultVars = lookToCssVars(DEFAULT_LOOK, false);
    expect(defaultVars["--radius"]).toBe("14px");
    expect(defaultVars["--block-padding"]).toBe("12px");
    expect(defaultVars["--border-width"]).toBe("0.5px");
    expect(defaultVars["--border-style"]).toBe("solid");
    expect(defaultVars["--surface-opacity"]).toBe("1");
    expect(defaultVars["--block-backdrop"]).toBe("none");

    const doc: ThemeDocument = {
      name: "Loud Studio",
      colors: { accent: "#FF00FF" },
      shape: { radius: 0, pill: 0, gap: 10 },
      typography: { scale: 1.25, "display-scale": 1.3, weight: "bold", "display-weight": "medium", "tabular-numbers": false },
      spacing: { density: "compact", padding: 10, "item-gap": 6 },
      borders: { width: 2, style: "dashed", color: "accent", opacity: 0.5 },
      effects: { shadow: "none", material: "glass", blur: 24, opacity: 0.9 },
      motion: { preset: "none", "duration-scale": 0, "animated-patterns": false },
      meters: { style: "ring", "chart-style": "area", thickness: 10, radius: 4, "track-opacity": 0.3, "show-labels": false },
    };
    const look = compileDraftToLook(doc);
    const vars = lookToCssVars(look, false);
    expect(vars["--accent"]).toBe("#FF00FF");
    expect(vars["--accent-ink"]).toBe("#141414");
    expect(vars["--radius"]).toBe("0px");
    expect(vars["--pill"]).toBe("0px");
    expect(vars["--type-scale"]).toBe("1.25");
    expect(vars["--font-weight"]).toBe("700");
    expect(vars["--tabular-nums"]).toBe("normal");
    expect(vars["--border-style"]).toBe("dashed");
    expect(vars["--border-width"]).toBe("2px");
    expect(vars["--block-shadow"]).toBe("none");
    expect(vars["--block-backdrop"]).toContain("blur(24px)");
    expect(vars["--motion-scale"]).toBe("0");
    expect(look.meters.style).toBe("ring");
    expect(look.meters.chartStyle).toBe("area");
    expect(look.meters.showLabels).toBe(false);
  });

  it("resolves scoped overrides in screen < widget-type < widget-instance order with resets", () => {
    const doc: ThemeDocument = {
      colors: { coral: "#FF00FF" },
      shape: { radius: 18 },
      borders: { width: 2, style: "dashed", color: "accent" },
      backgrounds: {
        coral: {
          gradient: { colors: ["#FF00FF", "#00FFFF"], angle: 90 },
          pattern: { type: "dots", spacing: 6 },
        },
      },
      overrides: {
        screens: {
          usage: { shape: { radius: 10 }, meters: { style: "segmented" } },
        },
        "widget-types": {
          "provider-card": { meters: { style: "ring", "chart-style": "line" } },
        },
        "widget-instances": {
          claude: {
            reset: ["colors.coral", "backgrounds.coral.pattern", "borders"],
            shape: { radius: 4 },
          },
        },
      },
    };
    const globalLook = compileDraftToLook(doc);

    const screenOnly = resolveScopedLook(globalLook, { screen: "usage" });
    expect(screenOnly.look.radius).toBe(10);
    expect(screenOnly.look.meters.style).toBe("segmented");
    expect(screenOnly.origins["shape.radius"]).toBe("screen:usage");

    const widgetInst = resolveScopedLook(globalLook, {
      screen: "usage",
      widgetType: "provider-card",
      widgetInstance: "claude",
    });
    expect(widgetInst.look.radius).toBe(4);
    expect(widgetInst.origins["shape.radius"]).toBe("widget-instance:claude");
    expect(widgetInst.look.meters.style).toBe("ring");
    expect(widgetInst.origins["meters.style"]).toBe("widget-type:provider-card");
    // Reset restored coral color & borders back to built-in default while preserving gradient!
    expect(widgetInst.look.light["coral"]).toBeUndefined();
    expect(widgetInst.look.borders.style).toBe("solid");
    expect(widgetInst.look.borders.width).toBe(0.5);
    expect(widgetInst.look.backgrounds["coral"]?.gradient).toBeDefined();
    expect(widgetInst.look.backgrounds["coral"]?.pattern).toBeUndefined();

    // Scoped CSS diff restores actual built-in coral hex rather than CSS `initial`.
    const diff = scopedCssVars(globalLook, widgetInst, false);
    expect(diff["--coral"]).toBe(builtinTokenHex("coral", false));
    expect(diff["--radius"]).toBe("4px");
  });

  it("supports undo/redo history, scope editing helpers, import validation and non-overwriting demo saves", () => {
    let h = createDraftHistory({ name: "Start" });
    expect(isDraftDirty(h)).toBe(false);

    const edited = updateScopeLayer(h.present, { kind: "widget-instance", id: "claude" }, (l) => {
      l.shape = { radius: 6 };
    });
    h = pushDraft(h, edited);
    expect(isDraftDirty(h)).toBe(true);
    expect(countScopeEntries(h.present, { kind: "widget-instance", id: "claude" })).toBe(1);

    const withReset = setScopeResetTarget(h.present, { kind: "widget-instance", id: "claude" }, "borders", true);
    h = pushDraft(h, withReset);
    expect(countScopeEntries(h.present, { kind: "widget-instance", id: "claude" })).toBe(2);

    h = undoDraft(h);
    expect(countScopeEntries(h.present, { kind: "widget-instance", id: "claude" })).toBe(1);
    h = redoDraft(h);
    expect(countScopeEntries(h.present, { kind: "widget-instance", id: "claude" })).toBe(2);

    const cleared = clearScopeOverrides(h.present, { kind: "widget-instance", id: "claude" });
    expect(cleared.overrides).toBeUndefined();

    expect(parseImportedThemeJson("not json").ok).toBe(false);
    expect(parseImportedThemeJson("[]").ok).toBe(false);
    expect(parseImportedThemeJson('{"name":"Imported"}').ok).toBe(true);
    expect(slugifyId("My Cool Theme!!")).toBe("my-cool-theme");

    const first = demoSaveThemeNew("aurora", { name: "Aurora New" });
    expect(first.id).not.toBe("aurora");
    const dup = demoDuplicateTheme("aurora");
    expect(dup.id).toContain("aurora-copy");
  });
});
