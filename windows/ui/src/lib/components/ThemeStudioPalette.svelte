<!--
  Theme Studio Palette panel: core and extended color tokens, WCAG contrast audit with one-click
  auto readable ink, palette shuffle with token locks, light/dark variant generation and local
  image palette extraction.
-->
<script lang="ts">
  import { appearance } from "../appearance.svelte";
  import {
    FILL_INK_PAIRS,
    TOKEN_CATALOG,
    auditContrast,
    builtinTokenHex,
    extractPaletteFromImageFile,
    generateOppositeAppearance,
    parseHex,
    readableInk,
    shufflePalette,
    toOpaqueHex,
    type ExtractedPalette,
    type TokenDescriptor,
  } from "../themeColor";
  import {
    clearSection,
    getScopeLayer,
    normalizeResetList,
    setScopeResetTarget,
    updateScopeLayer,
    type AppearanceTarget,
    type StudioScope,
    type ThemeDocument,
  } from "../themeStudio";
  import { tip } from "../tip.svelte";
  import Icons from "./Icons.svelte";
  import Segmented from "./Segmented.svelte";

  let {
    doc,
    scope,
    resolvedColors,
    onChange,
  }: {
    doc: ThemeDocument;
    scope: StudioScope;
    /** Effective resolved color map for the active appearance (from scoped resolution). */
    resolvedColors: Record<string, string>;
    onChange: (next: ThemeDocument) => void;
  } = $props();

  let target = $state<AppearanceTarget>("colors");
  let showMore = $state(false);
  let locked = $state<string[]>([]);
  let extracted = $state<ExtractedPalette | null>(null);
  let extractError = $state<string | null>(null);
  let extractInput: HTMLInputElement | undefined = $state();

  const layer = $derived(getScopeLayer(doc, scope));
  const dark = $derived(target === "dark" ? true : target === "light" ? false : appearance.dark);
  const coreTokens = TOKEN_CATALOG.filter((t) => t.group === "core");
  const extraGroups: Array<{ title: string; tokens: TokenDescriptor[] }> = [
    { title: "Card & switcher inks", tokens: TOKEN_CATALOG.filter((t) => t.group === "ink") },
    { title: "Chrome & elevation", tokens: TOKEN_CATALOG.filter((t) => t.group === "chrome") },
    { title: "Alerts & taskbar", tokens: TOKEN_CATALOG.filter((t) => t.group === "alerts") },
  ];

  const warnings = $derived(auditContrast(resolvedColors, dark));
  const resets = $derived(normalizeResetList(layer.reset));
  const colorsReset = $derived(resets.includes("colors") || resets.includes("all"));

  function currentHex(token: string): string {
    const map = target === "light" ? layer.light : target === "dark" ? layer.dark : layer.colors;
    const direct = map?.[token];
    if (direct) return direct;
    const eff = resolvedColors[token];
    if (eff) return eff;
    return builtinTokenHex(token, dark) ?? toOpaqueHex("");
  }

  function isTokenSet(token: string): boolean {
    if (target === "light") return !!layer.light?.[token];
    if (target === "dark") return !!layer.dark?.[token];
    return !!layer.colors?.[token];
  }

  function setTokenColor(token: string, hex: string) {
    const parsed = parseHex(hex);
    if (!parsed) return;
    onChange(
      updateScopeLayer(doc, scope, (l) => {
        const bucket = target === "light" ? (l.light ??= {}) : target === "dark" ? (l.dark ??= {}) : (l.colors ??= {});
        bucket[token] = hex.toUpperCase();
        // If setting a shared color, clear conflicting appearance-specific value only if identical.
        if (target === "colors") {
          if (l.light?.[token]) delete l.light[token];
          if (l.dark?.[token]) delete l.dark[token];
        }
      }),
    );
  }

  function clearTokenColor(token: string) {
    onChange(
      updateScopeLayer(doc, scope, (l) => {
        if (target === "light") {
          if (l.light) delete l.light[token];
        } else if (target === "dark") {
          if (l.dark) delete l.dark[token];
        } else {
          if (l.colors) delete l.colors[token];
        }
      }),
    );
  }

  function toggleLock(token: string) {
    locked = locked.includes(token) ? locked.filter((t) => t !== token) : [...locked, token];
  }

  function applyAutoReadableInk() {
    onChange(
      updateScopeLayer(doc, scope, (l) => {
        const bucket = target === "light" ? (l.light ??= {}) : target === "dark" ? (l.dark ??= {}) : (l.colors ??= {});
        for (const [fill, ink] of FILL_INK_PAIRS) {
          const fillHex = bucket[fill] ?? resolvedColors[fill] ?? builtinTokenHex(fill, dark);
          if (fillHex) bucket[ink] = readableInk(fillHex);
        }
        for (const w of warnings) {
          bucket[w.inkToken] = w.suggestedInk;
        }
      }),
    );
  }

  function fixSingleContrast(inkToken: string, suggestedInk: string) {
    onChange(
      updateScopeLayer(doc, scope, (l) => {
        const bucket = target === "light" ? (l.light ??= {}) : target === "dark" ? (l.dark ??= {}) : (l.colors ??= {});
        bucket[inkToken] = suggestedInk;
      }),
    );
  }

  function runShuffle() {
    const generated = shufflePalette(resolvedColors, dark, new Set(locked));
    onChange(
      updateScopeLayer(doc, scope, (l) => {
        const bucket =
          target === "light"
            ? (l.light ??= {})
            : target === "dark"
              ? (l.dark ??= {})
              : dark
                ? (l.dark ??= {})
                : (l.light ??= {});
        for (const [token, hex] of Object.entries(generated)) {
          bucket[token] = hex;
        }
      }),
    );
  }

  function runGenerateOpposite(sourceDark: boolean) {
    const opposite = generateOppositeAppearance(resolvedColors, sourceDark);
    const destKey = sourceDark ? "light" : "dark";
    onChange(
      updateScopeLayer(doc, scope, (l) => {
        const bucket = (l[destKey] ??= {});
        for (const [token, hex] of Object.entries(opposite)) {
          bucket[token] = hex;
        }
      }),
    );
  }

  async function onPickImage(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    const file = input.files?.[0];
    input.value = "";
    if (!file) return;
    extractError = null;
    try {
      extracted = await extractPaletteFromImageFile(file);
    } catch (err) {
      extractError = err instanceof Error ? err.message : "Could not extract palette from image.";
    }
  }

  function applyExtractedPalette() {
    if (!extracted) return;
    const pal = extracted;
    onChange(
      updateScopeLayer(doc, scope, (l) => {
        delete l.colors;
        l.light = { ...(l.light ?? {}), ...pal.light };
        l.dark = { ...(l.dark ?? {}), ...pal.dark };
      }),
    );
  }

  function clearColorsInScope() {
    let next = clearSection(doc, scope, "colors");
    next = clearSection(next, scope, "light");
    next = clearSection(next, scope, "dark");
    onChange(next);
  }
