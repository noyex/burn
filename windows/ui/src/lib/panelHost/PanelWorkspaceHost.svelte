<!--
  Isolated host adapter connecting Burn's live `Snapshot`, `LayoutEditorController`, `ShelfGrid`,
  safe widget click actions, and Theme Studio scoped preview so `App.svelte` stays lean.
-->
<script lang="ts">
  import { usageAccountTiles } from "../accountTiles";
  import { isTauri } from "../api";
  import type { BurnWorkspaceActions } from "../burnFileIntegration";
  import AccountGroupTile from "../components/AccountGroupTile.svelte";
  import BlockArt from "../components/BlockArt.svelte";
  import CommandChip from "../components/CommandChip.svelte";
  import Glyph from "../components/Glyph.svelte";
  import RoundButton from "../components/RoundButton.svelte";
  import ShelfGrid from "../components/ShelfGrid.svelte";
  import {
    LayoutWorkspace,
    type LayoutEditorController,
    type ShelfRenderContext,
    type WidgetClickActionEvent,
    type WidgetRenderContext,
  } from "../layoutEditor";
  import {
    LOGIN_COMMAND,
    PROVIDERS,
    type Period,
    type ShelfItem,
    type Snapshot,
  } from "../types";
  import { resolveGroupMembers, summarizeWidgetForClipboard, type PanelExternalDataProvider } from "./catalog";
  import PanelWidgetRenderer from "./PanelWidgetRenderer.svelte";
  import { resolveScreenScope } from "./scopes";

  let {
    controller,
    snap,
    hostData,
    selection = [],
    shelfWidth = 304,
    previewOnly = false,
    burnActions,
    onPeriod,
    onToggleShelfItem,
    onCopyShelfItem,
    onToggleShelfExpanded,
    onOpenSettings,
    onManageAccounts,
    onActionFeedback,
  }: {
    controller: LayoutEditorController;
    snap: Snapshot;
    hostData?: PanelExternalDataProvider;
    selection?: string[];
    shelfWidth?: number;
    previewOnly?: boolean;
    burnActions?: BurnWorkspaceActions;
    onPeriod: (p: Period) => void;
    onToggleShelfItem: (path: string) => void;
    onCopyShelfItem: (item: ShelfItem) => Promise<boolean>;
    onToggleShelfExpanded: (expanded: boolean) => void;
    onOpenSettings: (section?: "general" | "providers" | "accounts" | "themes" | "layout") => void;
    onManageAccounts: () => void;
    onActionFeedback?: (message: string) => void;
  } = $props();

  let expandedGroupId = $state<string | null>(null);
  const expandedGroup = $derived(
    expandedGroupId
      ? (snap.settings.accountSettings.groups.find((g) => g.id === expandedGroupId) ?? null)
      : null,
  );
  const expandedGroupMembers = $derived(expandedGroup ? resolveGroupMembers(snap, expandedGroup) : []);

  $effect(() => {
    if (previewOnly || controller.editing) expandedGroupId = null;
  });

  const accountUsage = $derived(usageAccountTiles(snap));
  const hasAnySource = $derived(Boolean(snap.connected.length || accountUsage.hasAccounts || accountUsage.tiles.length));
  const isDefaultEmptyUsage = $derived(
    !previewOnly &&
      !controller.editing &&
      controller.activeScreen.id === "screen-usage" &&
      !hasAnySource &&
      !snap.hasUsage &&
      snap.importPercent == null,
  );

  const availableThemes = $derived(
    snap.theme.available.map((t) => ({ id: t.id, title: t.title })),
  );

  async function handleWidgetAction(event: WidgetClickActionEvent) {
    switch (event.action.type) {
      case "openSettings": {
        const section = (event.action.target as "general" | "providers" | "accounts" | "themes" | "layout") ?? "general";
        if (section === "layout") {
          controller.setEditing(true);
        } else {
          onOpenSettings(section);
        }
        return;
      }
      case "copySummary": {
        if (!isTauri || previewOnly) return;
        const text = summarizeWidgetForClipboard(event.widget, snap, hostData);
        try {
          await navigator.clipboard.writeText(text);
          onActionFeedback?.("Summary copied");
        } catch {
          onActionFeedback?.("Clipboard unavailable");
        }
        return;
      }
      case "refreshSource": {
        await hostData?.onRefreshSource?.(event.widget);
        onActionFeedback?.(`Sync requested for ${event.widget.title ?? event.widget.source.targetId}`);
        return;
      }
      case "openKnownUrl": {
        if (!isTauri || previewOnly || !event.resolvedUrl) return;
        if (hostData?.onOpenExternalUrl) {
          await hostData.onOpenExternalUrl(event.resolvedUrl);
        } else if (typeof window !== "undefined") {
          window.open(event.resolvedUrl, "_blank", "noopener,noreferrer");
        }
        return;
      }
      default:
        return;
    }
  }
