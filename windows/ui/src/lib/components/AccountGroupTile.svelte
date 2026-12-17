<script lang="ts">
  import { accountGroupTileId, groupAvailability, type GroupMember } from "../accountTiles";
  import { clock } from "../clock.svelte";
  import type { AccountGroup } from "../types";
  import AccountMark from "./AccountMark.svelte";
  import AccountTile from "./AccountTile.svelte";
  import BlockArt from "./BlockArt.svelte";
  import Icons from "./Icons.svelte";

  let { group, members }: { group: AccountGroup; members: GroupMember[] } = $props();
  const memberListId = $props.id();
  const layout = $derived(group.layout ?? "stacked");
  const color = $derived(group.color ?? "neutral");
  const ink = $derived(group.color ? `${group.color}-ink` : "text");
  const availability = $derived(groupAvailability(members, clock.now));
  let expanded = $state(false);
</script>

{#snippet title()}
  <span class="title">
    <AccountMark icon={group.icon ?? "default"} size={15} />
    <strong>{group.name.trim() || "Account group"}</strong>
  </span>
{/snippet}

{#snippet memberRows(variant: "tile" | "stacked" | "compact")}
  {#each members as member (member.id)}
    <div class="member">
      {#if member.account}
        <AccountTile account={member.account} {variant} topLevel={false} />
      {:else}
        <div class="offline" class:block={variant === "tile"}>
          {#if variant === "tile"}<BlockArt fill="neutral" />{/if}
          <strong>{member.name}</strong>
          <span class="muted">Offline</span>
        </div>
      {/if}
    </div>
  {/each}
{/snippet}

<section
  class="group"
  class:block={layout !== "separate"}
  class:combined={layout === "combined"}
  style:--fill="var(--{color})"
  style:--ink="var(--{ink})"
  data-usage-tile={accountGroupTileId(group.id)}
  aria-label={group.name.trim() || "Account group"}
>
  {#if layout === "separate"}
    <div class="block group-strip">
      <BlockArt fill={color} />
      {@render title()}
    </div>
    <div class="separate">{@render memberRows("tile")}</div>
  {:else}
    <BlockArt fill={color} />
    {#if layout === "combined"}
      <button class="toggle" aria-expanded={expanded} aria-controls={memberListId} onclick={() => (expanded = !expanded)}>
        <span class="toggle-heading">
          {@render title()}
          <span class="indicator" class:expanded><Icons name="chevron-right" size={11} /></span>
        </span>
        <span class="availability"><strong class="tabular">{availability.ready}</strong><span>of {members.length} available</span></span>
        {#if availability.atLimit || availability.signedOut || availability.unknown}
          <span class="muted">
            {[availability.atLimit && `${availability.atLimit} at limit`, availability.signedOut && `${availability.signedOut} signed out`, availability.unknown && `${availability.unknown} unconfirmed`].filter(Boolean).join(" · ")}
          </span>
        {/if}
      </button>
      <div id={memberListId} class="members" hidden={!expanded}>
        {#if expanded}{@render memberRows("stacked")}{/if}
      </div>
    {:else}
      {@render title()}
      <div class="members" class:compact={layout === "compact"}>
        {@render memberRows(layout === "compact" ? "compact" : "stacked")}
      </div>
    {/if}
  {/if}
</section>

<style>
  .group.block, .group-strip { background: var(--fill); color: var(--ink); }
  .group-strip { padding-block: 8px; }
  .title, .toggle-heading, .availability, .offline {
    display: flex;
    align-items: center;
    gap: 7px;
    min-width: 0;
  }
  .title { flex: 1; }
  .title strong { font-size: 13px; font-weight: 700; overflow-wrap: anywhere; }
  .separate { display: grid; gap: var(--gap); margin-top: var(--gap); }
  .members { margin-top: 6px; }
  .members .member {
    padding-block: 10px;
    border-top: 1px solid color-mix(in srgb, currentColor 14%, transparent);
  }
  .members .member:last-child { padding-bottom: 0; }
  .members.compact .member { padding-block: 0; }
  .offline { justify-content: space-between; min-height: 30px; }
  .offline strong { overflow-wrap: anywhere; }
  .offline.block { background: var(--neutral); color: var(--text); }
  .combined { padding: 0; }
  .combined .members { margin: 0 12px 12px; }
  .toggle { display: block; width: 100%; padding: 12px; text-align: left; border-radius: var(--radius); }
  .toggle:focus-visible { outline: 2px solid currentColor; outline-offset: -3px; }
  .toggle:active .indicator { transform: scale(0.9); }
  .availability { align-items: baseline; margin-top: 4px; }
  .availability strong { font-family: var(--font-display); font-weight: 800; font-size: 36px; line-height: 1.08; }
  .indicator {
    display: grid;
    place-items: center;
    width: 28px;
    height: 28px;
    flex: none;
    border-radius: var(--pill);
    background: color-mix(in srgb, currentColor 12%, transparent);
    transition: transform 150ms var(--ease-out);
  }
  .indicator.expanded { rotate: 90deg; }
  .muted { font-size: 11px; opacity: 0.8; }
</style>
