<!--
  Applies scoped theme overrides (`screen`, `widgetType`, `widgetInstance`) to its subtree
  without affecting layout (`display: contents`). Provides merged scope context for descendants
  such as `BlockArt`, `UsageMeter`, `SpendBars` and upcoming Burn 2.0 grid tiles.
-->
<script lang="ts">
  import type { Snippet } from "svelte";
  import { setThemeScope, useScopedTheme } from "../themeScope.svelte";

  let {
    screen,
    widgetType,
    widgetInstance,
    children,
  }: {
    screen?: string;
    widgetType?: string;
    widgetInstance?: string;
    children: Snippet;
  } = $props();

  setThemeScope(() => ({ screen, widgetType, widgetInstance }));
  const scoped = useScopedTheme();
</script>

<div class="scoped-theme" style={scoped.style || undefined}>
  {@render children()}
</div>

<style>
  .scoped-theme {
    display: contents;
  }
</style>
