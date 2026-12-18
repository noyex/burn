<!-- What the period's usage would have cost at API prices, on the accent block. -->
<script lang="ts">
  import { bucketLabel, money, tokens } from "../format";
  import { setThemeScope, useScopedTheme } from "../themeScope.svelte";
  import { tip } from "../tip.svelte";
  import { PERIODS, PERIOD_TITLE, PROVIDERS, PROVIDER_NAME, type Period, type UsageSummary } from "../types";
  import BlockArt from "./BlockArt.svelte";
  import Pulse from "./Pulse.svelte";
  import Segmented from "./Segmented.svelte";
  import SpendBars from "./SpendBars.svelte";

  let {
    usage,
    error,
    period,
    onPeriod,
    customTitle,
    inheritScope = false,
  }: {
    usage: UsageSummary | null;
    error: string | null;
    period: Period;
    onPeriod: (p: Period) => void;
    customTitle?: string;
    inheritScope?: boolean;
  } = $props();

  setThemeScope(() => (inheritScope ? {} : { widgetType: "spend", widgetInstance: "spend" }));
  const scoped = useScopedTheme();

  const split = $derived(
    usage ? PROVIDERS.filter((p) => (usage.byProvider[p] ?? 0) > 0).map((p) => `${PROVIDER_NAME[p]} ${money(usage.byProvider[p]!)}`) : [],
  );
</script>

<div class="block spend" style={scoped.style || undefined}>
  <BlockArt fill="accent" />
  <div class="top">
    <span class="title" use:tip={"Estimated at API list prices"}>{customTitle?.trim() || "Spent"}</span>
    <Segmented options={PERIODS} selected={period} label={(p) => PERIOD_TITLE[p]} onSelect={onPeriod} ariaLabel="Period" />
  </div>
  {#if usage}
    <div class="sum">
      <span class="money tabular">{money(usage.cost)}</span>
      <span class="tokens">{tokens(usage.tokens)} tokens</span>
    </div>
    {#if split.length > 1}
      <div class="split tabular">{split.join(" · ")}</div>
    {/if}
    {#key `${usage.period}:${scoped.meters.chartStyle}`}
      <div class="chart"><SpendBars {usage} /></div>
    {/key}
    {#if scoped.meters.showLabels}
      <div class="axis">
        <span>{bucketLabel(usage.buckets[0]?.start, usage.unit)}</span>
        <span>{usage.period === "today" ? "now" : bucketLabel(usage.buckets.at(-1)?.start, usage.unit)}</span>
      </div>
    {/if}
  {:else if error}
    <div class="error">{error}</div>
  {:else}
    <Pulse>
      <span class="skel" style:width="120px" style:height="34px" style:margin-top="10px" style:opacity="0.14"></span>
      <span class="skel" style:width="100%" style:height="38px" style:margin-top="10px"></span>
    </Pulse>
  {/if}
</div>

<style>
  .spend {
    display: flex;
    flex-direction: column;
    height: 100%;
    overflow: hidden;
    background: color-mix(in srgb, var(--accent) calc(var(--surface-opacity) * 100%), transparent);
    color: var(--accent-ink);
  }
  .top {
    display: flex;
    align-items: center;
    justify-content: space-between;
  }
  .title {
    font-weight: var(--font-weight-strong);
    font-size: calc(12px * var(--type-scale));
  }
  .sum {
    display: flex;
    align-items: baseline;
    justify-content: space-between;
    margin-top: var(--item-gap);
  }
  .money {
    font-family: var(--font-display);
    font-weight: var(--font-display-weight);
    font-size: calc(40px * var(--display-scale));
    letter-spacing: -1.2px;
    line-height: 1;
  }
  .tokens,
  .split {
    font-size: calc(11px * var(--type-scale));
    opacity: 0.7;
  }
  .split {
    margin-top: 2px;
  }
  .chart {
    margin-top: calc(var(--item-gap) * 1.25);
  }
  .axis {
    display: flex;
    justify-content: space-between;
    font-size: calc(10px * var(--type-scale));
    opacity: 0.55;
    margin-top: 4px;
  }
  .error {
    font-size: calc(11px * var(--type-scale));
    opacity: 0.7;
    margin-top: 10px;
  }
  .skel {
    display: block;
    border-radius: var(--pill);
    background: currentColor;
    opacity: 0.1;
  }
</style>