</script>

{#snippet renderWidget(ctx: WidgetRenderContext)}
  <PanelWidgetRenderer
    {ctx}
    {snap}
    {hostData}
    {onPeriod}
    onManageAccounts={onManageAccounts}
    onOpenGroupDetail={previewOnly ? undefined : (id) => (expandedGroupId = id)}
  />
{/snippet}

{#snippet renderShelf(shelfCtx: ShelfRenderContext)}
  <div class="shelf-host">
    {#if !previewOnly}
      <div class="shelf-bar">
        <span class="shelf-meta tabular">
          {selection.length > 0
            ? `${selection.length} selected`
            : `${snap.shelf.length} ${snap.shelf.length === 1 ? "screenshot" : "screenshots"}`}
        </span>
        <RoundButton
          floating
          size={30}
          icon={shelfCtx.shelf.expanded ? "collapse" : "expand"}
          label={shelfCtx.shelf.expanded ? "Make shelf smaller" : "Make shelf bigger"}
          onclick={() => {
            const nextExpanded = !shelfCtx.shelf.expanded;
            shelfCtx.onUpdateShelf((s) => {
              s.expanded = nextExpanded;
            });
            onToggleShelfExpanded(nextExpanded);
          }}
        />
      </div>
    {/if}

    <ShelfGrid
      items={snap.shelf}
      width={shelfWidth}
      columns={shelfCtx.shelf.expanded ? shelfCtx.shelf.expandedColumns : shelfCtx.shelf.compactColumns}
      maxHeight={shelfCtx.shelf.expanded ? 560 : 380}
      {selection}
      onToggle={onToggleShelfItem}
      onCopy={onCopyShelfItem}
    />
  </div>
{/snippet}

<div class="host-shell">
  {#if expandedGroupId && !previewOnly && !controller.editing}
    <div class="group-detail">
      <div class="group-detail-head">
        <RoundButton icon="chevron-left" label="Back" onclick={() => (expandedGroupId = null)} />
      </div>
      {#if expandedGroup}
        <AccountGroupTile
          group={expandedGroup}
          members={expandedGroupMembers}
          layoutOverride="stacked"
          fillHeight={false}
        />
      {:else}
        <p class="hint">This group no longer exists.</p>
      {/if}
    </div>
  {:else if isDefaultEmptyUsage}
    <div class="block neutral-signin">
      <BlockArt fill="neutral" />
      <p class="hint">Sign in to a provider in a terminal:</p>
      {#each PROVIDERS as p (p)}
        <div class="signin-row"><Glyph provider={p} size={12} /><CommandChip command={LOGIN_COMMAND[p]} /></div>
      {/each}
    </div>
  {:else}
    <LayoutWorkspace
      {controller}
      {renderWidget}
      {renderShelf}
      shelfItems={snap.shelf}
      {availableThemes}
      {burnActions}
      resolveScreenScope={resolveScreenScope}
      onWidgetAction={handleWidgetAction}
      constrainWidth={false}
      {previewOnly}
    />

    {#if !previewOnly && controller.editing && (accountUsage.hasAccounts || snap.settings.accountSettings.groups.length > 0)}
      <div class="edit-account-bar">
        <button type="button" class="pill-button" onclick={onManageAccounts}>Manage accounts</button>
      </div>
    {/if}
  {/if}
</div>

<style>
  .host-shell {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
    min-width: 0;
  }
  .shelf-host {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
  }
  .shelf-bar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    padding: 0 2px;
  }
  .shelf-meta {
    font-size: calc(11px * var(--type-scale));
    color: var(--secondary);
  }
  .neutral-signin {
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
  .edit-account-bar {
    display: flex;
    align-items: center;
    gap: var(--gap);
  }
  .group-detail {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
  }
  .group-detail-head {
    display: flex;
    align-items: center;
  }
</style>
