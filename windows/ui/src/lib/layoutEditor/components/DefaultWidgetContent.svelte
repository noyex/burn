<!--
  Built-in themed fallback renderer for any LayoutWidget when no custom host snippet is provided.
  Uses Burn's .block + BlockArt + theme tokens exclusively so every theme (including loud themes) works.
-->
<script lang="ts">
  import BlockArt from "../../components/BlockArt.svelte";
  import type { LayoutIconId, WidgetRenderContext } from "../types";
  import LayoutGlyph from "./LayoutGlyph.svelte";

  let { ctx }: { ctx: WidgetRenderContext } = $props();

  const iconId = $derived<LayoutIconId>(ctx.display.icon ?? defaultIconForKind(ctx.widget.kind));
  const title = $derived(ctx.widget.title ?? ctx.widget.source.targetId);
  const bgVar = $derived(`var(--${ctx.surfaceToken})`);
  const inkVar = $derived(ctx.usesInkVar ? `var(--${ctx.surfaceToken}-ink)` : "var(--text)");
  const isSingleRow = $derived(ctx.frame.h <= 1 || ctx.display.density === "minimal");
  const isTall = $derived(ctx.frame.h >= 3);
  const isActionable = $derived(!ctx.editing && ctx.clickAction.type !== "none");
  const showSpark = $derived(
    ctx.display.showSparkline && !isSingleRow && ctx.datum.sparkline && ctx.datum.sparkline.length > 0 && ctx.frame.w >= 2,
  );
  const maxSpark = $derived(
    ctx.datum.sparkline ? Math.max(1, ...ctx.datum.sparkline) : 1,
  );

  function defaultIconForKind(kind: string): LayoutIconId {
    switch (kind) {
      case "spendSummary":
        return "wallet";
      case "usageBreakdown":
        return "chart";
      case "proxyStatus":
        return "server";
      case "resourceMetric":
      case "resourceOverview":
        return "cpu";
      case "accountGroupSummary":
        return "users";
      case "accountCard":
        return "user";
      case "toolLauncher":
        return "wrench";
      case "shelfPreview":
        return "shelf";
      default:
        return "gauge";
    }
  }
</script>

<div
  class="block tile"
  class:compact={ctx.display.density === "compact" || ctx.compact}
  class:single-row={isSingleRow}
  class:tall={isTall}
  class:actionable={isActionable}
  style:background={bgVar}
  style:color={inkVar}
