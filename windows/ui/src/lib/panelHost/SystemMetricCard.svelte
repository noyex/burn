<!--
  Themeable renderer for live Windows system widgets (`overview`, `disk`, `cpu`, `memory`,
  `battery`, `network`, `apps`) fed via `PanelExternalDataProvider.resolveSystemMetric`.
  Uses Burn theme CSS variables exclusively so Light, Dark, and Loud themes all hold cleanly.
-->
<script lang="ts">
  import BlockArt from "../components/BlockArt.svelte";
  import { LayoutGlyph, type LayoutIconId, type WidgetRenderContext } from "../layoutEditor";
  import { tip } from "../tip.svelte";
  import type { ExternalMetricReading } from "./catalog";

  let {
    ctx,
    reading,
    title,
  }: {
    ctx: WidgetRenderContext;
    reading: ExternalMetricReading | null;
    title?: string;
  } = $props();

  const targetId = $derived(ctx.widget.source.targetId);
  const label = $derived(title?.trim() || ctx.widget.title?.trim() || defaultTitle(targetId));
  const icon = $derived<LayoutIconId>(ctx.display.icon ?? defaultIcon(targetId));
  const isSingleRow = $derived(ctx.frame.h <= 1 || ctx.display.density === "minimal");
  const isUnavailable = $derived(!reading || reading.available === false);
  const isOverview = $derived(Boolean(reading?.columns && reading.columns.length > 0));
  const isRows = $derived(Boolean(reading?.rows && reading.rows.length > 0));
  const isNetwork = $derived(targetId === "network" && isRows);

  const artLevel = $derived.by<number | undefined>(() => {
    if (!reading || reading.available === false) return undefined;
    if (reading.progress === undefined) return undefined;
    if (targetId === "battery") return reading.progress / 100;
    return 1 - reading.progress / 100;
  });

  const sparklineGeometry = $derived.by(() => {
    const vals = reading?.sparkline;
    if (!vals || vals.length < 2) return null;
    const width = 120;
    const height = 24;
    const maxSlots = Math.max(30, vals.length);
    const step = width / (maxSlots - 1);
    const startX = (maxSlots - vals.length) * step;
    const points = vals.map((v, i) => {
      const clamped = Math.min(100, Math.max(0, v));
      const x = startX + i * step;
      const y = 1.5 + (height - 3) * (1 - clamped / 100);
      return [x, y] as const;
    });
    const line = points.map(([x, y], i) => `${i === 0 ? "M" : "L"}${x.toFixed(1)},${y.toFixed(1)}`).join(" ");
    const firstX = points[0][0].toFixed(1);
    const lastX = points[points.length - 1][0].toFixed(1);
    const area = `${line} L${lastX},${height} L${firstX},${height} Z`;
    return { width, height, line, area };
  });

  function defaultTitle(id: string): string {
    switch (id) {
      case "cpu":
        return "CPU";
      case "memory":
        return "Memory";
      case "disk":
        return "Disk";
      case "network":
        return "Network";
      case "battery":
        return "Battery";
      case "apps":
        return "Using most memory";
      case "overview":
        return "System";
      default:
        return "System";
    }
  }

  function defaultIcon(id: string): LayoutIconId {
    switch (id) {
      case "memory":
        return "memory";
      case "disk":
        return "disk";
      case "network":
        return "network";
      case "battery":
        return "bolt";
      case "apps":
        return "layers";
      default:
        return "cpu";
    }
  }
</script>

<div
  class="block sys-card"
  class:compact={ctx.compact || ctx.display.density === "compact"}
  class:single-row={isSingleRow}
  class:unavailable={isUnavailable}
  style:--fill="var(--{ctx.surfaceToken})"
  style:--ink={ctx.usesInkVar ? `var(--${ctx.surfaceToken}-ink)` : "var(--text)"}
  data-system-widget={targetId}
  data-telemetry-unavailable={isUnavailable ? "system" : undefined}
  use:tip={reading?.tooltip ?? ""}
