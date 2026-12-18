import { describe, expect, it } from "vitest";
import type { LayoutWidget } from "../layoutEngine";
import {
  DEFAULT_PANEL_WIDTH,
  MAX_PANEL_WIDTH,
  MIN_PANEL_WIDTH,
  canvasHeightPx,
  clampPanelWidth,
  computeGridMetrics,
  deltaToCanonicalSize,
  frameToPixels,
  isNarrowViewport,
  pointerToCanonicalPosition,
  viewportColumnsForWidth,
  viewportPresetForWidth,
} from "./geometry";

const sampleWidget: LayoutWidget = {
  id: "w-claude",
  kind: "providerCard",
  title: "Claude",
  source: { domain: "provider", targetId: "claude", scope: "5h" },
  frame: { x: 0, y: 0, w: 6, h: 2 },
  hidden: false,
  locked: false,
};

describe("layout editor geometry", () => {
  it("clamps panel widths and resolves responsive viewport columns", () => {
    expect(clampPanelWidth(100)).toBe(MIN_PANEL_WIDTH);
    expect(clampPanelWidth(1200)).toBe(MAX_PANEL_WIDTH);
    expect(clampPanelWidth(Number.NaN)).toBe(DEFAULT_PANEL_WIDTH);

    expect(viewportPresetForWidth(304)).toBe("compact");
    expect(viewportColumnsForWidth(304)).toBe(4);
    expect(isNarrowViewport(304)).toBe(true);

    expect(viewportPresetForWidth(440)).toBe("regular");
    expect(viewportColumnsForWidth(440)).toBe(6);
    expect(isNarrowViewport(440)).toBe(false);

    expect(viewportPresetForWidth(644)).toBe("wide");
    expect(viewportColumnsForWidth(644)).toBe(12);
  });

  it("maps frames to pixel geometry and dynamic canvas height", () => {
    const metrics = computeGridMetrics(644, 12, "standard", 6);
    const rect = frameToPixels({ x: 6, y: 1, w: 6, h: 2 }, metrics);
    expect(rect.left).toBeGreaterThan(300);
    expect(rect.width).toBeCloseTo((644 - 6) / 2, 1);
    expect(rect.height).toBe(metrics.rowHeight * 2 + 6);
    expect(canvasHeightPx(4, metrics)).toBe(metrics.rowHeight * 4 + 18);
  });

  it("projects pointer drag positions onto canonical 12-column coordinates in narrow and wide viewports", () => {
    const wideMetrics = computeGridMetrics(644, 12, "standard", 6);
    const stepWideX = wideMetrics.columnWidth + wideMetrics.gap;
    const stepWideY = wideMetrics.rowHeight + wideMetrics.gap;
    const posWide = pointerToCanonicalPosition(stepWideX * 6, stepWideY * 2, sampleWidget, wideMetrics);
    expect(posWide).toEqual({ x: 6, y: 2 });

    // Clamps right edge so w=6 never overflows 12 columns.
    const posClamped = pointerToCanonicalPosition(stepWideX * 11, -50, sampleWidget, wideMetrics);
    expect(posClamped).toEqual({ x: 6, y: 0 });

    // Compact 4-col viewport maps col 2 -> canonical x=6.
    const compactMetrics = computeGridMetrics(304, 4, "standard", 6);
    const stepCompactX = compactMetrics.columnWidth + compactMetrics.gap;
    const posCompact = pointerToCanonicalPosition(stepCompactX * 2, 0, sampleWidget, compactMetrics);
    expect(posCompact).toEqual({ x: 6, y: 0 });
  });

  it("computes dual-axis resize deltas clamped to widget constraints", () => {
    const metrics = computeGridMetrics(644, 12, "standard", 6);
    const stepX = metrics.columnWidth + metrics.gap;
    const stepY = metrics.rowHeight + metrics.gap;

    // Horizontal grow + vertical grow.
    const grown = deltaToCanonicalSize(
      sampleWidget.frame,
      stepX * 3,
      stepY * 2,
      "both",
      sampleWidget,
      metrics,
    );
    expect(grown).toEqual({ w: 9, h: 4 });

    // Horizontal shrink clamps at providerCard minW (3), vertical stays fixed on horizontal axis.
    const shrunkX = deltaToCanonicalSize(
      sampleWidget.frame,
      -stepX * 10,
      stepY * 4,
      "horizontal",
      sampleWidget,
      metrics,
    );
    expect(shrunkX).toEqual({ w: 3, h: 2 });

    // Vertical shrink clamps at minH (1), width stays fixed on vertical axis.
    const shrunkY = deltaToCanonicalSize(
      sampleWidget.frame,
      stepX * 5,
      -stepY * 5,
      "vertical",
      sampleWidget,
      metrics,
    );
    expect(shrunkY).toEqual({ w: 6, h: 1 });
  });
});
