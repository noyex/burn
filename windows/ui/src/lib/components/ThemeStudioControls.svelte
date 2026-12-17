<!--
  Theme Studio progressive controls for Shape & Spacing, Typography & Fonts, Borders & Effects,
  and Meters, Charts & Motion. Displays scope inheritance hints and per-section reset actions.
-->
<script lang="ts">
  import { PAINT_TOKEN_KEYS, builtinTokenHex, parseHex, toOpaqueHex } from "../themeColor";
  import type { NormalizedThemeLook } from "../theme.svelte";
  import {
    clearSection,
    firstFontFamily,
    getScopeLayer,
    normalizeResetList,
    setScopeResetTarget,
    updateScopeLayer,
    type StudioScope,
    type ThemeDocument,
    type ThemeLayerDoc,
  } from "../themeStudio";
  import { tip } from "../tip.svelte";
  import type {
    ThemeBorderStyleKind,
    ThemeChartStyleKind,
    ThemeDensity,
    ThemeDisplayFontWeight,
    ThemeFontWeight,
    ThemeMaterial,
    ThemeMeterStyleKind,
    ThemeMotionPreset,
    ThemeShadowLevel,
  } from "../types";
  import Segmented from "./Segmented.svelte";
  import Select from "./Select.svelte";
  import Switch from "./Switch.svelte";

  export type ControlsTab = "shape" | "type" | "surface" | "meters";

  let {
    tab,
    doc,
    scope,
    resolved,
    installedFonts,
    onChange,
  }: {
    tab: ControlsTab;
    doc: ThemeDocument;
    scope: StudioScope;
    resolved: NormalizedThemeLook;
    installedFonts: string[];
    onChange: (next: ThemeDocument) => void;
  } = $props();

  const layer = $derived(getScopeLayer(doc, scope));
  const resets = $derived(normalizeResetList(layer.reset));

  const FONT_OPTIONS = $derived([
    { id: "", label: "Burn default (Bricolage)" },
    ...installedFonts.map((f) => ({ id: f, label: f })),
  ]);

  const PAINT_OPTIONS = [
    { id: "", label: "Default" },
    ...PAINT_TOKEN_KEYS.map((k) => ({ id: k, label: k })),
  ];

  function patch(mutate: (l: ThemeLayerDoc) => void) {
    onChange(updateScopeLayer(doc, scope, mutate));
  }

  function resetSection(section: keyof ThemeLayerDoc) {
    onChange(clearSection(doc, scope, section));
  }

  function toggleBuiltInReset(target: string) {
    onChange(setScopeResetTarget(doc, scope, target, !resets.includes(target)));
  }

  const paintPreviewHex = (paint: string | undefined, fallbackToken: string) => {
    if (!paint) return toOpaqueHex(builtinTokenHex(fallbackToken, false) ?? "");
    return parseHex(paint) ? toOpaqueHex(paint) : toOpaqueHex(builtinTokenHex(paint, false) ?? "");
  };

  const textFontValue = $derived(firstFontFamily(layer.fonts?.text) ?? resolved.textFont ?? "");
  const displayFontValue = $derived(firstFontFamily(layer.fonts?.display) ?? resolved.displayFont ?? "");
</script>