>
  <BlockArt fill={ctx.surfaceToken} level={artLevel} />

  {#if isUnavailable}
    <div class="head">
      <span class="head-title">
        <LayoutGlyph name={icon} size={12} />
        <strong>{label}</strong>
      </span>
    </div>
    {#if isSingleRow}
      <div class="inline-row">
        <span class="val-inline tabular dim">{reading?.primaryValue ?? "--"}</span>
        <span class="muted">{reading?.primaryLabel ?? "Not connected"}</span>
      </div>
    {:else}
      <div class="spacer"></div>
      <div class="val tabular dim">{reading?.primaryValue ?? "--"}</div>
      <div class="caption">{reading?.primaryLabel ?? "Not connected"}</div>
    {/if}
  {:else if isOverview && reading?.columns}
    <div class="overview-grid" class:overview-single={isSingleRow}>
      {#each reading.columns as col, index (col.id)}
        {#if index > 0}
          <div class="divider" aria-hidden="true"></div>
        {/if}
        <div class="overview-col" data-system-col={col.id}>
          <div class="col-head">
            <span class="col-label">{col.label}</span>
            {#if col.status && col.status !== "normal"}
              <span class="dot" class:full={col.status === "full"} aria-hidden="true"></span>
            {/if}
          </div>
          <div class="col-val tabular" class:dim={!col.available}>
            <span>{col.value}</span>{#if col.unit}<span class="col-unit">{col.unit}</span>{/if}
          </div>
          {#if !isSingleRow && col.progress !== undefined && ctx.display.showProgress}
            <div class="meter thin" aria-hidden="true">
              <div class="meter-fill" style:width="{Math.min(100, Math.max(0, col.progress))}%"></div>
            </div>
          {/if}
        </div>
      {/each}
    </div>
  {:else if isNetwork && reading?.rows}
    {#if ctx.display.showHeader}
      <div class="head">
        <span class="head-title">
          <LayoutGlyph name={icon} size={12} />
          <strong>{label}</strong>
        </span>
      </div>
    {/if}
    <div class="spacer"></div>
    <div class="net-rates">
      {#each reading.rows as row (row.id)}
        <div class="net-row" class:net-secondary={row.tone === "secondary"}>
          <LayoutGlyph name={row.id === "up" ? "arrow-up" : "arrow-down"} size={row.tone === "secondary" ? 10 : 12} />
          <span class="tabular">{row.value}</span>
        </div>
      {/each}
    </div>
  {:else if isRows && reading?.rows}
    {#if ctx.display.showHeader}
      <div class="head">
        <span class="head-title">
          <LayoutGlyph name={icon} size={12} />
          <strong>{label}</strong>
        </span>
      </div>
    {/if}
    <div class="apps-list">
      {#each reading.rows as row (row.id)}
        <div class="app-row">
          <span class="app-name">{row.label}</span>
          <span class="app-mem tabular">{row.value}</span>
          {#if row.meta}
            <span class="app-cpu tabular">{row.meta}</span>
          {/if}
        </div>
      {/each}
    </div>
  {:else if isSingleRow && reading}
    <div class="inline-row">
      {#if ctx.display.showHeader}
        <span class="head-title">
          <LayoutGlyph name={icon} size={12} />
          <strong>{label}</strong>
        </span>
      {/if}
      <span class="val-inline tabular">
        {reading.primaryValue}{#if reading.primaryUnit}<span class="unit-inline"> {reading.primaryUnit}</span>{/if}
      </span>
    </div>
    {#if ctx.display.showProgress && reading.progress !== undefined}
      <div class="meter thin" aria-hidden="true">
        <div class="meter-fill" style:width="{Math.min(100, Math.max(0, reading.progress))}%"></div>
      </div>
    {/if}
  {:else if reading}
    {#if ctx.display.showHeader}
      <div class="head">
        <span class="head-title">
          <LayoutGlyph name={icon} size={12} />
          <strong>{label}</strong>
        </span>
        {#if targetId === "disk" && !ctx.compact}
          <span class="head-meta tabular">{reading.primaryLabel}</span>
        {/if}
        {#if ctx.display.showBadge && reading.badge}
          <span class="badge" class:warn={reading.status === "warn"} class:full={reading.status === "full"}>
            {reading.badge}
          </span>
        {/if}
      </div>
    {/if}

    <div class="spacer"></div>

    <div class="hero-val tabular" class:wide={ctx.canonicalFrame.w >= 9}>
      <span>{reading.primaryValue}</span>{#if reading.primaryUnit}<span class="hero-unit">{reading.primaryUnit}</span>{/if}
    </div>

    {#if ctx.display.showSparkline && sparklineGeometry}
      <svg
        class="sparkline"
        viewBox="0 0 {sparklineGeometry.width} {sparklineGeometry.height}"
        preserveAspectRatio="none"
        aria-hidden="true"
      >
        <line
          x1="0"
          y1={sparklineGeometry.height - 0.75}
          x2={sparklineGeometry.width}
          y2={sparklineGeometry.height - 0.75}
          stroke="currentColor"
          stroke-opacity="0.2"
          stroke-width="1.2"
        />
        <path d={sparklineGeometry.area} fill="currentColor" fill-opacity="0.14" />
        <path
          d={sparklineGeometry.line}
          fill="none"
          stroke="currentColor"
          stroke-width="1.5"
          stroke-linecap="round"
          stroke-linejoin="round"
        />
      </svg>
    {:else if ctx.display.showProgress && reading.progress !== undefined && targetId !== "battery"}
      <div class="meter" aria-hidden="true">
        <div class="meter-fill" style:width="{Math.min(100, Math.max(0, reading.progress))}%"></div>
      </div>
    {/if}

    {#if targetId !== "disk" && targetId !== "cpu"}
      <div class="caption">{ctx.display.subtitle ?? reading.primaryLabel}</div>
    {:else if targetId === "disk" && ctx.compact}
      <div class="caption">{reading.primaryLabel}</div>
    {/if}
  {/if}
</div>

<style>
  .sys-card {
    display: flex;
    flex-direction: column;
    gap: 5px;
    height: 100%;
    width: 100%;
    overflow: hidden;
    background: color-mix(in srgb, var(--fill) calc(var(--surface-opacity) * 100%), transparent);
    color: var(--ink);
  }
  .sys-card.compact {
    padding: 9px 11px;
    gap: 4px;
  }
  .sys-card.single-row {
    justify-content: center;
    padding: 8px 11px;
    gap: 5px;
  }
  .head {
    display: flex;
    align-items: center;
    gap: 6px;
    min-width: 0;
  }
  .head-title {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    min-width: 0;
    margin-right: auto;
  }
  .head-title strong {
    font-size: calc(12px * var(--type-scale));
    font-weight: var(--font-weight-strong);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .head-meta {
    font-size: calc(10.5px * var(--type-scale));
    opacity: 0.68;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .badge {
    font-size: calc(10px * var(--type-scale));
    font-weight: var(--font-weight-strong);
    padding: 1px 6px;
    border-radius: var(--pill);
    background: color-mix(in srgb, currentColor 15%, transparent);
    white-space: nowrap;
    flex: none;
  }
  .badge.warn,
  .badge.full {
    background: var(--ink);
    color: var(--fill);
  }
  .spacer {
    flex: 1;
    min-height: 2px;
  }
  .hero-val {
    font-family: var(--font-display);
    font-weight: var(--font-display-weight);
    font-size: calc(28px * var(--display-scale));
    line-height: 1;
    letter-spacing: -0.03em;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .compact .hero-val {
    font-size: calc(24px * var(--display-scale));
  }
  .hero-val.wide {
    font-size: calc(34px * var(--display-scale));
  }
  .hero-unit {
    margin-left: 0.22em;
    font-size: 0.44em;
    font-weight: var(--font-weight-strong);
    letter-spacing: 0;
    opacity: 0.85;
  }
  .val {
    font-family: var(--font-display);
    font-weight: var(--font-display-weight);
    font-size: calc(24px * var(--display-scale));
    line-height: 1;
  }
  .inline-row {
    display: flex;
    align-items: baseline;
    justify-content: space-between;
    gap: 8px;
    min-width: 0;
  }
  .val-inline {
    font-family: var(--font-display);
    font-weight: var(--font-display-weight);
    font-size: calc(17px * var(--display-scale));
    line-height: 1;
    white-space: nowrap;
  }
  .unit-inline {
    font-size: 0.65em;
    font-weight: var(--font-weight-strong);
    opacity: 0.8;
  }
  .dim {
    opacity: 0.5;
  }
  .caption,
  .muted {
    font-size: calc(10.5px * var(--type-scale));
    opacity: 0.74;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .meter {
    height: var(--meter-thickness);
    border-radius: var(--meter-radius);
    background: color-mix(in srgb, var(--meter-track) calc(var(--meter-track-opacity) * 100%), transparent);
    overflow: hidden;
    flex: none;
    margin-top: 2px;
  }
  .meter.thin {
    height: 4px;
  }
  .meter-fill {
    height: 100%;
    border-radius: var(--meter-radius);
    background: var(--meter-fill);
    transition: width var(--motion-slow) var(--ease-out);
  }
  .sparkline {
    width: 100%;
    height: 22px;
    display: block;
    flex: none;
    margin-top: 2px;
  }
  /* Dashboard multi-column overview (mirrors DashboardSystem in Swift) */
  .overview-grid {
    display: flex;
    align-items: stretch;
    height: 100%;
    gap: 0;
    min-width: 0;
  }
  .overview-single {
    align-items: center;
  }
  .divider {
    width: 1px;
    flex: none;
    margin: 2px 10px;
    background: color-mix(in srgb, currentColor 14%, transparent);
  }
  .overview-col {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    justify-content: space-between;
    gap: 4px;
  }
  .col-head {
    display: flex;
    align-items: center;
    gap: 4px;
    min-width: 0;
  }
  .col-label {
    font-size: calc(10.5px * var(--type-scale));
    opacity: 0.7;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .dot {
    width: 6px;
    height: 6px;
    border-radius: var(--pill);
    background: currentColor;
    opacity: 0.75;
    flex: none;
  }
  .dot.full {
    background: var(--danger);
    opacity: 1;
  }
  .col-val {
    font-family: var(--font-display);
    font-weight: var(--font-display-weight);
    font-size: calc(20px * var(--display-scale));
    line-height: 1.05;
    letter-spacing: -0.02em;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .col-unit {
    margin-left: 0.22em;
    font-size: 0.5em;
    font-weight: var(--font-weight-strong);
    letter-spacing: 0;
    opacity: 0.75;
  }
  /* Network throughput rows */
  .net-rates {
    display: flex;
    flex-direction: column;
    gap: 3px;
  }
  .net-row {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    font-family: var(--font-display);
    font-weight: var(--font-display-weight);
    font-size: calc(18px * var(--display-scale));
    line-height: 1.1;
    white-space: nowrap;
  }
  .net-row.net-secondary {
    font-family: var(--font);
    font-weight: var(--font-weight-strong);
    font-size: calc(12px * var(--type-scale));
    opacity: 0.78;
  }
  /* Top apps list */
  .apps-list {
    display: flex;
    flex-direction: column;
    gap: 4px;
    margin-top: 6px;
    overflow: hidden auto;
    scrollbar-width: thin;
  }
  .app-row {
    display: flex;
    align-items: center;
    gap: 8px;
    min-height: 28px;
    font-size: calc(12px * var(--type-scale));
  }
  .app-name {
    flex: 1;
    min-width: 0;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .app-mem {
    font-weight: var(--font-weight-strong);
    white-space: nowrap;
  }
  .app-cpu {
    min-width: 28px;
    text-align: right;
    font-size: calc(10.5px * var(--type-scale));
    opacity: 0.68;
    white-space: nowrap;
  }
</style>
