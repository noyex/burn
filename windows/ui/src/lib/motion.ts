// Page and card motion helpers shared by the panel. Respects theme motion settings and Reduce Motion.

import { fade } from "svelte/transition";
import { cubicOut } from "svelte/easing";
import { theme } from "./theme.svelte";

const PRESET_MULT = {
  none: 0,
  subtle: 1.35,
  standard: 1,
  snappy: 0.65,
} as const;

export const reducedMotion = () => {
  const systemReduced = typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches;
  const m = theme.motion;
  if (m.respectReduceMotion && systemReduced) return true;
  return m.preset === "none" || m.durationScale <= 0;
};

/** Effective duration in ms after applying theme motion preset, duration-scale and Reduce Motion. */
export function motionDuration(baseMs: number): number {
  if (reducedMotion()) return 0;
  const m = theme.motion;
  return Math.round(baseMs * PRESET_MULT[m.preset] * Math.max(0, Math.min(2, m.durationScale)));
}

/** The new page settles in (Mac `tabTransition` insertion). */
export function pageIn(node: HTMLElement) {
  const duration = motionDuration(220);
  const reduced = duration === 0;
  return {
    duration,
    easing: cubicOut,
    css: (t: number) => `opacity: ${t}; transform: ${reduced ? "none" : `scale(${0.98 + 0.02 * t})`}; transform-origin: top center`,
  };
}

/** The old page fades out quickly and drops out of the layout, so the window only sizes to the new one. */
export function pageOut(node: HTMLElement) {
  node.style.position = "absolute";
  node.style.top = "0";
  node.style.left = "0";
  node.style.right = "0";
  node.style.pointerEvents = "none";
  return fade(node, { duration: motionDuration(120) });
}

/** The panel preview slides in from under the theme page. */
export function previewIn(node: HTMLElement) {
  const duration = motionDuration(220);
  const reduced = duration === 0;
  return {
    duration,
    easing: cubicOut,
    css: (t: number) => `opacity: ${t}; transform: ${reduced ? "none" : `translateX(${(t - 1) * 12}px)`}`,
  };
}
