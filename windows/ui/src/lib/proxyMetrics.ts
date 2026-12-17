/**
 * Pure formatter connecting cached CLIProxyAPI state (`Snapshot.proxy` / `ProxyView`) to
 * `PanelExternalDataProvider.resolveProxyStatus`. Never performs network requests or invents
 * placeholder metrics when no cached proxy state is present.
 */

import type { ExternalMetricReading } from "./panelHost/catalog";
import type { ProxyView } from "./types";

const KNOWN_PROXY_TARGETS = new Set(["local-router", "local"]);

function shortHost(endpoint: string | null): string | undefined {
  if (!endpoint) return undefined;
  return endpoint.replace(/^https?:\/\//i, "").replace(/\/+$/, "") || undefined;
}

/**
 * Resolves a cached CLIProxyAPI `ExternalMetricReading` for `PanelExternalDataProvider.resolveProxyStatus`.
 * Returns `null` for unknown targets or when no cached proxy view exists.
 */
export function resolveProxyStatusReading(
  view: ProxyView | null | undefined,
  targetId: string,
  scope?: string,
): ExternalMetricReading | null {
  if (!view || !KNOWN_PROXY_TARGETS.has(targetId)) return null;

  const host = shortHost(view.endpoint);

  if (view.status === "connected") {
    const accounts = view.accounts;
    const total = accounts.length;
    const active = accounts.filter(
      (a) => !a.disabled && !a.requiresSignIn && a.status === "Active",
    ).length;
    const cooling = accounts.filter(
      (a) => !a.disabled && !a.requiresSignIn && a.status === "Cooling down",
    ).length;
    const signIn = accounts.filter((a) => a.requiresSignIn).length;
    const disabled = accounts.filter((a) => a.disabled).length;
    const badge = view.version ? `v${view.version}` : "Connected";

    if (total === 0) {
      const otherLabel =
        view.otherAccounts > 0
          ? `${view.otherAccounts} other ${view.otherAccounts === 1 ? "provider" : "providers"}`
          : "No accounts connected";
      return {
        primaryValue: scope === "accounts" ? "0" : "Connected",
        primaryLabel: otherLabel,
        secondaryValue: host,
        badge,
        status: "normal",
        available: true,
      };
    }

    const parts: string[] = [`${active} active`];
    if (cooling > 0) parts.push(`${cooling} cooling down`);
    if (signIn > 0) parts.push(`${signIn} sign-in`);
    if (disabled > 0) parts.push(`${disabled} off`);
    if (view.otherAccounts > 0) parts.push(`+${view.otherAccounts} other`);

    return {
      primaryValue: scope === "status" ? "Connected" : `${active}/${total}`,
      primaryLabel: scope === "accounts" ? "Proxy accounts active" : parts.join(" · "),
      secondaryValue: host,
      badge,
      progress: Math.round((active / total) * 100),
      status: active === 0 ? "warn" : "normal",
      available: true,
    };
  }

  switch (view.status) {
    case "needsKey":
      return {
        primaryValue: "Key needed",
        primaryLabel: "Add management key in Settings",
        secondaryValue: host,
        badge: "Setup",
        status: "warn",
        available: true,
      };
    case "keyRejected":
      return {
        primaryValue: "Rejected",
        primaryLabel: "Management key rejected",
        secondaryValue: host,
        badge: "Auth",
        status: "full",
        available: true,
      };
    case "locked":
      return {
        primaryValue: "Locked",
        primaryLabel: "Management temporarily locked",
        secondaryValue: host,
        badge: "Locked",
        status: "full",
        available: true,
      };
    case "managementOff":
      return {
        primaryValue: "Off",
        primaryLabel: "Enable v8 management in config",
        secondaryValue: host,
        badge: "Config",
        status: "warn",
        available: true,
      };
    case "starting":
      return {
        primaryValue: "Starting",
        primaryLabel: "Starting CLIProxyAPI",
        secondaryValue: host,
        badge: "Starting",
        status: "normal",
        available: true,
      };
    case "notRunning":
      return {
        primaryValue: "Offline",
        primaryLabel: "CLIProxyAPI not running",
        secondaryValue: host,
        badge: "Offline",
        status: "normal",
        available: false,
      };
    case "error":
      return {
        primaryValue: "Error",
        primaryLabel: view.message ?? "Connection error",
        secondaryValue: host,
        badge: "Error",
        status: "full",
        available: false,
      };
  }
}
