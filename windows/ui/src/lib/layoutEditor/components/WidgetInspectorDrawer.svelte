<!--
  Widget inspector: edits title, icon, source, metric, display options, styling token,
  safe click action (allowlisted only), size, group membership, and transfer across screens/profiles.
-->
<script lang="ts">
  import { effectiveConstraints, type LayoutWidget } from "../../layoutEngine";
  import BlockArt from "../../components/BlockArt.svelte";
  import Segmented from "../../components/Segmented.svelte";
  import Select from "../../components/Select.svelte";
  import Switch from "../../components/Switch.svelte";
  import {
    CLICK_ACTION_OPTIONS,
    KNOWN_SAFE_URLS,
    SETTINGS_SECTION_OPTIONS,
    readDisplayOptions,
    sanitizeClickAction,
    sanitizeSurfaceToken,
  } from "../actions";
  import { findSourceOption } from "../catalog";
  import type { LayoutEditorController } from "../store.svelte";
  import type {
    LayoutClickActionType,
    LayoutIconId,
    LayoutSurfaceToken,
    WidgetDensityOption,
  } from "../types";
  import type { BurnWorkspaceActions } from "../../burnFileIntegration";
  import LayoutGlyph from "./LayoutGlyph.svelte";

  let {
    controller,
    widget,
    burnActions,
    onClose,
  }: {
    controller: LayoutEditorController;
    widget: LayoutWidget;
    burnActions?: BurnWorkspaceActions;
    onClose: () => void;
  } = $props();

  let titleDraft = $state("");
  let subtitleDraft = $state("");
  let newGroupName = $state("");
  let transferDestination = $state("");

  $effect(() => {
    titleDraft = widget.title ?? "";
    const disp = readDisplayOptions(widget.options);
    subtitleDraft = disp.subtitle ?? "";
  });

  const display = $derived(readDisplayOptions(widget.options));
  const clickAction = $derived(sanitizeClickAction(widget.options, controller.screens));
  const surfaceToken = $derived(
    sanitizeSurfaceToken(widget.themeRef?.surfaceToken, widget.kind === "spendSummary" ? "accent" : "neutral"),
  );
  const constraints = $derived(effectiveConstraints(widget));

  const sourceKey = $derived(`${widget.source.domain}:${widget.source.targetId}`);
  const sourceOptions = $derived.by(() => {
    const list = controller.catalog.sources.map((s) => ({
      id: `${s.domain}:${s.targetId}`,
      label: `${s.label} (${s.domain})`,
    }));
    if (!list.some((opt) => opt.id === sourceKey)) {
      list.unshift({
        id: sourceKey,
        label: `${widget.title ?? widget.source.targetId} (${widget.source.domain})`,
      });
    }
    return list;
  });
  const isAccountBacked = $derived(widget.source.domain === "account" || widget.source.domain === "accountGroup");
  const hasCustomSurface = $derived(
    widget.options?.customSurfaceToken === true || (!isAccountBacked && Boolean(widget.themeRef?.surfaceToken)),
  );
  const currentSourceOption = $derived(
    findSourceOption(controller.catalog, widget.source.domain, widget.source.targetId),
  );
  const metricOptions = $derived.by(() => {
    const base = currentSourceOption?.metrics ?? [];
    const list = base.map((m) => ({ id: m.id, label: m.label }));
    if (widget.source.scope && !list.some((m) => m.id === widget.source.scope)) {
      list.unshift({ id: widget.source.scope, label: widget.source.scope });
    }
    return list.length > 0 ? list : [{ id: "default", label: "Default" }];
  });

  const currentGroup = $derived(
    controller.activeScreen.groups.find((g) => g.widgetIds.includes(widget.id)) ?? null,
  );

  const transferTargets = $derived.by(() => {
    const list: { id: string; label: string; profileId: string; screenId: string }[] = [];
    for (const profile of controller.profiles) {
      for (const screen of profile.screens) {
        if (screen.kind !== "grid") continue;
        if (profile.id === controller.activeProfile.id && screen.id === controller.activeScreen.id) continue;
        list.push({
          id: `${profile.id}::${screen.id}`,
          label: controller.profiles.length > 1 ? `${profile.name} / ${screen.name}` : screen.name,
          profileId: profile.id,
          screenId: screen.id,
        });
      }
    }
    return list;
  });

  $effect(() => {
    if (transferTargets.length > 0 && !transferTargets.some((t) => t.id === transferDestination)) {
      transferDestination = transferTargets[0].id;
    }
  });

  const screenActionTargets = $derived(
    controller.screens.map((s) => ({ id: s.id, label: s.name })),
  );
  const knownUrlTargets = Object.entries(KNOWN_SAFE_URLS).map(([id, info]) => ({
    id,
    label: info.label,
  }));

  function handleSourceChange(nextKey: string) {
    const found = controller.catalog.sources.find((s) => `${s.domain}:${s.targetId}` === nextKey);
    if (!found) return;
    controller.updateWidgetConfig(widget.id, {
      source: {
        domain: found.domain,
        targetId: found.targetId,
        scope: found.metrics[0]?.id,
      },
    });
  }

  function handleActionTypeChange(nextType: string) {
    const type = nextType as LayoutClickActionType;
    let target: string | undefined;
    if (type === "openScreen") target = controller.screens.find((s) => s.id !== controller.activeScreen.id)?.id ?? controller.screens[0]?.id;
    if (type === "openSettings") target = "general";
    if (type === "openKnownUrl") target = knownUrlTargets[0]?.id;
    controller.updateWidgetConfig(widget.id, { clickAction: { type, target } });
  }

  function handleGroupSelect(value: string) {
    if (value === "__none__") {
      if (currentGroup) controller.removeWidgetFromGroup(currentGroup.id, widget.id);
      return;
    }
    controller.addWidgetToGroup(value, widget.id);
  }

  function handleTransfer() {
    const target = transferTargets.find((t) => t.id === transferDestination);
    if (!target) return;
    controller.transferWidget(widget.id, target.profileId, target.screenId);
    onClose();
  }
