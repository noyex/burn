/**
 * Sanitized synthetic system readings for non-Tauri browser QA and PR screenshots ONLY.
 * Never invoked inside the Tauri desktop app (`isTauri === true` always uses native Win32 IPC).
 */

import type { SystemMetricsTransport, SystemRequest, SystemSnapshot } from "./systemMetrics";

export type SystemPreviewPreset = "laptop" | "desktop" | "low-disk" | "unavailable";

const GB = 1_000_000_000;
const GiB = 1024 ** 3;

export function parseSystemPreviewPreset(search: string): SystemPreviewPreset | null {
  const params = new URLSearchParams(search);
  const raw = params.get("systemDemo")?.trim().toLowerCase();
  if (!raw) return null;
  if (raw === "1" || raw === "true" || raw === "laptop") return "laptop";
  if (raw === "desktop") return "desktop";
  if (raw === "low-disk") return "low-disk";
  if (raw === "unavailable") return "unavailable";
  return null;
}

/** Creates a deterministic synthetic transport for browser preview QA (sanitized app names only). */
export function createPreviewSystemTransport(preset: SystemPreviewPreset): SystemMetricsTransport {
  let step = 0;
  const cpuSeries = [24, 31, 28, 36, 42, 34, 29, 38];

  return {
    async sample(request: SystemRequest): Promise<SystemSnapshot | null> {
      if (preset === "unavailable") return null;
      const idx = step++;
      const cpuVal = cpuSeries[idx % cpuSeries.length];
      const lowDisk = preset === "low-disk";
      return {
        cpu: request.cpu ? cpuVal : null,
        memory: request.memory
          ? {
              used: Math.round((lowDisk ? 28.4 : 18.6) * GiB),
              total: 32 * GiB,
            }
          : null,
        disk: request.disk
          ? {
              total: 512 * GB,
              free: Math.round((lowDisk ? 6.4 : 182) * GB),
            }
          : null,
        network: request.network
          ? {
              down: (3.8 + (idx % 3) * 0.7) * 1_000_000,
              up: (420 + (idx % 3) * 65) * 1_000,
            }
          : null,
        battery:
          request.battery && preset !== "desktop"
            ? {
                percent: lowDisk ? 18 : 84,
                charging: false,
                pluggedIn: false,
                minutes: lowDisk ? 42 : 255,
                health: 94,
                cycles: 112,
              }
            : null,
        apps:
          request.apps > 0
            ? [
                { id: "browser.exe", name: "Browser", memory: Math.round(4.6 * GiB), cpu: 6.2 },
                { id: "code.exe", name: "Code", memory: Math.round(3.1 * GiB), cpu: 11.4 },
                { id: "terminal.exe", name: "Terminal", memory: Math.round(1.4 * GiB), cpu: 2.1 },
                { id: "docker.exe", name: "Docker", memory: Math.round(1.1 * GiB), cpu: 1.5 },
                { id: "notes.exe", name: "Notes", memory: Math.round(0.6 * GiB), cpu: 0.4 },
              ].slice(0, request.apps)
            : [],
      };
    },
    reset() {
      step = 0;
    },
  };
}
