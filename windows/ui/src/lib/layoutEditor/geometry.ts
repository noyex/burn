import {
  LAYOUT_GRID_COLUMNS,
  LAYOUT_VIEWPORT_COLUMNS,
  clampFrame,
  effectiveConstraints,
  resolveResponsiveLayout,
  type LayoutFrame,
  type LayoutPlacement,
  type LayoutRowUnit,
  type LayoutScreen,
  type LayoutViewportPreset,
  type LayoutWidget,
} from "../layoutEngine";
import type { PanelWidthPreset } from "./types";

export const MIN_PANEL_WIDTH = 260;
export const MAX_PANEL_WIDTH = 760;
export const DEFAULT_PANEL_WIDTH = 304;

export const PANEL_WIDTH_PRESETS: readonly PanelWidthPreset[] = [
  { id: "compact", label: "Compact", width: 304, columns: LAYOUT_VIEWPORT_COLUMNS.compact },
  { id: "regular", label: "Regular", width: 440, columns: LAYOUT_VIEWPORT_COLUMNS.regular },
  { id: "wide", label: "Wide", width: 644, columns: LAYOUT_VIEWPORT_COLUMNS.wide },
];

export function clampPanelWidth(width: number): number {
  if (!Number.isFinite(width)) return DEFAULT_PANEL_WIDTH;
  return Math.round(Math.min(Math.max(width, MIN_PANEL_WIDTH), MAX_PANEL_WIDTH));
}

/** Maps actual panel pixel width to Burn's canonical responsive viewport preset (4 / 6 / 12 cols). */
export function viewportPresetForWidth(width: number): LayoutViewportPreset {
  if (width >= 560) return "wide";
  if (width >= 380) return "regular";
  return "compact";
}

export function viewportColumnsForWidth(width: number): number {
  return LAYOUT_VIEWPORT_COLUMNS[viewportPresetForWidth(width)];
}

export function isNarrowViewport(width: number): boolean {
  return width < 380;
}

export function rowUnitPx(rowUnit: LayoutRowUnit, narrow: boolean): number {
  if (rowUnit === "compact") return narrow ? 46 : 52;
  return narrow ? 58 : 66;
}

export interface GridMetrics {
  columns: number;
  columnWidth: number;
  rowHeight: number;
  gap: number;
}

export function computeGridMetrics(containerWidth: number, columns: number, rowUnit: LayoutRowUnit, gap: number): GridMetrics {
  const safeCols = Math.max(1, columns);
  const safeGap = Math.max(0, gap);
  const safeWidth = Math.max(120, containerWidth);
  const columnWidth = (safeWidth - safeGap * (safeCols - 1)) / safeCols;
  const rowHeight = rowUnitPx(rowUnit, safeWidth < 380);
  return { columns: safeCols, columnWidth, rowHeight, gap: safeGap };
}

/** Converts a responsive placement rectangle into CSS pixel geometry. */
export function frameToPixels(frame: LayoutFrame, metrics: GridMetrics): { left: number; top: number; width: number; height: number } {
  const left = frame.x * (metrics.columnWidth + metrics.gap);
  const top = frame.y * (metrics.rowHeight + metrics.gap);
  const width = frame.w * metrics.columnWidth + Math.max(0, frame.w - 1) * metrics.gap;
  const height = frame.h * metrics.rowHeight + Math.max(0, frame.h - 1) * metrics.gap;
  return { left, top, width, height };
}

/** Computes exact pixel height needed for `totalRows` without internal scrollbars. */
export function canvasHeightPx(totalRows: number, metrics: GridMetrics, minRows = 2): number {
  const rows = Math.max(minRows, totalRows);
  return rows * metrics.rowHeight + Math.max(0, rows - 1) * metrics.gap;
}

/**
 * Projects a pointer top-left position (in canvas-relative pixels) onto canonical 12-column `(x, y)` coordinates.
 * Works smoothly across 4-col, 6-col, and 12-col viewports.
 */
export function pointerToCanonicalPosition(
  pointerLeftPx: number,
  pointerTopPx: number,
  widget: LayoutWidget,
  metrics: GridMetrics,
): { x: number; y: number } {
  const stepX = Math.max(1, metrics.columnWidth + metrics.gap);
  const stepY = Math.max(1, metrics.rowHeight + metrics.gap);

  const viewCol = Math.round(pointerLeftPx / stepX);
  const viewRow = Math.max(0, Math.round(pointerTopPx / stepY));

  const scale = LAYOUT_GRID_COLUMNS / metrics.columns;
  const rawCanonicalX = Math.round(viewCol * scale);
  const constraints = effectiveConstraints(widget, LAYOUT_GRID_COLUMNS);
  const clamped = clampFrame(
    { x: rawCanonicalX, y: viewRow, w: widget.frame.w, h: widget.frame.h },
    constraints,
    LAYOUT_GRID_COLUMNS,
  );
  return { x: clamped.x, y: clamped.y };
}

export type ResizeAxis = "horizontal" | "vertical" | "both";

/**
 * Projects a pointer delta from a resize handle onto canonical 12-column `(w, h)`,
 * clamped strictly to the widget's effective constraints and 12-column right bound.
 */
export function deltaToCanonicalSize(
  startFrame: LayoutFrame,
  deltaXPx: number,
  deltaYPx: number,
  axis: ResizeAxis,
  widget: LayoutWidget,
  metrics: GridMetrics,
): { w: number; h: number } {
  const stepX = Math.max(1, metrics.columnWidth + metrics.gap);
  const stepY = Math.max(1, metrics.rowHeight + metrics.gap);
  const scale = LAYOUT_GRID_COLUMNS / metrics.columns;

  const deltaViewCols = axis === "vertical" ? 0 : Math.round(deltaXPx / stepX);
  const deltaCanonicalCols = Math.round(deltaViewCols * scale);
  const deltaRows = axis === "horizontal" ? 0 : Math.round(deltaYPx / stepY);

  const constraints = effectiveConstraints(widget, LAYOUT_GRID_COLUMNS);
  const maxWidthFromX = LAYOUT_GRID_COLUMNS - startFrame.x;
  const maxW = Math.min(constraints.maxW ?? LAYOUT_GRID_COLUMNS, maxWidthFromX);
  const minW = Math.min(constraints.minW, maxW);

  const desiredW = Math.min(Math.max(startFrame.w + deltaCanonicalCols, minW), maxW);
  const minH = constraints.minH;
  const maxH = constraints.maxH;
  const rawH = Math.max(minH, startFrame.h + deltaRows);
  const desiredH = maxH !== undefined ? Math.min(rawH, maxH) : rawH;

  return { w: desiredW, h: desiredH };
}

/** Finds the placement of `widgetId` inside a responsive layout result. */
export function placementForWidget(
  screen: LayoutScreen,
  columns: number,
  widgetId: string,
): LayoutPlacement | undefined {
  const result = resolveResponsiveLayout(screen, columns);
  return result.placements.find((p) => p.widgetId === widgetId);
}