</script>

<div class="section">
  <div class="bar">
    <Segmented
      tone="neutral"
      options={["colors", "light", "dark"] as AppearanceTarget[]}
      selected={target}
      label={(v) => (v === "colors" ? "Both" : v === "light" ? "Day" : "Night")}
      ariaLabel="Color appearance target"
      onSelect={(v) => (target = v)}
    />
    <div class="bar-actions">
      {#if scope.kind !== "global"}
        <button
          class="mini-btn"
          class:active={colorsReset}
          onclick={() => onChange(setScopeResetTarget(doc, scope, "colors", !colorsReset))}
          use:tip={"Reset colors in this scope back to Burn defaults"}
        >
          {colorsReset ? "Resetting" : "Built-in"}
        </button>
      {/if}
      <button class="mini-btn" onclick={clearColorsInScope} use:tip={"Clear color overrides in this scope"}>Clear</button>
    </div>
  </div>

  <!-- Smart Palette Tools -->
  <div class="tools">
    <button class="tool-btn" onclick={runShuffle} use:tip={"Generate a fresh palette while keeping locked colors"}>
      <Icons name="shuffle" size={11} />
      <span>Shuffle</span>
    </button>
    <button class="tool-btn" onclick={applyAutoReadableInk} use:tip={"Pick high-contrast ink for every fill token"}>
      <Icons name="check" size={11} />
      <span>Auto ink</span>
    </button>
    <button
      class="tool-btn"
      onclick={() => runGenerateOpposite(dark)}
      use:tip={dark ? "Derive a matching Day palette from Night" : "Derive a matching Night palette from Day"}
    >
      <Icons name={dark ? "sun" : "moon"} size={11} />
      <span>{dark ? "Gen Day" : "Gen Night"}</span>
    </button>
    <button class="tool-btn" onclick={() => extractInput?.click()} use:tip={"Extract a palette locally from a PNG or JPEG"}>
      <Icons name="image" size={11} />
      <span>From image</span>
    </button>
    <input
      bind:this={extractInput}
      class="sr-only"
      type="file"
      accept="image/png,image/jpeg,image/webp"
      onchange={onPickImage}
    />
  </div>

  {#if extractError}
    <p class="error">{extractError}</p>
  {/if}

  {#if extracted}
    <div class="extracted">
      <div class="swatches">
        {#each extracted.swatches as hex (hex)}
          <span class="swatch-chip" style:background={hex} use:tip={hex}></span>
        {/each}
      </div>
      <div class="extracted-actions">
        <button class="mini-btn prominent" onclick={applyExtractedPalette}>Apply Day & Night</button>
        <button class="mini-btn" onclick={() => (extracted = null)}>Dismiss</button>
      </div>
    </div>
  {/if}

  {#if warnings.length > 0}
    <div class="contrast-box" role="alert">
      <div class="contrast-head">
        <span class="contrast-title">
          <Icons name="alert-circle" size={11} />
          {warnings.length} contrast {warnings.length === 1 ? "warning" : "warnings"}
        </span>
        <button class="mini-btn" onclick={applyAutoReadableInk}>Fix all</button>
      </div>
      {#each warnings.slice(0, 4) as w (w.fillToken + w.inkToken)}
        <div class="contrast-row">
          <span class="contrast-pair">
            <span class="pair-chip" style:background={w.fillHex} style:color={w.inkHex}>Aa</span>
            <span>{w.label}</span>
            <span class="ratio tabular">{w.ratio}:1</span>
          </span>
          <button class="mini-btn" onclick={() => fixSingleContrast(w.inkToken, w.suggestedInk)}>Fix ink</button>
        </div>
      {/each}
    </div>
  {/if}

  <!-- Core color tokens -->
  <div class="token-list">
    {#each coreTokens as t (t.key)}
      {@const hex = currentHex(t.key)}
      {@const isLocked = locked.includes(t.key)}
      {@const setHere = isTokenSet(t.key)}
      <div class="token-row">
        <label class="color-well" use:tip={`Pick ${t.label} color`}>
          <span class="well-swatch" style:background={hex}></span>
          <input
            type="color"
            value={toOpaqueHex(hex)}
            aria-label="{t.label} color"
            oninput={(e) => setTokenColor(t.key, e.currentTarget.value)}
          />
        </label>
        <span class="token-label" class:custom={setHere}>{t.label}</span>
        <input
          class="hex-input tabular"
          type="text"
          value={hex}
          aria-label="{t.label} hex"
          onchange={(e) => setTokenColor(t.key, e.currentTarget.value)}
        />
        <button
          class="icon-btn"
          class:locked={isLocked}
          aria-label="{isLocked ? 'Unlock' : 'Lock'} {t.label} during shuffle"
          aria-pressed={isLocked}
          use:tip={isLocked ? "Locked on shuffle" : "Lock for shuffle"}
          onclick={() => toggleLock(t.key)}
        >
          <Icons name={isLocked ? "lock" : "unlock"} size={10} />
        </button>
        {#if setHere}
          <button
            class="icon-btn"
            aria-label="Clear {t.label}"
            use:tip={"Inherit / reset"}
            onclick={() => clearTokenColor(t.key)}
          >
            <Icons name="reset" size={10} />
          </button>
        {/if}
      </div>
    {/each}
  </div>

  <!-- Progressive disclosure for secondary tokens -->
  <button class="more-toggle" onclick={() => (showMore = !showMore)} aria-expanded={showMore}>
    <span>{showMore ? "Hide" : "More tokens"} (inks, chrome, alerts)</span>
    <Icons name={showMore ? "chevron-left" : "chevron-right"} size={9} />
  </button>

  {#if showMore}
    {#each extraGroups as grp (grp.title)}
      <div class="subhead">{grp.title}</div>
      <div class="token-list">
        {#each grp.tokens as t (t.key)}
          {@const hex = currentHex(t.key)}
          {@const setHere = isTokenSet(t.key)}
          <div class="token-row">
            <label class="color-well" use:tip={`Pick ${t.label} color`}>
              <span class="well-swatch" style:background={hex}></span>
              <input
                type="color"
                value={toOpaqueHex(hex)}
                aria-label="{t.label} color"
                oninput={(e) => setTokenColor(t.key, e.currentTarget.value)}
              />
            </label>
            <span class="token-label" class:custom={setHere}>{t.label}</span>
            <input
              class="hex-input tabular"
              type="text"
              value={hex}
              aria-label="{t.label} hex"
              onchange={(e) => setTokenColor(t.key, e.currentTarget.value)}
            />
            {#if setHere}
              <button class="icon-btn" aria-label="Clear {t.label}" onclick={() => clearTokenColor(t.key)}>
                <Icons name="reset" size={10} />
              </button>
            {/if}
          </div>
        {/each}
      </div>
    {/each}
  {/if}
</div>

<style>
  .section {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
  }
  .bar-actions {
    display: flex;
    align-items: center;
    gap: 4px;
  }
  .tools {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 5px;
  }
  .tool-btn {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 5px;
    height: 30px;
    padding: 0 8px;
    border-radius: var(--radius-small);
    background: var(--neutral);
    font-size: 11px;
    font-weight: 600;
    transition: background var(--motion-base) ease-out, transform var(--motion-fast) ease-out;
  }
  .tool-btn:hover {
    background: var(--neutral-hover);
  }
  .tool-btn:active {
    transform: scale(0.97);
  }
  .mini-btn {
    height: 24px;
    padding: 0 8px;
    border-radius: var(--pill);
    background: var(--neutral);
    font-size: 10px;
    font-weight: 600;
    color: var(--text);
    transition: background var(--motion-base) ease-out;
  }
  .mini-btn:hover {
    background: var(--neutral-hover);
  }
  .mini-btn.active,
  .mini-btn.prominent {
    background: var(--text);
    color: var(--base);
  }
  .extracted {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    padding: 8px;
    border-radius: var(--radius-small);
    background: var(--neutral);
  }
  .swatches {
    display: flex;
    gap: 4px;
  }
  .swatch-chip {
    width: 18px;
    height: 18px;
    border-radius: 50%;
    box-shadow: inset 0 0 0 0.5px var(--hairline);
  }
  .extracted-actions {
    display: flex;
    gap: 4px;
  }
  .contrast-box {
    display: flex;
    flex-direction: column;
    gap: 5px;
    padding: 8px 10px;
    border-radius: var(--radius-small);
    background: color-mix(in srgb, var(--danger) 10%, var(--neutral));
    border: 0.5px solid color-mix(in srgb, var(--danger) 35%, transparent);
  }
  .contrast-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
  }
  .contrast-title {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    font-size: 11px;
    font-weight: 700;
    color: var(--danger);
  }
  .contrast-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
    font-size: 11px;
  }
  .contrast-pair {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
  }
  .pair-chip {
    display: inline-grid;
    place-items: center;
    width: 22px;
    height: 18px;
    border-radius: 4px;
    font-size: 10px;
    font-weight: 700;
    box-shadow: inset 0 0 0 0.5px var(--hairline);
  }
  .ratio {
    color: var(--secondary);
    font-size: 10px;
  }
  .token-list {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .token-row {
    display: flex;
    align-items: center;
    gap: 6px;
    min-height: 30px;
    padding: 3px 6px;
    border-radius: var(--radius-small);
    background: var(--neutral);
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
  .token-label {
    flex: 1;
    min-width: 0;
    font-size: 11px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .token-label.custom {
    font-weight: 700;
  }
  .hex-input {
    width: 74px;
    height: 22px;
    padding: 0 6px;
    border: 0;
    border-radius: 5px;
    background: var(--surface);
    color: var(--text);
    font-family: ui-monospace, Consolas, monospace;
    font-size: 10.5px;
    text-transform: uppercase;
  }
  .icon-btn {
    display: grid;
    place-items: center;
    width: 24px;
    height: 24px;
    border-radius: var(--pill);
    color: var(--secondary);
    transition: background var(--motion-base) ease-out, color var(--motion-base) ease-out;
  }
  .icon-btn:hover {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .icon-btn.locked {
    color: var(--text);
    background: var(--raised);
  }
  .more-toggle {
    display: flex;
    align-items: center;
    justify-content: space-between;
    height: 30px;
    padding: 0 8px;
    border-radius: var(--radius-small);
    background: var(--neutral);
    font-size: 11px;
    color: var(--secondary);
  }
  .more-toggle:hover {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .subhead {
    padding: 2px 4px 0;
    font-size: 10px;
    font-weight: 700;
    letter-spacing: 0.04em;
    text-transform: uppercase;
    color: var(--secondary);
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
