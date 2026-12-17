<!--
  Progress meter rendered in the active theme's `meters` style (`bar`, `segmented`, `ring`, `minimal`).
  Reads thickness, radius, track opacity, fill/track paint and label visibility from the nearest scope.
-->
<script lang="ts">
  import { useScopedTheme } from "../themeScope.svelte";

  let {
    percent,
    compact = false,
    label,
  }: {
    /** 0..100 remaining or filled percentage. */
    percent: number;
    /** Compact variant (e.g. small card row). */
    compact?: boolean;
    /** Optional auxiliary label (shown when `meters.showLabels` is true). */
    label?: string;
  } = $props();

  const scoped = useScopedTheme();
  const meters = $derived(scoped.meters);
  const clamped = $derived(Math.max(0, Math.min(100, percent)));
  const fillPaint = $derived(meters.fill ?? "currentColor");
  const trackPaint = $derived(meters.track ?? "currentColor");
  const trackBg = $derived(`color-mix(in srgb, ${trackPaint} ${Math.round(meters.trackOpacity * 100)}%, transparent)`);
  const barHeight = $derived(compact ? Math.max(2, Math.min(meters.thickness, 10)) : Math.max(2, Math.min(meters.thickness, 20)));
  const radiusPx = $derived(`${meters.radius}px`);

  const SEGMENTS = 10;
  const filledSegments = $derived(Math.round((clamped / 100) * SEGMENTS));

  const ringSize = $derived(compact ? 22 : 34);
  const ringStroke = $derived(Math.max(2, Math.min(meters.thickness * (compact ? 0.45 : 0.6), ringSize * 0.28)));
  const ringRadius = $derived((ringSize - ringStroke) / 2);
  const ringCircumference = $derived(2 * Math.PI * ringRadius);
  const ringOffset = $derived(ringCircumference * (1 - clamped / 100));
</script>

{#if meters.style === "ring"}
  <div class="meter-ring" aria-hidden="true">
    <svg width={ringSize} height={ringSize} viewBox="0 0 {ringSize} {ringSize}">
      <circle
        cx={ringSize / 2}
        cy={ringSize / 2}
        r={ringRadius}
        fill="none"
        stroke={trackPaint}
        stroke-opacity={meters.trackOpacity}
        stroke-width={ringStroke}
      />
      <circle
        class="ring-fill"
        cx={ringSize / 2}
        cy={ringSize / 2}
        r={ringRadius}
        fill="none"
        stroke={fillPaint}
        stroke-width={ringStroke}
        stroke-linecap={meters.radius > 0 ? "round" : "butt"}
        stroke-dasharray={ringCircumference}
        stroke-dashoffset={ringOffset}
        transform="rotate(-90 {ringSize / 2} {ringSize / 2})"
      />
    </svg>
    {#if meters.showLabels && label}
      <span class="meter-label tabular">{label}</span>
    {/if}
  </div>
{:else if meters.style === "segmented"}
  <div class="meter-wrap" aria-hidden="true">
    <div class="segmented" style:height="{barHeight}px">
      {#each Array.from({ length: SEGMENTS }, (_, i) => i) as i (i)}
        <span
          class="seg"
          style:border-radius={radiusPx}
          style:background={i < filledSegments ? fillPaint : trackBg}
        ></span>
      {/each}
    </div>
    {#if meters.showLabels && label}
      <span class="meter-label tabular">{label}</span>
    {/if}
  </div>
{:else if meters.style === "minimal"}
  <div class="meter-wrap" aria-hidden="true">
    <div class="minimal-track" style:height="{Math.max(2, Math.round(barHeight * 0.5))}px" style:background={trackBg} style:border-radius={radiusPx}>
      <div class="fill" style:width="{clamped}%" style:background={fillPaint} style:border-radius={radiusPx}></div>
      <span class="dot" style:left="{clamped}%" style:background={fillPaint}></span>
    </div>
    {#if meters.showLabels && label}
      <span class="meter-label tabular">{label}</span>
    {/if}
  </div>
{:else}
  <div class="meter-wrap" aria-hidden="true">
    <div class="bar" style:height="{barHeight}px" style:border-radius={radiusPx} style:background={trackBg}>
      <div class="fill" style:width="{clamped}%" style:border-radius={radiusPx} style:background={fillPaint}></div>
    </div>
    {#if meters.showLabels && label}
      <span class="meter-label tabular">{label}</span>
    {/if}
  </div>
{/if}

<style>
  .meter-wrap {
    display: flex;
    align-items: center;
    gap: 6px;
    width: 100%;
  }
  .bar {
    flex: 1;
    overflow: hidden;
  }
  .fill {
    height: 100%;
    transition: width var(--motion-slow) var(--ease-out);
  }
  .segmented {
    flex: 1;
    display: grid;
    grid-template-columns: repeat(10, minmax(0, 1fr));
    gap: 2px;
  }
  .seg {
    height: 100%;
    transition: background var(--motion-base) ease-out;
  }
  .minimal-track {
    position: relative;
    flex: 1;
    overflow: visible;
  }
  .dot {
    position: absolute;
    top: 50%;
    width: 6px;
    height: 6px;
    border-radius: 50%;
    transform: translate(-50%, -50%);
    transition: left var(--motion-slow) var(--ease-out);
  }
  .meter-ring {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    flex: none;
  }
  .ring-fill {
    transition: stroke-dashoffset var(--motion-slow) var(--ease-out);
  }
  .meter-label {
    font-size: calc(10px * var(--type-scale));
    opacity: 0.72;
    white-space: nowrap;
  }
</style>
