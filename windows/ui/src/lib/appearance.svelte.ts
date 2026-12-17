// Follows the Windows app mode (light / dark) or a user Day / Night override.

import type { AppearanceMode } from "./types";

const query = typeof window !== "undefined" ? window.matchMedia("(prefers-color-scheme: dark)") : null;

function initialMode(): AppearanceMode {
  if (typeof location === "undefined") return "system";
  const param = new URLSearchParams(location.search).get("appearance");
  if (param === "light" || param === "dark" || param === "system") return param;
  return "system";
}

let systemDark = $state(query?.matches ?? false);
let mode = $state<AppearanceMode>(initialMode());
const listeners = new Set<() => void>();

function applyDataset() {
  if (typeof document === "undefined") return;
  const el = document.documentElement;
  if (mode === "system") {
    delete el.dataset.appearance;
  } else {
    el.dataset.appearance = mode;
  }
}

function notify() {
  for (const fn of listeners) fn();
}

applyDataset();

query?.addEventListener("change", (e) => {
  systemDark = e.matches;
  if (mode === "system") notify();
});

export const appearance = {
  get mode(): AppearanceMode {
    return mode;
  },
  get systemDark(): boolean {
    return systemDark;
  },
  get dark(): boolean {
    return mode === "system" ? systemDark : mode === "dark";
  },
};

export function setAppearanceMode(next: AppearanceMode) {
  if (mode === next) return;
  mode = next;
  applyDataset();
  notify();
}

export function onAppearanceChange(fn: () => void): () => void {
  listeners.add(fn);
  return () => listeners.delete(fn);
}