</script>

<section class="block inspector" aria-label="Widget settings">
  <BlockArt fill="surface" />

  <header class="head">
    <div class="head-left">
      <span class="title">Configure widget</span>
      <span class="dim tabular">{widget.frame.w}×{widget.frame.h}</span>
    </div>
    <div class="head-actions">
      <button
        type="button"
        class="icon-btn"
        aria-label={widget.locked ? "Unlock widget" : "Lock widget"}
        aria-pressed={widget.locked}
        onclick={() => controller.updateWidgetConfig(widget.id, { locked: !widget.locked })}
      >
        <LayoutGlyph name={widget.locked ? "lock" : "unlock"} size={12} />
      </button>
      <button type="button" class="icon-btn" aria-label="Close widget settings" onclick={onClose}>
        <LayoutGlyph name="close" size={12} />
      </button>
    </div>
  </header>

  <div class="scroll">
    <!-- Identity -->
    <div class="field-group">
      <label class="field">
        <span class="label">Title</span>
        <input
          class="text-input"
          type="text"
          bind:value={titleDraft}
          placeholder={isAccountBacked ? "Follow account / group name" : "Widget title"}
          onblur={() =>
            controller.updateWidgetConfig(widget.id, {
              title: titleDraft,
              customTitle: titleDraft.trim().length > 0,
            })}
          onkeydown={(e) => {
            if (e.key === "Enter") {
              controller.updateWidgetConfig(widget.id, {
                title: titleDraft,
                customTitle: titleDraft.trim().length > 0,
              });
            }
          }}
        />
      </label>

      <label class="field">
        <span class="label">Subtitle</span>
        <input
          class="text-input"
          type="text"
          bind:value={subtitleDraft}
          placeholder="Optional caption"
          onblur={() => controller.updateWidgetConfig(widget.id, { display: { subtitle: subtitleDraft } })}
          onkeydown={(e) => {
            if (e.key === "Enter") controller.updateWidgetConfig(widget.id, { display: { subtitle: subtitleDraft } });
          }}
        />
      </label>

      <div class="field">
        <span class="label">Icon</span>
        <div class="icon-grid" role="radiogroup" aria-label="Widget icon">
          {#each controller.catalog.icons as ic (ic.id)}
            <button
              type="button"
              class="icon-pick"
              class:selected={display.icon === ic.id}
              role="radio"
              aria-checked={display.icon === ic.id}
              aria-label={ic.label}
              onclick={() => controller.updateWidgetConfig(widget.id, { icon: ic.id as LayoutIconId })}
            >
              <LayoutGlyph name={ic.id} size={13} />
            </button>
          {/each}
        </div>
      </div>
    </div>

    <!-- Source & Metric -->
    <div class="field-group">
      <div class="row">
        <span class="label">Source</span>
        <Select value={sourceKey} options={sourceOptions} label="Data source" onChange={handleSourceChange} />
      </div>
      <div class="row">
        <span class="label">Metric</span>
        <Select
          value={widget.source.scope ?? metricOptions[0].id}
          options={metricOptions}
          label="Metric"
          onChange={(scope) => controller.updateWidgetConfig(widget.id, { metric: scope })}
        />
      </div>
    </div>

    <!-- Styling Token & Display Options -->
    <div class="field-group">
      <div class="field">
        <span class="label">Surface token</span>
        <div class="token-grid" role="radiogroup" aria-label="Styling token">
          {#if isAccountBacked}
            <button
              type="button"
              class="token-pill"
              class:selected={!hasCustomSurface}
              role="radio"
              aria-checked={!hasCustomSurface}
              onclick={() =>
                controller.updateWidgetConfig(widget.id, {
                  surfaceToken: null,
                  customSurfaceToken: false,
                })}
            >
              <span>Follow style</span>
            </button>
          {/if}
          {#each controller.catalog.surfaceTokens as st (st.token)}
            <button
              type="button"
              class="token-pill"
              class:selected={hasCustomSurface && surfaceToken === st.token}
              role="radio"
              aria-checked={hasCustomSurface && surfaceToken === st.token}
              onclick={() =>
                controller.updateWidgetConfig(widget.id, {
                  surfaceToken: st.token as LayoutSurfaceToken,
                  customSurfaceToken: true,
                })}
            >
              <span class="token-dot" style:background="var(--{st.token})"></span>
              <span>{st.label}</span>
            </button>
          {/each}
        </div>
      </div>

      <div class="row">
        <span class="label">Density</span>
        <Segmented
          tone="neutral"
          options={["comfortable", "compact", "minimal"] as WidgetDensityOption[]}
          selected={display.density}
          label={(v) => v[0].toUpperCase() + v.slice(1)}
          onSelect={(density) => controller.updateWidgetConfig(widget.id, { display: { density } })}
          ariaLabel="Display density"
        />
      </div>

      <div class="toggles">
        <button
          type="button"
          class="toggle-row"
          role="switch"
          aria-checked={display.showHeader}
          onclick={() => controller.updateWidgetConfig(widget.id, { display: { showHeader: !display.showHeader } })}
        >
          <span>Header & title</span>
          <Switch on={display.showHeader} />
        </button>
        <button
          type="button"
          class="toggle-row"
          role="switch"
          aria-checked={display.showProgress}
          onclick={() => controller.updateWidgetConfig(widget.id, { display: { showProgress: !display.showProgress } })}
        >
          <span>Progress bar</span>
          <Switch on={display.showProgress} />
        </button>
        <button
          type="button"
          class="toggle-row"
          role="switch"
          aria-checked={display.showReset}
          onclick={() => controller.updateWidgetConfig(widget.id, { display: { showReset: !display.showReset } })}
        >
          <span>Reset timer</span>
          <Switch on={display.showReset} />
        </button>
        <button
          type="button"
          class="toggle-row"
          role="switch"
          aria-checked={display.showBadge}
          onclick={() => controller.updateWidgetConfig(widget.id, { display: { showBadge: !display.showBadge } })}
        >
          <span>Status badge</span>
          <Switch on={display.showBadge} />
        </button>
        <button
          type="button"
          class="toggle-row"
          role="switch"
          aria-checked={display.showSparkline}
          onclick={() => controller.updateWidgetConfig(widget.id, { display: { showSparkline: !display.showSparkline } })}
        >
          <span>Trend bars</span>
          <Switch on={display.showSparkline} />
        </button>
      </div>
    </div>

    <!-- Safe Click Action -->
    <div class="field-group">
      <div class="row">
        <span class="label">Click action</span>
        <Select
          value={clickAction.type}
          options={CLICK_ACTION_OPTIONS.map((o) => ({ id: o.type, label: o.label }))}
          label="Click action"
          onChange={handleActionTypeChange}
        />
      </div>

      {#if clickAction.type === "openScreen"}
        <div class="row">
          <span class="label">Target screen</span>
          <Select
            value={clickAction.target ?? screenActionTargets[0]?.id ?? ""}
            options={screenActionTargets}
            label="Target screen"
            onChange={(target) => controller.updateWidgetConfig(widget.id, { clickAction: { type: "openScreen", target } })}
          />
        </div>
      {:else if clickAction.type === "openSettings"}
        <div class="row">
          <span class="label">Section</span>
          <Select
            value={clickAction.target ?? "general"}
            options={[...SETTINGS_SECTION_OPTIONS]}
            label="Settings section"
            onChange={(target) => controller.updateWidgetConfig(widget.id, { clickAction: { type: "openSettings", target } })}
          />
        </div>
      {:else if clickAction.type === "openKnownUrl"}
        <div class="row">
          <span class="label">Destination</span>
          <Select
            value={clickAction.target ?? knownUrlTargets[0]?.id ?? ""}
            options={knownUrlTargets}
            label="Provider dashboard"
            onChange={(target) => controller.updateWidgetConfig(widget.id, { clickAction: { type: "openKnownUrl", target } })}
          />
        </div>
      {/if}
    </div>

    <!-- Size, Group & Transfer -->
    <div class="field-group">
      <div class="row">
        <span class="label">Size (cols × rows)</span>
        <div class="steppers">
          <div class="stepper">
            <button
              type="button"
              class="step-btn"
              disabled={widget.locked || widget.frame.w <= constraints.minW}
              aria-label="Decrease width"
              onclick={() => controller.stepResizeWidget(widget.id, -1, 0)}
            >−</button>
            <span class="step-val tabular">W {widget.frame.w}</span>
            <button
              type="button"
              class="step-btn"
              disabled={widget.locked || widget.frame.w >= (constraints.maxW ?? 12)}
              aria-label="Increase width"
              onclick={() => controller.stepResizeWidget(widget.id, 1, 0)}
            >+</button>
          </div>
          <div class="stepper">
            <button
              type="button"
              class="step-btn"
              disabled={widget.locked || widget.frame.h <= constraints.minH}
              aria-label="Decrease height"
              onclick={() => controller.stepResizeWidget(widget.id, 0, -1)}
            >−</button>
            <span class="step-val tabular">H {widget.frame.h}</span>
            <button
              type="button"
              class="step-btn"
              disabled={widget.locked || (constraints.maxH !== undefined && widget.frame.h >= constraints.maxH)}
              aria-label="Increase height"
              onclick={() => controller.stepResizeWidget(widget.id, 0, 1)}
            >+</button>
          </div>
        </div>
      </div>

      <div class="row">
        <span class="label">Group</span>
        {#if controller.activeScreen.groups.length > 0}
          <Select
            value={currentGroup?.id ?? "__none__"}
            options={[
              { id: "__none__", label: "Ungrouped" },
              ...controller.activeScreen.groups.map((g) => ({ id: g.id, label: g.name })),
            ]}
            label="Widget group"
            onChange={handleGroupSelect}
          />
        {:else}
          <div class="inline-form">
            <input
              class="text-input compact"
              type="text"
              placeholder="New group name"
              bind:value={newGroupName}
            />
            <button
              type="button"
              class="pill-button"
              onclick={() => {
                controller.groupWidgets([widget.id], newGroupName || "Group 1");
                newGroupName = "";
              }}
            >Group</button>
          </div>
        {/if}
      </div>

      {#if transferTargets.length > 0}
        <div class="row">
          <span class="label">Transfer</span>
          <div class="inline-form">
            <Select
              value={transferDestination}
              options={transferTargets.map((t) => ({ id: t.id, label: t.label }))}
              label="Transfer destination"
              onChange={(v) => (transferDestination = v)}
            />
            <button type="button" class="pill-button" onclick={handleTransfer}>Move</button>
          </div>
        </div>
      {/if}

      {#if burnActions}
        <div class="row">
          <span class="label">Tile style (.burn)</span>
          <div class="inline-form">
            <button
              type="button"
              class="pill-button"
              onclick={() => burnActions.exportTileStyle(widget)}
            >
              Export
            </button>
            <button
              type="button"
              class="pill-button"
              onclick={() =>
                burnActions.importBurnFile({
                  profileId: controller.activeProfile.id,
                  screenId: controller.activeScreen.id,
                  widgetId: widget.id,
                })}
            >
              Import
            </button>
          </div>
        </div>
      {/if}
    </div>
  </div>

  <footer class="foot">
    <button type="button" class="pill-button" onclick={() => controller.duplicateWidget(widget.id)}>
      Duplicate
    </button>
    <button
      type="button"
      class="pill-button"
      onclick={() => {
        controller.hideWidget(widget.id);
        onClose();
      }}
    >
      Hide
    </button>
    <button
      type="button"
      class="pill-button destructive"
      onclick={() => {
        controller.removeWidget(widget.id);
        onClose();
      }}
    >
      Remove
    </button>
  </footer>
</section>

<style>
  .inspector {
    display: flex;
    flex-direction: column;
    gap: 10px;
    background: var(--surface);
    color: var(--text);
  }
  .head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .head-left {
    display: flex;
    align-items: baseline;
    gap: 6px;
  }
  .title {
    font-weight: 700;
    font-size: 13px;
  }
  .dim {
    font-size: 10.5px;
    color: var(--secondary);
  }
  .head-actions {
    display: flex;
    align-items: center;
    gap: 4px;
  }
  .icon-btn {
    position: relative;
    display: grid;
    place-items: center;
    width: 26px;
    height: 26px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--secondary);
    transition: background 140ms ease-out, color 140ms ease-out;
  }
  .icon-btn::after {
    content: "";
    position: absolute;
    inset: -6px;
  }
  .icon-btn:hover,
  .icon-btn[aria-pressed="true"] {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .scroll {
    display: flex;
    flex-direction: column;
    gap: 12px;
    max-height: 360px;
    overflow-y: auto;
    padding-right: 2px;
  }
  .field-group {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding-top: 8px;
    border-top: 1px solid var(--hairline);
  }
  .field-group:first-child {
    padding-top: 0;
    border-top: 0;
  }
  .field {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
  }
  .label {
    font-size: 11px;
    color: var(--secondary);
  }
  .text-input {
    height: 30px;
    padding: 0 10px;
    border: 0;
    border-radius: var(--radius-small);
    background: var(--neutral);
    color: var(--text);
    font: inherit;
    font-size: 11.5px;
    min-width: 0;
    width: 100%;
  }
  .text-input.compact {
    width: 112px;
  }
  .text-input:focus {
    outline: 1.5px solid var(--text);
  }
  .icon-grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(28px, 1fr));
    gap: 4px;
  }
  .icon-pick {
    display: grid;
    place-items: center;
    height: 28px;
    border-radius: var(--radius-small);
    background: var(--neutral);
    color: var(--secondary);
    transition: background 120ms ease-out, color 120ms ease-out;
  }
  .icon-pick:hover {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .icon-pick.selected {
    background: var(--text);
    color: var(--base);
  }
  .token-grid {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
  }
  .token-pill {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    height: 26px;
    padding: 0 9px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--text);
    font-size: 11px;
    transition: background 120ms ease-out;
  }
  .token-pill:hover {
    background: var(--neutral-hover);
  }
  .token-pill.selected {
    box-shadow: inset 0 0 0 1.5px var(--text);
    font-weight: 700;
  }
  .token-dot {
    width: 10px;
    height: 10px;
    border-radius: var(--pill);
    box-shadow: inset 0 0 0 0.5px var(--hairline);
  }
  .toggles {
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .toggle-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    min-height: 28px;
    width: 100%;
    font-size: 11.5px;
    color: var(--text);
  }
  .steppers {
    display: flex;
    align-items: center;
    gap: 6px;
  }
  .stepper {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    padding: 2px;
    border-radius: var(--pill);
    background: var(--neutral);
  }
  .step-btn {
    display: grid;
    place-items: center;
    width: 22px;
    height: 22px;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--text);
    font-weight: 700;
  }
  .step-btn:disabled {
    opacity: 0.35;
    cursor: default;
  }
  .step-val {
    font-size: 11px;
    padding: 0 4px;
  }
  .inline-form {
    display: flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
  }
  .foot {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
    padding-top: 8px;
    border-top: 1px solid var(--hairline);
    flex-wrap: wrap;
  }
</style>
