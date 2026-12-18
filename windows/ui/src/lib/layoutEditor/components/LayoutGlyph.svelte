<!-- Crisp 16x16 themed SVG glyphs for layout widgets, screens, and editor controls. -->
<script lang="ts">
  import type { LayoutIconId } from "../types";

  export type EditorChromeIcon =
    | "undo"
    | "redo"
    | "reset"
    | "plus"
    | "close"
    | "edit"
    | "check"
    | "trash"
    | "copy"
    | "eye"
    | "eye-off"
    | "lock"
    | "unlock"
    | "group"
    | "ungroup"
    | "arrow-up"
    | "arrow-down"
    | "arrow-left"
    | "arrow-right"
    | "sliders"
    | "width"
    | "transfer"
    | "search"
    | "chevron-down"
    | "chevron-right"
    | "grip";

  let { name, size = 13 }: { name: LayoutIconId | EditorChromeIcon; size?: number } = $props();
</script>

<svg width={size} height={size} viewBox="0 0 16 16" fill="none" aria-hidden="true">
  {#if name === "grid"}
    <rect x="2" y="2" width="5" height="5" rx="1.2" stroke="currentColor" stroke-width="1.5" />
    <rect x="9" y="2" width="5" height="5" rx="1.2" stroke="currentColor" stroke-width="1.5" />
    <rect x="2" y="9" width="5" height="5" rx="1.2" stroke="currentColor" stroke-width="1.5" />
    <rect x="9" y="9" width="5" height="5" rx="1.2" stroke="currentColor" stroke-width="1.5" />
  {:else if name === "gauge"}
    <path d="M2.5 11.5a6 6 0 1 1 11 0" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" />
    <path d="M8 9.5 11.2 5.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" />
    <circle cx="8" cy="10" r="1.2" fill="currentColor" />
  {:else if name === "flame"}
    <path d="M8.5 1.8c.4 2.4-2.2 3.3-2.2 5.6 0 1 .7 1.7 1.6 1.7 1.1 0 1.8-.9 1.7-2.2 1.8 1 2.9 2.7 2.9 4.5a4.5 4.5 0 1 1-9 0c0-2.8 2.1-5.2 5-9.6Z" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round" />
  {:else if name === "wallet"}
    <rect x="2" y="3.5" width="12" height="9.5" rx="2" stroke="currentColor" stroke-width="1.5" />
    <path d="M10.5 8.2h3.5v2h-3.5a1 1 0 0 1 0-2Z" stroke="currentColor" stroke-width="1.4" />
  {:else if name === "cpu"}
    <rect x="4.5" y="4.5" width="7" height="7" rx="1.2" stroke="currentColor" stroke-width="1.5" />
    <path d="M6.5 2v2.5M9.5 2v2.5M6.5 11.5V14M9.5 11.5V14M2 6.5h2.5M2 9.5h2.5M11.5 6.5H14M11.5 9.5H14" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" />
  {:else if name === "memory"}
    <rect x="2" y="4.5" width="12" height="6.5" rx="1.2" stroke="currentColor" stroke-width="1.5" />
    <path d="M5 7v1.5M8 7v1.5M11 7v1.5M4.5 11v2M8 11v2M11.5 11v2" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" />
  {:else if name === "disk"}
    <rect x="2.2" y="3" width="11.6" height="10" rx="2" stroke="currentColor" stroke-width="1.5" />
    <path d="M2.5 9.5h11" stroke="currentColor" stroke-width="1.4" />
    <circle cx="11" cy="11.2" r="0.9" fill="currentColor" />
  {:else if name === "network"}
    <circle cx="8" cy="3.5" r="1.7" stroke="currentColor" stroke-width="1.4" />
    <circle cx="3.5" cy="12" r="1.7" stroke="currentColor" stroke-width="1.4" />
    <circle cx="12.5" cy="12" r="1.7" stroke="currentColor" stroke-width="1.4" />
    <path d="M8 5.2v2.8m0 0-3.4 2.5M8 8l3.4 2.5" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" />
  {:else if name === "server"}
    <rect x="2.2" y="2.5" width="11.6" height="4.5" rx="1.2" stroke="currentColor" stroke-width="1.45" />
    <rect x="2.2" y="9" width="11.6" height="4.5" rx="1.2" stroke="currentColor" stroke-width="1.45" />
    <circle cx="4.6" cy="4.75" r="0.8" fill="currentColor" />
    <circle cx="4.6" cy="11.25" r="0.8" fill="currentColor" />
  {:else if name === "users"}
    <circle cx="6" cy="5.5" r="2.2" stroke="currentColor" stroke-width="1.45" />
    <path d="M2 13a4 4 0 0 1 8 0" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" />
    <circle cx="11.2" cy="6.2" r="1.6" stroke="currentColor" stroke-width="1.35" />
    <path d="M10.8 10.2a3.2 3.2 0 0 1 3.2 2.8" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" />
  {:else if name === "user"}
    <circle cx="8" cy="5.4" r="2.6" stroke="currentColor" stroke-width="1.5" />
    <path d="M3 13.5a5 5 0 0 1 10 0" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" />
  {:else if name === "sparkles"}
    <path d="M8 2 9.4 6.2 13.5 7.5 9.4 8.8 8 13 6.6 8.8 2.5 7.5 6.6 6.2Z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round" />
  {:else if name === "wrench"}
    <path d="M10.6 2.4a3.2 3.2 0 0 0-3.7 4.3L3 10.6a1.5 1.5 0 0 0 2.1 2.1l3.9-3.9a3.2 3.2 0 0 0 4.3-3.7l-1.9 1.9-1.8-1.8 1.9-1.9Z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round" />
  {:else if name === "layers"}
    <path d="m8 2.2 5.8 3.1L8 8.4 2.2 5.3 8 2.2Z" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round" />
    <path d="m2.2 8.4 5.8 3.1 5.8-3.1M2.2 11.2 8 14.3l5.8-3.1" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "clock"}
    <circle cx="8" cy="8" r="5.8" stroke="currentColor" stroke-width="1.5" />
    <path d="M8 4.8V8l2.4 1.5" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "bolt"}
    <path d="M9.2 1.8 3.6 8.8h4L6.8 14.2l5.6-7h-4l.8-5.4Z" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round" />
  {:else if name === "chart"}
    <path d="M3 13V8.2M8 13V3.2M13 13V5.8" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" />
  {:else if name === "shelf"}
    <path d="M4 2h8" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" />
    <rect x="2" y="4.2" width="12" height="9.6" rx="1.8" stroke="currentColor" stroke-width="1.5" />
    <path d="m2.8 11.8 3-3 2.2 2.2 1.7-1.7 3.5 3.5" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "star"}
    <path d="m8 2.1 1.8 3.7 4.1.6-3 2.9.7 4.1L8 11.5l-3.6 1.9.7-4.1-3-2.9 4.1-.6L8 2.1Z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round" />
  {:else if name === "shield"}
    <path d="M8 2 13 4v3.8c0 3.1-2.1 5.2-5 6.2-2.9-1-5-3.1-5-6.2V4l5-2Z" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round" />
  {:else if name === "undo"}
    <path d="M5.2 3.8 2.2 6.8l3 3M2.5 6.8h6.7a4.3 4.3 0 1 1 0 8.6H6.5" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "redo"}
    <path d="m10.8 3.8 3 3-3 3M13.5 6.8H6.8a4.3 4.3 0 1 0 0 8.6h2.7" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "reset"}
    <path d="M3 4.5v3.2h3.2M3.3 7.7A5.2 5.2 0 1 1 4.8 11.8" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "plus"}
    <path d="M8 3v10M3 8h10" stroke="currentColor" stroke-width="2" stroke-linecap="round" />
  {:else if name === "close"}
    <path d="m3.6 3.6 8.8 8.8m0-8.8-8.8 8.8" stroke="currentColor" stroke-width="2" stroke-linecap="round" />
  {:else if name === "edit"}
    <path d="M11.3 2.5 13.5 4.7 5.6 12.6 2.5 13.5l.9-3.1 7.9-7.9Z" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round" />
  {:else if name === "check"}
    <path d="m3 8.4 3.2 3.2L13 4.8" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "trash"}
    <path d="M2.8 4.2h10.4M6 4.2V2.8h4v1.4M4.2 4.2l.7 9h6.2l.7-9" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "copy"}
    <rect x="5.2" y="5.2" width="8.5" height="8.5" rx="1.6" stroke="currentColor" stroke-width="1.5" />
    <path d="M3.8 10.8H3.2a1 1 0 0 1-1-1V3.2a1 1 0 0 1 1-1h6.6a1 1 0 0 1 1 1v.6" stroke="currentColor" stroke-width="1.5" />
  {:else if name === "eye"}
    <path d="M1.8 8s2.3-4 6.2-4 6.2 4 6.2 4-2.3 4-6.2 4-6.2-4-6.2-4Z" stroke="currentColor" stroke-width="1.45" stroke-linejoin="round" />
    <circle cx="8" cy="8" r="1.8" stroke="currentColor" stroke-width="1.45" />
  {:else if name === "eye-off"}
    <path d="M2.2 2.2 13.8 13.8M6.5 4.2A6.5 6.5 0 0 1 14.2 8a7.8 7.8 0 0 1-1.9 2.3M9.8 11.7A6.3 6.3 0 0 1 1.8 8a7.7 7.7 0 0 1 2.2-2.5" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" />
  {:else if name === "lock"}
    <rect x="3.2" y="7" width="9.6" height="6.8" rx="1.5" stroke="currentColor" stroke-width="1.5" />
    <path d="M5.4 7V5a2.6 2.6 0 0 1 5.2 0v2" stroke="currentColor" stroke-width="1.5" />
  {:else if name === "unlock"}
    <rect x="3.2" y="7" width="9.6" height="6.8" rx="1.5" stroke="currentColor" stroke-width="1.5" />
    <path d="M5.4 7V5a2.6 2.6 0 0 1 5-1" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" />
  {:else if name === "group"}
    <rect x="2" y="2" width="12" height="12" rx="2" stroke="currentColor" stroke-width="1.4" stroke-dasharray="2.4 1.8" />
    <rect x="4.5" y="4.5" width="3" height="3" rx="0.6" fill="currentColor" />
    <rect x="8.5" y="8.5" width="3" height="3" rx="0.6" fill="currentColor" />
  {:else if name === "ungroup"}
    <rect x="2.2" y="2.2" width="5.2" height="5.2" rx="1" stroke="currentColor" stroke-width="1.45" />
    <rect x="8.6" y="8.6" width="5.2" height="5.2" rx="1" stroke="currentColor" stroke-width="1.45" />
    <path d="m10 6 3.5-3.5M6 10l-3.5 3.5" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" />
  {:else if name === "arrow-up"}
    <path d="M8 13V3.2M4.2 6.8 8 3l3.8 3.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "arrow-down"}
    <path d="M8 3v9.8M4.2 9.2 8 13l3.8-3.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "arrow-left"}
    <path d="M13 8H3.2M6.8 4.2 3 8l3.8 3.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "arrow-right"}
    <path d="M3 8h9.8M9.2 4.2 13 8l-3.8 3.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "sliders"}
    <path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" />
    <circle cx="5.5" cy="4.5" r="1.4" fill="currentColor" />
    <circle cx="10.5" cy="8" r="1.4" fill="currentColor" />
    <circle cx="6.5" cy="11.5" r="1.4" fill="currentColor" />
  {:else if name === "width"}
    <path d="M2.5 8h11M5 5.2 2.2 8 5 10.8M11 5.2 13.8 8 11 10.8" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "transfer"}
    <path d="M2.5 5.5h10M9.8 3l2.8 2.5L9.8 8M13.5 10.5h-10M6.2 8l-2.8 2.5L6.2 13" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "search"}
    <circle cx="7" cy="7" r="4.3" stroke="currentColor" stroke-width="1.55" />
    <path d="m10.4 10.4 3.2 3.2" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" />
  {:else if name === "chevron-down"}
    <path d="m3.5 6 4.5 4.5L12.5 6" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "chevron-right"}
    <path d="m6 3.5 4.5 4.5L6 12.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" />
  {:else if name === "grip"}
    <circle cx="5.5" cy="4.2" r="1" fill="currentColor" />
    <circle cx="10.5" cy="4.2" r="1" fill="currentColor" />
    <circle cx="5.5" cy="8" r="1" fill="currentColor" />
    <circle cx="10.5" cy="8" r="1" fill="currentColor" />
    <circle cx="5.5" cy="11.8" r="1" fill="currentColor" />
    <circle cx="10.5" cy="11.8" r="1" fill="currentColor" />
  {/if}
</svg>

<style>
  svg {
    display: block;
    flex: none;
  }
</style>
