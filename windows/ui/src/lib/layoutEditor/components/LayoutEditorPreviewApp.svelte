<!--
  Standalone isolated preview harness for Burn 2.0 Windows Layout Editor.
  Uses synthetic data only (never connects to Tauri or live user tokens).
  Supports URL params: ?mode=light|dark&theme=default|aurora|circuit|loud&width=304|440|644&edit=1&screen=shelf
-->
<script lang="ts">
  import { onMount } from "svelte";
  import BlockArt from "../../components/BlockArt.svelte";
  import Tip from "../../components/Tip.svelte";
  import { demoSnapshot, demoTheme } from "../../demo";
  import { applyTheme } from "../../theme.svelte";
  import type { ThemeLook } from "../../types";
  import loudThemeRaw from "../preview-loud-theme.json";
  import {
    DefaultWidgetContent,
    LayoutWorkspace,
    PANEL_WIDTH_PRESETS,
    createLayoutEditorController,
    createMemoryLayoutAdapter,
    type WidgetClickActionEvent,
    type WidgetRenderContext,
  } from "../index";

  const previewThemes = loudThemeRaw as unknown as { builtIn: ThemeLook; loud: ThemeLook };
  const loudLook = previewThemes.loud;
  const builtInLook = previewThemes.builtIn;

  const params = typeof window !== "undefined" ? new URLSearchParams(window.location.search) : new URLSearchParams();
  let appearanceMode = $state<"light" | "dark">(params.get("mode") === "dark" ? "dark" : "light");
  let themeChoice = $state<"default" | "aurora" | "circuit" | "loud">(
    (["default", "aurora", "circuit", "loud"].includes(params.get("theme") ?? "")
      ? params.get("theme")
      : "default") as "default" | "aurora" | "circuit" | "loud",
  );
  let useCustomSnippet = $state(params.get("customSnippet") === "1");
  let lastAction = $state<string | null>(null);
  let reportedSize = $state({ width: 0, height: 0 });
  let toastTimer: ReturnType<typeof setTimeout> | undefined;

  const syntheticSnap = demoSnapshot(null, "week", null, params.get("proxy"));
  const initialWidth = Number(params.get("width")) || 440;

  const controller = createLayoutEditorController({
    persistence: createMemoryLayoutAdapter(),
    legacySettings: syntheticSnap.settings,
    legacyConnectedProviders: ["claude", "codex", "cursor", "antigravity"],
    initialPreferences: { panelWidth: initialWidth },
  });

  // Seed one additional custom screen & sample group so standalone preview showcases the full capability immediately.
  if (params.get("seed") !== "0") {
    const opsScreen = controller.addCustomScreen("Ops", { icon: "server", activate: false });
    if (opsScreen) {
      const cpuTpl = controller.catalog.templates.find((t) => t.id === "tpl-system-cpu");
      const memTpl = controller.catalog.templates.find((t) => t.id === "tpl-system-memory");
      const proxyTpl = controller.catalog.templates.find((t) => t.id === "tpl-proxy-status");
      if (cpuTpl) controller.addWidgetFromTemplate(cpuTpl, { screenId: opsScreen });
      if (memTpl) controller.addWidgetFromTemplate(memTpl, { screenId: opsScreen });
      if (proxyTpl) controller.addWidgetFromTemplate(proxyTpl, { screenId: opsScreen });
    }
    const firstUsageWidget = controller.activeScreen.widgets[0];
    if (firstUsageWidget) {
      controller.updateWidgetConfig(firstUsageWidget.id, {
        clickAction: { type: "copySummary" },
      });
    }
    if (params.get("group") === "1") {
      const pair = controller.visibleWidgets.slice(0, 2).map((w) => w.id);
      if (pair.length === 2) controller.groupWidgets(pair, "Primary AI");
    }
    if (params.get("screen") === "shelf") {
      const shelf = controller.screens.find((s) => s.kind === "shelf");
      if (shelf) controller.switchScreen(shelf.id);
    } else if (params.get("screen") === "ops" && opsScreen) {
      controller.switchScreen(opsScreen);
    }
    if (params.get("edit") === "1") {
      controller.setEditing(true);
    }
  }

  function resolveLook(choice: typeof themeChoice): ThemeLook {
    if (choice === "loud") return loudLook;
    if (choice === "aurora") return demoTheme("aurora").look;
    if (choice === "circuit") return demoTheme("circuit").look;
    return builtInLook;
  }

  $effect(() => {
    const dark = appearanceMode === "dark";
    document.documentElement.style.colorScheme = dark ? "dark" : "light";
    // Apply built-in base colors via demo-themes default look or theme overrides.
    const look = resolveLook(themeChoice);
    applyTheme(look, dark);
  });

  function handleWidgetAction(event: WidgetClickActionEvent) {
    const label =
      event.action.type === "openKnownUrl"
        ? `Safe link: ${event.resolvedUrl}`
        : event.action.type === "copySummary"
          ? `Copied ${event.widget.title ?? event.widget.id} summary`
          : event.action.type === "refreshSource"
            ? `Refreshed ${event.widget.source.targetId}`
            : event.action.type === "openSettings"
              ? `Opened settings (${event.action.target})`
              : `Action: ${event.action.type}`;
    lastAction = label;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => (lastAction = null), 2600);
  }

  onMount(() => {
    return () => clearTimeout(toastTimer);
  });
</script>

