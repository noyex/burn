<script lang="ts">
  import type { AccountIcon, ProviderId } from "../types";
  import Glyph from "./Glyph.svelte";

  let { icon = "default", provider, size = 14 }: { icon?: AccountIcon; provider?: ProviderId; size?: number } = $props();
</script>

{#if icon === "default" && provider}
  <Glyph {provider} {size} />
{:else}
  <svg width={size} height={size} viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    {#if icon === "person"}
      <circle cx="8" cy="5" r="2.5" />
      <path d="M2.5 13.5v-1a4 4 0 0 1 4-4h3a4 4 0 0 1 4 4v1" />
    {:else if icon === "briefcase"}
      <rect x="1.5" y="5" width="13" height="9" rx="1.4" />
      <path d="M5.5 5V3.5a1 1 0 0 1 1-1h3a1 1 0 0 1 1 1V5M2 9h12M7 9v1h2V9" />
    {:else if icon === "star"}
      <path d="m8 1.8 1.9 3.9 4.3.6-3.1 3 .7 4.3L8 11.6l-3.8 2 .7-4.3-3.1-3 4.3-.6L8 1.8Z" />
    {:else}
      <rect x="1.5" y="5.5" width="10" height="8" rx="1.4" />
      <path d="M5 2.5h8a1.5 1.5 0 0 1 1.5 1.5v6.5" />
    {/if}
  </svg>
{/if}

<style>
  svg { display: block; flex: none; }
</style>
