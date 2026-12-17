import { describe, expect, it } from "vitest";
import {
  addItem,
  applyTarget,
  barOf,
  defaultBar,
  defaultWindowFor,
  entryColor,
  localId,
  moveItem,
  removeItem,
  setCustomized,
  status,
  stepDown,
  stepUp,
  targetOf,
  targetTitle,
  targets,
  windowsOf,
} from "./bar";
import { demoSnapshot } from "./demo";
import type { BarItem, Snapshot } from "./types";

const plain = () => demoSnapshot(null);
const custom = () => demoSnapshot("bar");
const item = (id: string, more: Partial<BarItem> = {}): BarItem => ({ id, window: "highest", startsGroup: false, ...more });
const ids = (items: BarItem[]) => items.map((i) => i.id);
const byId = (snap: Snapshot, id: string) => barOf(snap).items.find((i) => i.id === id)!;

describe("custom taskbar", () => {
  it("matches the Rust account ids", () => {
    // `Account::local_id(ProviderId::Codex)` in burn-core.
    expect(localId("codex")).toBe("codex/6c6f63616c2e636f646578/64656661756c74");
  });

  it("starts from what the widget shows now", () => {
    const snap = plain();
    snap.settings = { ...snap.settings, widgetHidden: ["cursor"], widgetWindows: { claude: "5h,week" } };
    const bar = setCustomized(snap, true);
    expect(bar.customized).toBe(true);
    expect(bar.items.map((i) => [i.account, i.window, i.look?.icon ?? true])).toEqual([
      [localId("claude"), "5h", true],
      // A further window sat next to the first without its logo.
      [localId("claude"), "week", false],
      [localId("codex"), "highest", true],
    ]);
    // Turning it off keeps the entries for next time; on again doesn't reseed.
    snap.settings = { ...snap.settings, bar: { ...bar, customized: false } };
    expect(setCustomized(snap, true).items).toEqual(bar.items);
  });

  it("never mutates its input", () => {
    const snap = custom();
    const bar = barOf(snap);
    const copy = structuredClone(bar);
    removeItem(bar, "team");
    moveItem(bar, "side", -1);
    addItem(bar, item("x"));
    setCustomized(snap, false);
    expect(bar).toEqual(copy);
  });

  it("moves, adds and removes entries, keeping groups", () => {
    const bar = barOf(custom());
    expect(ids(moveItem(bar, "side", -1).items).slice(0, 3)).toEqual(["claude", "side", "team"]);
    expect(moveItem(bar, "claude", -1)).toBe(bar);
    const [added, id] = addItem(bar, { window: "5h", provider: "codex" });
    expect(added.items.at(-1)).toMatchObject({ id, provider: "codex", window: "5h", startsGroup: false });
    // Team started the Codex group; it carries on from Side.
    const removed = removeItem(bar, "team");
    expect(removed.items.find((i) => i.id === "side")?.startsGroup).toBe(true);
    expect(removeItem(bar, "missing")).toBe(bar);
  });

  it("steps thresholds by five within 1–99", () => {
    expect([stepUp(20), stepUp(23), stepUp(95), stepUp(99)]).toEqual([25, 25, 99, 99]);
    expect([stepDown(20), stepDown(23), stepDown(5), stepDown(1)]).toEqual([15, 20, 1, 1]);
  });

  it("lists accounts, providers and groups to follow", () => {
    const snap = custom();
    const labels = targets(snap).map((t) => t.label);
    expect(labels).toContain("Codex · Side gig");
    expect(labels).toContain("Codex · Team");
    expect(labels).toContain("Most used Codex");
    expect(labels).toContain("Most used in Work");
    expect(targets(snap, "group:gone")[0]).toEqual({ id: "group:gone", label: "Removed group" });
    const followed = applyTarget(byId(snap, "team"), "group:work", snap);
    expect([followed.account, followed.provider, followed.group]).toEqual([null, null, "work"]);
    expect(targetOf(followed)).toBe("group:work");
    const named = applyTarget(followed, `account:${localId("cursor")}`, snap);
    expect([named.provider, targetOf(named)]).toEqual(["cursor", `account:${localId("cursor")}`]);
    expect(targetTitle("any", snap)).toBe("Most used");
  });

  it("offers every window the followed accounts report", () => {
    const snap = custom();
    expect(windowsOf(byId(snap, "side"), snap).map((w) => w.id)).toEqual(["week"]);
    // The local Codex account, then Old (no data), Side and Team, by id.
    expect(windowsOf(item("codex", { provider: "codex" }), snap).map((w) => w.id)).toEqual(["month", "week", "5h"]);
    // An account hidden from the bar is not followed.
    snap.settings.accountSettings.preferences[localId("claude")] = { showsInBar: false };
    expect(windowsOf(item("w", { group: "work" }), snap).map((w) => w.id)).toEqual(["5h", "week"]);
    expect(windowsOf(item("g", { group: "gone" }), snap)).toEqual([]);
  });

  it("starts an account on its own taskbar window", () => {
    const snap = custom();
    expect(defaultWindowFor(snap, localId("claude"))).toBe("5h");
    snap.settings.widgetWindows = { claude: "5h,week" };
    expect(defaultWindowFor(snap, localId("claude"))).toBe("5h");
    snap.settings.accountSettings.preferences[localId("claude")] = { barWindow: "week" };
    expect(defaultWindowFor(snap, localId("claude"))).toBe("week");
    const team = Object.values(snap.accounts).find((a) => a?.account.label === "Team")!.account.id;
    expect(defaultWindowFor(snap, team)).toBe("highest");
  });

  it("says what an entry shows or why not", () => {
    const snap = custom();
    expect(status(byId(snap, "side"), snap)).toBe("Week · 14% left · not updated");
    expect(status(byId(snap, "work"), snap)).toBe("Week · 19% left · Claude");
    expect(status(byId(snap, "cursor"), snap)).toBe("Month · 100% left · hidden until 20%");
    expect(status(byId(snap, "old"), snap)).toBe("No data yet");
    expect(status(item("x", { account: "codex/gone" }), snap)).toBe("Not signed in");
    expect(status(item("y", { group: "gone" }), snap)).toBe("Group was removed");
  });

  it("colors entries like the widget", () => {
    expect(entryColor(10, "coral")).toBe("var(--coral)");
    expect(entryColor(10, "system")).toBe("var(--text)");
    expect(entryColor(85, "coral")).toContain("--warn-on-light");
    expect(entryColor(100, "sky")).toContain("--full-on-dark");
  });

  it("defaults to the provider widget", () => {
    expect(barOf(plain())).toEqual(defaultBar());
    expect(plain().widget.map((e) => e.provider)).toEqual(["claude", "codex", "cursor"]);
  });
});
