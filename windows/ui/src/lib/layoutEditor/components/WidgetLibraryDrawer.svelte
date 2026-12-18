<!-- Searchable, categorized widget library drawer for adding widgets to the active grid screen. -->
<script lang="ts">
  import BlockArt from "../../components/BlockArt.svelte";
  import { filterWidgetTemplates } from "../catalog";
  import type { LayoutEditorController } from "../store.svelte";
  import {
    WIDGET_LIBRARY_CATEGORIES,
    type WidgetLibraryCategory,
    type WidgetLibraryTemplate,
  } from "../types";
  import LayoutGlyph from "./LayoutGlyph.svelte";

  let {
    controller,
    onClose,
    onAdded,
  }: {
    controller: LayoutEditorController;
    onClose: () => void;
    onAdded?: (widgetId: string) => void;
  } = $props();

  let query = $state("");
  let category = $state<WidgetLibraryCategory | "All">("All");

  const categories: readonly (WidgetLibraryCategory | "All")[] = ["All", ...WIDGET_LIBRARY_CATEGORIES];
  const filtered = $derived(filterWidgetTemplates(controller.catalog.templates, query, category));

  function addTemplate(tpl: WidgetLibraryTemplate) {
    if (controller.isShelfScreen) return;
    const id = controller.addWidgetFromTemplate(tpl);
    if (id) onAdded?.(id);
  }
</script>

<section class="block drawer" aria-label="Widget library">
  <BlockArt fill="surface" />

  <header class="head">
    <span class="title">Add widget</span>
    <button type="button" class="icon-close" aria-label="Close widget library" onclick={onClose}>
      <LayoutGlyph name="close" size={12} />
    </button>
  </header>

  {#if controller.isShelfScreen}
    <div class="shelf-notice">
      <p>Shelf is a dedicated screenshot screen. Switch to a grid screen or create a new one to add widgets.</p>
      <button
        type="button"
        class="pill-button prominent"
        onclick={() => {
          controller.addCustomScreen("Custom", { icon: "grid", activate: true });
        }}
      >
        New grid screen
      </button>
    </div>
  {:else}
    <label class="search-wrap">
      <LayoutGlyph name="search" size={12} />
      <input
        class="search-input"
        type="search"
        placeholder="Search providers, spend, system..."
        aria-label="Search widget library"
        bind:value={query}
      />
      {#if query.length > 0}
        <button type="button" class="clear-btn" aria-label="Clear search" onclick={() => (query = "")}>
          <LayoutGlyph name="close" size={10} />
        </button>
      {/if}
    </label>

    <div class="cats" role="tablist" aria-label="Widget categories">
      {#each categories as cat (cat)}
        <button
          type="button"
          class="cat-pill"
          class:selected={category === cat}
          role="tab"
          aria-selected={category === cat}
          onclick={() => (category = cat)}
        >
          {cat}
        </button>
      {/each}
    </div>

    <div class="list">
      {#if filtered.length === 0}
        <p class="empty">No matching widgets for "{query}".</p>
      {:else}
        {#each filtered as tpl (tpl.id)}
          {@const usesInk =
            tpl.surfaceToken === "coral" ||
            tpl.surfaceToken === "mono" ||
            tpl.surfaceToken === "lavender" ||
            tpl.surfaceToken === "sky" ||
            tpl.surfaceToken === "accent"}
          <button
            type="button"
            class="item"
            onclick={() => addTemplate(tpl)}
          >
            <span
              class="swatch"
              style:background="var(--{tpl.surfaceToken})"
              style:color={usesInk ? `var(--${tpl.surfaceToken}-ink)` : "var(--text)"}
            >
              <LayoutGlyph name={tpl.icon} size={13} />
            </span>
            <span class="meta">
              <span class="item-top">
                <span class="item-title">{tpl.title}</span>
                <span class="item-size tabular">{tpl.defaultSize.w}×{tpl.defaultSize.h}</span>
              </span>
              <span class="item-desc">{tpl.description}</span>
            </span>
            <span class="add-mark" aria-hidden="true">
              <LayoutGlyph name="plus" size={12} />
            </span>
          </button>
        {/each}
      {/if}
    </div>
  {/if}
</section>

<style>
  .drawer {
    display: flex;
    flex-direction: column;
    gap: 8px;
    background: var(--surface);
    color: var(--text);
  }
  .head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .title {
    font-weight: 700;
    font-size: 13px;
  }
  .icon-close {
    position: relative;
    display: grid;
    place-items: center;
    width: 26px;
    height: 26px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--secondary);
    transition: background 140ms ease-out, color 140ms ease-out;
  }
  .icon-close::after {
    content: "";
    position: absolute;
    inset: -6px;
  }
  .icon-close:hover {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .search-wrap {
    display: flex;
    align-items: center;
    gap: 7px;
    padding: 0 10px;
    height: 32px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--secondary);
  }
  .search-wrap:focus-within {
    box-shadow: 0 0 0 1.5px var(--text);
    color: var(--text);
  }
  .search-input {
    flex: 1;
    min-width: 0;
    border: 0;
    outline: none;
    background: transparent;
    color: var(--text);
    font: inherit;
    font-size: 11.5px;
  }
  .clear-btn {
    display: grid;
    place-items: center;
    width: 18px;
    height: 18px;
    border-radius: var(--pill);
    color: var(--secondary);
  }
  .clear-btn:hover {
    color: var(--text);
  }
  .cats {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
  }
  .cat-pill {
    position: relative;
    height: 24px;
    padding: 0 9px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--secondary);
    font-size: 10.5px;
    transition: background 140ms ease-out, color 140ms ease-out;
  }
  .cat-pill::after {
    content: "";
    position: absolute;
    inset: -4px 0;
  }
  .cat-pill:hover {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .cat-pill.selected {
    background: var(--text);
    color: var(--base);
    font-weight: 700;
  }
  .list {
    display: flex;
    flex-direction: column;
    gap: 4px;
    max-height: 260px;
    overflow-y: auto;
    padding-right: 2px;
  }
  .item {
    display: flex;
    align-items: center;
    gap: 9px;
    width: 100%;
    padding: 7px 8px;
    border-radius: var(--radius-small);
    background: color-mix(in srgb, var(--text) 4%, transparent);
    text-align: left;
    transition: background 140ms ease-out, transform 120ms ease-out;
  }
  .item:hover {
    background: var(--neutral-hover);
  }
  .item:active {
    transform: scale(0.99);
  }
  .swatch {
    display: grid;
    place-items: center;
    width: 28px;
    height: 28px;
    border-radius: var(--radius-small);
    flex: none;
    box-shadow: inset 0 0 0 0.5px var(--hairline);
  }
  .meta {
    display: flex;
    flex-direction: column;
    gap: 1px;
    min-width: 0;
    flex: 1;
  }
  .item-top {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
  }
  .item-title {
    font-weight: 700;
    font-size: 11.5px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .item-size {
    font-size: 10px;
    color: var(--secondary);
    flex: none;
  }
  .item-desc {
    font-size: 10.5px;
    color: var(--secondary);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .add-mark {
    display: grid;
    place-items: center;
    width: 22px;
    height: 22px;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--text);
    flex: none;
  }
  .empty {
    font-size: 11px;
    color: var(--secondary);
    padding: 12px 4px;
    text-align: center;
  }
  .shelf-notice {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 8px;
    font-size: 11.5px;
    color: var(--secondary);
  }
</style>
