<!--
  Theme Studio (ThemeView.svelte): browses built-in and user themes with reversible live hover
  preview, favorites, Day/Night/System switching, duplicate/import/export, and a progressive
  visual editor for colors, shape, typography, spacing, backgrounds, borders/effects, motion,
  meters/charts and scoped overrides (screen / widget-type / widget-instance).
-->
<script lang="ts">
  import { onDestroy, onMount } from "svelte";
  import {
    duplicateTheme,
    getThemeStudioMeta,
    isTauri,
    openThemesFolder,
    previewThemeJson,
    readThemeJson,
    saveThemeNew,
  } from "../api";
  import { appearance } from "../appearance.svelte";
  import { demoLookOf } from "../demo";
  import { BRAND } from "../level";
  import { resolveScopedLook } from "../themeScope.svelte";
  import {
    clearScopeOverrides,
    compileDraftToLook,
    countScopeEntries,
    createDraftHistory,
    isDraftDirty,
    listScopeIds,
    normalizeResetList,
    parseImportedThemeJson,
    pushDraft,
    redoDraft,
    serializeThemeDocument,
    setScopeResetTarget,
    slugifyId,
    undoDraft,
    type DraftHistory,
    type ImagePreviewEntry,
    type StudioScope,
    type ThemeDocument,
  } from "../themeStudio";
  import { tip } from "../tip.svelte";
  import {
    PROVIDERS,
    type AppearanceMode,
    type ThemeLook,
    type ThemeScopeContext,
    type ThemeScopeOption,
    type ThemeState,
    type ThemeStudioScopeCatalog,
    type ThemeSwatch,
  } from "../types";
  import Glyph from "./Glyph.svelte";
  import Icons from "./Icons.svelte";
  import RoundButton from "./RoundButton.svelte";
  import Segmented from "./Segmented.svelte";
  import Select from "./Select.svelte";
  import ThemeStudioArt from "./ThemeStudioArt.svelte";
  import ThemeStudioControls, { type ControlsTab } from "./ThemeStudioControls.svelte";
  import ThemeStudioPalette from "./ThemeStudioPalette.svelte";

  type ViewMode = "library" | "studio";
  type StudioTab = "palette" | ControlsTab | "art";
  type ScopeKind = StudioScope["kind"];

  let {
    theme,
    selected,
    appearanceMode,
    favorites,
    scopeCatalog,
    onPick,
    onAppearance,
    onToggleFavorite,
    onPreviewLook,
    onScopeFocus,
    onThemeSaved,
    onExportBurnTheme,
    onOpenBurnFile,
    onBack,
  }: {
    theme: ThemeState;
    selected: string | null;
    appearanceMode: AppearanceMode;
    favorites: string[];
    /** Friendly screen / widget-type / widget-instance options from the live panel layout. */
    scopeCatalog?: ThemeStudioScopeCatalog;
    onPick: (id: string | null) => void;
    onAppearance: (mode: AppearanceMode) => void;
    onToggleFavorite: (id: string) => void;
    onPreviewLook: (look: ThemeLook | null) => void;
    /** Notifies the live preview panel to focus the screen matching the selected Studio scope. */
    onScopeFocus?: (focus: { screenId?: string; widgetInstanceId?: string }) => void;
    onThemeSaved: (id: string) => void;
    /** Exports the active theme or Studio draft as a portable `.burn` file. */
    onExportBurnTheme?: (doc: ThemeDocument, name?: string) => void;
    /** Routes an imported `.burn` file through the preview-before-apply modal. */
    onOpenBurnFile?: (content: string, fileName: string) => void;
    onBack: () => void;
  } = $props();

  let mode = $state<ViewMode>("library");
  let filter = $state<"all" | "favorites">("all");
  let studioTab = $state<StudioTab>("palette");
  let scopeKind = $state<ScopeKind>("global");
  let scopeTargetId = $state("usage");
  let addingScopeId = $state(false);
  let customScopeInput = $state("");

  /** Working draft history while in Customize mode. */
  let history = $state<DraftHistory | null>(null);
  let draftBaseId = $state<string | null>(null);
  let imagePreviews = $state<Record<string, ImagePreviewEntry>>({});
  let installedFonts = $state<string[]>([]);
  let folderImages = $state<string[]>([]);
  let studioIssues = $state<string[]>([]);

  /** Import drawer state. */
  let importOpen = $state(false);
  let importText = $state("");
  let importError = $state<string | null>(null);
  let importFileInput: HTMLInputElement | undefined = $state();

  /** Brief status toast (saved, exported, duplicated, copied). */
  let statusMsg = $state<string | null>(null);
  let statusTimer: ReturnType<typeof setTimeout> | undefined;
  let copied = $state<string | null>(null);
  let copiedTimer: ReturnType<typeof setTimeout> | undefined;
  let busy = $state(false);

  /** Reversible hover preview cache and sequence guard. */
  const hoverCache = new Map<string, ThemeLook>();
  let hoverSeq = 0;
  let hoveringId = $state<string | null | undefined>(undefined);
  let previewSeq = 0;

  function flash(message: string) {
    statusMsg = message;
    clearTimeout(statusTimer);
    statusTimer = setTimeout(() => (statusMsg = null), 2400);
  }

  const allTiles = $derived([
    { id: null as string | null, favKey: "default", title: "Default", builtIn: true, swatch: theme.defaultSwatch },
    ...theme.available.map((t) => ({
      id: t.id as string | null,
      favKey: t.id,
      title: t.title,
      builtIn: t.builtIn,
      swatch: t.swatch,
    })),
  ]);

  const favoriteCount = $derived(allTiles.filter((t) => favorites.includes(t.favKey)).length);
  const visibleTiles = $derived.by(() => {
    const list = filter === "favorites" && favoriteCount > 0 ? allTiles.filter((t) => favorites.includes(t.favKey)) : allTiles;
    // Pin favorites to the front in "all" view only if desired? Keep Default first, then favorites, then rest.
    if (filter === "favorites") return list;
    const def = list.filter((t) => t.id === null);
    const favs = list.filter((t) => t.id !== null && favorites.includes(t.favKey));
    const rest = list.filter((t) => t.id !== null && !favorites.includes(t.favKey));
    return [...def, ...favs, ...rest];
  });

  const activeScope = $derived<StudioScope>(
    scopeKind === "global"
      ? { kind: "global" }
      : scopeKind === "screen"
        ? { kind: "screen", id: scopeTargetId }
        : scopeKind === "widget-type"
          ? { kind: "widget-type", id: scopeTargetId }
          : { kind: "widget-instance", id: scopeTargetId },
  );

  function buildScopeOptions(kind: "screen" | "widget-type" | "widget-instance"): ThemeScopeOption[] {
    if (!history) return [];
    const map =
      kind === "screen"
        ? history.present.overrides?.screens
        : kind === "widget-type"
          ? history.present.overrides?.["widget-types"]
          : history.present.overrides?.["widget-instances"];
    const base: ThemeScopeOption[] = scopeCatalog
      ? [
          ...(kind === "screen"
            ? scopeCatalog.screens
            : kind === "widget-type"
              ? scopeCatalog.widgetTypes
              : scopeCatalog.widgetInstances),
        ]
      : listScopeIds(history.present, kind).map((id) => ({ id, label: id }));

    const seen = new Set(base.map((opt) => opt.id));
    if (map) {
      for (const id of Object.keys(map)) {
        if (!seen.has(id)) {
          seen.add(id);
          base.push({ id, label: `${id} (saved)` });
        }
      }
    }
    if (scopeTargetId && !seen.has(scopeTargetId)) {
      base.push({ id: scopeTargetId, label: scopeTargetId });
    }
    return base;
  }

  const scopeOptions = $derived<ThemeScopeOption[]>(
    scopeKind === "global" || !history ? [] : buildScopeOptions(scopeKind),
  );

  const activeScopeOption = $derived(
    scopeKind === "global" ? null : (scopeOptions.find((o) => o.id === scopeTargetId) ?? null),
  );

  const compiledLook = $derived(
    history ? compileDraftToLook(history.present, imagePreviews, theme.look.backgrounds) : null,
  );

  const scopeContext = $derived<ThemeScopeContext>(
    scopeKind === "screen"
      ? { screen: scopeTargetId, screenFallback: activeScopeOption?.fallbackId }
      : scopeKind === "widget-type"
        ? { widgetType: scopeTargetId, widgetTypeFallback: activeScopeOption?.fallbackId }
        : scopeKind === "widget-instance"
          ? {
              screen: activeScopeOption?.screenId,
              widgetInstance: scopeTargetId,
              widgetInstanceFallback: activeScopeOption?.fallbackId,
            }
          : {},
  );

  const resolvedForScope = $derived(compiledLook ? resolveScopedLook(compiledLook, scopeContext) : null);
  const resolvedColorsForScope = $derived(
    resolvedForScope ? (appearance.dark ? resolvedForScope.look.dark : resolvedForScope.look.light) : {},
  );
  const scopeOverrideCount = $derived(history ? countScopeEntries(history.present, activeScope) : 0);
  const scopeResets = $derived(
    history && activeScope.kind !== "global"
      ? normalizeResetList(
          activeScope.kind === "screen"
            ? history.present.overrides?.screens?.[activeScope.id]?.reset
            : activeScope.kind === "widget-type"
              ? history.present.overrides?.["widget-types"]?.[activeScope.id]?.reset
              : history.present.overrides?.["widget-instances"]?.[activeScope.id]?.reset,
        )
      : [],
  );
  const dirty = $derived(history ? isDraftDirty(history) : false);

  /** Keep the live preview panel focused on the screen being edited in Studio. */
  $effect(() => {
    if (mode !== "studio" || !onScopeFocus) return;
    if (scopeKind === "screen") {
      onScopeFocus({ screenId: activeScopeOption?.screenId ?? scopeTargetId });
    } else if (scopeKind === "widget-instance") {
      onScopeFocus({ screenId: activeScopeOption?.screenId, widgetInstanceId: scopeTargetId });
    } else {
      onScopeFocus({});
    }
  });

  /** Push live preview look whenever the draft changes in studio mode. */
  $effect(() => {
    if (mode === "studio" && compiledLook) {
      onPreviewLook(compiledLook);
      if (isTauri && history) {
        const seq = ++previewSeq;
        const doc = history.present;
        const base = draftBaseId;
        previewThemeJson(doc, base)
          .then((res) => {
            if (seq !== previewSeq || mode !== "studio") return;
            studioIssues = res.issues;
            // Prefer authoritative Rust look when images or installed fonts are resolved on disk.
            onPreviewLook(res.look);
          })
          .catch(() => {});
      }
    }
  });

  async function loadStudioMeta() {
    try {
      const meta = await getThemeStudioMeta();
      installedFonts = meta.installedFonts;
      folderImages = meta.images;
    } catch {
      // Metadata optional if unavailable.
    }
  }

  onMount(() => {
    loadStudioMeta();
    const onKey = (e: KeyboardEvent) => {
      if (mode !== "studio" || !history) return;
      const mod = e.ctrlKey || e.metaKey;
      if (!mod) return;
      if (e.key.toLowerCase() === "z" && !e.shiftKey) {
        e.preventDefault();
        history = undoDraft(history);
      } else if ((e.key.toLowerCase() === "z" && e.shiftKey) || e.key.toLowerCase() === "y") {
        e.preventDefault();
        history = redoDraft(history);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });

  onDestroy(() => {
    clearTimeout(statusTimer);
    clearTimeout(copiedTimer);
    onPreviewLook(null);
  });

  /** A theme at a glance: its main fill with two of its other colors glowing through. */
  function orb(swatch: ThemeSwatch): string {
    const colors = appearance.dark ? swatch.dark : swatch.light;
    const c = (i: number) => colors[Math.min(i, colors.length - 1)];
    return `radial-gradient(circle 19px at 30% 28%, ${c(1)}, transparent), radial-gradient(circle 18px at 74% 80%, ${c(2)}, transparent), ${c(0)}`;
  }

  /** Reversible hover preview on the real panel next to ThemeView. */
  async function startHoverPreview(id: string | null) {
    if (mode !== "library") return;
    hoveringId = id;
    const seq = ++hoverSeq;
    if (!isTauri) {
      onPreviewLook(demoLookOf(id));
      return;
    }
    const key = id ?? "__default__";
    const cached = hoverCache.get(key);
    if (cached) {
      onPreviewLook(cached);
      return;
    }
    try {
      const raw = await readThemeJson(id);
      const preview = await previewThemeJson(raw, id);
      hoverCache.set(key, preview.look);
      if (seq === hoverSeq && hoveringId === id && mode === "library") {
        onPreviewLook(preview.look);
      }
    } catch {
      // Ignore hover preview errors for unreadable files.
    }
  }

  function clearHoverPreview() {
    hoverSeq += 1;
    hoveringId = undefined;
    if (mode === "library") onPreviewLook(null);
  }

  function selectTile(id: string | null) {
    clearHoverPreview();
    onPick(id);
  }

  async function openStudio(sourceId: string | null = selected) {
    clearHoverPreview();
    busy = true;
    try {
      const raw = await readThemeJson(sourceId);
      const baseTitle =
        (raw.name && raw.name.trim()) ||
        theme.available.find((t) => t.id === sourceId)?.title ||
        "Custom";
      const doc: ThemeDocument = {
        ...raw,
        name: sourceId ? `${baseTitle} Custom` : "Custom Theme",
      };
      draftBaseId = sourceId;
      history = createDraftHistory(doc);
      studioIssues = [];
      scopeKind = "global";
      mode = "studio";
    } catch (err) {
      flash(err instanceof Error ? err.message : "Could not load theme for editing.");
    } finally {
      busy = false;
    }
  }

  function switchMode(next: ViewMode) {
    if (next === mode) return;
    if (next === "studio") {
      if (history) {
        mode = "studio";
      } else {
        openStudio(selected);
      }
    } else {
      mode = "library";
      onPreviewLook(null);
    }
  }

  function updateDraft(next: ThemeDocument) {
    if (!history) return;
    history = pushDraft(history, next);
  }

  function handleUndo() {
    if (history) history = undoDraft(history);
  }

  function handleRedo() {
    if (history) history = redoDraft(history);
  }

  function handleResetDraft() {
    if (!history) return;
    if (scopeKind !== "global") {
      updateDraft(clearScopeOverrides(history.present, activeScope));
      flash(`Cleared ${scopeKind} overrides`);
      return;
    }
    const baseName = history.present.name ?? "Custom Theme";
    updateDraft({ name: baseName });
    flash("Reset draft to Burn defaults");
  }

  function handleCancelStudio() {
    history = null;
    studioIssues = [];
    mode = "library";
    onPreviewLook(null);
  }

  async function handleSaveNew() {
    if (!history || busy) return;
    busy = true;
    try {
      const doc: ThemeDocument = {
        ...history.present,
        name: (history.present.name ?? "").trim() || "Custom Theme",
      };
      const desiredId = slugifyId(doc.name ?? "custom-theme");
      const saved = await saveThemeNew(desiredId, doc, true);
      hoverCache.clear();
      history = createDraftHistory(doc);
      draftBaseId = saved.id;
      onThemeSaved(saved.id);
      flash(`Saved as ${saved.id}.json`);
    } catch (err) {
      flash(err instanceof Error ? err.message : "Could not save theme.");
    } finally {
      busy = false;
    }
  }

  async function handleDuplicate() {
    if (busy) return;
    busy = true;
    try {
      const saved = await duplicateTheme(selected, undefined, true);
      hoverCache.clear();
      onThemeSaved(saved.id);
      flash(`Duplicated as ${saved.id}.json`);
    } catch (err) {
      flash(err instanceof Error ? err.message : "Could not duplicate theme.");
    } finally {
      busy = false;
    }
  }

  async function handleExport(copyOnly = false) {
    if (copyOnly && !isTauri) return;
    try {
      const doc = mode === "studio" && history ? history.present : await readThemeJson(selected);
      const json = serializeThemeDocument(doc);
      if (copyOnly) {
        await navigator.clipboard.writeText(json);
        flash("Theme JSON copied");
        return;
      }
      const slug = slugifyId((doc.name && doc.name.trim()) || selected || "burn-theme");
      const blob = new Blob([json], { type: "application/json" });
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = `${slug}.json`;
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
      flash(`Exported ${slug}.json`);
    } catch {
      flash("Could not export theme JSON");
    }
  }

  async function handleExportBurn() {
    if (!onExportBurnTheme) return;
    try {
      const doc = mode === "studio" && history ? history.present : await readThemeJson(selected);
      const name = (doc.name && doc.name.trim()) || theme.available.find((t) => t.id === selected)?.title || undefined;
      onExportBurnTheme(doc, name);
    } catch {
      flash("Could not export .burn theme");
    }
  }

  async function importDocument(rawText: string, fileStem?: string) {
    importError = null;
    if (onOpenBurnFile) {
      try {
        const probe = JSON.parse(rawText) as Record<string, unknown>;
        if (probe && typeof probe === "object" && probe.format === "burn") {
          importOpen = false;
          importText = "";
          onOpenBurnFile(rawText, `${fileStem || "theme"}.burn`);
          return;
        }
      } catch {
        // Fall through to standard JSON validation error below.
      }
    }
    const parsed = parseImportedThemeJson(rawText);
    if (!parsed.ok) {
      importError = parsed.error;
      return;
    }
    busy = true;
    try {
      const desiredId = slugifyId(parsed.doc.name || fileStem || "imported-theme");
      const saved = await saveThemeNew(desiredId, parsed.doc, true);
      hoverCache.clear();
      onThemeSaved(saved.id);
      importOpen = false;
      importText = "";
      flash(`Imported as ${saved.id}.json`);
    } catch (err) {
      importError = err instanceof Error ? err.message : "Could not import theme.";
    } finally {
      busy = false;
    }
  }

  async function onImportFile(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    const file = input.files?.[0];
    input.value = "";
    if (!file) return;
    if (file.name.toLowerCase().endsWith(".burn") && onOpenBurnFile) {
      if (file.size > 512 * 1024) {
        importError = "File is larger than 524288 bytes.";
        return;
      }
      const text = await file.text();
      importOpen = false;
      importText = "";
      onOpenBurnFile(text, file.name);
      return;
    }
    const text = await file.text();
    const stem = file.name.replace(/\.json$/i, "");
    await importDocument(text, stem);
  }

  function changeScopeKind(next: ScopeKind) {
    scopeKind = next;
    addingScopeId = false;
    if (next !== "global" && history) {
      const opts = buildScopeOptions(next);
      scopeTargetId =
        opts[0]?.id ?? (next === "screen" ? "screen-usage" : next === "widget-type" ? "provider-card" : "w-usage-provider-claude");
    }
  }

  function confirmCustomScopeId() {
    const trimmed = customScopeInput.trim();
    if (!trimmed) {
      addingScopeId = false;
      return;
    }
    scopeTargetId = trimmed;
    customScopeInput = "";
    addingScopeId = false;
  }

  async function copyPrompt(prompt: string) {
    if (!isTauri) return;
    try {
      await navigator.clipboard.writeText(prompt);
    } catch {
      return;
    }
    copied = prompt;
    clearTimeout(copiedTimer);
    copiedTimer = setTimeout(() => (copied = null), 1800);
  }

  function leaveView() {
    clearHoverPreview();
    onPreviewLook(null);
    onBack();
  }
</script>

<div class="header">
  <RoundButton icon="chevron-left" label="Back" onclick={leaveView} />
  <h1>Theme</h1>
  <span class="grow"></span>
  <Segmented
    tone="neutral"
    options={["system", "light", "dark"] as AppearanceMode[]}
    selected={appearanceMode}
    label={(v) => (v === "system" ? "Auto" : v === "light" ? "Day" : "Night")}
    ariaLabel="Appearance mode"
    onSelect={onAppearance}
  />
</div>

<div class="mode-bar">
  <Segmented
    tone="neutral"
    options={["library", "studio"] as ViewMode[]}
    selected={mode}
    label={(v) => (v === "library" ? "Library" : dirty ? "Customize *" : "Customize")}
    ariaLabel="Theme view mode"
    onSelect={switchMode}
  />
  {#if mode === "library" && favoriteCount > 0}
    <Segmented
      tone="neutral"
      options={["all", "favorites"]}
      selected={filter}
      label={(v) => (v === "all" ? "All" : `Fav (${favoriteCount})`)}
      ariaLabel="Theme filter"
      onSelect={(v) => (filter = v)}
    />
  {/if}
</div>

{#if statusMsg}
  <p class="status-pill" role="status">{statusMsg}</p>
{/if}

{#if mode === "library"}
  <div class="grid" role="radiogroup" aria-label="Theme" tabindex="-1" onpointerleave={clearHoverPreview}>
    {#each visibleTiles as t (t.favKey)}
      {@const on = selected === t.id}
      {@const fav = favorites.includes(t.favKey)}
      <div class="tile-wrap">
        <button
          class="tile"
          class:on
          role="radio"
          aria-checked={on}
          aria-label={t.title}
          onclick={() => selectTile(t.id)}
          onpointerenter={() => startHoverPreview(t.id)}
          onfocus={() => startHoverPreview(t.id)}
          onblur={clearHoverPreview}
        >
          <span class="ring"><span class="orb" style:background={orb(t.swatch)}></span></span>
          <span class="name">{t.title}</span>
        </button>
        <button
          class="fav-btn"
          class:fav
          aria-label="{fav ? 'Remove' : 'Add'} {t.title} {fav ? 'from' : 'to'} favorites"
          aria-pressed={fav}
          use:tip={fav ? "Remove favorite" : "Favorite"}
          onclick={(e) => {
            e.stopPropagation();
            onToggleFavorite(t.favKey);
          }}
        >
          <Icons name={fav ? "star-filled" : "star"} size={9} />
        </button>
      </div>
    {/each}
  </div>

  {#if theme.issues.length > 0}
    <p class="issue">{theme.issues[0]}</p>
  {/if}

  <div class="lib-actions">
    <button class="pill-button prominent grow-btn" disabled={busy} onclick={() => openStudio(selected)}>
      <Icons name="sliders" size={11} />
      <span>{history ? "Resume studio" : "Customize"}</span>
    </button>
    <button class="icon-pill" disabled={busy} aria-label="Duplicate active theme" use:tip={"Duplicate as new JSON"} onclick={handleDuplicate}>
      <Icons name="copy" size={12} />
    </button>
    <button
      class="icon-pill"
      class:active={importOpen}
      aria-label="Import theme JSON"
      aria-expanded={importOpen}
      use:tip={"Import theme JSON"}
      onclick={() => (importOpen = !importOpen)}
    >
      <Icons name="upload" size={12} />
    </button>
    <button class="icon-pill" aria-label="Export active theme JSON" use:tip={"Export active theme JSON"} onclick={() => handleExport(false)}>
      <Icons name="download" size={12} />
    </button>
    {#if onExportBurnTheme}
      <button
        class="pill-button"
        disabled={busy || selected === null}
        aria-label="Export active theme as .burn"
        use:tip={selected === null ? "Pick or customize a theme to export .burn" : "Export portable .burn theme"}
        onclick={handleExportBurn}
      >
        .burn
      </button>
    {/if}
  </div>

  {#if importOpen}
    <div class="import-box">
      <div class="import-head">
        <span class="import-title">Import theme (.burn or .json)</span>
        <button class="mini-btn" onclick={() => importFileInput?.click()}>Choose file</button>
        <input bind:this={importFileInput} class="sr-only" type="file" accept=".burn,.json,application/vnd.burn+json,application/json" onchange={onImportFile} />
      </div>
      <textarea
        class="import-area"
        rows="4"
        placeholder={'Paste theme JSON, e.g. {"name": "My Theme", "colors": {"accent": "..."}}'}
        bind:value={importText}
      ></textarea>
      {#if importError}<p class="issue">{importError}</p>{/if}
      <div class="import-foot">
        <button class="mini-btn" onclick={() => (importOpen = false)}>Cancel</button>
        <button class="mini-btn prominent" disabled={busy || !importText.trim()} onclick={() => importDocument(importText)}>
          Save as new
        </button>
      </div>
    </div>
  {/if}

  <button
    class="ask"
    onclick={() => copyPrompt(theme.agentPrompt)}
    use:tip={"Copies a prompt. Paste it to Claude Code, Codex or Cursor and say what you want"}
    aria-label="Copy a prompt that asks your agent for a theme"
  >
    <span class="agents">
      {#each PROVIDERS as p (p)}
        <span class="agent" style:background="var(--{BRAND[p]})" style:color="var(--{BRAND[p]}-ink)"><Glyph provider={p} size={13} /></span>
      {/each}
    </span>
    <span class="grow">{copied === theme.agentPrompt ? "Copied. Paste it to your agent" : "Ask your agent"}</span>
    <Icons name={copied === theme.agentPrompt ? "check" : "copy"} size={11} />
  </button>
  <button class="ideas" onclick={() => copyPrompt(theme.ideasPrompt)} use:tip={"Copies a prompt: your agent designs four themes to pick from"}>
    {copied === theme.ideasPrompt ? "Copied. Paste it to your agent" : "No idea? Ask for a few designs"}
  </button>

  <div class="group">
    <button class="row" onclick={openThemesFolder}>
      <span class="grow">Open themes folder</span>
      <span class="secondary"><Icons name="chevron-right" size={10} /></span>
    </button>
  </div>
{:else if history && resolvedForScope}
  <!-- Studio Header Controls -->
  <div class="draft-bar">
    <input
      class="name-input"
      type="text"
      aria-label="Theme name"
      placeholder="Theme name"
      value={history.present.name ?? ""}
      oninput={(e) => updateDraft({ ...history!.present, name: e.currentTarget.value })}
    />
    <button
      class="icon-pill"
      disabled={history.past.length === 0}
      aria-label="Undo"
      use:tip={"Undo (Ctrl+Z)"}
      onclick={handleUndo}
    >
      <Icons name="undo" size={11} />
    </button>
    <button
      class="icon-pill"
      disabled={history.future.length === 0}
      aria-label="Redo"
      use:tip={"Redo (Ctrl+Shift+Z)"}
      onclick={handleRedo}
    >
      <Icons name="redo" size={11} />
    </button>
  </div>

  <!-- Scope & Inheritance Bar -->
  <div class="scope-box">
    <div class="scope-top">
      <Segmented
        tone="neutral"
        options={["global", "screen", "widget-type", "widget-instance"] as ScopeKind[]}
        selected={scopeKind}
        label={(v) => (v === "global" ? "Global" : v === "screen" ? "Screen" : v === "widget-type" ? "Type" : "Widget")}
        ariaLabel="Theme override scope"
        onSelect={changeScopeKind}
      />
    </div>
    {#if scopeKind !== "global"}
      <div class="scope-target">
        {#if addingScopeId}
          <input
            class="scope-input"
            type="text"
            placeholder="Custom {scopeKind} id (e.g. dashboard)"
            bind:value={customScopeInput}
            onkeydown={(e) => {
              if (e.key === "Enter") confirmCustomScopeId();
              if (e.key === "Escape") addingScopeId = false;
            }}
          />
          <button class="mini-btn prominent" onclick={confirmCustomScopeId}>Add</button>
        {:else}
          <Select
            label="Target {scopeKind}"
            value={scopeTargetId}
            options={scopeOptions}
            onChange={(id) => (scopeTargetId = id)}
          />
          <button
            class="mini-btn"
            onclick={() => (addingScopeId = true)}
            use:tip={"Add custom scope id for upcoming grid screens or widgets"}
          >
            + ID
          </button>
          <span class="grow"></span>
          {#if scopeOverrideCount > 0}
            <button
              class="mini-btn"
              onclick={() => updateDraft(clearScopeOverrides(history!.present, activeScope))}
              use:tip={"Clear all overrides in this scope so it inherits from enclosing scope"}
            >
              Inherit ({scopeOverrideCount})
            </button>
          {/if}
          <button
            class="mini-btn"
            class:active={scopeResets.includes("all")}
            onclick={() => updateDraft(setScopeResetTarget(history!.present, activeScope, "all", !scopeResets.includes("all")))}
            use:tip={"Reset every style in this scope back to Burn built-in defaults"}
          >
            Reset all
          </button>
        {/if}
      </div>
    {/if}
  </div>

  <!-- Progressive Section Tabs -->
  <div class="studio-tabs" role="tablist" aria-label="Style sections">
    {#each [
      { id: "palette", label: "Palette" },
      { id: "shape", label: "Shape" },
      { id: "type", label: "Type" },
      { id: "art", label: "Art" },
      { id: "surface", label: "Surface" },
      { id: "meters", label: "Meters" },
    ] as t (t.id)}
      <button
        class="tab-pill"
        class:on={studioTab === t.id}
        role="tab"
        aria-selected={studioTab === t.id}
        onclick={() => (studioTab = t.id as StudioTab)}
      >
        {t.label}
      </button>
    {/each}
  </div>

  <!-- Focused Section Body -->
  <div class="studio-body">
    {#if studioTab === "palette"}
      <ThemeStudioPalette
        doc={history.present}
        scope={activeScope}
        resolvedColors={resolvedColorsForScope}
        onChange={updateDraft}
      />
    {:else if studioTab === "art"}
      <ThemeStudioArt
        doc={history.present}
        scope={activeScope}
        images={folderImages}
        onChange={updateDraft}
        onImageSaved={(file, entry) => {
          imagePreviews = { ...imagePreviews, [file]: entry };
          if (!folderImages.includes(file)) folderImages = [...folderImages, file].sort();
        }}
      />
    {:else}
      <ThemeStudioControls
        tab={studioTab}
        doc={history.present}
        scope={activeScope}
        resolved={resolvedForScope.look}
        {installedFonts}
        onChange={updateDraft}
      />
    {/if}
  </div>

  {#if studioIssues.length > 0}
    <p class="issue">{studioIssues[0]}</p>
  {/if}

  <!-- Studio Action Footer -->
  <div class="studio-footer">
    <button class="pill-button" onclick={handleCancelStudio}>Cancel</button>
    <button class="pill-button" onclick={handleResetDraft} use:tip={scopeKind === "global" ? "Reset draft to defaults" : "Clear scope overrides"}>
      Reset
    </button>
    <button class="icon-pill" aria-label="Export draft JSON" use:tip={"Export draft JSON"} onclick={() => handleExport(false)}>
      <Icons name="download" size={11} />
    </button>
    {#if onExportBurnTheme}
      <button class="pill-button" aria-label="Export draft as .burn" use:tip={"Export portable .burn theme"} onclick={handleExportBurn}>
        .burn
      </button>
    {/if}
    <button class="icon-pill" aria-label="Copy draft JSON" use:tip={"Copy draft JSON"} onclick={() => handleExport(true)}>
      <Icons name="copy" size={11} />
    </button>
    <button class="pill-button prominent grow-btn" disabled={busy} onclick={handleSaveNew}>
      Save new
    </button>
  </div>
{/if}

<style>
  .header {
    display: flex;
    align-items: center;
    gap: 8px;
    padding-bottom: 2px;
  }
  h1 {
    font-size: calc(14px * var(--type-scale));
    font-weight: var(--font-weight-strong);
  }
  .mode-bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
  }
  .status-pill {
    padding: 5px 9px;
    border-radius: var(--radius-small);
    background: var(--neutral);
    font-size: 11px;
    color: var(--text);
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(4, minmax(0, 1fr));
    gap: var(--gap);
  }
  .tile-wrap {
    position: relative;
  }
  .tile {
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: 7px;
    width: 100%;
    min-height: 68px;
    padding: 0 2px;
    border-radius: var(--radius-small);
    background: var(--neutral);
    transition:
      background var(--motion-base) ease-out,
      transform var(--motion-fast) ease-out;
  }
  .tile:hover {
    background: var(--neutral-hover);
  }
  .tile:active {
    transform: scale(0.97);
  }
  .fav-btn {
    position: absolute;
    top: 3px;
    right: 3px;
    display: grid;
    place-items: center;
    width: 18px;
    height: 18px;
    border-radius: var(--pill);
    color: var(--secondary);
    opacity: 0;
    transition: opacity var(--motion-base) ease-out, color var(--motion-base) ease-out;
  }
  .tile-wrap:hover .fav-btn,
  .tile-wrap:focus-within .fav-btn,
  .fav-btn.fav {
    opacity: 1;
  }
  .fav-btn.fav {
    color: var(--text);
  }
  /* The selection ring, a hair away from the orb. */
  .ring {
    display: grid;
    place-items: center;
    width: 38px;
    height: 38px;
    border-radius: 50%;
    box-shadow: inset 0 0 0 1.5px transparent;
    transition: box-shadow var(--motion-base) ease-out;
  }
  .on .ring {
    box-shadow: inset 0 0 0 1.5px var(--text);
  }
  .orb {
    width: 32px;
    height: 32px;
    border-radius: 50%;
    box-shadow: inset 0 0 0 0.5px var(--hairline);
  }
  .name {
    max-width: 100%;
    font-size: 10px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .on .name {
    font-weight: var(--font-weight-strong);
  }
  .issue {
    padding: 0 4px;
    font-size: 11px;
    color: var(--danger);
  }
  .lib-actions {
    display: flex;
    align-items: center;
    gap: 5px;
  }
  .grow-btn {
    flex: 1;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 6px;
  }
  .icon-pill {
    display: grid;
    place-items: center;
    width: 28px;
    height: 28px;
    flex: none;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--text);
    transition: background var(--motion-base) ease-out, transform var(--motion-fast) ease-out;
  }
  .icon-pill:hover {
    background: var(--neutral-hover);
  }
  .icon-pill:active {
    transform: scale(0.95);
  }
  .icon-pill:disabled {
    opacity: 0.38;
    cursor: default;
  }
  .icon-pill.active {
    background: var(--text);
    color: var(--base);
  }
  .import-box {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 8px;
    border-radius: var(--radius-small);
    background: var(--neutral);
  }
  .import-head,
  .import-foot {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
  }
  .import-title {
    font-size: 11px;
    font-weight: 700;
  }
  .import-area {
    width: 100%;
    padding: 6px;
    border: 0;
    border-radius: 6px;
    background: var(--surface);
    color: var(--text);
    font-family: ui-monospace, Consolas, monospace;
    font-size: 10.5px;
    resize: vertical;
    user-select: text;
    -webkit-user-select: text;
  }
  .draft-bar {
    display: flex;
    align-items: center;
    gap: 5px;
  }
  .name-input,
  .scope-input {
    flex: 1;
    min-width: 0;
    height: 28px;
    padding: 0 9px;
    border: 0;
    border-radius: var(--radius-small);
    background: var(--neutral);
    color: var(--text);
    font: inherit;
    font-size: 12px;
    font-weight: 600;
    user-select: text;
    -webkit-user-select: text;
  }
  .scope-box {
    display: flex;
    flex-direction: column;
    gap: 5px;
  }
  .scope-top {
    display: flex;
    align-items: center;
  }
  .scope-target {
    display: flex;
    align-items: center;
    gap: 5px;
    flex-wrap: wrap;
  }
  .studio-tabs {
    display: grid;
    grid-template-columns: repeat(6, minmax(0, 1fr));
    gap: 3px;
  }
  .tab-pill {
    height: 25px;
    padding: 0 4px;
    border-radius: var(--pill);
    background: var(--neutral);
    font-size: 10.5px;
    font-weight: 600;
    color: var(--secondary);
    transition: background var(--motion-base) ease-out, color var(--motion-base) ease-out;
  }
  .tab-pill:hover {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .tab-pill.on {
    background: var(--text);
    color: var(--base);
  }
  .studio-body {
    max-height: 360px;
    overflow-y: auto;
    padding-right: 2px;
  }
  .studio-footer {
    display: flex;
    align-items: center;
    gap: 5px;
    padding-top: 4px;
  }
  .mini-btn {
    height: 24px;
    padding: 0 8px;
    border-radius: var(--pill);
    background: var(--neutral);
    font-size: 10px;
    font-weight: 600;
    color: var(--text);
  }
  .mini-btn:hover {
    background: var(--neutral-hover);
  }
  .mini-btn.active,
  .mini-btn.prominent {
    background: var(--text);
    color: var(--base);
  }
  .mini-btn:disabled {
    opacity: 0.4;
    cursor: default;
  }
  /* Secondary agent prompt row so Customize remains the single clear primary CTA. */
  .ask {
    display: flex;
    align-items: center;
    gap: 10px;
    height: 40px;
    margin-top: 2px;
    padding: 0 12px 0 8px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--text);
    font-size: 12px;
    font-weight: 600;
    text-align: left;
    transition: background var(--motion-base) ease-out, transform var(--motion-fast) ease-out;
  }
  .ask:hover {
    background: var(--neutral-hover);
  }
  .ask:active {
    transform: scale(0.97);
  }
  .agents {
    display: flex;
  }
  .agent {
    display: grid;
    place-items: center;
    width: 24px;
    height: 24px;
    border-radius: 50%;
    /* Cuts each badge out of the one under it. */
    box-shadow: inset 0 0 0 1.5px var(--neutral);
  }
  .agent + .agent {
    margin-left: -7px;
  }
  .grow {
    flex: 1;
    min-width: 0;
  }
  .ideas {
    min-height: 28px;
    font-size: 11px;
    color: var(--secondary);
    transition: color var(--motion-base) ease-out;
  }
  .ideas:hover {
    color: var(--text);
  }
  .group {
    padding: 0 12px;
    border-radius: var(--radius);
    background: var(--neutral);
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    width: 100%;
    min-height: 38px;
    text-align: left;
  }
  .secondary {
    color: var(--secondary);
  }
  .sr-only {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
  }
</style>
