import { afterEach, describe, expect, it, vi } from "vitest";
import { bytes, memory, minutes, rate } from "./format";
import { demoSnapshot } from "./demo";
import { createInitialPanelDocument } from "./panelHost";
import {
  EMPTY_SYSTEM_REQUEST,
  computeSystemRequest,
  createSystemMetricsMonitor,
  isEmptySystemRequest,
  resolveSystemMetricReading,
  type SystemMetricsTransport,
  type SystemRequest,
  type SystemSnapshot,
} from "./systemMetrics";

const GB = 1_000_000_000;
const GiB = 1024 ** 3;

describe("systemMetrics formatting, request planning, shared sampling, and honest states", () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it("formats bytes, binary memory, rates, and minutes matching Swift Format.swift", () => {
    expect(bytes(182 * GB)).toBe("182 GB");
    expect(bytes(8.4 * GB)).toBe("8.4 GB");
    expect(bytes(1_000 * GB)).toBe("1 TB");
    expect(memory(16 * GiB)).toBe("16 GB");
    expect(rate(0)).toBe("0 KB/s");
    expect(rate(500)).toBe("0 KB/s");
    expect(rate(4_200_000)).toBe("4.2 MB/s");
    expect(minutes(45)).toBe("45m");
    expect(minutes(240)).toBe("4h");
    expect(minutes(250)).toBe("4h 10m");
  });

  it("plans minimal requests only from active visible non-hidden non-collapsed system widgets", () => {
    const snap = demoSnapshot(null);
    const doc = createInitialPanelDocument(snap);
    const screens = doc.profiles[0].screens;
    const dashboard = screens.find((s) => s.id === "screen-dashboard")!;
    const usage = screens.find((s) => s.id === "screen-usage")!;
    const system = screens.find((s) => s.id === "screen-system")!;
    const shelf = screens.find((s) => s.id === "screen-shelf")!;

    // Panel closed -> zero sampling regardless of screen.
    expect(isEmptySystemRequest(computeSystemRequest(system, false))).toBe(true);
    expect(isEmptySystemRequest(computeSystemRequest(dashboard, false))).toBe(true);

    // Usage & Shelf screens have no system widgets -> zero sampling.
    expect(computeSystemRequest(usage, true)).toEqual(EMPTY_SYSTEM_REQUEST);
    expect(computeSystemRequest(shelf, true)).toEqual(EMPTY_SYSTEM_REQUEST);

    // Dashboard has only System Overview (cpu,memory,disk) -> no network, battery, or process scan.
    expect(computeSystemRequest(dashboard, true)).toEqual({
      cpu: true,
      memory: true,
      disk: true,
      network: false,
      battery: false,
      apps: 0,
    });

    // System screen enables all 6 live metrics (apps = 4).
    expect(computeSystemRequest(system, true)).toEqual({
      cpu: true,
      memory: true,
      disk: true,
      network: true,
      battery: true,
      apps: 4,
    });

    // Hidden widgets and collapsed groups do not trigger sampling.
    const modified = structuredClone(system);
    modified.widgets.find((w) => w.id === "w-system-apps")!.hidden = true;
    modified.groups.push({
      id: "grp-power",
      name: "Power & Net",
      widgetIds: ["w-system-battery", "w-system-network"],
      collapsed: true,
    });
    expect(computeSystemRequest(modified, true)).toEqual({
      cpu: true,
      memory: true,
      disk: true,
      network: false,
      battery: false,
      apps: 0,
    });
  });

  it("shares one on-demand sampling loop, runs a quick initial pair, and stops cleanly on panel close", async () => {
    vi.useFakeTimers();
    let clock = 100_000;
    const calls: SystemRequest[] = [];
    let resets = 0;

    const responses: (SystemSnapshot | null)[] = [
      // First sample: CPU & network priming (null), instant metrics ready.
      {
        cpu: null,
        memory: { used: 16 * GiB, total: 32 * GiB },
        disk: { total: 512 * GB, free: 180 * GB },
        network: null,
        battery: null,
        apps: [],
      },
      // Second sample (after 600ms quick delay): CPU ready.
      {
        cpu: 31.6,
        memory: { used: 16.5 * GiB, total: 32 * GiB },
        disk: { total: 512 * GB, free: 180 * GB },
        network: null,
        battery: null,
        apps: [],
      },
      // Third sample (after 2000ms steady interval): CPU updated.
      {
        cpu: 44.2,
        memory: { used: 17 * GiB, total: 32 * GiB },
        disk: { total: 512 * GB, free: 179 * GB },
        network: null,
        battery: null,
        apps: [],
      },
    ];

    const transport: SystemMetricsTransport = {
      async sample(req) {
        calls.push(req);
        return responses.shift() ?? responses[responses.length - 1] ?? null;
      },
      reset() {
        resets += 1;
      },
    };

    const monitor = createSystemMetricsMonitor({
      transport,
      now: () => clock,
      firstDelayMs: 600,
      intervalMs: 2000,
    });

    const dashReq: SystemRequest = { cpu: true, memory: true, disk: true, network: false, battery: false, apps: 0 };
    monitor.setRequest(dashReq);
    await vi.advanceTimersByTimeAsync(0);

    expect(calls).toHaveLength(1);
    expect(monitor.getState().snapshot.cpu).toBeNull();
    // During priming (sample 1), CPU reports measuring rather than fabricated 0%.
    const primingCpu = resolveSystemMetricReading(monitor.getState(), "cpu");
    expect(primingCpu?.available).toBe(false);
    expect(primingCpu?.primaryValue).toBe("…");

    // Quick follow-up at 600ms completes CPU rate.
    clock += 600;
    await vi.advanceTimersByTimeAsync(600);
    expect(calls).toHaveLength(2);
    expect(monitor.getState().snapshot.cpu).toBeCloseTo(31.6);
    expect(monitor.getState().cpuHistory).toEqual([31.6]);

    // Steady cadence waits 2000ms (not firing early at 1000ms).
    clock += 1000;
    await vi.advanceTimersByTimeAsync(1000);
    expect(calls).toHaveLength(2);

    clock += 1000;
    await vi.advanceTimersByTimeAsync(1000);
    expect(calls).toHaveLength(3);
    expect(monitor.getState().cpuHistory).toEqual([31.6, 44.2]);

    // Panel closes -> stops timer, calls reset, no further samples fire.
    monitor.stop();
    expect(resets).toBe(1);
    expect(monitor.getState().status).toBe("idle");

    clock += 30_000;
    await vi.advanceTimersByTimeAsync(30_000);
    expect(calls).toHaveLength(3);

    // Reopening after >10s pause clears stale sparkline history.
    monitor.setRequest(dashReq);
    expect(monitor.getState().cpuHistory).toEqual([]);
    monitor.stop();
  });

  it("renders honest unavailable states for desktop without battery and failed backend", async () => {
    vi.useFakeTimers();
    const desktopTransport: SystemMetricsTransport = {
      async sample(req) {
        return {
          cpu: req.cpu ? 22 : null,
          memory: req.memory ? { used: 12 * GiB, total: 32 * GiB } : null,
          disk: req.disk ? { total: 500 * GB, free: 5 * GB } : null,
          network: req.network ? { down: 2_500_000, up: 400_000 } : null,
          battery: null,
          apps: req.apps > 0 ? [{ id: "code.exe", name: "Code", memory: 2 * GiB, cpu: 8.4 }] : [],
        };
      },
    };

    const monitor = createSystemMetricsMonitor({ transport: desktopTransport });
    monitor.setRequest({ cpu: true, memory: true, disk: true, network: true, battery: true, apps: 4 });
    await vi.advanceTimersByTimeAsync(0);

    const state = monitor.getState();
    const battery = resolveSystemMetricReading(state, "battery")!;
    expect(battery.available).toBe(false);
    expect(battery.primaryValue).toBe("--");
    expect(battery.primaryLabel).toBe("No battery detected");

    const disk = resolveSystemMetricReading(state, "disk", "free")!;
    expect(disk.available).toBe(true);
    expect(disk.status).toBe("warn"); // 5 GB < 10 GB low threshold
    expect(disk.badge).toBe("Low");

    const net = resolveSystemMetricReading(state, "network")!;
    expect(net.available).toBe(true);
    expect(net.rows?.map((r) => r.value)).toEqual(["2.5 MB/s", "400 KB/s"]);

    const apps = resolveSystemMetricReading(state, "apps", "4")!;
    expect(apps.available).toBe(true);
    expect(apps.rows?.[0]).toEqual({ id: "code.exe", label: "Code", value: "2 GB", meta: "8%" });

    const overview = resolveSystemMetricReading(state, "overview", "cpu,memory,disk")!;
    expect(overview.available).toBe(true);
    expect(overview.columns?.map((c) => c.id)).toEqual(["cpu", "memory", "disk"]);

    monitor.stop();

    // Unavailable transport (e.g. non-Windows or IPC error) yields null -> honest Not connected.
    const unavailableMonitor = createSystemMetricsMonitor({
      transport: { async sample() { return null; } },
    });
    unavailableMonitor.setRequest({ cpu: true, memory: false, disk: false, network: false, battery: false, apps: 0 });
    await vi.advanceTimersByTimeAsync(0);
    expect(unavailableMonitor.getState().status).toBe("unavailable");
    expect(resolveSystemMetricReading(unavailableMonitor.getState(), "cpu")).toBeNull();
    unavailableMonitor.stop();
  });
});
