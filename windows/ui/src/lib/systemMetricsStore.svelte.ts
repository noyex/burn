/**
 * Reactive Svelte 5 runes wrapper around `createSystemMetricsMonitor` so all visible system
 * widgets share one on-demand sampling loop and update seamlessly via `PanelExternalDataProvider`.
 */

import { isTauri, resetSystemMetrics, sampleSystem } from "./api";
import type { ExternalMetricReading, PanelExternalDataProvider } from "./panelHost/catalog";
import {
  EMPTY_SYSTEM_REQUEST,
  createSystemMetricsMonitor,
  emptySystemSnapshot,
  resolveSystemMetricReading,
  type SystemMetricsTransport,
  type SystemMonitorState,
  type SystemRequest,
} from "./systemMetrics";
import { createPreviewSystemTransport, parseSystemPreviewPreset } from "./systemMetricsPreview";

export interface ReactiveSystemMetrics {
  readonly state: SystemMonitorState;
  setRequest(request: SystemRequest): void;
  refreshNow(): void;
  stop(): void;
  resolveSystemMetric(targetId: string, scope?: string): ExternalMetricReading | null;
  asProvider(extra?: Omit<PanelExternalDataProvider, "resolveSystemMetric">): PanelExternalDataProvider;
}

function defaultTransport(): SystemMetricsTransport {
  if (!isTauri && typeof location !== "undefined") {
    const preset = parseSystemPreviewPreset(location.search);
    if (preset) {
      return createPreviewSystemTransport(preset);
    }
  }
  return {
    sample: (request) => sampleSystem(request),
    reset: () => resetSystemMetrics(),
  };
}

export function createReactiveSystemMetrics(
  transport: SystemMetricsTransport = defaultTransport(),
): ReactiveSystemMetrics {
  let state = $state<SystemMonitorState>({
    status: "idle",
    request: { ...EMPTY_SYSTEM_REQUEST },
    snapshot: emptySystemSnapshot(),
    cpuHistory: [],
    sampleCounts: { cpu: 0, memory: 0, disk: 0, network: 0, battery: 0, apps: 0 },
  });

  const monitor = createSystemMetricsMonitor({
    transport,
    onStateChange: (next) => {
      state = next;
    },
  });

  function resolveSystemMetric(targetId: string, scope?: string): ExternalMetricReading | null {
    // Reading reactive `state` registers Svelte dependency for every consumer.
    return resolveSystemMetricReading(state, targetId, scope);
  }

  return {
    get state() {
      return state;
    },
    setRequest: (req) => monitor.setRequest(req),
    refreshNow: () => monitor.refreshNow(),
    stop: () => monitor.stop(),
    resolveSystemMetric,
    asProvider(extra) {
      return {
        ...extra,
        resolveSystemMetric,
        onRefreshSource: async (widget) => {
          if (widget.source.domain === "system") {
            monitor.refreshNow();
          }
          await extra?.onRefreshSource?.(widget);
        },
      };
    },
  };
}
