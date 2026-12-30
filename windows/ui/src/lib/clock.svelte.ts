// A shared "now" that ticks only while the panel is visible, so hidden panels don't burn wakeups.

export const clock = $state({ now: Date.now() });

const inTauri = typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
let panelActive = !inTauri;
let timer: ReturnType<typeof setInterval> | undefined;

function syncClock() {
  const shouldRun = panelActive && (typeof document === "undefined" || !document.hidden);
  if (shouldRun && timer === undefined) {
    clock.now = Date.now();
    timer = setInterval(() => {
      clock.now = Date.now();
    }, 15_000);
  } else if (!shouldRun && timer !== undefined) {
    clearInterval(timer);
    timer = undefined;
  }
}

export function setClockActive(active: boolean) {
  panelActive = active;
  syncClock();
}

if (typeof document !== "undefined") {
  document.addEventListener("visibilitychange", syncClock);
}
syncClock();