<div class="preview-page" data-appearance={appearanceMode}>
  <aside class="block harness-bar" aria-label="Preview harness controls">
    <BlockArt fill="surface" />
    <div class="harness-group">
      <span class="harness-title">Layout Editor Preview</span>
      <span class="harness-dim tabular">
        {reportedSize.width}×{reportedSize.height}px · {controller.viewportColumns} cols
      </span>
    </div>

    <div class="harness-controls">
      <div class="btn-row" role="group" aria-label="Appearance">
        <button
          type="button"
          class="pill-button"
          class:prominent={appearanceMode === "light"}
          onclick={() => (appearanceMode = "light")}
        >Light</button>
        <button
          type="button"
          class="pill-button"
          class:prominent={appearanceMode === "dark"}
          onclick={() => (appearanceMode = "dark")}
        >Dark</button>
      </div>

      <div class="btn-row" role="group" aria-label="Theme">
        {#each ["default", "aurora", "circuit", "loud"] as t (t)}
          <button
            type="button"
            class="pill-button"
            class:prominent={themeChoice === t}
            onclick={() => (themeChoice = t as typeof themeChoice)}
          >{t[0].toUpperCase() + t.slice(1)}</button>
        {/each}
      </div>

      <div class="btn-row" role="group" aria-label="Panel width">
        {#each PANEL_WIDTH_PRESETS as preset (preset.id)}
          <button
            type="button"
            class="pill-button"
            class:prominent={controller.panelWidth === preset.width}
            onclick={() => controller.setPanelWidth(preset.width)}
          >{preset.width}px</button>
        {/each}
      </div>

      <button
        type="button"
        class="pill-button"
        class:prominent={useCustomSnippet}
        onclick={() => (useCustomSnippet = !useCustomSnippet)}
      >
        {useCustomSnippet ? "Custom Snippet: ON" : "Custom Snippet: OFF"}
      </button>
    </div>
  </aside>

  {#if lastAction}
    <div class="block toast" role="status">
      <BlockArt fill="accent" />
      <span>{lastAction}</span>
    </div>
  {/if}

  {#snippet injectedWidget(ctx: WidgetRenderContext)}
    {#if useCustomSnippet}
      <div
        class="block custom-demo-card"
        style:background="var(--{ctx.surfaceToken})"
        style:color={ctx.usesInkVar ? `var(--${ctx.surfaceToken}-ink)` : "var(--text)"}
      >
        <BlockArt fill={ctx.surfaceToken} level={ctx.datum.progress !== undefined ? ctx.datum.progress / 100 : undefined} />
        <div class="custom-top">
          <span class="custom-title">{ctx.widget.title ?? ctx.widget.source.targetId}</span>
          <span class="custom-tag">Injected</span>
        </div>
        <div class="custom-val tabular">{ctx.datum.primaryValue}</div>
        <div class="custom-sub">{ctx.widget.source.domain} / {ctx.widget.source.scope ?? "default"}</div>
      </div>
    {:else}
      <DefaultWidgetContent {ctx} />
    {/if}
  {/snippet}

  <div class="stage-frame">
    <LayoutWorkspace
      {controller}
      renderWidget={useCustomSnippet ? injectedWidget : undefined}
      shelfItems={syntheticSnap.shelf}
      onWidgetAction={handleWidgetAction}
      onContentResize={(sz) => (reportedSize = sz)}
    />
  </div>
</div>

<Tip />

<style>
  :global(html),
  :global(body) {
    background: var(--base);
    overflow: auto;
    min-height: 100vh;
  }
  .preview-page {
    min-height: 100vh;
    padding: 18px;
    background: var(--base);
    color: var(--text);
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 14px;
  }
  .harness-bar {
    width: min(760px, 100%);
    display: flex;
    flex-direction: column;
    gap: 10px;
    background: var(--surface);
    color: var(--text);
  }
  .harness-group {
    display: flex;
    align-items: baseline;
    justify-content: space-between;
    gap: 10px;
    flex-wrap: wrap;
  }
  .harness-title {
    font-weight: 700;
    font-size: 13px;
  }
  .harness-dim {
    font-size: 11px;
    color: var(--secondary);
  }
  .harness-controls {
    display: flex;
    align-items: center;
    gap: 10px;
    flex-wrap: wrap;
  }
  .btn-row {
    display: inline-flex;
    align-items: center;
    gap: 4px;
  }
  .toast {
    padding: 6px 14px;
    border-radius: var(--pill);
    background: var(--accent);
    color: var(--accent-ink);
    font-weight: 700;
    font-size: 11.5px;
  }
  .stage-frame {
    padding: 12px;
    border-radius: var(--radius);
    background: color-mix(in srgb, var(--text) 4%, transparent);
    box-shadow: inset 0 0 0 1px var(--hairline);
    max-width: 100%;
  }
  .custom-demo-card {
    display: flex;
    flex-direction: column;
    justify-content: space-between;
    height: 100%;
    padding: 10px 12px;
  }
  .custom-top {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
  }
  .custom-title {
    font-weight: 700;
    font-size: 12px;
  }
  .custom-tag {
    font-size: 9.5px;
    padding: 1px 6px;
    border-radius: var(--pill);
    background: color-mix(in srgb, currentColor 16%, transparent);
  }
  .custom-val {
    font-family: var(--font-display);
    font-weight: 800;
    font-size: 26px;
    line-height: 1;
  }
  .custom-sub {
    font-size: 10.5px;
    opacity: 0.72;
  }
</style>