>
  <BlockArt
    fill={ctx.surfaceToken}
    level={ctx.datum.progress !== undefined ? ctx.datum.progress / 100 : undefined}
  />

  {#if isSingleRow}
    <div class="row-line">
      {#if ctx.display.showHeader}
        <span class="brand">
          <LayoutGlyph name={iconId} size={12} />
          <span class="title">{title}</span>
        </span>
      {/if}
      <span class="value-inline tabular">{ctx.datum.primaryValue}</span>
      {#if isActionable}
        <span class="action-hint" aria-hidden="true"><LayoutGlyph name="chevron-right" size={10} /></span>
      {/if}
    </div>
    {#if ctx.display.showProgress && ctx.datum.progress !== undefined}
      <div class="bar" aria-hidden="true">
        <div class="fill" style:width="{Math.min(100, Math.max(0, ctx.datum.progress))}%"></div>
      </div>
    {/if}
    {#if ctx.display.subtitle || (ctx.display.showReset && ctx.datum.resetLabel)}
      <div class="caption">{ctx.display.subtitle ?? ctx.datum.resetLabel}</div>
    {/if}
  {:else}
    {#if ctx.display.showHeader}
      <div class="header">
        <span class="brand">
          <LayoutGlyph name={iconId} size={12} />
          <span class="title">{title}</span>
        </span>
        {#if ctx.datum.plan && !ctx.compact}
          <span class="plan">{ctx.datum.plan}</span>
        {/if}
        {#if ctx.display.showBadge && ctx.datum.badge}
          <span class="badge">{ctx.datum.badge}</span>
        {/if}
        {#if isActionable}
          <span class="action-hint" aria-hidden="true"><LayoutGlyph name="chevron-right" size={10} /></span>
        {/if}
      </div>
    {/if}

    <div class="spacer"></div>

    <div class="metric-row">
      <div class="metric-main">
        <div class="value tabular" class:large={isTall}>{ctx.datum.primaryValue}</div>
        <div class="caption">
          {ctx.display.subtitle ?? ctx.datum.primaryLabel}
          {#if ctx.display.showReset && ctx.datum.resetLabel && !ctx.compact}
            · {ctx.datum.resetLabel}
          {/if}
        </div>
      </div>

      {#if ctx.datum.secondaryValue && !ctx.compact}
        <div class="secondary tabular">{ctx.datum.secondaryValue}</div>
      {/if}
    </div>

    {#if ctx.display.showProgress && ctx.datum.progress !== undefined && !showSpark}
      <div class="bar" aria-hidden="true">
        <div class="fill" style:width="{Math.min(100, Math.max(0, ctx.datum.progress))}%"></div>
      </div>
    {/if}

    {#if showSpark && ctx.datum.sparkline}
      <div class="spark" aria-hidden="true">
        {#each ctx.datum.sparkline as val, idx (idx)}
          <span
            class="spark-bar"
            style:height="{Math.max(14, Math.round((val / maxSpark) * 100))}%"
          ></span>
        {/each}
      </div>
    {/if}
  {/if}
</div>

<style>
  .tile {
    display: flex;
    flex-direction: column;
    height: 100%;
    width: 100%;
    padding: 10px 12px;
    overflow: hidden;
    gap: 4px;
    transition: transform 150ms var(--ease-out);
  }
  .tile.compact {
    padding: 8px 10px;
    gap: 3px;
  }
  .tile.single-row {
    justify-content: center;
    padding: 8px 10px;
    gap: 4px;
  }
  .tile.actionable {
    cursor: pointer;
  }
  .tile.actionable:hover .action-hint {
    opacity: 0.95;
    transform: translateX(1px);
  }
  .header,
  .row-line {
    display: flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
  }
  .brand {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    min-width: 0;
    margin-right: auto;
  }
  .title {
    font-weight: 700;
    font-size: 12px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .plan {
    font-size: 10px;
    opacity: 0.65;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .badge {
    font-size: 10px;
    font-weight: 700;
    padding: 1px 6px;
    border-radius: var(--pill);
    background: color-mix(in srgb, currentColor 16%, transparent);
    white-space: nowrap;
  }
  .action-hint {
    opacity: 0.55;
    transition:
      opacity 150ms ease-out,
      transform 150ms var(--ease-out);
  }
  .spacer {
    flex: 1;
    min-height: 2px;
  }
  .metric-row {
    display: flex;
    align-items: flex-end;
    justify-content: space-between;
    gap: 8px;
    min-width: 0;
  }
  .metric-main {
    min-width: 0;
  }
  .value {
    font-family: var(--font-display);
    font-weight: 800;
    font-size: 28px;
    line-height: 1;
    letter-spacing: -0.8px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .compact .value {
    font-size: 22px;
  }
  .value.large {
    font-size: 36px;
  }
  .value-inline {
    font-family: var(--font-display);
    font-weight: 800;
    font-size: 18px;
    line-height: 1;
    white-space: nowrap;
  }
  .secondary {
    font-size: 10.5px;
    opacity: 0.72;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    text-align: right;
  }
  .caption {
    font-size: 10.5px;
    opacity: 0.74;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    margin-top: 2px;
  }
  .bar {
    height: 4px;
    border-radius: var(--pill);
    background: color-mix(in srgb, currentColor 20%, transparent);
    overflow: hidden;
    flex: none;
  }
  .fill {
    height: 100%;
    border-radius: var(--pill);
    background: currentColor;
    transition: width 220ms var(--ease-out);
  }
  .spark {
    display: flex;
    align-items: flex-end;
    gap: 3px;
    height: 20px;
    margin-top: 4px;
    flex: none;
  }
  .spark-bar {
    flex: 1;
    border-radius: var(--radius-small);
    background: color-mix(in srgb, currentColor 32%, transparent);
    min-height: 3px;
  }
  .spark-bar:last-child {
    background: currentColor;
  }
</style>
