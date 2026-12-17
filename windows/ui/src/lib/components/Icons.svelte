<!-- Small filled glyphs standing in for the SF Symbols the Mac app uses. -->
<script lang="ts">
  let {
    name,
    size = 10,
  }: {
    name:
      | "alert-circle"
      | "gear"
      | "share"
      | "check"
      | "plus"
      | "close"
      | "chevron-left"
      | "chevron-right"
      | "copy"
      | "usage"
      | "shelf"
      | "expand"
      | "collapse"
      | "star"
      | "star-filled"
      | "undo"
      | "redo"
      | "shuffle"
      | "lock"
      | "unlock"
      | "upload"
      | "download"
      | "image"
      | "reset"
      | "sliders"
      | "sun"
      | "moon"
      | "monitor";
    size?: number;
  } = $props();
</script>

<svg width={size} height={size} viewBox="0 0 16 16" aria-hidden="true">
  {#if name === "alert-circle"}
    <mask id="ac"><rect width="16" height="16" fill="white" /><rect x="7" y="3.6" width="2" height="5.6" rx="1" fill="black" /><circle cx="8" cy="11.6" r="1.15" fill="black" /></mask>
    <circle cx="8" cy="8" r="8" fill="currentColor" mask="url(#ac)" />
  {:else if name === "gear"}
    <path
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linejoin="round"
      d="M6.7 1.5h2.6l.4 1.9 1.3.7 1.8-.7 1.3 2.2-1.4 1.3v1.4l1.4 1.3-1.3 2.2-1.8-.7-1.3.7-.4 1.9H6.7l-.4-1.9-1.3-.7-1.8.7-1.3-2.2 1.4-1.3V7.3L1.9 6l1.3-2.2 1.8.7 1.3-.7Z"
    />
    <circle cx="8" cy="8" r="2.1" fill="none" stroke="currentColor" stroke-width="1.5" />
  {:else if name === "share"}
    <path fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" d="M8 10V1.8M5.2 4.4 8 1.6l2.8 2.8M5.5 6.5H4a1 1 0 0 0-1 1v6a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1v-6a1 1 0 0 0-1-1h-1.5" />
  {:else if name === "check"}
    <path fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" d="m3 8.5 3.2 3.2L13 4.8" />
  {:else if name === "plus"}
    <path fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" d="M8 3v10M3 8h10" />
  {:else if name === "close"}
    <path fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" d="m3.5 3.5 9 9m0-9-9 9" />
  {:else if name === "chevron-left"}
    <path fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" d="m10 3-5 5 5 5" />
  {:else if name === "chevron-right"}
    <path fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" d="m6 3 5 5-5 5" />
  {:else if name === "copy"}
    <rect x="5" y="5" width="9" height="9" rx="2" fill="none" stroke="currentColor" stroke-width="1.6" />
    <path d="M3.5 11H3a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1h7a1 1 0 0 1 1 1v.5" fill="none" stroke="currentColor" stroke-width="1.6" />
  {:else if name === "usage"}
    <path fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" d="M3.5 13V8.5M8 13V3M12.5 13V6" />
  {:else if name === "shelf"}
    <g fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">
      <path d="M4 1.8h8" />
      <rect x="1.8" y="4" width="12.4" height="10" rx="2" />
      <path d="m2.6 12 3.1-3.1 2.4 2.4 1.7-1.7 3.4 3.4" />
    </g>
  {:else if name === "expand"}
    <path fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" d="M9.5 2.5h4v4M13.5 2.5 9 7M6.5 13.5h-4v-4M2.5 13.5 7 9" />
  {:else if name === "collapse"}
    <path fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" d="M13 6.5H9.5V3M9.5 6.5 14 2M3 9.5h3.5V13M6.5 9.5 2 14" />
  {:else if name === "star"}
    <path fill="none" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" d="m8 1.9 1.9 3.9 4.3.6-3.1 3 .7 4.3L8 11.7l-3.8 2 .7-4.3-3.1-3 4.3-.6Z" />
  {:else if name === "star-filled"}
    <path fill="currentColor" stroke="currentColor" stroke-width="1" stroke-linejoin="round" d="m8 1.9 1.9 3.9 4.3.6-3.1 3 .7 4.3L8 11.7l-3.8 2 .7-4.3-3.1-3 4.3-.6Z" />
  {:else if name === "undo"}
    <path fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" d="M5.5 4 2.5 7l3 3M3 7h6.2a4.3 4.3 0 0 1 0 8.6H7.5" />
  {:else if name === "redo"}
    <path fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" d="m10.5 4 3 3-3 3M13 7H6.8a4.3 4.3 0 0 0 0 8.6h1.7" />
  {:else if name === "shuffle"}
    <path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M2 4.5h2.5l5 7H14M11.5 9.2 14 11.5l-2.5 2.3M2 11.5h2.5l1.6-2.2M9.9 6.7l1.6-2.2H14M11.5 2.2 14 4.5l-2.5 2.3" />
  {:else if name === "lock"}
    <rect x="3.5" y="7" width="9" height="7" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.6" />
    <path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2" />
  {:else if name === "unlock"}
    <rect x="3.5" y="7" width="9" height="7" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.6" />
    <path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" d="M5.5 7V5a2.5 2.5 0 0 1 4.8-1" />
  {:else if name === "upload"}
    <path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M8 11V2.5M4.8 5.5 8 2.3l3.2 3.2M2.8 11v2.2a1 1 0 0 0 1 1h8.4a1 1 0 0 0 1-1V11" />
  {:else if name === "download"}
    <path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M8 2.5V11M4.8 8 8 11.2 11.2 8M2.8 11v2.2a1 1 0 0 0 1 1h8.4a1 1 0 0 0 1-1V11" />
  {:else if name === "image"}
    <rect x="2" y="3" width="12" height="10" rx="1.8" fill="none" stroke="currentColor" stroke-width="1.5" />
    <circle cx="5.6" cy="6.2" r="1.1" fill="currentColor" />
    <path fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" d="m3 11.5 3.1-3 2.3 2.2 1.8-1.8 2.8 2.6" />
  {:else if name === "reset"}
    <path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M3.5 5.2A5.5 5.5 0 1 1 2.8 9.8M3.5 2.5v3h3" />
  {:else if name === "sliders"}
    <path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11" />
    <circle cx="5.5" cy="4.5" r="1.6" fill="currentColor" />
    <circle cx="10.5" cy="8" r="1.6" fill="currentColor" />
    <circle cx="6.5" cy="11.5" r="1.6" fill="currentColor" />
  {:else if name === "sun"}
    <circle cx="8" cy="8" r="3" fill="none" stroke="currentColor" stroke-width="1.6" />
    <path fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" d="M8 1.5v1.6M8 12.9v1.6M1.5 8h1.6M12.9 8h1.6M3.4 3.4l1.1 1.1M11.5 11.5l1.1 1.1M12.6 3.4l-1.1 1.1M4.5 11.5l-1.1 1.1" />
  {:else if name === "moon"}
    <path fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" d="M12.8 10.4A5.4 5.4 0 0 1 5.6 3.2a5.5 5.5 0 1 0 7.2 7.2Z" />
  {:else if name === "monitor"}
    <rect x="2" y="2.8" width="12" height="8.2" rx="1.4" fill="none" stroke="currentColor" stroke-width="1.5" />
    <path fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" d="M5.5 13.5h5M8 11v2.5" />
  {/if}
</svg>

<style>
  svg {
    display: block;
    flex: none;
  }
</style>
