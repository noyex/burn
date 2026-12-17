<!--
  Theme Studio Art panel: block backgrounds (gradients, local PNG/JPEG images, static & animated
  patterns) per slot (`accent`, `coral`, `mono`, `lavender`, `sky`, `neutral`, `surface`), with
  per-layer scoped reset support.
-->
<script lang="ts">
  import { saveThemeImage } from "../api";
  import { PAINT_TOKEN_KEYS, builtinTokenHex, parseHex, toOpaqueHex } from "../themeColor";
  import {
    BACKGROUND_SLOTS,
    getScopeLayer,
    normalizeResetList,
    setScopeResetTarget,
    updateScopeLayer,
    type DraftBackground,
    type ImagePreviewEntry,
    type StudioScope,
    type ThemeDocument,
  } from "../themeStudio";
  import { tip } from "../tip.svelte";
  import type { ThemeBackgroundSlot, ThemePatternKind } from "../types";
  import Icons from "./Icons.svelte";
  import Select from "./Select.svelte";
  import Switch from "./Switch.svelte";

  let {
    doc,
    scope,
    images,
    onChange,
    onImageSaved,
  }: {
    doc: ThemeDocument;
    scope: StudioScope;
    images: string[];
    onChange: (next: ThemeDocument) => void;
    onImageSaved: (file: string, entry: ImagePreviewEntry) => void;
  } = $props();

  let slot = $state<ThemeBackgroundSlot>("accent");
  let uploadError = $state<string | null>(null);
  let fileInput: HTMLInputElement | undefined = $state();

  const layer = $derived(getScopeLayer(doc, scope));
  const currentBg = $derived<DraftBackground>(layer.backgrounds?.[slot] ?? {});
  const resets = $derived(normalizeResetList(layer.reset));

  const PATTERNS: { id: ThemePatternKind; label: string }[] = [
    { id: "dots", label: "Dots" },
    { id: "grid", label: "Grid" },
    { id: "lines", label: "Lines" },
    { id: "wave", label: "Wave (animated)" },
    { id: "level", label: "Level (animated)" },
    { id: "halftone", label: "Halftone (animated)" },
    { id: "rain", label: "Rain (animated)" },
  ];

  const FADES = [
    { id: "none", label: "None" },
    { id: "top", label: "Fade top" },
    { id: "bottom", label: "Fade bottom" },
  ];

  const PAINT_OPTIONS = [
    { id: "", label: "Default ink" },
    ...PAINT_TOKEN_KEYS.map((k) => ({ id: k, label: k })),
  ];

  function patchBg(mutate: (bg: DraftBackground) => void) {
    onChange(
      updateScopeLayer(doc, scope, (l) => {
        const bgs = (l.backgrounds ??= {});
        const entry: DraftBackground = { ...(bgs[slot] ?? {}) };
        mutate(entry);
        bgs[slot] = entry;
      }),
    );
  }

  function toggleGradient(on: boolean) {
    patchBg((bg) => {
      if (on) {
        const c1 = builtinTokenHex(slot, false) ?? toOpaqueHex("");
        const c2 = builtinTokenHex("coral", false) ?? toOpaqueHex("");
        bg.gradient = { colors: [c1, c2], angle: 135 };
      } else {
        delete bg.gradient;
      }
    });
  }

  function setGradientStop(index: number, value: string) {
    patchBg((bg) => {
      if (!bg.gradient) return;
      const colors = [...bg.gradient.colors];
      colors[index] = value;
      bg.gradient = { ...bg.gradient, colors };
    });
  }

  function addGradientStop() {
    patchBg((bg) => {
      if (!bg.gradient) return;
      const last = bg.gradient.colors[bg.gradient.colors.length - 1] ?? "accent";
      bg.gradient = { ...bg.gradient, colors: [...bg.gradient.colors, last] };
    });
  }

  function removeGradientStop(index: number) {
    patchBg((bg) => {
      if (!bg.gradient || bg.gradient.colors.length <= 2) return;
      bg.gradient = { ...bg.gradient, colors: bg.gradient.colors.filter((_, i) => i !== index) };
    });
  }

  function togglePattern(on: boolean) {
    patchBg((bg) => {
      if (on) {
        bg.pattern = { type: "dots", opacity: 0.25, spacing: 8, size: 1.5 };
      } else {
        delete bg.pattern;
      }
    });
  }

  function toggleImage(on: boolean) {
    patchBg((bg) => {
      if (on) {
        const first = images[0] ?? "";
        if (first) bg.image = { file: first, opacity: 0.45 };
        else fileInput?.click();
      } else {
        delete bg.image;
      }
    });
  }

  async function onUploadImage(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    const file = input.files?.[0];
    input.value = "";
    if (!file) return;
    uploadError = null;
    try {
      const dataUrl = await new Promise<string>((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve(String(reader.result ?? ""));
        reader.onerror = () => reject(new Error("Could not read image file."));
        reader.readAsDataURL(file);
      });
      const base64 = dataUrl.includes(",") ? dataUrl.split(",")[1] : dataUrl;
      const saved = await saveThemeImage(file.name, base64, dataUrl);
      onImageSaved(saved.file, { path: saved.path, version: saved.version });
      patchBg((bg) => {
        bg.image = { file: saved.file, opacity: bg.image?.opacity ?? 0.45 };
      });
    } catch (err) {
      uploadError = err instanceof Error ? err.message : "Could not save background image.";
    }
  }

  function hasSlotArt(s: ThemeBackgroundSlot): boolean {
    const bg = layer.backgrounds?.[s];
    return !!(bg?.gradient || bg?.image || bg?.pattern);
  }

  const paintPreviewHex = (paint: string | undefined) => {
    if (!paint) return toOpaqueHex(builtinTokenHex(slot, false) ?? "");
    return parseHex(paint) ? toOpaqueHex(paint) : toOpaqueHex(builtinTokenHex(paint, false) ?? "");
  };
