<!-- The panel (PopoverView.swift): provider cards, spend, and a footer, floating over the desktop. -->
<script lang="ts">
  import { onMount } from "svelte";
  import { usageAccountTiles } from "./lib/accountTiles";
  import { setPatternsActive } from "./lib/patternCanvas";
  import { contentResized, getState, hidePanel, onPanel, onState, setPeriod, setTheme, shelfCopy, shelfDelete } from "./lib/api";
  import { appearance, setAppearanceMode } from "./lib/appearance.svelte";
  import { clock } from "./lib/clock.svelte";
  import { demoCurrentThemeState, demoTheme, demoUsage } from "./lib/demo";
  import { synced } from "./lib/format";
  import { customSize, hasCard, order, panelProviders, rows as arrange, sizes } from "./lib/layout";
  import { pageIn, pageOut, previewIn, reducedMotion } from "./lib/motion";
  import { cubicOut } from "svelte/easing";
  import { scale } from "svelte/transition";
  import { holdToEdit } from "./lib/press";
  import { applyTheme } from "./lib/theme.svelte";
  import { reorder, setCardSize, setShelfExpanded, setShowsInPanel, setShowsSpending, setTab } from "./lib/settings";
  import { LOGIN_COMMAND, PROVIDERS, PROVIDER_NAME, type AccountSettings, type CardSize, type Period, type ProviderId, type Settings, type ShelfItem, type Snapshot, type Tab, type ThemeLook } from "./lib/types";
  import AccountGroupTile from "./lib/components/AccountGroupTile.svelte";
  import AccountTile from "./lib/components/AccountTile.svelte";
  import BlockArt from "./lib/components/BlockArt.svelte";
  import CardGrid from "./lib/components/CardGrid.svelte";
  import CommandChip from "./lib/components/CommandChip.svelte";
  import EditChrome from "./lib/components/EditChrome.svelte";
  import Glyph from "./lib/components/Glyph.svelte";
  import Icons from "./lib/components/Icons.svelte";
  import IssueRow from "./lib/components/IssueRow.svelte";
  import RoundButton from "./lib/components/RoundButton.svelte";
  import ScopedTheme from "./lib/components/ScopedTheme.svelte";
  import ShareButton from "./lib/components/ShareButton.svelte";
  import ShelfGrid from "./lib/components/ShelfGrid.svelte";
  import SettingsView from "./lib/components/SettingsView.svelte";
  import SpendBlock from "./lib/components/SpendBlock.svelte";
  import TabSwitcher from "./lib/components/TabSwitcher.svelte";
  import Tip from "./lib/components/Tip.svelte";
  import { tip } from "./lib/tip.svelte";
  import { installUpdate, isTauri, quit, setAccountSettings, setLaunchAtLogin, setSettings } from "./lib/api";

  let snap = $state<Snapshot | null>(null);
  /** False while the panel is closed, so the content animates in on every open. */
  let visible = $state(false);
  let root: HTMLDivElement | undefined = $state();
  let content: HTMLDivElement | undefined = $state();
  let view = $state<"usage" | "settings">("usage");
  /** The provider page open in settings. */
  let settingsProvider = $state<ProviderId | null>(null);
  /** The theme page is open; the panel stands next to it as a live preview. */
  let pickingTheme = $state(false);
  let pickingAccounts = $state(false);
  let editing = $state(false);
  /** Paths of the selected screenshots. */
  let selection = $state<string[]>([]);
  let confirmingClear = $state(false);
  let copiedSelection = $state(false);
  let clearTimer: ReturnType<typeof setTimeout> | undefined;
  let copiedTimer: ReturnType<typeof setTimeout> | undefined;

  const USAGE_WIDTH = 304;
  const STUDIO_WIDTH = 328;
  const PREVIEW_GAP = 14;
  const EXPANDED_WIDTH = 644;
  const tab = $derived(snap?.settings.tab ?? "usage");
  const expanded = $derived(snap?.settings.shelfExpanded ?? false);
  /** Doesn't depend on the tab, so the shelf keeps its grid while it fades out. */
  const shelfWidth = $derived(expanded ? EXPANDED_WIDTH : USAGE_WIDTH);
  const previewShown = $derived(view === "settings" && pickingTheme);
  const contentWidth = $derived(
    view === "settings" ? (previewShown ? STUDIO_WIDTH + USAGE_WIDTH + PREVIEW_GAP : USAGE_WIDTH) : tab === "shelf" ? shelfWidth : USAGE_WIDTH,
  );
  const usageRow = $derived(tab === "usage" && !editing);
  const shelfRow = $derived(tab === "shelf");
  const editRow = $derived(tab === "usage" && editing);
  const selectedItems = $derived<ShelfItem[]>(snap ? snap.shelf.filter((i) => selection.includes(i.path)) : []);

  const accountUsage = $derived(snap ? usageAccountTiles(snap) : null);
  const shown = $derived(snap ? panelProviders(snap).filter((p) => !accountUsage?.replacedProviders.has(p)) : []);
  const cards = $derived(snap ? shown.filter((p) => hasCard(snap!, p)) : []);
  const issues = $derived(shown.filter((p) => !cards.includes(p)));
  const sizeOf = $derived(snap ? sizes(snap.settings.panelLayout, cards, (p) => customSize(snap!, p)) : new Map());
  const cardRows = $derived(arrange(cards, sizeOf));
  const spendShown = $derived(snap != null && snap.settings.showsSpending && (snap.hasUsage || snap.importPercent != null));

  /** Hidden providers that are signed in, and whether the Spent block is hidden: what "+" brings back. */
  const hiddenProviders = $derived(snap ? order(snap.settings.providerOrder).filter((p) => snap!.connected.includes(p) && snap!.settings.panelHidden.includes(p) && !accountUsage?.replacedProviders.has(p)) : []);
  const hasProviders = $derived(Boolean(snap?.connected.length || accountUsage?.hasAccounts));
  const hasAccountTiles = $derived(Boolean(accountUsage?.tiles.length));
  const panelEmpty = $derived(hasProviders && shown.length === 0 && !hasAccountTiles && !spendShown);

  /** Shows the change right away, then hands the whole settings object to the app. */
  function commit(next: Settings) {
    if (!snap) return;
    snap.settings = next;
    setSettings(next);
  }

  async function commitAccountSettings(next: AccountSettings) {
    await setAccountSettings(next);
    if (snap) snap.settings.accountSettings = next;
  }

  function manageAccounts() {
    editing = false;
    view = "settings";
    pickingAccounts = true;
  }

  /** The theme just picked, until the app reports it: snapshots sent meanwhile still name the old one. */
  let pickedTheme = $state<string | null | undefined>(undefined);
  /** Temporary live preview look from Theme Studio hover or draft editing. */
  let previewLook = $state<ThemeLook | null>(null);
  const selectedTheme = $derived(snap && pickedTheme !== undefined ? pickedTheme : (snap?.theme.selected ?? null));

  /** Marks the pick at once; the look follows when the app has read the file. */
  function pickTheme(id: string | null) {
    if (!snap) return;
    previewLook = null;
    if (isTauri) {
      pickedTheme = id;
      // Refused (the file is gone): show what is really on.
      setTheme(id).catch(() => (pickedTheme = undefined));
    } else snap.theme = demoTheme(id);
  }

  function handleThemeSaved(id: string) {
    if (!snap) return;
    previewLook = null;
    if (isTauri) {
      pickedTheme = id;
    } else {
      snap.theme = demoCurrentThemeState();
    }
  }

  // Keep Day / Night / System appearance synced with settings.
  let appearanceUrlLocked = typeof location !== "undefined" && new URLSearchParams(location.search).has("appearance");
  $effect(() => {
    const mode = snap?.settings.appearance;
    if (!mode) return;
    if (appearanceUrlLocked) {
      appearanceUrlLocked = false;
      if (!isTauri && snap) snap.settings = { ...snap.settings, appearance: appearance.mode };
      return;
    }
    setAppearanceMode(mode);
  });

  // Clear temporary hover/draft preview whenever leaving the theme view.
  $effect(() => {
    if (!previewShown && previewLook !== null) previewLook = null;
  });

  // Colors, shape, fonts and extended styling of the active or previewed theme.
  const activeLook = $derived(previewLook ?? snap?.theme.look ?? null);
  const lookKey = $derived(activeLook ? JSON.stringify(activeLook) : null);
  $effect(() => {
    if (lookKey) applyTheme(JSON.parse(lookKey), appearance.dark);
  });

  function launchAtLogin(on: boolean) {
    if (!snap) return;
    snap.launchAtLogin = on;
    setLaunchAtLogin(on);
  }

  const startEditing = () => {
    if (snap && snap.settings.tab !== "usage") commit(setTab(snap.settings, "usage"));
    view = "usage";
    editing = true;
  };

  function chooseTab(t: Tab) {
    if (!snap || snap.settings.tab === t) return;
    // Editing only exists on the usage page.
    editing = false;
    commit(setTab(snap.settings, t));
  }

  // Pruned or cleared screenshots must not stay selected.
  $effect(() => {
    if (!snap) return;
    const paths = new Set(snap.shelf.map((i) => i.path));
    if (selection.some((p) => !paths.has(p))) selection = selection.filter((p) => paths.has(p));
  });

  const toggle = (path: string) => (selection = selection.includes(path) ? selection.filter((p) => p !== path) : [...selection, path]);

  function removeShelf(paths?: string[]) {
    if (!snap) return;
    snap.shelf = paths ? snap.shelf.filter((i) => !paths.includes(i.path)) : [];
    shelfDelete(paths);
  }

  function clearAll() {
    if (!confirmingClear) {
      confirmingClear = true;
      clearTimeout(clearTimer);
      clearTimer = setTimeout(() => (confirmingClear = false), 3000);
      return;
    }
    clearTimeout(clearTimer);
    confirmingClear = false;
    removeShelf();
  }

  async function copySelection() {
    if (!(await shelfCopy(selectedItems.map((i) => i.path)))) return;
    copiedSelection = true;
    clearTimeout(copiedTimer);
    copiedTimer = setTimeout(() => (copiedSelection = false), 1200);
  }

  const copyOne = (item: ShelfItem) => shelfCopy([item.path]);

  const pop = (node: Element) => {
    const reduced = reducedMotion();
    return scale(node, { start: 0.8, duration: reduced ? 0 : 180, easing: cubicOut });
  };
  const stopEditing = () => (editing = false);

  function choosePeriod(p: Period) {
    if (!snap) return;
    snap.period = p;
    if (isTauri) setPeriod(p);
    else snap.usage = demoUsage(p);
  }

  onMount(() => {
    let cancelled = false;
    (async () => {
      // Labels are measured (segmented control, panel size): wait for the brand font first.
      await document.fonts.ready;
      const first = await getState();
      if (cancelled) return;
      snap = first;
      await onState((s) => {
        if (s.theme.selected === pickedTheme) pickedTheme = undefined;
        snap = s;
      });
      await onPanel(
        () => {
          clock.now = Date.now();
          setPatternsActive(true);
          visible = false;
          requestAnimationFrame(() => requestAnimationFrame(() => (visible = true)));
        },
        () => {
          setPatternsActive(false);
          visible = false;
          // The panel opens on the usage page again, never in the middle of editing.
          editing = false;
          view = "usage";
          settingsProvider = null;
          pickingTheme = false;
          previewLook = null;
          pickingAccounts = false;
          selection = [];
          confirmingClear = false;
        },
      );
      // Development aid for screenshots: `#settings`, `#settings/claude`, `#settings/theme` or `#edit` opens there.
      const [start, page] = location.hash.slice(1).split("/");
      if (start === "settings") {
        view = "settings";
        if (page === "theme") pickingTheme = true;
        else if (page === "accounts") pickingAccounts = true;
        else settingsProvider = (page as ProviderId) || null;
      } else if (start === "edit") editing = true;
      else if (start === "shelf") snap.settings = setTab(snap.settings, "shelf");
    })();

    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        if (editing) editing = false;
        else hidePanel();
      } else if (e.key === "Enter" && editing && !(e.target as Element).closest("button, select, [data-card]")) {
        editing = false;
      }
    };
    window.addEventListener("keydown", onKey);
    return () => {
      cancelled = true;
      clearTimeout(clearTimer);
      clearTimeout(copiedTimer);
      window.removeEventListener("keydown", onKey);
    };
  });

  // The window is sized to the content, so it never covers more of the desktop than it shows.
  $effect(() => {
    if (!root || !content) return;
    const el = root;
    const observer = new ResizeObserver(() => contentResized(el.offsetWidth, el.scrollHeight));
    observer.observe(el);
    observer.observe(content);
    return () => observer.disconnect();
  });
