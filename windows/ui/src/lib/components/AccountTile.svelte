<script lang="ts">
  import { accountTileId, type AccountView } from "../accountTiles";
  import { clock } from "../clock.svelte";
  import { remaining, reset, resetsSoon } from "../format";
  import { PROVIDER_NAME } from "../types";
  import AccountMark from "./AccountMark.svelte";
  import BlockArt from "./BlockArt.svelte";
  import Icons from "./Icons.svelte";

  let {
    account,
    variant = "tile",
    topLevel = true,
    surfaceOverride,
    usesInkVar = true,
    titleOverride,
    fillHeight = false,
  }: {
    account: AccountView;
    variant?: "tile" | "stacked" | "compact";
    topLevel?: boolean;
    surfaceOverride?: string;
    usesInkVar?: boolean;
    titleOverride?: string;
    fillHeight?: boolean;
  } = $props();
  const { snapshot, name, color, icon, plan, status, main, windows } = $derived(account);
  const { id, provider, lastUsedAt } = $derived(snapshot.account);
  const displayName = $derived(titleOverride?.trim() || name);
  const surface = $derived(surfaceOverride ?? color);
  const inkToken = $derived(surfaceOverride ? (usesInkVar ? `${surfaceOverride}-ink` : "text") : `${color}-ink`);
  const fullTile = $derived(variant === "tile");
  const compact = $derived(variant === "compact");
  let open = $state(false);
  const date = new Intl.DateTimeFormat("en-US", { dateStyle: "medium", timeStyle: "short" });
</script>

{#snippet identity()}
  <span class="identity">
    <span class="mark" style:--mark-fill="var(--{color})" style:--mark-ink="var(--{color}-ink)">
      <AccountMark {icon} {provider} />
    </span>
    <span class="names">
      <strong>{displayName}</strong>
      <span class="muted">{PROVIDER_NAME[provider]}{plan ? ` · ${plan}` : ""}</span>
      {#if compact && status !== "Connected"}<span class="muted">{status}</span>{/if}
    </span>
  </span>
{/snippet}

<div
  class="account"
  class:block={fullTile}
  class:tile={fullTile}
  class:fill-height={fillHeight}
  style:--fill="var(--{surface})"
  style:--ink="var(--{inkToken})"
  data-usage-tile={topLevel ? accountTileId(id) : undefined}
  data-account-id={id}
  role="group"
  aria-label={displayName}
>
  {#if fullTile}
    <BlockArt fill={surface} level={main ? remaining(main.percent) / 100 : undefined} />
  {/if}

  {#if compact}
    <details bind:open>
      <summary>
        {@render identity()}
        {#if main}
          <span class="quick tabular">
            <strong>{remaining(main.percent)}%</strong>
            <span class="muted">{main.label} left</span>
          </span>
        {/if}
        <span class="chevron" class:open><Icons name="chevron-right" size={9} /></span>
      </summary>
      {@render details()}
    </details>
  {:else}
    <div class="heading">{@render identity()}</div>
    {@render details()}
  {/if}
</div>

{#snippet details()}
  <div class="details">
    {#if windows.length}
      <dl>
        {#each windows as window (window.id)}
          {@const time = reset(window.resetsAt, clock.now)}
          <div class="limit">
            <dt>{window.label}</dt>
            <dd class="tabular"><strong>{remaining(window.percent)}%</strong> left</dd>
            {#if time}
              <dd class="muted">{resetsSoon(window.resetsAt, clock.now) ? `Resets in ${time}` : `Resets ${time}`}</dd>
            {/if}
          </div>
        {/each}
      </dl>
    {/if}
    {#if (!compact && status !== "Connected") || lastUsedAt != null}
      <div class="meta muted">
        {#if !compact && status !== "Connected"}<span>{status}</span>{/if}
        {#if lastUsedAt != null}<span>Last used {date.format(lastUsedAt)}</span>{/if}
      </div>
    {/if}
  </div>
{/snippet}

<style>
  .tile {
    background: color-mix(in srgb, var(--fill) calc(var(--surface-opacity) * 100%), transparent);
    color: var(--ink);
  }
  .fill-height {
    height: 100%;
    overflow: hidden auto;
    scrollbar-width: thin;
  }
  .heading, summary, .identity {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
  }
  .identity { flex: 1; }
  .mark {
    display: grid;
    place-items: center;
    width: 26px;
    height: 26px;
    flex: none;
    border-radius: var(--radius-small);
    background: var(--mark-fill);
    color: var(--mark-ink);
    box-shadow: inset 0 0 0 1px color-mix(in srgb, currentColor 20%, transparent);
  }
  .tile .mark {
    background: color-mix(in srgb, currentColor 12%, transparent);
    color: inherit;
    box-shadow: none;
  }
  .names, .quick {
    display: flex;
    flex-direction: column;
    min-width: 0;
    line-height: 1.25;
  }
  .names { overflow-wrap: anywhere; }
  strong { font-weight: 700; }
  .muted { font-size: 11px; opacity: 0.8; }
  .details { padding-top: 6px; }
  .limit {
    display: grid;
    grid-template-columns: minmax(0, 1fr) auto minmax(85px, auto);
    align-items: baseline;
    gap: 8px;
    padding: 3px 0;
  }
  dt { overflow-wrap: anywhere; }
  dd:last-child.muted { text-align: right; }
  .meta {
    display: flex;
    flex-wrap: wrap;
    justify-content: space-between;
    gap: 4px 8px;
    padding: 2px 0;
  }
  summary { min-height: 40px; list-style: none; cursor: pointer; }
  summary::-webkit-details-marker { display: none; }
  summary:focus-visible { outline: 2px solid currentColor; outline-offset: 2px; }
  .quick { align-items: flex-end; text-align: right; }
  .chevron {
    display: grid;
    place-items: center;
    flex: none;
    width: 14px;
    transition: transform 150ms var(--ease-out);
  }
  .chevron.open { transform: rotate(90deg); }
</style>
