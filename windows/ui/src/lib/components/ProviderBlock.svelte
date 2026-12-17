<!--
  One provider as a solid block in its card color (UsageBlocks.swift `ProviderBlock`).
  L spans the width with the other windows on the right; M lists them below; S is one row with a
  meter of what's left. Scoped as widgetType="provider-card", widgetInstance=provider.
-->
<script lang="ts">
  import { clock } from "../clock.svelte";
  import { remaining, reset, resetsSoon } from "../format";
  import { cardSecondaries } from "../layout";
  import { alertColor, level } from "../level";
  import { isCustomMeters } from "../theme.svelte";
  import { setThemeScope, useScopedTheme } from "../themeScope.svelte";
  import { tip } from "../tip.svelte";
  import { PROVIDER_NAME, limitsOf, type CardColor, type CardSize, type LimitState, type LimitWindow, type ProviderId } from "../types";
  import BigPercent from "./BigPercent.svelte";
  import BlockArt from "./BlockArt.svelte";
  import Glyph from "./Glyph.svelte";
  import Icons from "./Icons.svelte";
  import Pulse from "./Pulse.svelte";
  import UsageMeter from "./UsageMeter.svelte";

  let {
    provider,
    state,
    primary,
    size,
    color,
    surfaceOverride,
    usesInkVar = true,
    hidden = [],
    customTitle,
    inheritScope = false,
  }: {
    provider: ProviderId;
    state: LimitState;
    primary: LimitWindow | null;
    size: CardSize;
    color: CardColor;
    surfaceOverride?: string;
    usesInkVar?: boolean;
    hidden?: string[];
    customTitle?: string;
    /** When mounted inside a layout cell's ScopedTheme, keep the cell's widgetInstance ID. */
    inheritScope?: boolean;
  } = $props();

  setThemeScope(() => (inheritScope ? {} : { widgetType: "provider-card", widgetInstance: provider }));
  const scoped = useScopedTheme();

  const fillToken = $derived(surfaceOverride ?? color);
  const inkToken = $derived(surfaceOverride ? (usesInkVar ? `${surfaceOverride}-ink` : "text") : `${color}-ink`);

  const limits = $derived(limitsOf(state));
  const others = $derived(limits && primary ? cardSecondaries(limits.windows, primary, hidden) : []);
  const hero = $derived(size === "l");
  const name = $derived(customTitle?.trim() || PROVIDER_NAME[provider]);
  const primaryLevel = $derived(primary ? level(primary.percent) : "normal");
  const customMeter = $derived(isCustomMeters(scoped.meters));
  const ringStyle = $derived(scoped.meters.style === "ring");

  function caption(w: LimitWindow): string {
    const r = reset(w.resetsAt, clock.now);
    if (!r) return w.label;
    if (!hero) return `${w.label} · ${r}`;
    return resetsSoon(w.resetsAt, clock.now) ? `${w.label} · resets in ${r}` : `${w.label} · resets ${r}`;
  }

  /** Why a window is flagged, and when it comes back. */
  function alertTip(w: LimitWindow): string {
    const r = reset(w.resetsAt, clock.now);
    const what = level(w.percent) === "full" ? `${w.label} limit used up` : `${w.label} limit almost used up, ${remaining(w.percent)}% left`;
    if (!r) return what;
    return resetsSoon(w.resetsAt, clock.now) ? `${what}. Resets in ${r}` : `${what}. Resets ${r}`;
  }

  function a11y(w: LimitWindow): string {
    return `${name} ${w.label}: ${remaining(w.percent)}% left, resets ${reset(w.resetsAt, clock.now)}`;
  }
</script>

