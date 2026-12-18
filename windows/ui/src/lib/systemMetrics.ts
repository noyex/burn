/**
 * Typed Windows system metrics client, active-widget request planner, shared on-demand sampler,
 * and `ExternalMetricReading` formatter for `PanelExternalDataProvider.resolveSystemMetric`.
 *
 * Design guarantees:
 * - Zero background sampling: only samples while the panel is visible and at least one visible
 *   non-collapsed system widget is on the active screen.
 * - Single shared sampler loop serving all visible system widgets.
 * - Honest unavailable / measuring states: never fabricates live production numbers.
 */

import { bytes, bytesParts, memory, memoryParts, minutes, rate } from "./format";
import type { LayoutScreen } from "./layoutEngine";
import type { ExternalMetricColumn, ExternalMetricReading, ExternalMetricRow } from "./panelHost/catalog";

export interface SystemRequest {
  cpu: boolean;
  memory: boolean;
  disk: boolean;
  network: boolean;
  battery: boolean;
  /** Number of busiest apps to list; 0 skips the process scan completely. */
  apps: number;
}

export interface SystemMemory {
  used: number;
  total: number;
}

export interface SystemDisk {
  total: number;
  free: number;
}

export interface SystemNetwork {
  down: number;
  up: number;
}

export interface SystemBattery {
  percent: number;
  charging: boolean;
  pluggedIn: boolean;
  minutes: number | null;
  health: number | null;
  cycles: number | null;
}

export interface SystemApp {
  id: string;
  name: string;
  memory: number;
  cpu: number | null;
}

export interface SystemSnapshot {
  cpu: number | null;
  memory: SystemMemory | null;
  disk: SystemDisk | null;
  network: SystemNetwork | null;
  battery: SystemBattery | null;
  apps: SystemApp[];
}

export type SystemMetricKey = "cpu" | "memory" | "disk" | "network" | "battery" | "apps";

export type SystemMonitorStatus = "idle" | "sampling" | "ready" | "unavailable";

export interface SystemMonitorState {
  status: SystemMonitorStatus;
  request: SystemRequest;
  snapshot: SystemSnapshot;
  cpuHistory: readonly number[];
  sampleCounts: Readonly<Record<SystemMetricKey, number>>;
}

export const SYSTEM_DEFAULT_APP_COUNT = 4;
export const SYSTEM_MAX_APPS = 20;
export const SYSTEM_HISTORY_LENGTH = 30;
export const SYSTEM_FIRST_DELAY_MS = 600;
export const SYSTEM_INTERVAL_MS = 2000;
export const SYSTEM_HISTORY_GAP_MS = 10_000;

/** Matches `SystemMonitor.swift` disk warning thresholds. */
export const DISK_LOW_BYTES = 10_000_000_000;
export const DISK_FULL_BYTES = 3_000_000_000;

export const EMPTY_SYSTEM_REQUEST: SystemRequest = Object.freeze({
  cpu: false,
  memory: false,
  disk: false,
  network: false,
  battery: false,
  apps: 0,
});

export function emptySystemSnapshot(): SystemSnapshot {
  return { cpu: null, memory: null, disk: null, network: null, battery: null, apps: [] };
}

export function isEmptySystemRequest(req: SystemRequest): boolean {
  return !req.cpu && !req.memory && !req.disk && !req.network && !req.battery && req.apps <= 0;
}

export function systemRequestsEqual(a: SystemRequest, b: SystemRequest): boolean {
  return (
    a.cpu === b.cpu &&
    a.memory === b.memory &&
    a.disk === b.disk &&
    a.network === b.network &&
    a.battery === b.battery &&
    a.apps === b.apps
  );
}

export function parseAppsScope(scope?: string): number {
  if (!scope) return SYSTEM_DEFAULT_APP_COUNT;
  const match = scope.match(/\d+/);
  if (!match) return SYSTEM_DEFAULT_APP_COUNT;
  const parsed = Number.parseInt(match[0], 10);
  if (!Number.isFinite(parsed) || parsed <= 0) return SYSTEM_DEFAULT_APP_COUNT;
  return Math.min(SYSTEM_MAX_APPS, Math.max(1, parsed));
}