{#snippet sectionHead(title: string, sectionKey: keyof ThemeLayerDoc, resetKey: string)}
  <div class="card-head">
    <span class="card-title">{title}</span>
    <div class="head-actions">
      {#if scope.kind !== "global"}
        <button
          class="mini-btn"
          class:active={resets.includes(resetKey)}
          onclick={() => toggleBuiltInReset(resetKey)}
          use:tip={`Reset ${title.toLowerCase()} in this scope back to Burn defaults`}
        >
          {resets.includes(resetKey) ? "Resetting" : "Built-in"}
        </button>
      {/if}
      {#if layer[sectionKey] != null}
        <button class="mini-btn" onclick={() => resetSection(sectionKey)} use:tip={"Clear local override"}>
          {scope.kind === "global" ? "Reset" : "Inherit"}
        </button>
      {/if}
    </div>
  </div>
{/snippet}

<div class="section">
  {#if tab === "shape"}
    <div class="card">
      {@render sectionHead("Shape", "shape", "shape")}
      <div class="field-row">
        <span class="label">Block radius</span>
        <input
          type="range"
          min="0"
          max="24"
          step="1"
          value={resolved.radius}
          oninput={(e) => patch((l) => ((l.shape ??= {}).radius = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.radius}px</span>
      </div>
      <div class="field-row">
        <span class="label">Block gap</span>
        <input
          type="range"
          min="2"
          max="12"
          step="1"
          value={resolved.gap}
          oninput={(e) => patch((l) => ((l.shape ??= {}).gap = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.gap}px</span>
      </div>
      <div class="field-row">
        <span class="label">Pill corners</span>
        <Segmented
          tone="neutral"
          options={["0", "6", "999"]}
          selected={resolved.pill === 0 ? "0" : resolved.pill <= 12 ? "6" : "999"}
          label={(v) => (v === "0" ? "Square" : v === "6" ? "Soft" : "Round")}
          ariaLabel="Pill radius preset"
          onSelect={(v) => patch((l) => ((l.shape ??= {}).pill = Number(v)))}
        />
      </div>
    </div>

    <div class="card">
      {@render sectionHead("Spacing & density", "spacing", "spacing")}
      <div class="field-row">
        <span class="label">Density</span>
        <Segmented
          tone="neutral"
          options={["compact", "comfortable", "spacious"] as ThemeDensity[]}
          selected={resolved.spacing.density}
          label={(v) => v[0].toUpperCase() + v.slice(1)}
          ariaLabel="Visual density"
          onSelect={(v) => patch((l) => ((l.spacing ??= {}).density = v))}
        />
      </div>
      <div class="field-row">
        <span class="label">Inner padding</span>
        <input
          type="range"
          min="4"
          max="28"
          step="1"
          value={resolved.spacing.padding}
          oninput={(e) => patch((l) => ((l.spacing ??= {}).padding = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.spacing.padding}px</span>
      </div>
      <div class="field-row">
        <span class="label">Item gap</span>
        <input
          type="range"
          min="2"
          max="20"
          step="1"
          value={resolved.spacing.itemGap}
          oninput={(e) => patch((l) => ((l.spacing ??= {})["item-gap"] = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.spacing.itemGap}px</span>
      </div>
    </div>
  {:else if tab === "type"}
    <div class="card">
      {@render sectionHead("Fonts", "fonts", "fonts")}
      <div class="field-row">
        <span class="label">Text font</span>
        <Select
          label="Text font"
          value={installedFonts.includes(textFontValue) ? textFontValue : ""}
          options={FONT_OPTIONS}
          onChange={(v) =>
            patch((l) => {
              l.fonts ??= {};
              if (v) l.fonts.text = v;
              else delete l.fonts.text;
            })}
        />
      </div>
      <div class="field-row">
        <span class="label">Display font</span>
        <Select
          label="Display font"
          value={installedFonts.includes(displayFontValue) ? displayFontValue : ""}
          options={FONT_OPTIONS}
          onChange={(v) =>
            patch((l) => {
              l.fonts ??= {};
              if (v) l.fonts.display = v;
              else delete l.fonts.display;
            })}
        />
      </div>
    </div>

    <div class="card">
      {@render sectionHead("Typography", "typography", "typography")}
      <div class="field-row">
        <span class="label">Text scale</span>
        <input
          type="range"
          min="0.75"
          max="1.5"
          step="0.05"
          value={resolved.typography.scale}
          oninput={(e) => patch((l) => ((l.typography ??= {}).scale = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{Math.round(resolved.typography.scale * 100)}%</span>
      </div>
      <div class="field-row">
        <span class="label">Number scale</span>
        <input
          type="range"
          min="0.75"
          max="1.6"
          step="0.05"
          value={resolved.typography.displayScale}
          oninput={(e) => patch((l) => ((l.typography ??= {})["display-scale"] = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{Math.round(resolved.typography.displayScale * 100)}%</span>
      </div>
      <div class="field-row">
        <span class="label">Body weight</span>
        <Select
          label="Body weight"
          value={resolved.typography.weight}
          options={[
            { id: "regular", label: "Regular" },
            { id: "medium", label: "Medium" },
            { id: "semibold", label: "Semibold" },
            { id: "bold", label: "Bold" },
          ]}
          onChange={(v) => patch((l) => ((l.typography ??= {}).weight = v as ThemeFontWeight))}
        />
      </div>
      <div class="field-row">
        <span class="label">Number weight</span>
        <Select
          label="Display weight"
          value={resolved.typography.displayWeight}
          options={[
            { id: "medium", label: "Medium" },
            { id: "semibold", label: "Semibold" },
            { id: "bold", label: "Bold" },
            { id: "heavy", label: "Heavy" },
          ]}
          onChange={(v) => patch((l) => ((l.typography ??= {})["display-weight"] = v as ThemeDisplayFontWeight))}
        />
      </div>
      <div class="field-row">
        <span class="label">Tabular numbers</span>
        <button
          class="sw-btn"
          role="switch"
          aria-checked={resolved.typography.tabularNumbers}
          aria-label="Tabular numbers"
          onclick={() => patch((l) => ((l.typography ??= {})["tabular-numbers"] = !resolved.typography.tabularNumbers))}
        >
          <Switch on={resolved.typography.tabularNumbers} />
        </button>
      </div>
    </div>
  {:else if tab === "surface"}
    <div class="card">
      {@render sectionHead("Borders", "borders", "borders")}
      <div class="field-row">
        <span class="label">Style</span>
        <Segmented
          tone="neutral"
          options={["none", "solid", "dashed"] as ThemeBorderStyleKind[]}
          selected={resolved.borders.style}
          label={(v) => v[0].toUpperCase() + v.slice(1)}
          ariaLabel="Border style"
          onSelect={(v) => patch((l) => ((l.borders ??= {}).style = v))}
        />
      </div>
      <div class="field-row">
        <span class="label">Width</span>
        <input
          type="range"
          min="0"
          max="4"
          step="0.5"
          value={resolved.borders.width}
          oninput={(e) => patch((l) => ((l.borders ??= {}).width = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.borders.width}px</span>
      </div>
      <div class="field-row">
        <span class="label">Color</span>
        <Select
          label="Border color token"
          value={PAINT_TOKEN_KEYS.includes(layer.borders?.color ?? "") ? (layer.borders?.color ?? "") : ""}
          options={PAINT_OPTIONS}
          onChange={(v) =>
            patch((l) => {
              l.borders ??= {};
              if (v) l.borders.color = v;
              else delete l.borders.color;
            })}
        />
        <label class="color-well" use:tip={"Custom border hex"}>
          <span
            class="well-swatch"
            style:background={layer.borders?.color ? (parseHex(layer.borders.color) ? layer.borders.color : `var(--${layer.borders.color})`) : "var(--hairline)"}
          ></span>
          <input
            type="color"
            value={paintPreviewHex(layer.borders?.color, "text")}
            aria-label="Border custom hex"
            oninput={(e) => patch((l) => ((l.borders ??= {}).color = e.currentTarget.value.toUpperCase()))}
          />
        </label>
      </div>
      <div class="field-row">
        <span class="label">Opacity</span>
        <input
          type="range"
          min="0"
          max="1"
          step="0.05"
          value={resolved.borders.opacity}
          oninput={(e) => patch((l) => ((l.borders ??= {}).opacity = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{Math.round(resolved.borders.opacity * 100)}%</span>
      </div>
    </div>

    <div class="card">
      {@render sectionHead("Effects & material", "effects", "effects")}
      <div class="field-row">
        <span class="label">Material</span>
        <Segmented
          tone="neutral"
          options={["solid", "translucent", "glass"] as ThemeMaterial[]}
          selected={resolved.effects.material}
          label={(v) => v[0].toUpperCase() + v.slice(1)}
          ariaLabel="Surface material"
          onSelect={(v) => patch((l) => ((l.effects ??= {}).material = v))}
        />
      </div>
      <div class="field-row">
        <span class="label">Shadow</span>
        <Select
          label="Shadow preset"
          value={resolved.effects.shadow}
          options={[
            { id: "none", label: "None" },
            { id: "subtle", label: "Subtle" },
            { id: "medium", label: "Medium" },
            { id: "strong", label: "Strong" },
          ]}
          onChange={(v) => patch((l) => ((l.effects ??= {}).shadow = v as ThemeShadowLevel))}
        />
      </div>
      <div class="field-row">
        <span class="label">Shadow blur</span>
        <input
          type="range"
          min="0"
          max="48"
          step="1"
          value={resolved.effects.shadowRadius}
          oninput={(e) => patch((l) => ((l.effects ??= {})["shadow-radius"] = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.effects.shadowRadius}px</span>
      </div>
      <div class="field-row">
        <span class="label">Shadow offset</span>
        <input
          type="range"
          min="-16"
          max="24"
          step="1"
          value={resolved.effects.shadowY}
          oninput={(e) => patch((l) => ((l.effects ??= {})["shadow-y"] = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.effects.shadowY}px</span>
      </div>
      <div class="field-row">
        <span class="label">Shadow alpha</span>
        <input
          type="range"
          min="0"
          max="1"
          step="0.05"
          value={resolved.effects.shadowOpacity}
          oninput={(e) => patch((l) => ((l.effects ??= {})["shadow-opacity"] = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{Math.round(resolved.effects.shadowOpacity * 100)}%</span>
      </div>
      <div class="field-row">
        <span class="label">Backdrop blur</span>
        <input
          type="range"
          min="0"
          max="40"
          step="1"
          value={resolved.effects.blur}
          oninput={(e) => patch((l) => ((l.effects ??= {}).blur = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.effects.blur}px</span>
      </div>
      <div class="field-row">
        <span class="label">Surface opacity</span>
        <input
          type="range"
          min="0.2"
          max="1"
          step="0.05"
          value={resolved.effects.opacity}
          oninput={(e) => patch((l) => ((l.effects ??= {}).opacity = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{Math.round(resolved.effects.opacity * 100)}%</span>
      </div>
    </div>
  {:else if tab === "meters"}
    <div class="card">
      {@render sectionHead("Meters & charts", "meters", "meters")}
      <div class="field-row">
        <span class="label">Meter style</span>
        <Select
          label="Meter style"
          value={resolved.meters.style}
          options={[
            { id: "bar", label: "Bar" },
            { id: "segmented", label: "Segmented" },
            { id: "ring", label: "Ring" },
            { id: "minimal", label: "Minimal" },
          ]}
          onChange={(v) => patch((l) => ((l.meters ??= {}).style = v as ThemeMeterStyleKind))}
        />
      </div>
      <div class="field-row">
        <span class="label">Chart style</span>
        <Segmented
          tone="neutral"
          options={["bar", "line", "area", "spark"] as ThemeChartStyleKind[]}
          selected={resolved.meters.chartStyle}
          label={(v) => v[0].toUpperCase() + v.slice(1)}
          ariaLabel="Spend chart style"
          onSelect={(v) => patch((l) => ((l.meters ??= {})["chart-style"] = v))}
        />
      </div>
      <div class="field-row">
        <span class="label">Thickness</span>
        <input
          type="range"
          min="2"
          max="20"
          step="1"
          value={resolved.meters.thickness}
          oninput={(e) => patch((l) => ((l.meters ??= {}).thickness = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.meters.thickness}px</span>
      </div>
      <div class="field-row">
        <span class="label">Track opacity</span>
        <input
          type="range"
          min="0"
          max="1"
          step="0.02"
          value={resolved.meters.trackOpacity}
          oninput={(e) => patch((l) => ((l.meters ??= {})["track-opacity"] = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{Math.round(resolved.meters.trackOpacity * 100)}%</span>
      </div>
      <div class="field-row">
        <span class="label">Meter radius</span>
        <Segmented
          tone="neutral"
          options={["0", "4", "999"]}
          selected={resolved.meters.radius === 0 ? "0" : resolved.meters.radius <= 12 ? "4" : "999"}
          label={(v) => (v === "0" ? "Sharp" : v === "4" ? "Soft" : "Round")}
          ariaLabel="Meter corner radius"
          onSelect={(v) => patch((l) => ((l.meters ??= {}).radius = Number(v)))}
        />
      </div>
      <div class="field-row">
        <span class="label">Fill override</span>
        <Select
          label="Meter fill token"
          value={PAINT_TOKEN_KEYS.includes(layer.meters?.fill ?? "") ? (layer.meters?.fill ?? "") : ""}
          options={PAINT_OPTIONS}
          onChange={(v) =>
            patch((l) => {
              l.meters ??= {};
              if (v) l.meters.fill = v;
              else delete l.meters.fill;
            })}
        />
        <label class="color-well" use:tip={"Custom meter fill hex"}>
          <span class="well-swatch" style:background={paintPreviewHex(layer.meters?.fill, "accent")}></span>
          <input
            type="color"
            value={paintPreviewHex(layer.meters?.fill, "accent")}
            aria-label="Meter fill custom hex"
            oninput={(e) => patch((l) => ((l.meters ??= {}).fill = e.currentTarget.value.toUpperCase()))}
          />
        </label>
      </div>
      <div class="field-row">
        <span class="label">Track override</span>
        <Select
          label="Meter track token"
          value={PAINT_TOKEN_KEYS.includes(layer.meters?.track ?? "") ? (layer.meters?.track ?? "") : ""}
          options={PAINT_OPTIONS}
          onChange={(v) =>
            patch((l) => {
              l.meters ??= {};
              if (v) l.meters.track = v;
              else delete l.meters.track;
            })}
        />
        <label class="color-well" use:tip={"Custom meter track hex"}>
          <span class="well-swatch" style:background={paintPreviewHex(layer.meters?.track, "secondary")}></span>
          <input
            type="color"
            value={paintPreviewHex(layer.meters?.track, "secondary")}
            aria-label="Meter track custom hex"
            oninput={(e) => patch((l) => ((l.meters ??= {}).track = e.currentTarget.value.toUpperCase()))}
          />
        </label>
      </div>
      <div class="field-row">
        <span class="label">Show labels</span>
        <button
          class="sw-btn"
          role="switch"
          aria-checked={resolved.meters.showLabels}
          aria-label="Show meter and chart labels"
          onclick={() => patch((l) => ((l.meters ??= {})["show-labels"] = !resolved.meters.showLabels))}
        >
          <Switch on={resolved.meters.showLabels} />
        </button>
      </div>
    </div>

    <div class="card">
      {@render sectionHead("Motion", "motion", "motion")}
      <div class="field-row">
        <span class="label">Preset</span>
        <Segmented
          tone="neutral"
          options={["none", "subtle", "standard", "snappy"] as ThemeMotionPreset[]}
          selected={resolved.motion.preset}
          label={(v) => v[0].toUpperCase() + v.slice(1)}
          ariaLabel="Motion preset"
          onSelect={(v) => patch((l) => ((l.motion ??= {}).preset = v))}
        />
      </div>
      <div class="field-row">
        <span class="label">Speed scale</span>
        <input
          type="range"
          min="0"
          max="2"
          step="0.1"
          value={resolved.motion.durationScale}
          oninput={(e) => patch((l) => ((l.motion ??= {})["duration-scale"] = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{resolved.motion.durationScale.toFixed(1)}x</span>
      </div>
      <div class="field-row">
        <span class="label">Animated patterns</span>
        <button
          class="sw-btn"
          role="switch"
          aria-checked={resolved.motion.animatedPatterns}
          aria-label="Allow animated background patterns"
          onclick={() => patch((l) => ((l.motion ??= {})["animated-patterns"] = !resolved.motion.animatedPatterns))}
        >
          <Switch on={resolved.motion.animatedPatterns} />
        </button>
      </div>
      <div class="field-row">
        <span class="label">Respect Reduce Motion</span>
        <button
          class="sw-btn"
          role="switch"
          aria-checked={resolved.motion.respectReduceMotion}
          aria-label="Respect system Reduce Motion"
          onclick={() => patch((l) => ((l.motion ??= {})["respect-reduce-motion"] = !resolved.motion.respectReduceMotion))}
        >
          <Switch on={resolved.motion.respectReduceMotion} />
        </button>
      </div>
    </div>
  {/if}
</div>

<style>
  .section {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .card {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding: 9px 10px;
    border-radius: var(--radius-small);
    background: var(--neutral);
  }
  .card-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
  }
  .card-title {
    font-size: 11.5px;
    font-weight: 700;
  }
  .head-actions {
    display: flex;
    align-items: center;
    gap: 4px;
  }
  .mini-btn {
    height: 22px;
    padding: 0 7px;
    border-radius: var(--pill);
    background: var(--surface);
    font-size: 10px;
    font-weight: 600;
  }
  .mini-btn:hover {
    background: var(--raised);
  }
  .mini-btn.active {
    background: var(--text);
    color: var(--base);
  }
  .field-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    font-size: 11px;
  }
  .label {
    flex: 1;
    min-width: 0;
    color: var(--secondary);
  }
  input[type="range"] {
    width: 100px;
    accent-color: var(--text);
  }
  .val {
    width: 36px;
    text-align: right;
    font-size: 10.5px;
    color: var(--text);
  }
  .sw-btn {
    display: grid;
    place-items: center;
  }
  .color-well {
    position: relative;
    width: 22px;
    height: 22px;
    flex: none;
    cursor: pointer;
  }
  .well-swatch {
    display: block;
    width: 22px;
    height: 22px;
    border-radius: 50%;
    box-shadow: inset 0 0 0 1px var(--hairline);
  }
  .color-well input {
    position: absolute;
    inset: 0;
    opacity: 0;
    width: 100%;
    height: 100%;
    cursor: pointer;
  }
</style>
