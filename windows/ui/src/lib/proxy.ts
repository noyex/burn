import { invoke } from "@tauri-apps/api/core";
import { isTauri } from "./api";
import { demoProxyStatus, demoProxyView } from "./demo";
import type { ProxyProvider, ProxyView } from "./types";

export type { ProxyAccount, ProxyProvider, ProxyView } from "./types";
export const proxyProviders: ProxyProvider[] = ["claude", "codex", "antigravity"];

export const strategies = ["round-robin", "weighted-round-robin", "fill-first"] as const;
export type Strategy = (typeof strategies)[number];
export interface Routing {
  strategy: Strategy | null;
  affinity: boolean;
  ttl: string | null;
  etag: string | null;
}

export type AccountChange =
  | { kind: "enable" | "disable" | "delete" | "resetCooldown" | "releaseSessions" }
  | { kind: "priority"; priority?: number; weight?: number };

export type RoutingChange =
  | { kind: "strategy"; value: Strategy }
  | { kind: "affinity"; value: boolean }
  | { kind: "ttl"; value: string };

interface Operations {
  refresh: { args: { address?: string; config?: string }; result: ProxyView };
  storeKey: { args: { key: string }; result: ProxyView };
  forgetKey: { args: object; result: ProxyView };
  models: { args: { key: string }; result: string[] };
  account: { args: { key: string; change: AccountChange }; result: ProxyView };
  routing: { args: object; result: Routing };
  changeRouting: { args: { change: RoutingChange; etag: string | null }; result: Routing };
  startLogin: { args: { provider: ProxyProvider; key?: string }; result: "waiting" };
  pollLogin: { args: object; result: "waiting" | "done" };
  cancelLogin: { args: object; result: null };
  start: { args: { executable: string; config: string }; result: ProxyView };
  stop: { args: object; result: ProxyView };
  restart: { args: object; result: ProxyView };
}

let simulatedStatus: ProxyView["status"] | undefined;

export function proxyRequest<K extends keyof Operations>(
  kind: K,
  args: Operations[K]["args"],
): Promise<Operations[K]["result"]> {
  if (isTauri) return invoke("cli_proxy", { request: { kind, ...args } });

  simulatedStatus ??= demoProxyStatus(new URLSearchParams(location.search).get("proxy"));
  if (kind === "storeKey") simulatedStatus = "connected";
  if (kind === "forgetKey" || kind === "start") simulatedStatus = "needsKey";
  if (kind === "stop") simulatedStatus = "notRunning";
  if (kind === "restart") simulatedStatus = "connected";
  if (kind === "refresh" && (args as Operations["refresh"]["args"]).address?.trim() && simulatedStatus === "notRunning") {
    simulatedStatus = "needsKey";
  }
  const view = demoProxyView(simulatedStatus);
  const routing: Routing = { strategy: "round-robin", affinity: true, ttl: "30m", etag: "demo" };
  const results: { [K in keyof Operations]: Operations[K]["result"] } = {
    refresh: view, storeKey: view, forgetKey: view, models: ["GPT-5.5", "GPT-5.5 Mini"],
    account: view, routing, changeRouting: routing, startLogin: "waiting", pollLogin: "done",
    cancelLogin: null, start: view, stop: view, restart: view,
  };
  return Promise.resolve(results[kind]);
}