export function parseOverviewParts(scope?: string): readonly ("cpu" | "memory" | "disk" | "network" | "battery")[] {
  const raw = (scope?.trim() || "cpu,memory,disk")
    .split(",")
    .map((part) => part.trim().toLowerCase())
    .filter(Boolean);
  const out: ("cpu" | "memory" | "disk" | "network" | "battery")[] = [];
  for (const token of raw) {
    if (
      (token === "cpu" || token === "memory" || token === "disk" || token === "network" || token === "battery") &&
      !out.includes(token)
    ) {
      out.push(token);
    }
  }
  return out.length > 0 ? out : ["cpu", "memory", "disk"];
}

/**
 * Computes the minimal `SystemRequest` required by currently visible, non-hidden,
 * non-collapsed `system` widgets on the active screen while the panel is open.
 */
export function computeSystemRequest(
  activeScreen: LayoutScreen | null | undefined,
  visible: boolean,
): SystemRequest {
  if (!visible || !activeScreen || activeScreen.kind !== "grid") {
    return { ...EMPTY_SYSTEM_REQUEST };
  }

  const collapsedWidgetIds = new Set<string>();
  for (const group of activeScreen.groups) {
    if (group.collapsed) {
      for (const id of group.widgetIds) collapsedWidgetIds.add(id);
    }
  }

  const req: SystemRequest = { ...EMPTY_SYSTEM_REQUEST };
  for (const widget of activeScreen.widgets) {
    if (widget.hidden || collapsedWidgetIds.has(widget.id)) continue;
    if (widget.source.domain !== "system") continue;

    switch (widget.source.targetId) {
      case "cpu":
        req.cpu = true;
        break;
      case "memory":
        req.memory = true;
        break;
      case "disk":
        req.disk = true;
        break;
      case "network":
        req.network = true;
        break;
      case "battery":
        req.battery = true;
        break;
      case "apps":
        req.apps = Math.max(req.apps, parseAppsScope(widget.source.scope));
        break;
      case "overview":
        for (const part of parseOverviewParts(widget.source.scope)) {
          req[part] = true;
        }
        break;
    }
  }

  return req;
}

export interface SystemMetricsTransport {
  sample(request: SystemRequest): Promise<SystemSnapshot | null>;
  reset?(): void | Promise<void>;
}

export interface SystemMetricsMonitorOptions {
  transport: SystemMetricsTransport;
  onStateChange?: (state: SystemMonitorState) => void;
  firstDelayMs?: number;
  intervalMs?: number;
  historyGapMs?: number;
  historyLength?: number;
  now?: () => number;
  setTimer?: (fn: () => void, ms: number) => ReturnType<typeof setTimeout>;
  clearTimer?: (handle: ReturnType<typeof setTimeout>) => void;
}

export interface SystemMetricsMonitor {
  getState(): SystemMonitorState;
  setRequest(request: SystemRequest): void;
  refreshNow(): void;
  stop(): void;
}

function emptyCounts(): Record<SystemMetricKey, number> {
  return { cpu: 0, memory: 0, disk: 0, network: 0, battery: 0, apps: 0 };
}

function hasNewlyEnabledRateMetric(prev: SystemRequest, next: SystemRequest): boolean {
  return (!prev.cpu && next.cpu) || (!prev.network && next.network) || (prev.apps === 0 && next.apps > 0);
}

/**
 * Shared on-demand system metrics sampler.
 * Runs a quick initial pair (`firstDelayMs`, 600ms) so rate metrics (CPU, network, app CPU)
 * appear promptly like macOS `SystemMonitor.swift`, then samples every `intervalMs` (2000ms),
 * and halts immediately when `setRequest` becomes empty or `stop()` is called.
 */
