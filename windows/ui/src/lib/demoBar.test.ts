import { expect, it } from "vitest";
import { barOf, targetTitle, updateItem } from "./bar";
import { demoSnapshot, refreshDemoBar } from "./demo";

it("keeps demo taskbar readings current after account and bar edits", () => {
  const snap = demoSnapshot("bar");
  expect(snap.barPreview.team).toMatchObject({ percent: 22, stale: false });
  expect(snap.barPreview.side).toMatchObject({ percent: 86, stale: true, windowLabel: "Week" });
  expect(snap.barPreview.old).toBeUndefined();
  const team = snap.barPreview.team!;
  const group = snap.settings.accountSettings.groups[0];
  group.name = "Renamed team";
  group.accountIDs = [team.accountId];
  snap.settings.bar = updateItem(barOf(snap), "team", { window: "week" });
  const updated = refreshDemoBar(snap);
  expect(targetTitle("group:work", updated)).toBe("Most used in Renamed team");
  expect(updated.barPreview.work).toMatchObject({ accountId: team.accountId, percent: 47 });
  expect(updated.widget.find((entry) => entry.name === "Team")?.used).toBe(47);
  expect(demoSnapshot("bar").settings.accountSettings.groups[0].name).toBe("Work");
});