</script>

<div class="section">
  <div class="slots" role="radiogroup" aria-label="Block slot">
    {#each BACKGROUND_SLOTS as s (s)}
      <button
        class="slot-pill"
        class:on={slot === s}
        role="radio"
        aria-checked={slot === s}
        onclick={() => (slot = s)}
      >
        <span class="slot-dot" style:background="var(--{s})"></span>
        <span>{s}</span>
        {#if hasSlotArt(s)}<span class="active-mark" aria-hidden="true"></span>{/if}
      </button>
    {/each}
  </div>

  <!-- Gradient layer -->
  <div class="card">
    <div class="card-head">
      <span class="card-title">Gradient</span>
      <div class="head-right">
        {#if scope.kind !== "global"}
          {@const key = `backgrounds.${slot}.gradient`}
          <button
            class="mini-btn"
            class:active={resets.includes(key)}
            onclick={() => onChange(setScopeResetTarget(doc, scope, key, !resets.includes(key)))}
            use:tip={"Reset inherited gradient for this slot"}
          >
            {resets.includes(key) ? "Resetting" : "Reset"}
          </button>
        {/if}
        <button class="sw-btn" role="switch" aria-checked={!!currentBg.gradient} aria-label="Enable gradient" onclick={() => toggleGradient(!currentBg.gradient)}>
          <Switch on={!!currentBg.gradient} />
        </button>
      </div>
    </div>

    {#if currentBg.gradient}
      <div class="field-row">
        <span class="label">Angle</span>
        <input
          type="range"
          min="-360"
          max="360"
          step="5"
          value={currentBg.gradient.angle ?? 180}
          oninput={(e) => patchBg((bg) => bg.gradient && (bg.gradient.angle = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{currentBg.gradient.angle ?? 180}°</span>
      </div>
      <div class="stops">
        {#each currentBg.gradient.colors as stop, i (i)}
          <div class="stop-row">
            <label class="color-well">
              <span class="well-swatch" style:background={parseHex(stop) ? stop : `var(--${stop})`}></span>
              <input
                type="color"
                value={paintPreviewHex(stop)}
                aria-label="Gradient stop {i + 1}"
                oninput={(e) => setGradientStop(i, e.currentTarget.value.toUpperCase())}
              />
            </label>
            <input
              class="text-in"
              type="text"
              value={stop}
              aria-label="Gradient stop {i + 1} value"
              onchange={(e) => setGradientStop(i, e.currentTarget.value.trim())}
            />
            {#if currentBg.gradient.colors.length > 2}
              <button class="icon-btn" aria-label="Remove stop" onclick={() => removeGradientStop(i)}>
                <Icons name="close" size={9} />
              </button>
            {/if}
          </div>
        {/each}
        <button class="mini-btn" onclick={addGradientStop}>+ Add stop</button>
      </div>
    {/if}
  </div>

  <!-- Image layer -->
  <div class="card">
    <div class="card-head">
      <span class="card-title">Background image</span>
      <div class="head-right">
        {#if scope.kind !== "global"}
          {@const key = `backgrounds.${slot}.image`}
          <button
            class="mini-btn"
            class:active={resets.includes(key)}
            onclick={() => onChange(setScopeResetTarget(doc, scope, key, !resets.includes(key)))}
          >
            {resets.includes(key) ? "Resetting" : "Reset"}
          </button>
        {/if}
        <button class="sw-btn" role="switch" aria-checked={!!currentBg.image} aria-label="Enable image" onclick={() => toggleImage(!currentBg.image)}>
          <Switch on={!!currentBg.image} />
        </button>
      </div>
    </div>

    <div class="img-actions">
      <button class="mini-btn" onclick={() => fileInput?.click()}>
        {currentBg.image ? "Replace PNG/JPEG" : "Choose PNG/JPEG"}
      </button>
      {#if images.length > 0}
        <Select
          label="Folder image"
          value={currentBg.image?.file ?? ""}
          options={[{ id: "", label: "Pick folder image…" }, ...images.map((f) => ({ id: f, label: f }))]}
          onChange={(file) => {
            if (!file) patchBg((bg) => delete bg.image);
            else patchBg((bg) => (bg.image = { file, opacity: bg.image?.opacity ?? 0.45 }));
          }}
        />
      {/if}
      <input bind:this={fileInput} class="sr-only" type="file" accept="image/png,image/jpeg" onchange={onUploadImage} />
    </div>
    {#if uploadError}<p class="error">{uploadError}</p>{/if}

    {#if currentBg.image}
      <div class="field-row">
        <span class="label">{currentBg.image.file}</span>
        <input
          type="range"
          min="0"
          max="1"
          step="0.05"
          value={currentBg.image.opacity ?? 1}
          oninput={(e) => patchBg((bg) => bg.image && (bg.image.opacity = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{Math.round((currentBg.image.opacity ?? 1) * 100)}%</span>
      </div>
    {/if}
  </div>

  <!-- Pattern layer -->
  <div class="card">
    <div class="card-head">
      <span class="card-title">Pattern</span>
      <div class="head-right">
        {#if scope.kind !== "global"}
          {@const key = `backgrounds.${slot}.pattern`}
          <button
            class="mini-btn"
            class:active={resets.includes(key)}
            onclick={() => onChange(setScopeResetTarget(doc, scope, key, !resets.includes(key)))}
          >
            {resets.includes(key) ? "Resetting" : "Reset"}
          </button>
        {/if}
        <button class="sw-btn" role="switch" aria-checked={!!currentBg.pattern} aria-label="Enable pattern" onclick={() => togglePattern(!currentBg.pattern)}>
          <Switch on={!!currentBg.pattern} />
        </button>
      </div>
    </div>

    {#if currentBg.pattern}
      <div class="field-row">
        <span class="label">Type</span>
        <Select
          label="Pattern type"
          value={currentBg.pattern.type}
          options={PATTERNS}
          onChange={(id) => patchBg((bg) => bg.pattern && (bg.pattern.type = id as ThemePatternKind))}
        />
      </div>
      <div class="field-row">
        <span class="label">Color</span>
        <Select
          label="Pattern color token"
          value={PAINT_TOKEN_KEYS.includes(currentBg.pattern.color ?? "") ? (currentBg.pattern.color ?? "") : ""}
          options={PAINT_OPTIONS}
          onChange={(id) =>
            patchBg((bg) => {
              if (!bg.pattern) return;
              if (id) bg.pattern.color = id;
              else delete bg.pattern.color;
            })}
        />
        <label class="color-well" use:tip={"Custom hex color"}>
          <span class="well-swatch" style:background={paintPreviewHex(currentBg.pattern.color)}></span>
          <input
            type="color"
            value={paintPreviewHex(currentBg.pattern.color)}
            aria-label="Pattern custom color"
            oninput={(e) => patchBg((bg) => bg.pattern && (bg.pattern.color = e.currentTarget.value.toUpperCase()))}
          />
        </label>
      </div>
      {#if ["wave", "level", "rain"].includes(currentBg.pattern.type)}
        <div class="field-row">
          <span class="label">Highlight</span>
          <label class="color-well" use:tip={"Highlight hex color"}>
            <span class="well-swatch" style:background={paintPreviewHex(currentBg.pattern.highlight ?? currentBg.pattern.color)}></span>
            <input
              type="color"
              value={paintPreviewHex(currentBg.pattern.highlight ?? currentBg.pattern.color)}
              aria-label="Pattern highlight color"
              oninput={(e) => patchBg((bg) => bg.pattern && (bg.pattern.highlight = e.currentTarget.value.toUpperCase()))}
            />
          </label>
          {#if currentBg.pattern.highlight}
            <button class="mini-btn" onclick={() => patchBg((bg) => bg.pattern && delete bg.pattern.highlight)}>Auto</button>
          {/if}
        </div>
      {/if}
      <div class="field-row">
        <span class="label">Opacity</span>
        <input
          type="range"
          min="0"
          max="1"
          step="0.05"
          value={currentBg.pattern.opacity ?? 0.25}
          oninput={(e) => patchBg((bg) => bg.pattern && (bg.pattern.opacity = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{Math.round((currentBg.pattern.opacity ?? 0.25) * 100)}%</span>
      </div>
      <div class="field-row">
        <span class="label">Spacing</span>
        <input
          type="range"
          min="3"
          max="64"
          step="1"
          value={currentBg.pattern.spacing ?? 8}
          oninput={(e) => patchBg((bg) => bg.pattern && (bg.pattern.spacing = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{currentBg.pattern.spacing ?? 8}</span>
      </div>
      <div class="field-row">
        <span class="label">Mark size</span>
        <input
          type="range"
          min="0.5"
          max="16"
          step="0.5"
          value={currentBg.pattern.size ?? 1.5}
          oninput={(e) => patchBg((bg) => bg.pattern && (bg.pattern.size = Number(e.currentTarget.value)))}
        />
        <span class="val tabular">{currentBg.pattern.size ?? 1.5}</span>
      </div>
      <div class="field-row">
        <span class="label">Fade</span>
        <Select
          label="Pattern fade"
          value={currentBg.pattern.fade ?? "none"}
          options={FADES}
          onChange={(id) =>
            patchBg((bg) => {
              if (!bg.pattern) return;
              if (id === "top" || id === "bottom") bg.pattern.fade = id;
              else delete bg.pattern.fade;
            })}
        />
      </div>
    {/if}
  </div>
</div>

<style>
  .section {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .slots {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
  }
  .slot-pill {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    height: 26px;
    padding: 0 8px;
    border-radius: var(--pill);
    background: var(--neutral);
    font-size: 11px;
    text-transform: capitalize;
  }
  .slot-pill.on {
    background: var(--text);
    color: var(--base);
    font-weight: 700;
  }
  .slot-dot {
    width: 10px;
    height: 10px;
    border-radius: 50%;
    box-shadow: inset 0 0 0 0.5px var(--hairline);
  }
  .active-mark {
    width: 4px;
    height: 4px;
    border-radius: 50%;
    background: currentColor;
  }
  .card {
    display: flex;
    flex-direction: column;
    gap: 7px;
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
  .head-right {
    display: flex;
    align-items: center;
    gap: 6px;
  }
  .sw-btn {
    display: grid;
    place-items: center;
  }
  .field-row {
    display: flex;
    align-items: center;
    gap: 8px;
    font-size: 11px;
  }
  .label {
    flex: 1;
    min-width: 0;
    color: var(--secondary);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  input[type="range"] {
    width: 108px;
    accent-color: var(--text);
  }
  .val {
    width: 34px;
    text-align: right;
    font-size: 10.5px;
    color: var(--text);
  }
  .stops {
    display: flex;
    flex-direction: column;
    gap: 5px;
  }
  .stop-row {
    display: flex;
    align-items: center;
    gap: 6px;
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
  .text-in {
    flex: 1;
    min-width: 0;
    height: 24px;
    padding: 0 7px;
    border: 0;
    border-radius: 5px;
    background: var(--surface);
    color: var(--text);
    font-family: ui-monospace, Consolas, monospace;
    font-size: 11px;
  }
  .mini-btn {
    align-self: flex-start;
    height: 24px;
    padding: 0 8px;
    border-radius: var(--pill);
    background: var(--surface);
    font-size: 10.5px;
    font-weight: 600;
  }
  .mini-btn:hover {
    background: var(--raised);
  }
  .mini-btn.active {
    background: var(--text);
    color: var(--base);
  }
  .img-actions {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
  }
  .icon-btn {
    display: grid;
    place-items: center;
    width: 22px;
    height: 22px;
    border-radius: var(--pill);
    color: var(--secondary);
  }
  .icon-btn:hover {
    background: var(--surface);
    color: var(--text);
  }
  .error {
    font-size: 11px;
    color: var(--danger);
  }
  .sr-only {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
  }
</style>