{#snippet header(plan: string | null, showAlert: boolean, trailing?: () => any)}
  <div class="header">
    <span class="brand">
      <Glyph {provider} size={12} />
      <span class="name">{name}</span>
    </span>
    {#if plan}<span class="plan">{plan}</span>{/if}
    {#if showAlert && primary && primaryLevel !== "normal"}
      <span
        class="pill"
        style:background="var(--{color}-ink)"
        style:color={alertColor(primaryLevel, color, scoped.lightInk[color])}
        use:tip={alertTip(primary)}
      >
        {primaryLevel === "full" ? "Empty" : "Low"}
      </span>
    {/if}
    {@render trailing?.()}
  </div>
{/snippet}

{#snippet windowLabel(w: LimitWindow)}
  <span class="label">
    {#if level(w.percent) !== "normal"}
      <span use:tip={alertTip(w)}><Icons name="alert-circle" size={10} /></span>
    {/if}
    {w.label}
  </span>
{/snippet}

{#snippet small(w: LimitWindow)}
  <div class="small" aria-label={a11y(w)}>
    <span class="dim">{@render windowLabel(w)}</span>
    <span class="bold tabular">{remaining(w.percent)}%</span>
    {#if reset(w.resetsAt, clock.now)}<span class="dim">· {reset(w.resetsAt, clock.now)}</span>{/if}
  </div>
{/snippet}

<div
  class="block card {size}"
  style="{scoped.style ? `${scoped.style}; ` : ''}--block-fill: var(--{fillToken}); color: var(--{inkToken});"
  role="group"
  aria-label={name}
>
  <BlockArt fill={fillToken} level={primary ? remaining(primary.percent) / 100 : undefined} />
  {#if limits && primary}
    {#if size === "s"}
      {#snippet value()}
        <span class="value-s tabular">{remaining(primary!.percent)}%</span>
      {/snippet}
      {@render header(limits.plan, true, value)}
      <UsageMeter percent={remaining(primary.percent)} compact />
      {#if scoped.meters.showLabels}
        <div class="caption" aria-label={a11y(primary)}>{caption(primary)}</div>
      {/if}
    {:else if size === "m"}
      {@render header(limits.plan, true)}
      <div class="grow"></div>
      <div class="metric-row" aria-label={a11y(primary)}>
        <div class="metric-main">
          <BigPercent value={remaining(primary.percent)} size={38} />
          {#if scoped.meters.showLabels}<div class="caption">{caption(primary)}</div>{/if}
        </div>
        {#if customMeter && ringStyle}
          <UsageMeter percent={remaining(primary.percent)} />
        {/if}
      </div>
      {#if customMeter && !ringStyle}
        <div class="meter-slot"><UsageMeter percent={remaining(primary.percent)} /></div>
      {/if}
      {#each others as w (w.id)}
        <div class="after-3">{@render small(w)}</div>
      {/each}
    {:else}
      {@render header(limits.plan, true)}
      <div class="grow"></div>
      <div class="hero-row">
        <div class="hero-main">
          <div class="metric-row" aria-label={a11y(primary)}>
            <div class="metric-main">
              <BigPercent value={remaining(primary.percent)} size={52} />
              {#if scoped.meters.showLabels}<div class="caption">{caption(primary)}</div>{/if}
            </div>
            {#if customMeter && ringStyle}
              <UsageMeter percent={remaining(primary.percent)} />
            {/if}
          </div>
          {#if customMeter && !ringStyle}
            <div class="meter-slot"><UsageMeter percent={remaining(primary.percent)} /></div>
          {/if}
          {#each others.filter((w) => w.minor) as w (w.id)}
            <div class="after-4">{@render small(w)}</div>
          {/each}
        </div>
        <div class="hero-side">
          {#each others.filter((w) => !w.minor) as w (w.id)}
            <div class="hero-secondary" aria-label={a11y(w)}>
              <span class="dim">{@render windowLabel(w)}</span>
              <span class="value-l tabular">{remaining(w.percent)}%</span>
              <span class="dim">{reset(w.resetsAt, clock.now)}</span>
            </div>
          {/each}
        </div>
      </div>
    {/if}
  {:else if limits}
    <!-- Loaded but no windows reported: nothing to pulse for. -->
    {@render header(limits.plan, false)}
  {:else if size === "s"}
    {#snippet loadingValue()}
      <Pulse><span class="skel" style:width="36px" style:height="16px" style:opacity="0.22"></span></Pulse>
    {/snippet}
    {@render header(null, false, loadingValue)}
    <Pulse>
      <span class="skel" style:width="100%" style:height="4px" style:margin-top="5px"></span>
      <span class="skel" style:width="84px" style:height="9px" style:margin-top="6px"></span>
    </Pulse>
  {:else}
    {@render header(null, false)}
    <div class="grow"></div>
    <Pulse>
      <span class="skel" style:width={hero ? "92px" : "64px"} style:height={hero ? "40px" : "30px"} style:opacity="0.22"></span>
      <span class="skel" style:width="84px" style:height="9px" style:margin-top="6px"></span>
    </Pulse>
  {/if}
</div>

<style>
  .card {
    display: flex;
    flex-direction: column;
    min-height: 92px;
    height: 100%;
    background: color-mix(in srgb, var(--block-fill) calc(var(--surface-opacity) * 100%), transparent);
  }
  .card.l {
    min-height: 96px;
  }
  .card.s {
    min-height: 0;
    padding: calc(var(--block-padding) * 0.833);
    gap: calc(var(--item-gap) * 0.625);
  }
  .header {
    display: flex;
    align-items: center;
    gap: calc(var(--item-gap) * 0.75);
    white-space: nowrap;
    min-width: 0;
  }
  .brand {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    flex: none;
    margin-right: auto;
  }
  .name {
    font-weight: var(--font-weight-strong);
    font-size: calc(12px * var(--type-scale));
  }
  .plan {
    font-size: calc(10.5px * var(--type-scale));
    opacity: 0.6;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .pill {
    font-size: calc(10px * var(--type-scale));
    font-weight: var(--font-weight-strong);
    padding: 1px 6px;
    border-radius: var(--pill);
  }
  .grow {
    flex: 1;
    min-height: calc(var(--item-gap) * 1.25);
  }
  .metric-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: var(--item-gap);
  }
  .metric-main {
    min-width: 0;
  }
  .meter-slot {
    margin-top: calc(var(--item-gap) * 0.65);
  }
  .caption {
    font-size: calc(11px * var(--type-scale));
    opacity: 0.75;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    margin-top: 1px;
  }
  .after-3 {
    margin-top: calc(var(--item-gap) * 0.375);
  }
  .after-4 {
    margin-top: calc(var(--item-gap) * 0.5);
  }
  .small {
    display: flex;
    align-items: center;
    gap: 4px;
    font-size: calc(11px * var(--type-scale));
    white-space: nowrap;
  }
  .dim {
    opacity: 0.75;
  }
  .bold {
    font-weight: var(--font-weight-strong);
  }
  .label {
    display: inline-flex;
    align-items: center;
    gap: 3px;
  }
  .hero-row {
    display: flex;
    align-items: flex-end;
    justify-content: space-between;
    gap: var(--item-gap);
  }
  .hero-main {
    min-width: 0;
    flex: 1;
  }
  .hero-side {
    display: flex;
    align-items: flex-end;
    gap: 14px;
  }
  .hero-secondary {
    display: flex;
    flex-direction: column;
    align-items: flex-end;
    gap: 1px;
    font-size: calc(11px * var(--type-scale));
    white-space: nowrap;
  }
  .value-l {
    font-family: var(--font-display);
    font-weight: var(--font-display-weight);
    font-size: calc(22px * var(--display-scale));
    line-height: 1.05;
  }
  .value-s {
    font-family: var(--font-display);
    font-weight: var(--font-display-weight);
    font-size: calc(20px * var(--display-scale));
    line-height: 1;
  }
  .skel {
    display: block;
    border-radius: var(--pill);
    background: currentColor;
    opacity: 0.16;
  }
</style>