</script>

{#snippet usageBlocks()}
  {#if snap}
    <ScopedTheme screen="usage">
    {#if !hasProviders}
      <div class="block neutral reveal" style:--i={0}>
        <BlockArt fill="neutral" />
        <p class="hint">Sign in to a provider in a terminal:</p>
        {#each PROVIDERS as p (p)}
          <div class="signin-row"><Glyph provider={p} size={12} /><CommandChip command={LOGIN_COMMAND[p]} /></div>
        {/each}
      </div>
    {:else if cards.length || issues.length}
      <CardGrid
        {snap}
        {cards}
        rows={cardRows}
        {sizeOf}
        {editing}
        onEdit={startEditing}
        onHide={(p) => commit(setShowsInPanel(snap!.settings, p, false))}
        onSize={(p, size: CardSize) => commit(setCardSize(snap!.settings, p, size, cards))}
        onReorder={(next) => commit(reorder(snap!.settings, next))}
      />
      {#each issues as p (p)}
        <div class="reveal" style:--i={cardRows.length} use:holdToEdit={editing ? null : startEditing}>
          <EditChrome {editing} title={PROVIDER_NAME[p]} seed={PROVIDERS.indexOf(p) * 1.9} onHide={() => commit(setShowsInPanel(snap!.settings, p, false))}>
            <IssueRow provider={p} state={snap.limits[p] ?? { state: "loading" }} />
          </EditChrome>
        </div>
      {/each}
    {/if}

    {#each accountUsage?.tiles ?? [] as tile (tile.id)}
      {#if tile.kind === "group"}
        <AccountGroupTile group={tile.group} members={tile.members} />
      {:else}
        <AccountTile account={tile.account} />
      {/if}
    {/each}

    {#if spendShown}
      <div class="reveal" style:--i={cardRows.length + 1} use:holdToEdit={editing ? null : startEditing}>
        <EditChrome {editing} title="Spent" seed={5.3} onHide={() => commit(setShowsSpending(snap!.settings, false))}>
          {#if snap.hasUsage}
            <SpendBlock usage={snap.usage} error={snap.usageError} period={snap.period} onPeriod={choosePeriod} />
          {:else}
            <div class="block importing">
              <BlockArt fill="accent" />
              <span>Importing usage from local session logs…</span>
              <div class="progress"><div style:width="{snap.importPercent ?? 0}%"></div></div>
            </div>
          {/if}
        </EditChrome>
      </div>
    {/if}

    {#if editing && (hiddenProviders.length > 0 || !snap.settings.showsSpending || hasAccountTiles || accountUsage?.replacedProviders.size)}
      <div class="hidden-list">
        {#if hasAccountTiles || accountUsage?.replacedProviders.size}
          <button class="add" onclick={manageAccounts}>Manage accounts</button>
        {/if}
        {#each hiddenProviders as p (p)}
          <button class="add" aria-label="Show {PROVIDER_NAME[p]}" onclick={() => commit(setShowsInPanel(snap!.settings, p, true))}>
            <Icons name="plus" size={9} />{PROVIDER_NAME[p]}
          </button>
        {/each}
        {#if !snap.settings.showsSpending}
          <button class="add" aria-label="Show Spent" onclick={() => commit(setShowsSpending(snap!.settings, true))}>
            <Icons name="plus" size={9} />Spent
          </button>
        {/if}
      </div>
    {:else if !editing && panelEmpty}
      <div class="block neutral empty reveal" style:--i={0}>
        <BlockArt fill="neutral" />
        <p class="hint">Everything is hidden from the panel</p>
        {#if accountUsage?.hasAccounts && (!snap.connected.length || accountUsage.replacedProviders.size)}
          <button class="pill-button prominent" onclick={manageAccounts}>Manage accounts</button>
        {:else}
          <button class="pill-button prominent" onclick={startEditing}>Edit panel</button>
        {/if}
      </div>
    {/if}
    </ScopedTheme>
  {/if}
{/snippet}

<div class="root" class:account-scroll={pickingAccounts || (tab === "usage" && hasAccountTiles)} bind:this={root}>
  {#if snap}
    <div class="content" class:visible style:width="{contentWidth}px" bind:this={content}>
      <div class="stage">
        {#if view === "settings"}
          <div class="page beside" in:pageIn out:pageOut>
            <div class="block settings" class:studio-wide={previewShown}>
              <BlockArt fill="surface" />
              <SettingsView
                {snap}
                bind:provider={settingsProvider}
                bind:pickingTheme
                bind:pickingAccounts
                {selectedTheme}
                {commit}
                onAccountSettings={commitAccountSettings}
                onTheme={pickTheme}
                onPreviewLook={(l) => (previewLook = l)}
                onThemeSaved={handleThemeSaved}
                onLaunch={launchAtLogin}
                onBack={() => (view = "usage")}
                onArrange={startEditing}
                onQuit={quit}
              />
            </div>
            {#if previewShown}
              <!-- Only there to be looked at. -->
              <div class="page preview" inert aria-hidden="true" in:previewIn>
                <div class="top"><TabSwitcher selected="usage" onSelect={() => {}} /></div>
                {@render usageBlocks()}
              </div>
            {/if}
          </div>
        {:else}
          <div class="page" in:pageIn out:pageOut>
            <div class="top">
              <TabSwitcher selected={tab} onSelect={chooseTab} />
              {#if tab === "shelf"}
                <div class="expand" transition:pop>
                  <RoundButton
                    floating
                    size={36}
                    icon={expanded ? "collapse" : "expand"}
                    label={expanded ? "Make shelf smaller" : "Make shelf bigger"}
                    onclick={() => commit(setShelfExpanded(snap!.settings, !expanded))}
                  />
                </div>
              {/if}
            </div>

            <div class="stage">
              {#if tab === "usage"}
                <div class="page" in:pageIn out:pageOut>
                  {@render usageBlocks()}
                </div>
              {:else}
                <div class="page" in:pageIn out:pageOut>
                  <ScopedTheme screen="shelf">
                    <ShelfGrid
                      items={snap.shelf}
                      width={shelfWidth}
                      columns={expanded ? 4 : 2}
                      maxHeight={expanded ? 560 : 380}
                      {selection}
                      onToggle={toggle}
                      onCopy={copyOne}
                    />
                  </ScopedTheme>
                </div>
              {/if}
            </div>

          {#snippet trailing(updateShown: boolean)}
            {#if snap!.update && updateShown}
              <button class="pill-button prominent" disabled={snap!.updating} onclick={installUpdate} use:tip={`Update to Burn ${snap!.update}`}>
                {snap!.updating ? "Updating…" : "Update"}
              </button>
            {/if}
            <RoundButton icon="gear" label="Settings" onclick={() => (view = "settings")} />
          {/snippet}

            <footer class="footer reveal" style:--i={cardRows.length + 2}>
              <div class="row-in" class:off={!usageRow} inert={!usageRow}>
                <span class="status grow" class:hidden={!snap.hasUsage}>{snap.syncing ? "Syncing…" : synced(snap.lastSync, clock.now)}</span>
                {#if snap.usage && snap.usage.cost > 0}<ShareButton period={snap.period} />{/if}
                {@render trailing(true)}
              </div>
              <div class="row-in" class:off={!shelfRow} inert={!shelfRow}>
                <span class="status grow">{selection.length > 0 ? `${selection.length} selected` : ""}</span>
                {#if selection.length > 0}
                  <button class="pill-button" onclick={() => (selection = [])}>Deselect</button>
                  <button class="pill-button prominent copy" onclick={copySelection}>{copiedSelection ? "Copied" : `Copy ${selection.length}`}</button>
                {:else if snap.shelf.length > 0}
                  <button class="pill-button" class:destructive={confirmingClear} onclick={clearAll}>{confirmingClear ? "Clear all?" : "Clear"}</button>
                {/if}
                <!-- Kept out of the way while screenshots are selected; the footer is full then. -->
                {@render trailing(selection.length === 0)}
              </div>
              <div class="row-in" class:off={!editRow} inert={!editRow}>
                <span class="status grow">{cards.length > 1 ? "Drag to reorder" : ""}</span>
                <button class="pill-button prominent" onclick={stopEditing}>Done</button>
              </div>
            </footer>
          </div>
        {/if}
      </div>
    </div>
  {/if}
  <Tip />
</div>

<style>
  /* Room around the blocks for their shadows (Bento.shadowInset), and on top for the edit chrome's hide buttons. */
  .root {
    width: fit-content;
    min-width: 332px;
    padding: 12px 14px 18px;
  }
  .account-scroll {
    max-height: 100vh;
    overflow: hidden auto;
    scrollbar-width: thin;
  }
  .content {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
    transform-origin: bottom center;
    transform: scale(0.96);
    opacity: 0;
  }
  .content.visible {
    transform: none;
    opacity: 1;
    transition:
      transform 200ms var(--ease-out),
      opacity 200ms var(--ease-out);
  }
  /* Blocks fade and lift in, staggered (Bento.swift `Reveal`). Only on the way in. */
  .stage {
    position: relative;
  }
  .page {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
  }
  .settings {
    background: color-mix(in srgb, var(--surface) calc(var(--surface-opacity) * 100%), transparent);
  }
  /* Settings, and the panel next to it while a theme is being picked. */
  .beside {
    flex-direction: row;
    align-items: flex-start;
    gap: 14px;
  }
  .beside > * {
    flex: none;
    width: 304px;
  }
  .beside > .studio-wide {
    width: 328px;
  }
  /* Above the shelf's scroll area, which reaches a little past the grid for shadows. */
  .top {
    position: relative;
    z-index: 1;
    display: flex;
    align-items: center;
    justify-content: space-between;
    padding-bottom: 2px;
  }
  :global(.reveal) {
    opacity: 0;
    transform: translateY(6px);
  }
  .visible :global(.reveal) {
    opacity: 1;
    transform: none;
    transition:
      opacity 220ms var(--ease-out),
      transform 220ms var(--ease-out);
    transition-delay: calc(var(--i, 0) * 30ms);
  }
  .empty {
    align-items: center;
    padding: 18px 12px;
  }
  .hidden-list {
    display: flex;
    flex-wrap: wrap;
    gap: var(--gap);
    animation: fade-in 180ms var(--ease-out);
  }
  .add {
    position: relative;
    display: inline-flex;
    align-items: center;
    gap: 5px;
    height: 32px;
    padding: 0 12px;
    border-radius: var(--pill);
    background: var(--surface);
    font-size: 12px;
    font-weight: 700;
    box-shadow:
      0 4px 20px var(--shadow),
      inset 0 0 0 0.5px var(--hairline);
    transition: transform 120ms ease-out;
  }
  .add::after {
    content: "";
    position: absolute;
    inset: -4px -2px;
  }
  .add:active {
    transform: scale(0.97);
  }
  @keyframes fade-in {
    from {
      opacity: 0;
    }
  }
  .neutral {
    background: color-mix(in srgb, var(--neutral) calc(var(--surface-opacity) * 100%), transparent);
    display: flex;
    flex-direction: column;
    gap: var(--item-gap);
  }
  .hint {
    color: var(--secondary);
  }
  .signin-row {
    display: flex;
    align-items: center;
    gap: var(--item-gap);
  }
  .importing {
    background: color-mix(in srgb, var(--accent) calc(var(--surface-opacity) * 100%), transparent);
    color: var(--accent-ink);
    font-size: calc(11px * var(--type-scale));
    display: flex;
    flex-direction: column;
    gap: var(--item-gap);
  }
  .progress {
    height: var(--meter-thickness);
    border-radius: var(--meter-radius);
    background: color-mix(in srgb, var(--meter-track) calc(var(--meter-track-opacity) * 100%), transparent);
    overflow: hidden;
  }
  .progress div {
    height: 100%;
    background: var(--meter-fill);
    transition: width var(--motion-slow) var(--ease-out);
  }
  .footer {
    display: grid;
    min-height: 36px;
    margin-top: 2px;
    padding: 4px 4px 4px 12px;
    border-radius: var(--pill);
    background: color-mix(in srgb, var(--surface) calc(var(--surface-opacity) * 100%), transparent);
    box-shadow: var(--block-shadow);
    border: var(--border-width) var(--border-style) var(--border-color);
    backdrop-filter: var(--block-backdrop);
    -webkit-backdrop-filter: var(--block-backdrop);
    font-size: calc(11px * var(--type-scale));
  }
  /* Both rows sit in the same cell and crossfade, so the footer never changes size. */
  .row-in {
    grid-area: 1 / 1;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: var(--gap);
    transition: opacity 150ms ease-out;
  }
  .row-in.off {
    opacity: 0;
    pointer-events: none;
  }
  .status {
    color: var(--secondary);
  }
  .grow {
    flex: 1;
    min-width: 0;
  }
  .copy {
    min-width: 64px;
  }
  .status.hidden {
    opacity: 0;
  }
</style>
