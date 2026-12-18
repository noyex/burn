import { describe, expect, it } from "vitest";
import { createDefaultLayoutDocument } from "../layoutEngine";
import {
  KNOWN_SAFE_URLS,
  buildWidgetClickEvent,
  readDisplayOptions,
  resolveKnownUrl,
  sanitizeClickAction,
  sanitizeSurfaceToken,
  writeClickActionToOptions,
  writeDisplayOptions,
} from "./actions";

describe("safe click actions and widget options", () => {
  const doc = createDefaultLayoutDocument("windows");
  const screens = doc.profiles[0].screens;

  it("rejects arbitrary commands, scripts, and unvalidated URLs", () => {
    expect(
      sanitizeClickAction({
        clickActionType: "exec",
        clickActionTarget: "powershell -c calc.exe",
      }),
    ).toEqual({ type: "none" });

    expect(
      sanitizeClickAction({
        clickActionType: "openKnownUrl",
        clickActionTarget: "https://evil.example/payload",
      }),
    ).toEqual({ type: "none" });

    expect(
      sanitizeClickAction({
        clickActionType: "openKnownUrl",
        clickActionTarget: "javascript:alert(1)",
      }),
    ).toEqual({ type: "none" });

    expect(resolveKnownUrl("file:///C:/Windows/System32/cmd.exe")).toBeUndefined();
  });

  it("strips legacy or smuggled command keys when writing options", () => {
    const options: Record<string, string | number | boolean | string[]> = {
      command: "rm -rf /",
      shellCommand: "cmd /c dir",
      exec: "calc.exe",
      script: "alert(1)",
      customUrl: "https://untrusted.example",
    };

    writeClickActionToOptions(options, { type: "openKnownUrl", target: "claude-console" }, screens);

    expect(options.command).toBeUndefined();
    expect(options.shellCommand).toBeUndefined();
    expect(options.exec).toBeUndefined();
    expect(options.script).toBeUndefined();
    expect(options.customUrl).toBeUndefined();
    expect(options.clickActionType).toBe("openKnownUrl");
    expect(options.clickActionTarget).toBe("claude-console");
  });

  it("validates screen targets against available screens", () => {
    expect(
      sanitizeClickAction({ clickActionType: "openScreen", clickActionTarget: "screen-shelf" }, screens),
    ).toEqual({ type: "openScreen", target: "screen-shelf" });

    expect(
      sanitizeClickAction({ clickActionType: "openScreen", clickActionTarget: "screen-missing" }, screens),
    ).toEqual({ type: "none" });

    expect(
      sanitizeClickAction({ clickActionType: "openScreen", clickActionTarget: "screen; rm -rf /" }, screens),
    ).toEqual({ type: "none" });
  });

  it("builds click events with allowlisted HTTPS URLs only", () => {
    const widget = {
      ...screens[0].widgets[0],
      options: { clickActionType: "openKnownUrl", clickActionTarget: "cursor-billing" },
    };
    const event = buildWidgetClickEvent(widget, screens);
    expect(event).not.toBeNull();
    expect(event?.resolvedUrl).toBe(KNOWN_SAFE_URLS["cursor-billing"].url);
  });

  it("sanitizes display options and theme surface tokens", () => {
    const opts: Record<string, string | number | boolean | string[]> = {};
    writeDisplayOptions(opts, {
      icon: "flame",
      subtitle: "Primary quota",
      density: "compact",
      showProgress: false,
      showReset: true,
    });
    const parsed = readDisplayOptions(opts);
    expect(parsed.icon).toBe("flame");
    expect(parsed.subtitle).toBe("Primary quota");
    expect(parsed.density).toBe("compact");
    expect(parsed.showProgress).toBe(false);
    expect(parsed.showReset).toBe(true);

    expect(sanitizeSurfaceToken("coral")).toBe("coral");
    expect(sanitizeSurfaceToken("#ff0000", "neutral")).toBe("neutral");
    expect(sanitizeSurfaceToken("unknown", "surface")).toBe("surface");
  });
});