export function createSystemMetricsMonitor(options: SystemMetricsMonitorOptions): SystemMetricsMonitor {
  const firstDelayMs = options.firstDelayMs ?? SYSTEM_FIRST_DELAY_MS;
  const intervalMs = options.intervalMs ?? SYSTEM_INTERVAL_MS;
  const historyGapMs = options.historyGapMs ?? SYSTEM_HISTORY_GAP_MS;
  const historyLength = options.historyLength ?? SYSTEM_HISTORY_LENGTH;
  const now = options.now ?? (() => Date.now());
  const setTimer = options.setTimer ?? ((fn, ms) => setTimeout(fn, ms));
  const clearTimer = options.clearTimer ?? ((h) => clearTimeout(h));

  let status: SystemMonitorStatus = "idle";
  let request: SystemRequest = { ...EMPTY_SYSTEM_REQUEST };
  let snapshot: SystemSnapshot = emptySystemSnapshot();
  let cpuHistory: number[] = [];
  let sampleCounts: Record<SystemMetricKey, number> = emptyCounts();
  let lastSampleAt: number | null = null;
  let timer: ReturnType<typeof setTimeout> | null = null;
  let generation = 0;
  let inFlight = false;
  let pendingQuickPair = false;

  function emit() {
    options.onStateChange?.(getState());
  }

  function getState(): SystemMonitorState {
    return {
      status,
      request: { ...request },
      snapshot: { ...snapshot, apps: [...snapshot.apps] },
      cpuHistory: [...cpuHistory],
      sampleCounts: { ...sampleCounts },
    };
  }

  function clearScheduled() {
    if (timer !== null) {
      clearTimer(timer);
      timer = null;
    }
  }

  function pruneDisabledMetrics(nextReq: SystemRequest) {
    if (!nextReq.cpu) {
      snapshot.cpu = null;
      sampleCounts.cpu = 0;
    }
    if (!nextReq.memory) {
      snapshot.memory = null;
      sampleCounts.memory = 0;
    }
    if (!nextReq.disk) {
      snapshot.disk = null;
      sampleCounts.disk = 0;
    }
    if (!nextReq.network) {
      snapshot.network = null;
      sampleCounts.network = 0;
    }
    if (!nextReq.battery) {
      snapshot.battery = null;
      sampleCounts.battery = 0;
    }
    if (nextReq.apps <= 0) {
      snapshot.apps = [];
      sampleCounts.apps = 0;
    }
  }

  function scheduleNext(gen: number, delayMs: number) {
    clearScheduled();
    if (gen !== generation || isEmptySystemRequest(request)) return;
    timer = setTimer(() => {
      timer = null;
      void runSample(gen);
    }, delayMs);
  }

  async function runSample(gen: number) {
    if (gen !== generation || isEmptySystemRequest(request)) return;
    if (inFlight) return;

    const req = { ...request };
    inFlight = true;
    const useQuickFollowUp = pendingQuickPair;
    pendingQuickPair = false;

    try {
      const next = await options.transport.sample(req);
      if (gen !== generation || isEmptySystemRequest(request)) return;

      if (next === null) {
        status = "unavailable";
        snapshot = emptySystemSnapshot();
        cpuHistory = [];
        sampleCounts = emptyCounts();
        emit();
        return;
      }

      const merged: SystemSnapshot = {
        cpu: req.cpu ? (next.cpu ?? (sampleCounts.cpu >= 2 ? snapshot.cpu : null)) : null,
        memory: req.memory ? (next.memory ?? null) : null,
        disk: req.disk ? (next.disk ?? null) : null,
        network: req.network ? (next.network ?? (sampleCounts.network >= 2 ? snapshot.network : null)) : null,
        battery: req.battery ? (next.battery ?? null) : null,
        apps: req.apps > 0 ? (next.apps.length > 0 ? next.apps : []) : [],
      };

      if (req.cpu) sampleCounts.cpu += 1;
      if (req.memory) sampleCounts.memory += 1;
      if (req.disk) sampleCounts.disk += 1;
      if (req.network) sampleCounts.network += 1;
      if (req.battery) sampleCounts.battery += 1;
      if (req.apps > 0) sampleCounts.apps += 1;

      snapshot = merged;
      lastSampleAt = now();
      if (req.cpu && next.cpu != null && Number.isFinite(next.cpu)) {
        cpuHistory = [...cpuHistory, Math.min(100, Math.max(0, next.cpu))].slice(-historyLength);
      }

      status = "ready";
      emit();
      scheduleNext(gen, useQuickFollowUp ? firstDelayMs : intervalMs);
    } catch {
      if (gen !== generation || isEmptySystemRequest(request)) return;
      status = "unavailable";
      snapshot = emptySystemSnapshot();
      cpuHistory = [];
      sampleCounts = emptyCounts();
      emit();
    } finally {
      if (gen === generation) {
        inFlight = false;
      }
    }
  }

  function stop() {
    const wasActive = !isEmptySystemRequest(request) || timer !== null || status !== "idle";
    generation += 1;
    clearScheduled();
    inFlight = false;
    pendingQuickPair = false;
    request = { ...EMPTY_SYSTEM_REQUEST };
    sampleCounts = emptyCounts();
    status = "idle";
    if (wasActive) {
      try {
        void options.transport.reset?.();
      } catch {
        // Ignore reset errors on shutdown.
      }
      emit();
    }
  }

  function setRequest(nextReq: SystemRequest) {
    const normalized: SystemRequest = {
      cpu: Boolean(nextReq.cpu),
      memory: Boolean(nextReq.memory),
      disk: Boolean(nextReq.disk),
      network: Boolean(nextReq.network),
      battery: Boolean(nextReq.battery),
      apps: nextReq.apps > 0 ? Math.min(SYSTEM_MAX_APPS, Math.floor(nextReq.apps)) : 0,
    };

    if (isEmptySystemRequest(normalized)) {
      stop();
      return;
    }

    if (systemRequestsEqual(request, normalized) && status !== "idle") {
      return;
    }

    const wasIdle = isEmptySystemRequest(request) || status === "idle";
    const needsQuickPair = wasIdle || hasNewlyEnabledRateMetric(request, normalized);

    if (wasIdle && (lastSampleAt === null || now() - lastSampleAt > historyGapMs)) {
      cpuHistory = [];
    }

    pruneDisabledMetrics(normalized);
    request = normalized;
    if (status === "idle" || status === "unavailable") {
      status = "sampling";
    }
    pendingQuickPair = needsQuickPair;
    generation += 1;
    clearScheduled();
    inFlight = false;
    const gen = generation;
    emit();
    void runSample(gen);
  }

  function refreshNow() {
    if (isEmptySystemRequest(request)) return;
    generation += 1;
    clearScheduled();
    inFlight = false;
    const gen = generation;
    void runSample(gen);
  }

  return { getState, setRequest, refreshNow, stop };
}

