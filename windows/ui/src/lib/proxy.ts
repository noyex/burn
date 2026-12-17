import { invoke } from "@tauri-apps/api/core";
import { isTauri } from "./api";
import type { ProviderId } from "./types";

export type ProxyProvider = Exclude<ProviderId, "cursor">;
export const proxyProviders: ProxyProvider[] = ["claude", "codex", "antigravity"];

export interface ProxyAccount {
  key: string;
  label: string;
  provider: ProxyProvider;
  status: string;
  disabled: boolean;
  requiresSignIn: boolean;
  priority: number | null;
  weight: number | null;
}

export interface ProxyView {
  endpoint: string | null;
  status: "connected" | "notRunning" | "starting" | "needsKey" | "keyRejected" | "locked" | "managementOff" | "error";
  version: string | null;
  message: string | null;
  accounts: ProxyAccount[];
  otherAccounts: number;
  managed: boolean;
}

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

const demoAccounts: ProxyAccount[] = [
  { key: "demo-codex", label: "Personal", provider: "codex", status: "Active", disabled: false, requiresSignIn: false, priority: 10, weight: 2 },
  { key: "demo-claude", label: "Studio", provider: "claude", status: "Sign-in required", disabled: false, requiresSignIn: true, priority: null, weight: null },
];

export function proxyRequest<K extends keyof Operations>(
  kind: K,
  args: Operations[K]["args"],
): Promise<Operations[K]["result"]> {
  if (isTauri) return invoke("cli_proxy", { request: { kind, ...args } });

  const demo = new URLSearchParams(location.search).get("proxy");
  const status = demo === "setup" || kind === "stop" ? "notRunning"
    : demo === "key" || kind === "forgetKey" ? "needsKey" : "connected";
  const view: ProxyView = {
    endpoint: status === "notRunning" ? null : "http://127.0.0.1:8317",
    status,
    version: status === "connected" ? "8.1.28" : null,
    message: null,
    accounts: status === "connected" ? demoAccounts : [],
    otherAccounts: 0,
    managed: false,
  };
  const routing: Routing = { strategy: "round-robin", affinity: true, ttl: "30m", etag: "demo" };
  const results: { [K in keyof Operations]: Operations[K]["result"] } = {
    refresh: view, storeKey: view, forgetKey: view, models: ["GPT-5.5", "GPT-5.5 Mini"],
    account: view, routing, changeRouting: routing, startLogin: "waiting", pollLogin: "done",
    cancelLogin: null, start: view, stop: view, restart: view,
  };
  return Promise.resolve(results[kind]);
}
