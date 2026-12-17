<!--
  Usage spend chart: supports `bar` (stacked cost bars per bucket), `line`, `area` and `spark`
  from the active theme's `meters.chartStyle`. Hover tooltips work in every style.
-->
<script lang="ts">
  import { bucketLabel, bucketTitle, money } from "../format";
  import { motionDuration } from "../motion";
  import { useScopedTheme } from "../themeScope.svelte";
  import { showTip } from "../tip.svelte";
  import { PROVIDERS, PROVIDER_NAME, type ProviderId, type UsageBucket, type UsageSummary } from "../types";

  let { usage, animated = true }: { usage: UsageSummary; animated?: boolean } = $props();

  const scoped = useScopedTheme();
  const meters = $derived(scoped.meters);
  const chartStyle = $derived(meters.chartStyle);
  const fillPaint = $derived(meters.fill ?? "currentColor");
  const trackPaint = $derived(meters.track ?? "currentColor");
  const barRadius = $derived(meters.radius >= 999 ? 1.5 : Math.min(meters.radius, 8));
  const strokeWidth = $derived(Math.max(1.4, Math.min(meters.thickness * 0.38, 4.5)));
  const animMs = $derived(animated ? motionDuration(400) : 0);

  const SHADES: Record<ProviderId, number> = { claude: 1, antigravity: 0.7, codex: 0.45, cursor: 0.25 };
  const STACK = [...PROVIDERS].reverse();
  const HEIGHT = 38;

  const total = (b: UsageBucket) => PROVIDERS.reduce((s, p) => s + (b.cost[p] ?? 0), 0);
  const peak = $derived(Math.max(...usage.buckets.map(total), Number.MIN_VALUE));

  let width = $state(272);
  const count = $derived(Math.max(usage.buckets.length, 1));
  const slot = $derived(width / count);
  const spacing = $derived(slot > 6 ? 2 : slot > 3 ? 1 : 0);
  let hovered = $state<number | null>(null);

  const points = $derived(
    usage.buckets.map((b, i) => {
      const x = count === 1 ? width / 2 : (i / (count - 1)) * (width - 6) + 3;
      const ratio = total(b) / peak;
      const y = HEIGHT - 3 - ratio * (HEIGHT - 8);
      return { x, y, value: total(b) };
    }),
  );

  const linePath = $derived(
    points.map((pt, i) => `${i === 0 ? "M" : "L"}${pt.x.toFixed(1)},${pt.y.toFixed(1)}`).join(" "),
  );

  const areaPath = $derived(
    points.length > 0
      ? `${linePath} L${points[points.length - 1].x.toFixed(1)},${HEIGHT} L${points[0].x.toFixed(1)},${HEIGHT} Z`
      : "",
  );

  function tipText(b: UsageBucket): string {
    const split = PROVIDERS.filter((p) => (b.cost[p] ?? 0) > 0).map((p) => `${PROVIDER_NAME[p]} ${money(b.cost[p]!)}`);
    const cost = split.length > 1 ? [money(total(b)), ...split].join(" · ") : money(total(b));
    return `${bucketTitle(b.start, usage.unit)}\n${cost}`;
  }

  function onMove(e: PointerEvent, el: HTMLElement) {
    const r = el.getBoundingClientRect();
    const i = Math.min(Math.max(Math.floor((e.clientX - r.left) / slot), 0), usage.buckets.length - 1);
    if (i === hovered) return;
    hovered = i;
    const anchor =
      chartStyle === "bar"
        ? ((el.children[i] as HTMLElement | undefined)?.getBoundingClientRect() ?? r)
        : new DOMRect(r.left + (i + 0.5) * slot - 1, r.top, 2, r.height);
    showTip(tipText(usage.buckets[i]), anchor);
  }

  function onLeave() {
    hovered = null;
    showTip(null, null);
  }

  const peakBucket = $derived(usage.buckets.reduce<UsageBucket | null>((m, b) => (m == null || total(b) > total(m) ? b : m), null));
  const description = $derived(
    peakBucket && total(peakBucket) > 0 ? `Peak ${money(total(peakBucket))} on ${bucketLabel(peakBucket.start, usage.unit)}` : "No usage",
  );
</script>

