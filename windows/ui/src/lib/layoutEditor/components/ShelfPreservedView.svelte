<!--
  Preserves Burn's dedicated Shelf screenshot screen (`kind === "shelf"`) and `ShelfSemantics`.
  Hosts can inject a custom `renderShelf` snippet; otherwise falls back to Burn's `ShelfGrid`
  plus clean inline Shelf semantics controls in edit mode.
-->
<script lang="ts">
  import { DEFAULT_SHELF_SEMANTICS, type LayoutScreen, type ShelfSemantics } from "../../layoutEngine";
  import type { ShelfItem } from "../../types";
  import BlockArt from "../../components/BlockArt.svelte";
  import Segmented from "../../components/Segmented.svelte";
  import ShelfGrid from "../../components/ShelfGrid.svelte";
  import Switch from "../../components/Switch.svelte";
  import type { ShelfContentSnippet } from "../types";
  import LayoutGlyph from "./LayoutGlyph.svelte";

  let {
    screen,
    panelWidth,
    editing,
    items = [],
    renderShelf,
    onUpdateShelf,
  }: {
    screen: LayoutScreen;
    panelWidth: number;
    editing: boolean;
    items?: readonly ShelfItem[];
    renderShelf?: ShelfContentSnippet;
    onUpdateShelf: (mutate: (shelf: ShelfSemantics) => void) => void;
  } = $props();

  let selection = $state<string[]>([]);
  const shelf = $derived<ShelfSemantics>(screen.shelf ?? DEFAULT_SHELF_SEMANTICS);
  const columns = $derived(shelf.expanded ? shelf.expandedColumns : shelf.compactColumns);
  const retentionOptions: string[] = ["0", "7", "14", "30"];
  const retentionValue = $derived(
    retentionOptions.includes(String(shelf.retentionDays)) ? String(shelf.retentionDays) : "7",
  );

  function toggleItem(path: string) {
    selection = selection.includes(path) ? selection.filter((p) => p !== path) : [...selection, path];
  }

  async function copyItem(_item: ShelfItem): Promise<boolean> {
    return true;
  }
</script>

{#if renderShelf}
  {@render renderShelf({ screen, shelf, panelWidth, editing, items, onUpdateShelf })}
{:else}
  <div class="shelf-wrap">
    {#if editing}
      <div class="block shelf-controls">
        <BlockArt fill="surface" />
        <div class="controls-head">
          <span class="head-title">
            <LayoutGlyph name="shelf" size={13} />
            Shelf settings
          </span>
          <span class="head-note">Preserved screenshot screen</span>
        </div>

        <div class="row">
          <span class="label">Layout</span>
          <Segmented
            tone="neutral"
            options={["compact", "expanded"]}
            selected={shelf.expanded ? "expanded" : "compact"}
            label={(v) => (v === "expanded" ? `Wide (${shelf.expandedColumns})` : `Compact (${shelf.compactColumns})`)}
            onSelect={(v) =>
              onUpdateShelf((s) => {
                s.expanded = v === "expanded";
              })}
            ariaLabel="Shelf grid mode"
          />
        </div>

        <div class="row">
          <span class="label">Keep screenshots</span>
          <Segmented
            tone="neutral"
            options={retentionOptions}
            selected={retentionValue}
            label={(v) => (v === "0" ? "Forever" : `${v}d`)}
            onSelect={(v) =>
              onUpdateShelf((s) => {
                s.retentionDays = Number(v);
              })}
            ariaLabel="Shelf retention"
          />
        </div>

        <button
          type="button"
          class="toggle-row"
          role="switch"
          aria-checked={shelf.captureEnabled}
          onclick={() =>
            onUpdateShelf((s) => {
              s.captureEnabled = !s.captureEnabled;
            })}
        >
          <span class="label">Capture clipboard images</span>
          <Switch on={shelf.captureEnabled} />
        </button>

        <button
          type="button"
          class="toggle-row"
          role="switch"
          aria-checked={shelf.showFooterActions}
          onclick={() =>
            onUpdateShelf((s) => {
              s.showFooterActions = !s.showFooterActions;
            })}
        >
          <span class="label">Show footer actions</span>
          <Switch on={shelf.showFooterActions} />
        </button>
      </div>
    {/if}

    <ShelfGrid
      items={[...items]}
      width={Math.max(240, panelWidth - 24)}
      {columns}
      maxHeight={340}
      {selection}
      onToggle={toggleItem}
      onCopy={copyItem}
    />

    {#if shelf.showFooterActions && items.length > 0}
      <div class="block shelf-footer">
        <BlockArt fill="neutral" />
        <span class="footer-meta tabular">
          {selection.length > 0 ? `${selection.length} selected` : `${items.length} screenshots`}
        </span>
        <button
          type="button"
          class="pill-button"
          onclick={() =>
            onUpdateShelf((s) => {
              s.expanded = !s.expanded;
            })}
        >
          {shelf.expanded ? "Compact" : "Expand"}
        </button>
      </div>
    {/if}
  </div>
{/if}

<style>
  .shelf-wrap {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
  }
  .shelf-controls {
    display: flex;
    flex-direction: column;
    gap: 8px;
    background: var(--surface);
    color: var(--text);
  }
  .controls-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .head-title {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    font-weight: 700;
    font-size: 12px;
  }
  .head-note {
    font-size: 10.5px;
    color: var(--secondary);
  }
  .row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
  }
  .toggle-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    width: 100%;
    min-height: 30px;
    text-align: left;
  }
  .label {
    font-size: 11.5px;
    color: var(--text);
  }
  .shelf-footer {
    display: flex;
    align-items: center;
    justify-content: space-between;
    padding: 8px 12px;
    background: var(--neutral);
    color: var(--text);
  }
  .footer-meta {
    font-size: 11px;
    color: var(--secondary);
  }
</style>
