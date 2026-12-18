<!--
  Interactive 12-column / responsive viewing and editing canvas backed by PR #47 layoutEngine.
  Features live drag with insertion feedback, dual-axis resize handles, group strip + collapse,
  keyboard move/resize, injectable `renderWidget` snippet, and dynamic height.
-->
<script lang="ts">
  import {
    resolveResponsiveLayout,
    resolveThemeReference,
    type LayoutFrame,
    type LayoutScreen,
    type LayoutWidget,
    type LayoutWidgetGroup,
  } from "../../layoutEngine";
  import { holdToEdit } from "../../press";
  import { tip } from "../../tip.svelte";
  import {
    buildWidgetClickEvent,
    readDisplayOptions,
    sanitizeClickAction,
    sanitizeSurfaceToken,
    surfaceTokenUsesInkVar,
  } from "../actions";
  import { resolveSyntheticWidgetDatum } from "../catalog";
  import {
    canvasHeightPx,
    computeGridMetrics,
    deltaToCanonicalSize,
    frameToPixels,
    pointerToCanonicalPosition,
    type ResizeAxis,
  } from "../geometry";
  import type { LayoutEditorController } from "../store.svelte";
  import type {
    WidgetClickActionEvent,
    WidgetContentSnippet,
    WidgetRenderContext,
  } from "../types";
  import BlockArt from "../../components/BlockArt.svelte";
  import DefaultWidgetContent from "./DefaultWidgetContent.svelte";
  import LayoutGlyph from "./LayoutGlyph.svelte";

  let {
    controller,
    renderWidget,
    onWidgetAction,
    onOpenInspector,
    onOpenLibrary,
  }: {
    controller: LayoutEditorController;
    renderWidget?: WidgetContentSnippet;
    onWidgetAction?: (event: WidgetClickActionEvent) => void;
    onOpenInspector?: (widgetId: string) => void;
    onOpenLibrary?: () => void;
  } = $props();

  let canvasEl = $state<HTMLDivElement | undefined>();
  let measuredWidth = $state(0);
  let measuredGap = $state(6);
  let editingGroupId = $state<string | null>(null);
  let editingGroupName = $state("");

  interface DragState {
    widgetId: string;
    pointerId: number;
    startClientX: number;
    startClientY: number;
    grabOffsetX: number;
    grabOffsetY: number;
    cardWidth: number;
    cardHeight: number;
    liftedX: number;
    liftedY: number;
    targetX: number;
    targetY: number;
    active: boolean;
  }

  interface ResizeState {
    widgetId: string;
    pointerId: number;
    axis: ResizeAxis;
    startClientX: number;
    startClientY: number;
    startFrame: LayoutFrame;
    targetW: number;
    targetH: number;
  }

  let drag = $state<DragState | null>(null);
  let resize = $state<ResizeState | null>(null);

  $effect(() => {
    if (!canvasEl) return;
    const el = canvasEl;
    const measure = () => {
      measuredWidth = el.clientWidth;
      const rawGap = getComputedStyle(document.documentElement).getPropertyValue("--gap").trim();
      const parsed = Number.parseFloat(rawGap);
      measuredGap = Number.isFinite(parsed) ? parsed : 6;
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  });

  $effect(() => {
    if (!controller.editing) {
      drag = null;
      resize = null;
      editingGroupId = null;
    }
  });

  const effectiveWidth = $derived(measuredWidth > 0 ? measuredWidth : Math.max(240, controller.panelWidth - 16));
  const metrics = $derived(
    computeGridMetrics(
      effectiveWidth,
      controller.viewportColumns,
      controller.activeScreen.grid.rowUnit,
      measuredGap,
    ),
  );

  const displayScreen = $derived.by<LayoutScreen>(() => {
    if (drag?.active) {
      return controller.previewMoveWidget(drag.widgetId, drag.targetX, drag.targetY);
    }
    if (resize) {
      return controller.previewResizeWidget(resize.widgetId, resize.targetW, resize.targetH);
    }
    return controller.activeScreen;
  });

  const collapsedWidgetIds = $derived.by(() => {
    const ids = new Set<string>();
    for (const group of displayScreen.groups) {
      if (group.collapsed) {
        for (const wid of group.widgetIds) ids.add(wid);
      }
    }
    return ids;
  });

  const screenForProjection = $derived.by<LayoutScreen>(() => {
    if (collapsedWidgetIds.size === 0) return displayScreen;
    return {
      ...displayScreen,
      widgets: displayScreen.widgets.map((w) =>
        collapsedWidgetIds.has(w.id) ? { ...w, hidden: true } : w,
      ),
    };
  });

  const responsive = $derived(resolveResponsiveLayout(screenForProjection, controller.viewportColumns));

  const widgetById = $derived(new Map(displayScreen.widgets.map((w) => [w.id, w])));

  const groupByWidgetId = $derived.by(() => {
    const map = new Map<string, LayoutWidgetGroup>();
    for (const group of displayScreen.groups) {
      for (const wid of group.widgetIds) map.set(wid, group);
    }
    return map;
  });

  const activeGhostPlacement = $derived.by(() => {
    const activeId = drag?.active ? drag.widgetId : resize?.widgetId;
    if (!activeId) return null;
    return responsive.placements.find((p) => p.widgetId === activeId) ?? null;
  });

  const activeGhostWidget = $derived.by(() => {
    const activeId = drag?.active ? drag.widgetId : resize?.widgetId;
    return activeId ? widgetById.get(activeId) ?? null : null;
  });

  const totalHeight = $derived(
    responsive.placements.length > 0 ? canvasHeightPx(responsive.totalRows, metrics, 1) : 132,
  );

  function buildContext(widget: LayoutWidget, frame: LayoutFrame): WidgetRenderContext {
    const themeRef = resolveThemeReference(
      controller.document,
      controller.activeProfile.id,
      controller.activeScreen.id,
      widget.id,
    );
    const fallbackToken = widget.kind === "spendSummary" ? "accent" : "neutral";
    const surfaceToken = sanitizeSurfaceToken(themeRef?.surfaceToken, fallbackToken);
    const usesInkVar = surfaceTokenUsesInkVar(surfaceToken);
    const display = readDisplayOptions(widget.options);
    const clickAction = sanitizeClickAction(widget.options, controller.screens);
    const datum = controller.catalog.resolvePreviewDatum
      ? controller.catalog.resolvePreviewDatum(widget)
      : resolveSyntheticWidgetDatum(widget);
    const px = frameToPixels(frame, metrics);
    const compact = px.width < 175 || frame.h <= 1;

    return {
      widget,
      frame,
      canonicalFrame: widget.frame,
      viewportColumns: controller.viewportColumns,
      surfaceToken,
      usesInkVar,
      themeRef,
      display,
      clickAction,
      editing: controller.editing,
      selected: controller.selectedWidgetIds.includes(widget.id),
      compact,
      datum,
      onTriggerAction: () => triggerWidgetAction(widget),
    };
  }

  function triggerWidgetAction(widget: LayoutWidget) {
    if (controller.editing) return;
    const event = buildWidgetClickEvent(widget, controller.screens);
    if (!event) return;
    if (event.action.type === "openScreen" && event.action.target) {
      controller.switchScreen(event.action.target);
    } else if (event.action.type === "toggleExpanded") {
      controller.togglePanelWidth();
    }
    onWidgetAction?.(event);
  }

  function onWidgetPointerDown(e: PointerEvent, widget: LayoutWidget, frame: LayoutFrame) {
    if (!controller.editing || e.button !== 0) return;
    if ((e.target as Element).closest("[data-nodrag], [data-resize]")) return;

    if (e.shiftKey) {
      controller.selectWidget(widget.id, { toggleMulti: true });
      return;
    }

    controller.selectWidget(widget.id);
    if (widget.locked || !canvasEl) return;

    const canvasRect = canvasEl.getBoundingClientRect();
    const px = frameToPixels(frame, metrics);
    const grabOffsetX = e.clientX - canvasRect.left - px.left;
    const grabOffsetY = e.clientY - canvasRect.top - px.top;

    drag = {
      widgetId: widget.id,
      pointerId: e.pointerId,
      startClientX: e.clientX,
      startClientY: e.clientY,
      grabOffsetX,
      grabOffsetY,
      cardWidth: px.width,
      cardHeight: px.height,
      liftedX: px.left,
      liftedY: px.top,
      targetX: widget.frame.x,
      targetY: widget.frame.y,
      active: false,
    };
  }

  function onResizePointerDown(e: PointerEvent, widget: LayoutWidget, axis: ResizeAxis) {
    if (!controller.editing || e.button !== 0 || widget.locked || !canvasEl) return;
    e.stopPropagation();
    e.preventDefault();
    controller.selectWidget(widget.id);
    canvasEl.setPointerCapture(e.pointerId);
    resize = {
      widgetId: widget.id,
      pointerId: e.pointerId,
      axis,
      startClientX: e.clientX,
      startClientY: e.clientY,
      startFrame: { ...widget.frame },
      targetW: widget.frame.w,
      targetH: widget.frame.h,
    };
  }

  function onCanvasPointerMove(e: PointerEvent) {
    if (resize && canvasEl) {
      const widget = controller.activeScreen.widgets.find((w) => w.id === resize!.widgetId);
      if (!widget) return;
      const dx = e.clientX - resize.startClientX;
      const dy = e.clientY - resize.startClientY;
      const next = deltaToCanonicalSize(resize.startFrame, dx, dy, resize.axis, widget, metrics);
      if (next.w !== resize.targetW || next.h !== resize.targetH) {
        resize = { ...resize, targetW: next.w, targetH: next.h };
      }
      return;
    }

    if (!drag || !canvasEl) return;
    const widget = controller.activeScreen.widgets.find((w) => w.id === drag!.widgetId);
    if (!widget) return;

    if (!drag.active) {
      if (Math.hypot(e.clientX - drag.startClientX, e.clientY - drag.startClientY) < 4) return;
      canvasEl.setPointerCapture(e.pointerId);
      drag = { ...drag, active: true };
    }

    const canvasRect = canvasEl.getBoundingClientRect();
    const liftedX = e.clientX - canvasRect.left - drag.grabOffsetX;
    const liftedY = e.clientY - canvasRect.top - drag.grabOffsetY;
    const pos = pointerToCanonicalPosition(liftedX, liftedY, widget, metrics);

    drag = {
      ...drag,
      liftedX,
      liftedY,
      targetX: pos.x,
      targetY: pos.y,
    };
  }

  function finishPointerInteraction() {
    if (resize) {
      const done = resize;
      resize = null;
      if (done.targetW !== done.startFrame.w || done.targetH !== done.startFrame.h) {
        controller.resizeWidget(done.widgetId, done.targetW, done.targetH);
      }
      return;
    }
    if (drag) {
      const done = drag;
      drag = null;
      if (done.active) {
        controller.moveWidget(done.widgetId, done.targetX, done.targetY);
      }
    }
  }

  function onWidgetKeyDown(e: KeyboardEvent, widget: LayoutWidget) {
    if (!controller.editing) {
      if ((e.key === "Enter" || e.key === " ") && sanitizeClickAction(widget.options, controller.screens).type !== "none") {
        e.preventDefault();
        triggerWidgetAction(widget);
      }
      return;
    }

    if (e.target !== e.currentTarget) return;

    const arrowDelta: Record<string, [number, number]> = {
      ArrowLeft: [-1, 0],
      ArrowRight: [1, 0],
      ArrowUp: [0, -1],
      ArrowDown: [0, 1],
    };

    const delta = arrowDelta[e.key];
    if (delta) {
      e.preventDefault();
      if (e.shiftKey) {
        controller.stepResizeWidget(widget.id, delta[0], delta[1]);
      } else {
        controller.nudgeWidget(widget.id, delta[0], delta[1]);
      }
      return;
    }

    if (e.key === "Enter" || e.key === " ") {
      e.preventDefault();
      controller.selectWidget(widget.id);
      onOpenInspector?.(widget.id);
    } else if (e.key === "Delete" || e.key === "Backspace") {
      e.preventDefault();
      controller.removeWidget(widget.id);
    } else if (e.key === "d" || e.key === "D") {
      e.preventDefault();
      controller.duplicateWidget(widget.id);
    } else if (e.key === "h" || e.key === "H") {
      e.preventDefault();
      controller.hideWidget(widget.id);
    }
  }

  function startGroupRename(group: LayoutWidgetGroup) {
    editingGroupId = group.id;
    editingGroupName = group.name;
  }

  function commitGroupRename(groupId: string) {
    if (editingGroupName.trim().length > 0) {
      controller.renameGroup(groupId, editingGroupName);
    }
    editingGroupId = null;
  }
</script>

{#if displayScreen.groups.length > 0}
  <div class="groups-strip" role="region" aria-label="Widget groups">
    {#each displayScreen.groups as group (group.id)}
      {@const groupToken = sanitizeSurfaceToken(group.themeRef?.surfaceToken, "surface")}
      <div
        class="group-chip"
        class:collapsed={group.collapsed}
        class:selected={controller.selectedGroupId === group.id}
      >
        <BlockArt fill="surface" />
        <button
          type="button"
          class="group-toggle"
          aria-expanded={!group.collapsed}
          onclick={() => controller.toggleGroupCollapsed(group.id)}
        >
          <span class="group-dot" style:background="var(--{groupToken})"></span>
          <LayoutGlyph name={group.collapsed ? "chevron-right" : "chevron-down"} size={11} />
          {#if editingGroupId === group.id}
            <!-- svelte-ignore a11y_autofocus -->
            <input
              class="group-input"
              type="text"
              bind:value={editingGroupName}
              autofocus
              onclick={(e) => e.stopPropagation()}
              onblur={() => commitGroupRename(group.id)}
              onkeydown={(e) => {
                e.stopPropagation();
                if (e.key === "Enter") commitGroupRename(group.id);
                if (e.key === "Escape") editingGroupId = null;
              }}
            />
          {:else}
            <span class="group-name">{group.name}</span>
          {/if}
          <span class="group-count tabular">{group.widgetIds.length}</span>
        </button>

        {#if controller.editing}
          <div class="group-actions">
            <button
              type="button"
              class="mini-btn"
              aria-label="Move group up"
              use:tip={"Move group up"}
              onclick={() => controller.moveGroup(group.id, 0, -1)}
            >
              <LayoutGlyph name="arrow-up" size={11} />
            </button>
            <button
              type="button"
              class="mini-btn"
              aria-label="Move group down"
              use:tip={"Move group down"}
              onclick={() => controller.moveGroup(group.id, 0, 1)}
            >
              <LayoutGlyph name="arrow-down" size={11} />
            </button>
            <button
              type="button"
              class="mini-btn"
              aria-label="Rename group"
              use:tip={"Rename group"}
              onclick={() => startGroupRename(group)}
            >
              <LayoutGlyph name="edit" size={11} />
            </button>
            <button
              type="button"
              class="mini-btn"
              aria-label="Ungroup {group.name}"
              use:tip={"Ungroup"}
              onclick={() => controller.ungroup(group.id)}
            >
              <LayoutGlyph name="ungroup" size={11} />
            </button>
          </div>
        {/if}
      </div>
    {/each}
  </div>
{/if}

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
  class="canvas"
  class:editing={controller.editing}
  class:interacting={Boolean(drag?.active || resize)}
  bind:this={canvasEl}
  style:height="{totalHeight}px"
  onpointermove={onCanvasPointerMove}
  onpointerup={finishPointerInteraction}
  onpointercancel={finishPointerInteraction}
  onlostpointercapture={finishPointerInteraction}
>
  {#if controller.editing && (drag?.active || resize)}
    <div
      class="grid-guide"
      aria-hidden="true"
      style:grid-template-columns="repeat({metrics.columns}, 1fr)"
      style:gap="{metrics.gap}px"
    >
      {#each Array(metrics.columns) as _, col (col)}
        <div class="guide-col"></div>
      {/each}
    </div>
  {/if}

  {#if activeGhostPlacement && activeGhostWidget}
    {@const ghostPx = frameToPixels(activeGhostPlacement.frame, metrics)}
    <div
      class="insertion-ghost"
      aria-hidden="true"
      style:left="{ghostPx.left}px"
      style:top="{ghostPx.top}px"
      style:width="{ghostPx.width}px"
      style:height="{ghostPx.height}px"
    >
      <span class="ghost-badge tabular">
        {#if resize}
          {activeGhostWidget.frame.w}×{activeGhostWidget.frame.h}
        {:else}
          col {activeGhostWidget.frame.x + 1} · row {activeGhostWidget.frame.y + 1}
        {/if}
      </span>
    </div>
  {/if}

  {#if responsive.placements.length === 0 && collapsedWidgetIds.size === 0}
    <div class="block empty-state">
      <BlockArt fill="neutral" />
      <p class="empty-title">This screen is empty</p>
      <p class="empty-sub">Add cards from the library or switch screens.</p>
      {#if onOpenLibrary}
        <button type="button" class="pill-button prominent" onclick={onOpenLibrary}>
          Add widget
        </button>
      {/if}
    </div>
  {/if}

  {#each responsive.placements as placement (placement.widgetId)}
    {@const widget = widgetById.get(placement.widgetId)}
    {#if widget}
      {@const px = frameToPixels(placement.frame, metrics)}
      {@const ctx = buildContext(widget, placement.frame)}
      {@const isDragged = Boolean(drag?.active && drag.widgetId === widget.id)}
      {@const isResized = Boolean(resize && resize.widgetId === widget.id)}
      {@const isSelected = controller.selectedWidgetIds.includes(widget.id)}
      {@const widgetGroup = groupByWidgetId.get(widget.id)}
      <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
      <div
        class="cell"
        class:selected={controller.editing && isSelected}
        class:locked={widget.locked}
        class:dragged={isDragged}
        class:resized={isResized}
        data-widget-id={widget.id}
        role={controller.editing ? "group" : ctx.clickAction.type !== "none" ? "button" : undefined}
        tabindex={controller.editing || ctx.clickAction.type !== "none" ? 0 : -1}
        aria-label={controller.editing
          ? `${widget.title ?? widget.id}, width ${widget.frame.w}, height ${widget.frame.h}. Arrows move, Shift+Arrows resize, Enter edits.`
          : widget.title ?? widget.id}
        style:left="{px.left}px"
        style:top="{px.top}px"
        style:width="{px.width}px"
        style:height="{px.height}px"
        onpointerdown={(e) => onWidgetPointerDown(e, widget, placement.frame)}
        onclick={() => {
          if (!controller.editing) triggerWidgetAction(widget);
        }}
        onkeydown={(e) => onWidgetKeyDown(e, widget)}
        use:holdToEdit={controller.editing ? null : () => controller.setEditing(true)}
      >
        <div class="cell-body" class:non-interactive={controller.editing}>
          {#if renderWidget}
            {@render renderWidget(ctx)}
          {:else}
            <DefaultWidgetContent {ctx} />
          {/if}
        </div>

        {#if controller.editing && !isDragged}
          {#if widgetGroup}
            <span class="group-tag" data-nodrag>{widgetGroup.name}</span>
          {/if}

          <div class="widget-chrome" data-nodrag>
            <button
              type="button"
              class="chrome-btn"
              class:active={isSelected}
              aria-label="Select {widget.title ?? widget.id} for grouping"
              aria-pressed={isSelected}
              use:tip={"Select (Shift+click for multiple)"}
              onclick={(e) => {
                e.stopPropagation();
                controller.selectWidget(widget.id, { toggleMulti: true });
              }}
            >
              <LayoutGlyph name="check" size={10} />
            </button>
            <button
              type="button"
              class="chrome-btn"
              aria-label="Edit {widget.title ?? widget.id}"
              use:tip={"Configure widget"}
              onclick={(e) => {
                e.stopPropagation();
                controller.selectWidget(widget.id);
                onOpenInspector?.(widget.id);
              }}
            >
              <LayoutGlyph name="sliders" size={10} />
            </button>
            <button
              type="button"
              class="chrome-btn"
              aria-label="Duplicate {widget.title ?? widget.id}"
              use:tip={"Duplicate"}
              onclick={(e) => {
                e.stopPropagation();
                controller.duplicateWidget(widget.id);
              }}
            >
              <LayoutGlyph name="copy" size={10} />
            </button>
            <button
              type="button"
              class="chrome-btn"
              aria-label="Hide {widget.title ?? widget.id}"
              use:tip={"Hide"}
              onclick={(e) => {
                e.stopPropagation();
                controller.hideWidget(widget.id);
              }}
            >
              <LayoutGlyph name="eye-off" size={10} />
            </button>
            <button
              type="button"
              class="chrome-btn danger"
              aria-label="Remove {widget.title ?? widget.id}"
              use:tip={"Remove"}
              onclick={(e) => {
                e.stopPropagation();
                controller.removeWidget(widget.id);
              }}
            >
              <LayoutGlyph name="trash" size={10} />
            </button>
          </div>

          {#if widget.locked}
            <span class="lock-badge" data-nodrag use:tip={"Locked widget"}>
              <LayoutGlyph name="lock" size={10} />
            </span>
          {:else}
            <button
              type="button"
              class="resize-edge resize-right"
              data-resize="horizontal"
              aria-label="Resize width of {widget.title ?? widget.id}"
              onpointerdown={(e) => onResizePointerDown(e, widget, "horizontal")}
            ></button>
            <button
              type="button"
              class="resize-edge resize-bottom"
              data-resize="vertical"
              aria-label="Resize height of {widget.title ?? widget.id}"
              onpointerdown={(e) => onResizePointerDown(e, widget, "vertical")}
            ></button>
            <button
              type="button"
              class="resize-corner"
              data-resize="both"
              aria-label="Resize width and height of {widget.title ?? widget.id}"
              use:tip={`Resize (${widget.frame.w}×${widget.frame.h})`}
              onpointerdown={(e) => onResizePointerDown(e, widget, "both")}
            >
              <span class="corner-mark" aria-hidden="true"></span>
            </button>
          {/if}
        {/if}
      </div>
    {/if}
  {/each}

  {#if drag?.active}
    {@const liftedWidget = widgetById.get(drag.widgetId)}
    {@const liftedPlacement = responsive.placements.find((p) => p.widgetId === drag?.widgetId)}
    {#if liftedWidget && liftedPlacement}
      {@const liftedCtx = buildContext(liftedWidget, liftedPlacement.frame)}
      <div
        class="lifted"
        aria-hidden="true"
        style:width="{drag.cardWidth}px"
        style:height="{drag.cardHeight}px"
        style:transform="translate({drag.liftedX}px, {drag.liftedY}px) scale(1.02)"
      >
        {#if renderWidget}
          {@render renderWidget(liftedCtx)}
        {:else}
          <DefaultWidgetContent ctx={liftedCtx} />
        {/if}
      </div>
    {/if}
  {/if}
</div>

<style>
  .groups-strip {
    display: flex;
    flex-wrap: wrap;
    gap: var(--gap);
    margin-bottom: var(--gap);
  }
  .group-chip {
    position: relative;
    isolation: isolate;
    display: flex;
    align-items: center;
    gap: 4px;
    padding: 3px 6px 3px 8px;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--text);
    box-shadow:
      0 2px 8px var(--shadow),
      inset 0 0 0 0.5px var(--hairline);
    max-width: 100%;
  }
  .group-chip.selected {
    box-shadow:
      0 0 0 1.5px var(--selection),
      0 2px 8px var(--shadow);
  }
  .group-toggle {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    min-height: 24px;
    font-size: 11px;
    font-weight: 700;
    min-width: 0;
  }
  .group-dot {
    width: 8px;
    height: 8px;
    border-radius: var(--pill);
    flex: none;
    box-shadow: inset 0 0 0 0.5px var(--hairline);
  }
  .group-name {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .group-input {
    width: 96px;
    padding: 1px 6px;
    border: 0;
    border-radius: var(--radius-small);
    background: var(--neutral);
    color: var(--text);
    font: inherit;
    font-size: 11px;
  }
  .group-count {
    font-size: 10px;
    color: var(--secondary);
    padding: 0 4px;
  }
  .group-actions {
    display: inline-flex;
    align-items: center;
    gap: 2px;
    margin-left: 2px;
  }
  .mini-btn {
    display: grid;
    place-items: center;
    width: 22px;
    height: 22px;
    border-radius: var(--pill);
    color: var(--secondary);
    transition: background 140ms ease-out, color 140ms ease-out;
  }
  .mini-btn:hover {
    background: var(--neutral);
    color: var(--text);
  }

  .canvas {
    position: relative;
    width: 100%;
    transition: height 180ms var(--ease-out);
  }
  .grid-guide {
    position: absolute;
    inset: 0;
    display: grid;
    pointer-events: none;
    z-index: 0;
  }
  .guide-col {
    border-radius: var(--radius-small);
    background: color-mix(in srgb, var(--text) 4%, transparent);
    border: 1px dashed color-mix(in srgb, var(--text) 10%, transparent);
  }
  .insertion-ghost {
    position: absolute;
    z-index: 1;
    border-radius: var(--radius);
    background: color-mix(in srgb, var(--text) 10%, transparent);
    border: 2px dashed var(--text);
    display: grid;
    place-items: center;
    pointer-events: none;
    transition:
      left 140ms var(--ease-out),
      top 140ms var(--ease-out),
      width 140ms var(--ease-out),
      height 140ms var(--ease-out);
  }
  .ghost-badge {
    padding: 3px 8px;
    border-radius: var(--pill);
    background: var(--switcher);
    color: var(--switcher-ink);
    font-size: 10.5px;
    font-weight: 700;
    box-shadow: 0 2px 8px var(--shadow);
  }

  .cell {
    position: absolute;
    z-index: 2;
    border-radius: var(--radius);
    outline: none;
    transition:
      left 180ms var(--ease-out),
      top 180ms var(--ease-out),
      width 180ms var(--ease-out),
      height 180ms var(--ease-out),
      opacity 140ms ease-out;
  }
  .editing .cell {
    cursor: grab;
    touch-action: none;
  }
  .editing .cell.locked {
    cursor: default;
  }
  .cell.selected {
    z-index: 4;
    box-shadow: 0 0 0 2px var(--selection);
  }
  .cell:focus-visible {
    z-index: 5;
    box-shadow: 0 0 0 2px var(--text);
  }
  .cell.dragged {
    opacity: 0;
    pointer-events: none;
  }
  .cell.resized {
    z-index: 4;
    opacity: 0.92;
  }
  .cell-body {
    width: 100%;
    height: 100%;
  }
  .cell-body.non-interactive {
    pointer-events: none;
  }

  .group-tag {
    position: absolute;
    left: 6px;
    bottom: 6px;
    z-index: 5;
    padding: 1px 6px;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--text);
    font-size: 9.5px;
    font-weight: 700;
    box-shadow:
      0 2px 6px var(--shadow),
      inset 0 0 0 0.5px var(--hairline);
    pointer-events: none;
  }

  .widget-chrome {
    position: absolute;
    top: 5px;
    right: 5px;
    z-index: 6;
    display: flex;
    align-items: center;
    gap: 2px;
    padding: 2px;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--text);
    box-shadow:
      0 2px 10px var(--shadow),
      inset 0 0 0 0.5px var(--hairline);
    opacity: 0;
    transform: translateY(-2px);
    transition:
      opacity 140ms ease-out,
      transform 140ms var(--ease-out);
  }
  .cell:hover .widget-chrome,
  .cell:focus-within .widget-chrome,
  .cell.selected .widget-chrome {
    opacity: 1;
    transform: translateY(0);
  }
  .chrome-btn {
    position: relative;
    display: grid;
    place-items: center;
    width: 22px;
    height: 22px;
    border-radius: var(--pill);
    color: var(--secondary);
    transition: background 120ms ease-out, color 120ms ease-out;
  }
  .chrome-btn::after {
    content: "";
    position: absolute;
    inset: -5px -2px;
  }
  .chrome-btn:hover {
    background: var(--neutral);
    color: var(--text);
  }
  .chrome-btn.active {
    background: var(--text);
    color: var(--base);
  }
  .chrome-btn.danger:hover {
    color: var(--danger);
  }

  .lock-badge {
    position: absolute;
    right: 6px;
    bottom: 6px;
    z-index: 6;
    display: grid;
    place-items: center;
    width: 20px;
    height: 20px;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--secondary);
    box-shadow: 0 2px 6px var(--shadow);
  }

  .resize-edge {
    position: absolute;
    z-index: 5;
    opacity: 0;
    transition: opacity 140ms ease-out;
  }
  .cell:hover .resize-edge,
  .cell.selected .resize-edge,
  .cell:focus-within .resize-edge {
    opacity: 1;
  }
  .resize-right {
    top: 24px;
    bottom: 20px;
    right: 0;
    width: 10px;
    cursor: ew-resize;
  }
  .resize-right::before {
    content: "";
    position: absolute;
    top: 25%;
    bottom: 25%;
    right: 2px;
    width: 3px;
    border-radius: var(--pill);
    background: var(--surface);
    box-shadow: 0 1px 4px var(--shadow);
  }
  .resize-bottom {
    left: 20px;
    right: 22px;
    bottom: 0;
    height: 10px;
    cursor: ns-resize;
  }
  .resize-bottom::before {
    content: "";
    position: absolute;
    left: 28%;
    right: 28%;
    bottom: 2px;
    height: 3px;
    border-radius: var(--pill);
    background: var(--surface);
    box-shadow: 0 1px 4px var(--shadow);
  }
  .resize-corner {
    position: absolute;
    right: 0;
    bottom: 0;
    z-index: 7;
    width: 22px;
    height: 22px;
    display: grid;
    place-items: center;
    cursor: nwse-resize;
    opacity: 0;
    transition: opacity 140ms ease-out, transform 120ms ease-out;
  }
  .resize-corner::after {
    content: "";
    position: absolute;
    inset: -6px 0 0 -6px;
  }
  .cell:hover .resize-corner,
  .cell.selected .resize-corner,
  .cell:focus-within .resize-corner {
    opacity: 1;
  }
  .corner-mark {
    width: 10px;
    height: 10px;
    border-right: 2.5px solid var(--text);
    border-bottom: 2.5px solid var(--text);
    border-bottom-right-radius: min(var(--radius-small), 3px);
    background: transparent;
    filter: drop-shadow(0 1px 2px var(--shadow));
  }

  .lifted {
    position: absolute;
    top: 0;
    left: 0;
    z-index: 10;
    pointer-events: none;
    cursor: grabbing;
    opacity: 0.88;
    border-radius: var(--radius);
    box-shadow: 0 12px 32px var(--shadow);
  }

  .empty-state {
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: 6px;
    min-height: 132px;
    background: var(--neutral);
    color: var(--text);
    text-align: center;
  }
  .empty-title {
    font-weight: 700;
    font-size: 13px;
  }
  .empty-sub {
    font-size: 11px;
    color: var(--secondary);
    margin-bottom: 4px;
  }

  @media (prefers-reduced-motion: reduce) {
    .canvas,
    .cell,
    .insertion-ghost,
    .widget-chrome {
      transition: none;
    }
  }
</style>
