<!--
  Reusable Burn 2.0 layout viewing canvas and interactive editor workspace.
  - Backed by PR #47 layoutEngine document/history via `LayoutEditorController`
  - Accepts injectable `renderWidget` and `renderShelf` snippets for host integration
  - Adapts cleanly from narrow (260-304px) to wide (644px+) dimensions with dynamic height reporting
  - 100% themeable through Burn CSS variables and BlockArt
-->
<script lang="ts">
  import { slide } from "svelte/transition";
  import { cubicOut } from "svelte/easing";
  import BlockArt from "../../components/BlockArt.svelte";
  import ScopedTheme from "../../components/ScopedTheme.svelte";
  import { reducedMotion } from "../../motion";
  import { tip } from "../../tip.svelte";
  import type { LayoutScreen } from "../../layoutEngine";
  import type { ShelfItem, ThemeScopeContext } from "../../types";
  import { resolveScreenIcon } from "../catalog";
  import type { LayoutEditorController } from "../store.svelte";
  import type {
    ShelfContentSnippet,
    WidgetClickActionEvent,
    WidgetContentSnippet,
  } from "../types";
  import type { BurnWorkspaceActions } from "../../burnFileIntegration";
  import LayoutCanvas from "./LayoutCanvas.svelte";
  import LayoutGlyph from "./LayoutGlyph.svelte";
  import ShelfPreservedView from "./ShelfPreservedView.svelte";
  import ScreenProfileDrawer from "./ScreenProfileDrawer.svelte";
  import WidgetInspectorDrawer from "./WidgetInspectorDrawer.svelte";
  import WidgetLibraryDrawer from "./WidgetLibraryDrawer.svelte";

  type ActiveDrawer =
    | null
    | { kind: "library" }
    | { kind: "inspector"; widgetId: string }
    | { kind: "manager"; tab: "screens" | "profiles" };

  let {
    controller,
    renderWidget,
    renderShelf,
    shelfItems = [],
    availableThemes = [],
    burnActions,
    resolveScreenScope,
    onWidgetAction,
    onContentResize,
    constrainWidth = true,
    showHeader = true,
    previewOnly = false,
  }: {
    controller: LayoutEditorController;
    renderWidget?: WidgetContentSnippet;
    renderShelf?: ShelfContentSnippet;
    shelfItems?: readonly ShelfItem[];
    availableThemes?: readonly { id: string; title: string }[];
    burnActions?: BurnWorkspaceActions;
    resolveScreenScope?: (screen: LayoutScreen) => ThemeScopeContext;
    onWidgetAction?: (event: WidgetClickActionEvent) => void;
    onContentResize?: (size: { width: number; height: number }) => void;
    /** When true, sizes the workspace to `controller.panelWidth`; set false if parent owns width. */
    constrainWidth?: boolean;
    showHeader?: boolean;
    /** Hides editing controls when rendered as a live preview beside Theme Studio. */
    previewOnly?: boolean;
  } = $props();

  const activeScreenScope = $derived<ThemeScopeContext>(
    resolveScreenScope ? resolveScreenScope(controller.activeScreen) : { screen: controller.activeScreen.id },
  );

  let rootEl = $state<HTMLDivElement | undefined>();
  let drawer = $state<ActiveDrawer>(null);
  let hiddenTrayOpen = $state(false);
  let groupNameDraft = $state("");
  let showingGroupPrompt = $state(false);

  const inspectedWidget = $derived.by(() => {
    if (drawer?.kind !== "inspector") return null;
    const id = drawer.widgetId;
    return controller.activeScreen.widgets.find((w) => w.id === id) ?? null;
  });

  $effect(() => {
    if (!controller.editing) {
      drawer = null;
      showingGroupPrompt = false;
      hiddenTrayOpen = false;
    }
  });

  $effect(() => {
    if (drawer?.kind === "inspector" && !inspectedWidget) {
      drawer = null;
    }
  });

  $effect(() => {
    if (!rootEl || !onContentResize) return;
    const el = rootEl;
    const report = () => onContentResize({ width: Math.ceil(el.offsetWidth), height: Math.ceil(el.offsetHeight) });
    report();
    const observer = new ResizeObserver(report);
    observer.observe(el);
    return () => observer.disconnect();
  });

  const drawerTransition = (node: Element) =>
    slide(node, { duration: reducedMotion() ? 0 : 180, easing: cubicOut });

  function toggleLibrary() {
    drawer = drawer?.kind === "library" ? null : { kind: "library" };
  }

  function toggleManager(tab: "screens" | "profiles") {
    drawer = drawer?.kind === "manager" && drawer.tab === tab ? null : { kind: "manager", tab };
  }

  function openInspector(widgetId: string) {
    controller.selectWidget(widgetId);
    drawer = { kind: "inspector", widgetId };
  }

  function isEditableElement(target: EventTarget | null): boolean {
    if (!(target instanceof HTMLElement)) return false;
    return target.tagName === "INPUT" || target.tagName === "TEXTAREA" || target.tagName === "SELECT" || target.isContentEditable;
  }

  function handleKeyDown(e: KeyboardEvent) {
    if (e.key === "Escape") {
      if (drawer) {
        e.preventDefault();
        drawer = null;
        return;
      }
      if (showingGroupPrompt) {
        e.preventDefault();
        showingGroupPrompt = false;
        return;
      }
      if (controller.selectedWidgetIds.length > 0) {
        e.preventDefault();
        controller.clearSelection();
        return;
      }
      if (controller.editing) {
        e.preventDefault();
        controller.setEditing(false);
      }
      return;
    }

    if (!controller.editing || isEditableElement(e.target)) return;

    const mod = e.ctrlKey || e.metaKey;
    if (mod && e.key.toLowerCase() === "z" && !e.shiftKey) {
      e.preventDefault();
      controller.undo();
    } else if ((mod && e.key.toLowerCase() === "z" && e.shiftKey) || (mod && e.key.toLowerCase() === "y")) {
      e.preventDefault();
      controller.redo();
    }
  }

  function commitQuickGroup() {
    controller.groupSelectedWidgets(groupNameDraft.trim() || undefined);
    groupNameDraft = "";
    showingGroupPrompt = false;
  }