{#if chartStyle === "line" || chartStyle === "area"}
  <div
    class="svg-chart"
    class:animated={animMs > 0}
    style:--chart-ms="{animMs}ms"
    bind:clientWidth={width}
    role="img"
    aria-label="Cost per {usage.unit}. {description}"
    onpointermove={(e) => onMove(e, e.currentTarget)}
    onpointerleave={onLeave}
  >
    <svg width="100%" height={HEIGHT} viewBox="0 0 {Math.max(width, 10)} {HEIGHT}" preserveAspectRatio="none">
      <line
        x1="0"
        y1={HEIGHT - 1}
        x2={Math.max(width, 10)}
        y2={HEIGHT - 1}
        stroke={trackPaint}
        stroke-opacity={meters.trackOpacity}
        stroke-width="1"
      />
      {#if chartStyle === "area" && areaPath}
        <path d={areaPath} fill={fillPaint} fill-opacity={Math.max(0.14, meters.trackOpacity + 0.08)} />
      {/if}
      {#if linePath}
        <path
          d={linePath}
          fill="none"
          stroke={fillPaint}
          stroke-width={strokeWidth}
          stroke-linecap="round"
          stroke-linejoin="round"
        />
      {/if}
      {#if hovered != null && points[hovered]}
        <circle cx={points[hovered].x} cy={points[hovered].y} r={Math.max(3, strokeWidth + 1)} fill={fillPaint} />
      {/if}
    </svg>
  </div>
{:else if chartStyle === "spark"}
  <div
    class="svg-chart"
    class:animated={animMs > 0}
    style:--chart-ms="{animMs}ms"
    bind:clientWidth={width}
    role="img"
    aria-label="Cost per {usage.unit}. {description}"
    onpointermove={(e) => onMove(e, e.currentTarget)}
    onpointerleave={onLeave}
  >
    <svg width="100%" height={HEIGHT} viewBox="0 0 {Math.max(width, 10)} {HEIGHT}" preserveAspectRatio="none">
      {#each points as pt, i (i)}
        <line
          x1={pt.x}
          y1={HEIGHT - 1}
          x2={pt.x}
          y2={pt.y}
          stroke={pt.value > 0 ? fillPaint : trackPaint}
          stroke-opacity={hovered != null && hovered !== i ? 0.35 : pt.value > 0 ? 0.85 : meters.trackOpacity}
          stroke-width={Math.max(1.5, Math.min(meters.thickness * 0.45, 5))}
          stroke-linecap={meters.radius > 0 ? "round" : "butt"}
        />
        {#if pt.value > 0}
          <circle
            cx={pt.x}
            cy={pt.y}
            r={hovered === i ? 3 : 1.7}
            fill={fillPaint}
            fill-opacity={hovered != null && hovered !== i ? 0.35 : 1}
          />
        {/if}
      {/each}
    </svg>
  </div>
{:else}
  <div
    class="bars"
    class:animated={animMs > 0}
    style:--chart-ms="{animMs}ms"
    style:gap="{spacing}px"
    bind:clientWidth={width}
    role="img"
    aria-label="Cost per {usage.unit}. {description}"
    onpointermove={(e) => onMove(e, e.currentTarget)}
    onpointerleave={onLeave}
  >
    {#each usage.buckets as b, i (b.start)}
      <div class="col" class:dim={hovered != null && hovered !== i}>
        <div class="stack" style:border-radius="{barRadius}px {barRadius}px 0 0">
          {#each STACK as p (p)}
            {#if (b.cost[p] ?? 0) > 0}
              <div
                class="seg"
                style:background={fillPaint}
                style:height="{Math.max(1, (HEIGHT * (b.cost[p] ?? 0)) / peak)}px"
                style:opacity={SHADES[p]}
              ></div>
            {/if}
          {/each}
          {#if total(b) === 0}
            <div class="seg" style:background={trackPaint} style:height="1px" style:opacity={meters.trackOpacity}></div>
          {/if}
        </div>
      </div>
    {/each}
  </div>
{/if}

<style>
  .bars,
  .svg-chart {
    height: 38px;
    transform-origin: bottom;
  }
  .bars {
    display: flex;
    align-items: flex-end;
  }
  .svg-chart {
    display: block;
    width: 100%;
  }
  .svg-chart svg {
    display: block;
    overflow: visible;
  }
  .bars.animated,
  .svg-chart.animated {
    animation: grow var(--chart-ms, 400ms) var(--ease-out) both;
  }
  @keyframes grow {
    from {
      transform: scaleY(0.02);
    }
  }
  .col {
    flex: 1;
    height: 100%;
    display: flex;
    align-items: flex-end;
    transition: opacity var(--motion-base) ease-out;
  }
  .col.dim {
    opacity: 0.45;
  }
  .stack {
    width: 100%;
    display: flex;
    flex-direction: column;
    overflow: hidden;
  }
</style>