function diskStatus(free: number): "normal" | "warn" | "full" {
  if (free < DISK_FULL_BYTES) return "full";
  if (free < DISK_LOW_BYTES) return "warn";
  return "normal";
}

function memoryStatus(used: number, total: number): "normal" | "warn" | "full" {
  const ratio = total > 0 ? used / total : 0;
  if (ratio >= 0.92) return "full";
  if (ratio >= 0.82) return "warn";
  return "normal";
}

function memoryPressureCaption(status: "normal" | "warn" | "full"): string {
  switch (status) {
    case "full":
      return "Out of memory";
    case "warn":
      return "Getting tight";
    default:
      return "Running smoothly";
  }
}

function cpuStatus(percent: number): "normal" | "warn" | "full" {
  if (percent >= 92) return "full";
  if (percent >= 75) return "warn";
  return "normal";
}

function batteryStatus(b: SystemBattery): "normal" | "warn" | "full" {
  if (b.pluggedIn || b.charging) return "normal";
  if (b.percent <= 10) return "full";
  if (b.percent <= 20) return "warn";
  return "normal";
}

function batteryCaption(b: SystemBattery): string {
  if (b.charging) return "Charging";
  if (b.pluggedIn) return "Plugged in";
  return b.minutes != null ? `${minutes(b.minutes)} left` : "On battery";
}

function batteryTooltip(b: SystemBattery): string | undefined {
  const parts: string[] = [];
  if (b.health != null) parts.push(`Health ${b.health}%`);
  if (b.cycles != null) parts.push(`${b.cycles} cycles`);
  return parts.length > 0 ? parts.join(" · ") : undefined;
}

/**
 * Resolves a live `ExternalMetricReading` for `PanelExternalDataProvider.resolveSystemMetric`.
 * Returns honest measuring/unavailable descriptors when data is absent or unsupported.
 */