</script>

<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
<div
  class="workspace"
  class:narrow={controller.isNarrow}
  class:editing={controller.editing}
  bind:this={rootEl}
  style:width={constrainWidth ? `${controller.panelWidth}px` : "100%"}
  role="region"
  aria-label="Layout workspace"
  onkeydown={handleKeyDown}
>
  <span class="sr-only" aria-live="polite">{controller.statusMessage}</span>

  {#if showHeader}
    <header class="top-bar">
      {#if !controller.editing}
        <div class="switcher" role="tablist" aria-label="Screens">
          {#each controller.visibleScreens as screen (screen.id)}
            {@const active = controller.activeScreen.id === screen.id}
            <button
              type="button"
              class="switch-tab"
              class:selected={active}
              role="tab"
              aria-selected={active}
              use:tip={screen.name}
              onclick={() => controller.switchScreen(screen.id)}
            >
              <LayoutGlyph name={resolveScreenIcon(screen)} size={13} />
              {#if !controller.isNarrow || controller.visibleScreens.length <= 3 || active}
                <span class="tab-label">{screen.name}</span>
              {/if}
            </button>
          {/each}
        </div>

        <div class="top-right">
          {#if controller.profiles.length > 1}
            <button
              type="button"
              class="profile-chip"
              use:tip={`Active profile: ${controller.activeProfile.name}`}
              onclick={() => {
                controller.setEditing(true);
                drawer = { kind: "manager", tab: "profiles" };
              }}
            >
              <LayoutGlyph name="layers" size={11} />
              <span class="profile-name">{controller.activeProfile.name}</span>
            </button>
          {/if}

          {#if !previewOnly}
            <button
              type="button"
              class="round-ctl"
              aria-label="Edit layout"
              use:tip={"Edit layout"}
              onclick={() => controller.setEditing(true)}
            >
              <LayoutGlyph name="edit" size={13} />
            </button>
          {/if}
        </div>
      {:else}
        <div class="block edit-toolbar">
          <BlockArt fill="surface" />

          <div class="edit-row">
            <button
              type="button"
              class="pill-button"
              class:active-pill={drawer?.kind === "library"}
              aria-expanded={drawer?.kind === "library"}
              onclick={toggleLibrary}
            >
              <span class="btn-inner">
                <LayoutGlyph name="plus" size={11} />
                <span>Add</span>
              </span>
            </button>

            <div class="icon-cluster">
              <button
                type="button"
                class="tool-icon"
                disabled={!controller.canUndo}
                aria-label="Undo"
                use:tip={"Undo (Ctrl+Z)"}
                onclick={() => controller.undo()}
              >
                <LayoutGlyph name="undo" size={12} />
              </button>
              <button
                type="button"
                class="tool-icon"
                disabled={!controller.canRedo}
                aria-label="Redo"
                use:tip={"Redo (Ctrl+Shift+Z)"}
                onclick={() => controller.redo()}
              >
                <LayoutGlyph name="redo" size={12} />
              </button>
              <button
                type="button"
                class="tool-icon"
                aria-label="Reset current screen"
                use:tip={"Reset current screen"}
                onclick={() => controller.resetActiveScreen()}
              >
                <LayoutGlyph name="reset" size={12} />
              </button>
            </div>

            <button
              type="button"
              class="pill-button prominent done-btn"
              onclick={() => controller.setEditing(false)}
            >
              Done
            </button>
          </div>

          <div class="edit-subrow">
            <div class="screen-tabs" role="tablist" aria-label="Edit screens">
              {#each controller.screens as screen (screen.id)}
                {@const active = controller.activeScreen.id === screen.id}
                {@const hidden = !controller.isScreenVisible(screen.id)}
                <button
                  type="button"
                  class="mini-tab"
                  class:selected={active}
                  class:muted={hidden}
                  role="tab"
                  aria-selected={active}
                  onclick={() => controller.switchScreen(screen.id)}
                >
                  <LayoutGlyph name={resolveScreenIcon(screen)} size={11} />
                  <span>{screen.name}</span>
                </button>
              {/each}
            </div>

            <div class="manager-btns">
              <button
                type="button"
                class="tool-pill"
                class:active-pill={drawer?.kind === "manager" && drawer.tab === "screens"}
                aria-label="Manage screens"
                use:tip={"Screens & order"}
                onclick={() => toggleManager("screens")}
              >
                <LayoutGlyph name="layers" size={11} />
                {#if !controller.isNarrow}<span>Screens</span>{/if}
              </button>
              <button
                type="button"
                class="tool-pill tabular"
                class:active-pill={drawer?.kind === "manager" && drawer.tab === "profiles"}
                aria-label="Profiles and panel width"
                use:tip={"Profiles & panel width"}
                onclick={() => toggleManager("profiles")}
              >
                <LayoutGlyph name="width" size={11} />
                <span>{controller.panelWidth}px</span>
              </button>
            </div>
          </div>
        </div>
      {/if}
    </header>
  {/if}

  {#if controller.editing && !controller.isShelfScreen && controller.selectedWidgetIds.length > 0}
    <div class="block selection-bar" transition:drawerTransition>
      <BlockArt fill="neutral" />
      <span class="sel-count tabular">{controller.selectedWidgetIds.length} selected</span>

      {#if showingGroupPrompt}
        <div class="group-prompt">
          <!-- svelte-ignore a11y_autofocus -->
          <input
            class="group-name-input"
            type="text"
            placeholder="Group name"
            bind:value={groupNameDraft}
            autofocus
            onkeydown={(e) => {
              if (e.key === "Enter") commitQuickGroup();
              if (e.key === "Escape") showingGroupPrompt = false;
            }}
          />
          <button type="button" class="pill-button prominent" onclick={commitQuickGroup}>Save</button>
        </div>
      {:else}
        <div class="sel-actions">
          {#if controller.selectedWidgetIds.length === 1 && controller.selectedWidgetId}
            <button
              type="button"
              class="tool-pill"
              onclick={() => openInspector(controller.selectedWidgetId!)}
            >
              <LayoutGlyph name="sliders" size={11} />
              <span>Edit</span>
            </button>
          {/if}
          <button
            type="button"
            class="tool-pill"
            onclick={() => (showingGroupPrompt = true)}
          >
            <LayoutGlyph name="group" size={11} />
            <span>Group</span>
          </button>
          <button
            type="button"
            class="tool-pill"
            onclick={() => controller.clearSelection()}
          >
            Clear
          </button>
        </div>
      {/if}
    </div>
  {/if}

  {#if drawer?.kind === "library"}
    <div transition:drawerTransition>
      <WidgetLibraryDrawer
        {controller}
        onClose={() => (drawer = null)}
        onAdded={() => {
          if (controller.isNarrow) drawer = null;
        }}
      />
    </div>
  {:else if drawer?.kind === "inspector" && inspectedWidget}
    <div transition:drawerTransition>
      <WidgetInspectorDrawer
        {controller}
        widget={inspectedWidget}
        {burnActions}
        onClose={() => (drawer = null)}
      />
    </div>
  {:else if drawer?.kind === "manager"}
    <div transition:drawerTransition>
      <ScreenProfileDrawer
        {controller}
        initialTab={drawer.tab}
        {availableThemes}
        {burnActions}
        onClose={() => (drawer = null)}
      />
    </div>
  {/if}

  <main class="stage">
    <ScopedTheme screen={activeScreenScope.screen} screenFallback={activeScreenScope.screenFallback}>
      {#if controller.isShelfScreen}
        <ShelfPreservedView
          screen={controller.activeScreen}
          panelWidth={controller.panelWidth}
          editing={controller.editing}
          items={shelfItems}
          {renderShelf}
          onUpdateShelf={(mutate) => controller.updateShelf(controller.activeScreen.id, mutate)}
        />
      {:else}
        <LayoutCanvas
          {controller}
          {renderWidget}
          {onWidgetAction}
          onOpenInspector={openInspector}
          onOpenLibrary={() => {
            controller.setEditing(true);
            drawer = { kind: "library" };
          }}
        />
      {/if}
    </ScopedTheme>
  </main>

  {#if controller.editing && !controller.isShelfScreen && controller.hiddenWidgets.length > 0}
    <div class="block hidden-tray">
      <BlockArt fill="neutral" />
      <button
        type="button"
        class="tray-toggle"
        aria-expanded={hiddenTrayOpen}
        onclick={() => (hiddenTrayOpen = !hiddenTrayOpen)}
      >
        <span class="tray-title">
          <LayoutGlyph name="eye-off" size={12} />
          <span>Hidden widgets ({controller.hiddenWidgets.length})</span>
        </span>
        <LayoutGlyph name={hiddenTrayOpen ? "chevron-down" : "chevron-right"} size={12} />
      </button>

      {#if hiddenTrayOpen}
        <div class="tray-list" transition:drawerTransition>
          {#each controller.hiddenWidgets as hidden (hidden.id)}
            <div class="tray-row">
              <span class="tray-name">{hidden.title ?? hidden.source.targetId}</span>
              <div class="tray-actions">
                <button
                  type="button"
                  class="pill-button"
                  onclick={() => controller.restoreWidget(hidden.id)}
                >
                  Restore
                </button>
                <button
                  type="button"
                  class="tool-icon danger"
                  aria-label="Delete {hidden.title ?? hidden.id}"
                  onclick={() => controller.removeWidget(hidden.id)}
                >
                  <LayoutGlyph name="trash" size={11} />
                </button>
              </div>
            </div>
          {/each}
        </div>
      {/if}
    </div>
  {/if}
</div>

<style>
  .workspace {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
    max-width: 100%;
    color: var(--text);
    font-family: var(--font);
    transition: width 200ms var(--ease-out);
  }
  .sr-only {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .top-bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: var(--gap);
    min-width: 0;
  }
  .switcher {
    display: flex;
    align-items: center;
    gap: 2px;
    padding: 3px;
    border-radius: var(--pill);
    background: var(--switcher);
    color: var(--switcher-ink);
    box-shadow:
      0 4px 20px var(--shadow),
      inset 0 0 0 0.5px var(--hairline);
    overflow-x: auto;
    scrollbar-width: none;
    max-width: 100%;
  }
  .switcher::-webkit-scrollbar {
    display: none;
  }
  .switch-tab {
    position: relative;
    display: inline-flex;
    align-items: center;
    gap: 5px;
    height: 28px;
    padding: 0 10px;
    border-radius: var(--pill);
    font-size: 11.5px;
    opacity: 0.62;
    white-space: nowrap;
    transition: opacity 140ms ease-out, background 140ms ease-out, transform 120ms ease-out;
  }
  .switch-tab::after {
    content: "";
    position: absolute;
    inset: -5px 0;
  }
  .switch-tab:hover {
    opacity: 0.9;
  }
  .switch-tab.selected {
    opacity: 1;
    font-weight: 700;
    background: color-mix(in srgb, var(--switcher-ink) 18%, transparent);
  }
  .switch-tab:active {
    transform: scale(0.96);
  }
  .tab-label {
    max-width: 84px;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .top-right {
    display: flex;
    align-items: center;
    gap: 6px;
    flex: none;
  }
  .profile-chip {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    height: 30px;
    padding: 0 10px;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--secondary);
    font-size: 11px;
    box-shadow:
      0 4px 16px var(--shadow),
      inset 0 0 0 0.5px var(--hairline);
    transition: background 140ms ease-out, color 140ms ease-out;
  }
  .profile-chip:hover {
    background: var(--raised);
    color: var(--text);
  }
  .profile-name {
    max-width: 72px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .round-ctl {
    position: relative;
    display: grid;
    place-items: center;
    width: 32px;
    height: 32px;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--secondary);
    box-shadow:
      0 4px 20px var(--shadow),
      inset 0 0 0 0.5px var(--hairline);
    transition: background 140ms ease-out, color 140ms ease-out, transform 120ms ease-out;
  }
  .round-ctl::after {
    content: "";
    position: absolute;
    inset: -5px;
  }
  .round-ctl:hover {
    background: var(--raised);
    color: var(--text);
  }
  .round-ctl:active {
    transform: scale(0.96);
  }

  .edit-toolbar {
    width: 100%;
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding: 8px 10px;
    background: var(--surface);
    color: var(--text);
  }
  .edit-row {
    display: flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
  }
  .btn-inner {
    display: inline-flex;
    align-items: center;
    gap: 5px;
  }
  .icon-cluster {
    display: inline-flex;
    align-items: center;
    gap: 2px;
    padding: 2px;
    border-radius: var(--pill);
    background: var(--neutral);
  }
  .tool-icon {
    position: relative;
    display: grid;
    place-items: center;
    width: 24px;
    height: 24px;
    border-radius: var(--pill);
    color: var(--text);
    transition: background 120ms ease-out, opacity 120ms ease-out;
  }
  .tool-icon::after {
    content: "";
    position: absolute;
    inset: -5px -2px;
  }
  .tool-icon:hover:not(:disabled) {
    background: var(--neutral-hover);
  }
  .tool-icon:disabled {
    opacity: 0.32;
    cursor: default;
  }
  .tool-icon.danger:hover {
    color: var(--danger);
  }
  .done-btn {
    margin-left: auto;
  }
  .active-pill {
    box-shadow: inset 0 0 0 1.5px var(--text);
    font-weight: 700;
  }
  .edit-subrow {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
    flex-wrap: wrap;
    padding-top: 6px;
    border-top: 1px solid var(--hairline);
  }
  .screen-tabs {
    display: flex;
    align-items: center;
    gap: 4px;
    overflow-x: auto;
    scrollbar-width: none;
    min-width: 0;
    flex: 1;
  }
  .screen-tabs::-webkit-scrollbar {
    display: none;
  }
  .mini-tab {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    height: 24px;
    padding: 0 8px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--secondary);
    font-size: 10.5px;
    white-space: nowrap;
    flex: none;
  }
  .mini-tab.selected {
    background: var(--text);
    color: var(--base);
    font-weight: 700;
  }
  .mini-tab.muted {
    opacity: 0.55;
  }
  .manager-btns {
    display: flex;
    align-items: center;
    gap: 4px;
    flex: none;
  }
  .tool-pill {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    height: 24px;
    padding: 0 8px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--text);
    font-size: 10.5px;
    white-space: nowrap;
    transition: background 120ms ease-out;
  }
  .tool-pill:hover {
    background: var(--neutral-hover);
  }

  .selection-bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    padding: 6px 10px;
    background: var(--neutral);
    color: var(--text);
    flex-wrap: wrap;
  }
  .sel-count {
    font-size: 11px;
    font-weight: 700;
  }
  .sel-actions,
  .group-prompt {
    display: flex;
    align-items: center;
    gap: 4px;
    flex-wrap: wrap;
  }
  .group-name-input {
    width: 112px;
    height: 26px;
    padding: 0 8px;
    border: 0;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--text);
    font: inherit;
    font-size: 11px;
  }

  .stage {
    min-width: 0;
  }

  .hidden-tray {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 8px 10px;
    background: var(--neutral);
    color: var(--text);
  }
  .tray-toggle {
    display: flex;
    align-items: center;
    justify-content: space-between;
    width: 100%;
    min-height: 24px;
    font-size: 11.5px;
    font-weight: 700;
  }
  .tray-title {
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .tray-list {
    display: flex;
    flex-direction: column;
    gap: 4px;
    padding-top: 4px;
    border-top: 1px solid var(--hairline);
  }
  .tray-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .tray-name {
    font-size: 11.5px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .tray-actions {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    flex: none;
  }

  @media (prefers-reduced-motion: reduce) {
    .workspace {
      transition: none;
    }
  }
</style>