export function resolveSystemMetricReading(
  state: SystemMonitorState,
  targetId: string,
  scope?: string,
): ExternalMetricReading | null {
  const { status, snapshot, cpuHistory, sampleCounts } = state;

  if (status === "unavailable") {
    return null;
  }

  switch (targetId) {
    case "cpu": {
      if (snapshot.cpu != null) {
        const rounded = Math.round(snapshot.cpu);
        return {
          primaryValue: `${rounded}%`,
          primaryLabel: "CPU busy",
          progress: rounded,
          sparkline: cpuHistory.length > 0 ? cpuHistory : [rounded],
          status: cpuStatus(rounded),
          available: true,
        };
      }
      if (sampleCounts.cpu < 2 && status !== "idle") {
        return {
          primaryValue: "…",
          primaryLabel: "Measuring CPU…",
          available: false,
          status: "normal",
        };
      }
      return {
        primaryValue: "--",
        primaryLabel: "CPU unavailable",
        available: false,
        status: "normal",
      };
    }

    case "memory": {
      if (snapshot.memory) {
        const { used, total } = snapshot.memory;
        const [usedNum] = memoryParts(used);
        const [totalNum, totalUnit] = memoryParts(total);
        const pct = Math.round(Math.min(100, Math.max(0, (used / Math.max(total, 1)) * 100)));
        const level = memoryStatus(used, total);
        return {
          primaryValue: usedNum,
          primaryUnit: `/ ${totalNum} ${totalUnit}`,
          primaryLabel: memoryPressureCaption(level),
          secondaryValue: `${pct}% used`,
          badge: level === "full" ? "Full" : level === "warn" ? "Low" : undefined,
          progress: pct,
          status: level,
          available: true,
        };
      }
      if (sampleCounts.memory === 0 && status === "sampling") {
        return { primaryValue: "…", primaryLabel: "Reading memory…", available: false, status: "normal" };
      }
      return { primaryValue: "--", primaryLabel: "Memory unavailable", available: false, status: "normal" };
    }

    case "disk": {
      if (snapshot.disk) {
        const { total, free } = snapshot.disk;
        const used = Math.max(total - free, 0);
        const pct = Math.round(Math.min(100, Math.max(0, (used / Math.max(total, 1)) * 100)));
        const level = diskStatus(free);
        const [freeNum, freeUnit] = bytesParts(free);
        const [usedNum, usedUnit] = bytesParts(used);
        if (scope === "used") {
          return {
            primaryValue: `${pct}%`,
            primaryLabel: `${usedNum} ${usedUnit} of ${bytes(total)} used`,
            secondaryValue: `${freeNum} ${freeUnit} free`,
            badge: level === "full" ? "Full" : level === "warn" ? "Low" : undefined,
            progress: pct,
            status: level,
            available: true,
          };
        }
        return {
          primaryValue: freeNum,
          primaryUnit: `${freeUnit} free`,
          primaryLabel: `${bytes(used)} of ${bytes(total)} used`,
          secondaryValue: `${pct}% used`,
          badge: level === "full" ? "Full" : level === "warn" ? "Low" : undefined,
          progress: pct,
          status: level,
          available: true,
        };
      }
      if (sampleCounts.disk === 0 && status === "sampling") {
        return { primaryValue: "…", primaryLabel: "Reading disk…", available: false, status: "normal" };
      }
      return { primaryValue: "--", primaryLabel: "Disk unavailable", available: false, status: "normal" };
    }

    case "network": {
      if (snapshot.network) {
        const downText = rate(snapshot.network.down);
        const upText = rate(snapshot.network.up);
        const rows: ExternalMetricRow[] = [
          { id: "down", label: "Down", value: downText, tone: "primary" },
          { id: "up", label: "Up", value: upText, tone: "secondary" },
        ];
        return {
          primaryValue: downText,
          primaryLabel: "Download",
          secondaryValue: `Up ${upText}`,
          rows,
          status: "normal",
          available: true,
        };
      }
      if (sampleCounts.network < 2 && status !== "idle") {
        return { primaryValue: "…", primaryLabel: "Measuring network…", available: false, status: "normal" };
      }
      return { primaryValue: "--", primaryLabel: "No active network", available: false, status: "normal" };
    }

    case "battery": {
      if (snapshot.battery) {
        const b = snapshot.battery;
        const level = batteryStatus(b);
        return {
          primaryValue: `${b.percent}%`,
          primaryLabel: batteryCaption(b),
          badge: b.charging ? "Charging" : b.pluggedIn ? "AC" : level === "full" ? "Critical" : level === "warn" ? "Low" : undefined,
          progress: b.percent,
          tooltip: batteryTooltip(b),
          status: level,
          available: true,
        };
      }
      if (sampleCounts.battery >= 1) {
        return {
          primaryValue: "--",
          primaryLabel: "No battery detected",
          secondaryValue: "Desktop power",
          available: false,
          status: "normal",
        };
      }
      if (status === "sampling") {
        return { primaryValue: "…", primaryLabel: "Checking battery…", available: false, status: "normal" };
      }
      return { primaryValue: "--", primaryLabel: "Battery unavailable", available: false, status: "normal" };
    }

    case "apps": {
      const limit = parseAppsScope(scope);
      if (snapshot.apps.length > 0) {
        const shown = snapshot.apps.slice(0, limit);
        const rows: ExternalMetricRow[] = shown.map((app) => ({
          id: app.id,
          label: app.name,
          value: memory(app.memory),
          meta: app.cpu != null ? `${Math.round(app.cpu)}%` : "…",
        }));
        return {
          primaryValue: shown[0].name,
          primaryLabel: "Using most memory",
          secondaryValue: memory(shown[0].memory),
          rows,
          status: "normal",
          available: true,
        };
      }
      if (sampleCounts.apps === 0 && status === "sampling") {
        return { primaryValue: "…", primaryLabel: "Reading apps…", available: false, status: "normal" };
      }
      return { primaryValue: "--", primaryLabel: "Process list unavailable", available: false, status: "normal" };
    }

    case "overview": {
      const parts = parseOverviewParts(scope);
      const columns: ExternalMetricColumn[] = [];
      let anyAvailable = false;
      let worstStatus: "normal" | "warn" | "full" = "normal";

      const elevate = (s: "normal" | "warn" | "full") => {
        if (s === "full" || (s === "warn" && worstStatus === "normal")) worstStatus = s;
      };

      for (const part of parts) {
        if (part === "cpu") {
          if (snapshot.cpu != null) {
            const pct = Math.round(snapshot.cpu);
            const s = cpuStatus(pct);
            elevate(s);
            anyAvailable = true;
            columns.push({ id: "cpu", label: "CPU", value: `${pct}%`, progress: pct, status: s, available: true });
          } else {
            columns.push({
              id: "cpu",
              label: "CPU",
              value: sampleCounts.cpu < 2 && status !== "idle" ? "…" : "--",
              available: false,
            });
          }
        } else if (part === "memory") {
          if (snapshot.memory) {
            const [usedNum] = memoryParts(snapshot.memory.used);
            const [totalNum, totalUnit] = memoryParts(snapshot.memory.total);
            const pct = Math.round((snapshot.memory.used / Math.max(snapshot.memory.total, 1)) * 100);
            const s = memoryStatus(snapshot.memory.used, snapshot.memory.total);
            elevate(s);
            anyAvailable = true;
            columns.push({
              id: "memory",
              label: "Memory",
              value: usedNum,
              unit: `/ ${totalNum} ${totalUnit}`,
              progress: pct,
              status: s,
              available: true,
            });
          } else {
            columns.push({
              id: "memory",
              label: "Memory",
              value: sampleCounts.memory === 0 && status === "sampling" ? "…" : "--",
              available: false,
            });
          }
        } else if (part === "disk") {
          if (snapshot.disk) {
            const [freeNum, freeUnit] = bytesParts(snapshot.disk.free);
            const used = Math.max(snapshot.disk.total - snapshot.disk.free, 0);
            const pct = Math.round((used / Math.max(snapshot.disk.total, 1)) * 100);
            const s = diskStatus(snapshot.disk.free);
            elevate(s);
            anyAvailable = true;
            columns.push({
              id: "disk",
              label: "Disk free",
              value: freeNum,
              unit: freeUnit,
              progress: pct,
              status: s,
              available: true,
            });
          } else {
            columns.push({
              id: "disk",
              label: "Disk free",
              value: sampleCounts.disk === 0 && status === "sampling" ? "…" : "--",
              available: false,
            });
          }
        } else if (part === "network") {
          if (snapshot.network) {
            anyAvailable = true;
            columns.push({ id: "network", label: "Net down", value: rate(snapshot.network.down), available: true });
          } else {
            columns.push({
              id: "network",
              label: "Net down",
              value: sampleCounts.network < 2 && status !== "idle" ? "…" : "--",
              available: false,
            });
          }
        } else if (part === "battery") {
          if (snapshot.battery) {
            const s = batteryStatus(snapshot.battery);
            elevate(s);
            anyAvailable = true;
            columns.push({
              id: "battery",
              label: "Battery",
              value: `${snapshot.battery.percent}%`,
              progress: snapshot.battery.percent,
              status: s,
              available: true,
            });
          } else {
            columns.push({ id: "battery", label: "Battery", value: "--", available: false });
          }
        }
      }

      const summaryParts = columns
        .filter((c) => c.available)
        .map((c) => `${c.label} ${c.value}${c.unit ? ` ${c.unit}` : ""}`);

      return {
        primaryValue: columns[0]?.value ?? "--",
        primaryLabel: anyAvailable ? summaryParts.join(" · ") : status === "sampling" ? "Sampling system…" : "System telemetry unavailable",
        columns,
        status: worstStatus,
        available: anyAvailable || status === "sampling",
      };
    }

    default:
      return null;
  }
}
