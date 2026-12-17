<!-- The custom taskbar widget (MenuBarSettingsView.swift): which accounts, in what order and groups,
     and how each entry looks. Edits only the saved config; the widget redraws from cached limits. -->
<script lang="ts">
  import {
    TONES,
    addItem,
    applyTarget,
    barOf,
    defaultWindowFor,
    entryColor,
    isLowOnly,
    lookOf,
    moveItem,
    removeItem,
    resetBar,
    setCustomized,
    status,
    stepDown,
    stepUp,
    targetOf,
    targetTitle,
    targets,
    thresholdOf,
    toneTitle,
    updateItem,
    windowsOf,
  } from "../bar";
  import { remaining } from "../format";
  import { HIGHEST } from "../layout";
  import { tip } from "../tip.svelte";
  import type { BarConfig, BarGauge, BarItem, BarLook, Snapshot } from "../types";
  import Glyph from "./Glyph.svelte";
  import Icons from "./Icons.svelte";
  import RoundButton from "./RoundButton.svelte";
  import Segmented from "./Segmented.svelte";
  import Select from "./Select.svelte";
  import ToggleRow from "./ToggleRow.svelte";

  let { snap, commitBar, onBack }: { snap: Snapshot; commitBar: (next: BarConfig) => void; onBack: () => void } = $props();

  const bar = $derived(barOf(snap));
  let expanded = $state<string | null>(null);
  const GAUGES: BarGauge[] = ["none", "bar", "ring"];
  const SHOW = [
    { id: "default", label: "Like the rest" },
    { id: "always", label: "Always" },
    { id: "low", label: "Only when low" },
  ];

  function add(target: string) {
    if (!target) return;
    const base = applyTarget({ id: "", window: HIGHEST, startsGroup: false }, target, snap);
    if (base.account) base.window = defaultWindowFor(snap, base.account);
    const [next, id] = addItem(bar, { ...base, id: undefined });
    commitBar(next);
    expanded = id;
  }

  const providerOf = (item: BarItem) => item.provider ?? (item.account ? snap.accounts[item.account]?.account.provider : null) ?? null;
  const showValue = (item: BarItem) => (item.lowOnly == null ? "default" : item.lowOnly ? "low" : "always");
  const set = (item: BarItem, change: Partial<BarItem>) => commitBar(updateItem(bar, item.id, change));
</script>

{#snippet lookRows(look: BarLook, change: (next: BarLook) => void)}
  <div class="item"><ToggleRow label="Icon" checked={look.icon} onChange={(on) => change({ ...look, icon: on })} /></div>
  <div class="item"><ToggleRow label="Account name" checked={look.name} onChange={(on) => change({ ...look, name: on })} /></div>
  <div class="item"><ToggleRow label="Percent left" checked={look.percent} onChange={(on) => change({ ...look, percent: on })} /></div>
  <div class="item row">
    <span class="label">Gauge</span>
    <Segmented tone="neutral" options={GAUGES} selected={look.gauge} label={(g) => g[0].toUpperCase() + g.slice(1)} ariaLabel="Gauge" onSelect={(g) => change({ ...look, gauge: g })} />
  </div>
  <div class="item row">
    <span class="label">Color</span>
    <div class="swatches" role="radiogroup" aria-label="Color">
      {#each TONES as t (t)}
        <button class="swatch" class:on={look.tone === t} role="radio" aria-checked={look.tone === t} aria-label={toneTitle(t)} use:tip={toneTitle(t)} onclick={() => change({ ...look, tone: t })}>
          <span class="dot" style:background={t === "system" ? "var(--text)" : `var(--${t})`}></span>
        </button>
      {/each}
    </div>
  </div>
{/snippet}

{#snippet threshold(value: number, change: (v: number) => void)}
  <div class="item row">
    <span class="label">Show at</span>
    <span class="secondary tabular">{value}% left</span>
    <span class="stepper">
      <button aria-label="Lower" onclick={() => change(stepDown(value))}>−</button>
      <button aria-label="Higher" onclick={() => change(stepUp(value))}>+</button>
    </span>
  </div>
{/snippet}

<div class="header">
  <RoundButton icon="chevron-left" label="Back" onclick={onBack} />
  <h1>Taskbar</h1>
</div>

<div class="preview" aria-label="Taskbar preview">
  {#if snap.widget.length === 0}
    <span class="secondary small">{bar.customized ? "Nothing to show right now" : "No limits yet"}</span>
  {:else}
    <div class="strip">
      {#each snap.widget as e, i (i)}
        {#if e.divider}<span class="divider"></span>{/if}
        <span class="entry" class:sub={e.sub} class:stale={e.stale} style:color={entryColor(e.used, e.tone)}>
          {#if e.logo}<Glyph provider={e.provider} size={14} />{/if}
          {#if e.name}<span class="name">{e.name}</span>{/if}
          {#if e.gauge === "bar"}
            <span class="gauge-bar"><span style:width="{Math.max(remaining(e.used), remaining(e.used) > 0 ? 18 : 0)}%"></span></span>
          {:else if e.gauge === "ring"}
            <svg class="ring" width="14" height="14" viewBox="0 0 14 14" aria-hidden="true">
              <circle cx="7" cy="7" r="6" class="track" />
              {#if remaining(e.used) > 0}
                <circle cx="7" cy="7" r="6" pathLength="100" stroke-dasharray="{Math.min(remaining(e.used), 99.9)} 100" transform="rotate(-90 7 7)" />
              {/if}
            </svg>
          {/if}
          {#if e.percent}<span class="tabular">{e.sub ? "/ " : ""}{remaining(e.used)}%</span>{/if}
        </span>
      {/each}
    </div>
  {/if}
</div>

<div class="group">
  <div class="item"><ToggleRow label="Custom layout" checked={bar.customized} onChange={(on) => commitBar(setCustomized(snap, on))} /></div>
</div>

{#if bar.customized}
  <h2>Entries</h2>
  <div class="group">
    {#each bar.items as item, i (item.id)}
      {@const p = providerOf(item)}
      {@const open = expanded === item.id}
      <div class="item">
        <button class="row link" aria-expanded={open} onclick={() => (expanded = open ? null : item.id)}>
          {#if p}<Glyph provider={p} size={13} />{:else}<span class="any" aria-hidden="true"><Icons name="usage" size={13} /></span>{/if}
          <span class="label two">
            <span class="title">{targetTitle(targetOf(item), snap)}</span>
            <span class="secondary small ellipsis">{status(item, snap)}</span>
          </span>
          {#if item.startsGroup}<span class="secondary small">New group</span>{/if}
          <span class="secondary chev" class:open><Icons name="chevron-right" size={10} /></span>
        </button>
        {#if open}
          {@const win = windowsOf(item, snap)}
          <div class="editor">
            <div class="item row">
              <span class="label">Shows</span>
              <Select label="Shows" value={targetOf(item)} options={targets(snap, targetOf(item))} onChange={(t) => commitBar(updateItem(bar, item.id, applyTarget(item, t, snap)))} />
            </div>
            {#if win.length > 1}
              <div class="item row">
                <span class="label">Limit</span>
                <Select
                  label="Limit"
                  value={win.some((w) => w.id === item.window) ? item.window : HIGHEST}
                  options={[{ id: HIGHEST, label: "Highest" }, ...win.map((w) => ({ id: w.id, label: w.label }))]}
                  onChange={(id) => set(item, { window: id })}
                />
              </div>
            {/if}
            <div class="item row">
              <label class="label" for="nick-{item.id}">Short name</label>
              <input
                id="nick-{item.id}"
                class="nick"
                maxlength="12"
                placeholder="Account name"
                value={item.nickname ?? ""}
                onchange={(e) => set(item, { nickname: e.currentTarget.value.trim() || null })}
              />
            </div>
            <div class="item"><ToggleRow label="Own style" checked={item.look != null} onChange={(on) => set(item, { look: on ? { ...bar.look } : null })} /></div>
            {#if item.look}
              {@render lookRows(lookOf(bar, item), (look) => set(item, { look }))}
            {/if}
            <div class="item row">
              <span class="label">Show</span>
              <Select
                label="Show"
                value={showValue(item)}
                options={SHOW.map((o) => (o.id === "default" ? { ...o, label: bar.lowOnly ? "Like the rest (when low)" : "Like the rest (always)" } : o))}
                onChange={(id) => set(item, { lowOnly: id === "default" ? null : id === "low" })}
              />
            </div>
            {#if isLowOnly(bar, item)}
              {@render threshold(thresholdOf(bar, item), (v) => set(item, { lowThreshold: v }))}
            {/if}
            <div class="item"><ToggleRow label="Divider before" checked={item.startsGroup} onChange={(on) => set(item, { startsGroup: on })} /></div>
            <div class="item row">
              <span class="order">
                <button class="pill" disabled={i === 0} onclick={() => commitBar(moveItem(bar, item.id, -1))}>Move up</button>
                <button class="pill" disabled={i === bar.items.length - 1} onclick={() => commitBar(moveItem(bar, item.id, 1))}>Move down</button>
              </span>
              <span class="grow"></span>
              <button
                class="pill danger"
                onclick={() => {
                  expanded = null;
                  commitBar(removeItem(bar, item.id));
                }}>Remove</button
              >
            </div>
          </div>
        {/if}
      </div>
    {/each}
    <div class="item row">
      <span class="label add"><Icons name="plus" size={11} /> Add entry</span>
      <!-- Recreated after each add, so the dropdown goes back to "Choose…". -->
      {#key bar.items.length}
        <Select label="Add entry" value="" options={[{ id: "", label: "Choose…" }, ...targets(snap)]} onChange={add} />
      {/key}
    </div>
  </div>

  <h2>Style</h2>
  <div class="group">
    {@render lookRows(bar.look, (look) => commitBar({ ...bar, look }))}
  </div>

  <h2>Order and alerts</h2>
  <div class="group">
    <div class="item" use:tip={"Within each group, the entry closest to its limit comes first"}>
      <ToggleRow label="Most used first" checked={bar.sortsByUsage} onChange={(on) => commitBar({ ...bar, sortsByUsage: on })} />
    </div>
    <div class="item"><ToggleRow label="Only when low" checked={bar.lowOnly} onChange={(on) => commitBar({ ...bar, lowOnly: on })} /></div>
    {#if bar.lowOnly}
      {@render threshold(bar.lowThreshold, (v) => commitBar({ ...bar, lowThreshold: v }))}
    {/if}
  </div>

  <button
    class="reset secondary"
    onclick={() => {
      expanded = null;
      commitBar(resetBar());
    }}>Reset to one entry per provider</button
  >
{:else}
  <p class="note">Shows each signed-in provider. Turn on to choose accounts, their order and style.</p>
{/if}

<style>
  .header {
    display: flex;
    align-items: center;
    gap: 10px;
    padding-bottom: 4px;
  }
  h1 {
    font-size: 14px;
    font-weight: 700;
  }
  h2 {
    margin-top: 6px;
    padding-left: 4px;
    font-size: 10px;
    font-weight: 700;
    letter-spacing: 0.04em;
    text-transform: uppercase;
    color: var(--secondary);
  }
  .group {
    padding: 0 12px;
    border-radius: var(--radius);
    background: var(--neutral);
  }
  .item + .item,
  .editor {
    border-top: 0.5px solid color-mix(in srgb, var(--text) 10%, transparent);
  }
  .editor {
    padding-left: 21px;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    min-height: 40px;
  }
  .link {
    width: 100%;
    text-align: left;
  }
  .label {
    flex: 1;
    min-width: 0;
  }
  .two {
    display: flex;
    flex-direction: column;
    gap: 1px;
    padding: 4px 0;
  }
  .title,
  .ellipsis {
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .secondary {
    color: var(--secondary);
  }
  .small {
    font-size: 10px;
  }
  .grow {
    flex: 1;
  }
  .any {
    display: grid;
    flex: none;
  }
  .chev {
    display: grid;
    place-items: center;
    width: 16px;
    transition: transform 200ms var(--ease-out);
  }
  .chev.open {
    transform: rotate(90deg);
  }
  .add {
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .nick {
    width: 130px;
    height: 30px;
    padding: 0 12px;
    border: 0;
    border-radius: var(--pill);
    background: color-mix(in srgb, var(--text) 6%, transparent);
    color: var(--text);
    font: inherit;
    font-size: 11px;
    text-align: right;
  }
  .nick::placeholder {
    color: var(--secondary);
  }
  .nick:focus-visible {
    outline: 2px solid var(--text);
    outline-offset: 2px;
  }
  .stepper {
    display: inline-flex;
    gap: 4px;
  }
  .stepper button,
  .pill {
    min-width: 30px;
    height: 30px;
    padding: 0 10px;
    border-radius: var(--pill);
    background: color-mix(in srgb, var(--text) 6%, transparent);
    font-size: 11px;
    transition: background 150ms ease-out;
  }
  .stepper button:hover,
  .pill:hover:not(:disabled) {
    background: color-mix(in srgb, var(--text) 10%, transparent);
  }
  .pill:disabled {
    opacity: 0.4;
    cursor: default;
  }
  .pill.danger {
    color: var(--danger);
  }
  .order {
    display: inline-flex;
    gap: 4px;
  }
  .swatches {
    display: flex;
  }
  .swatch {
    display: grid;
    place-items: center;
    width: 26px;
    height: 40px;
  }
  .dot {
    width: 16px;
    height: 16px;
    border-radius: 50%;
    box-shadow: inset 0 0 0 0.5px var(--hairline);
    transition: box-shadow 150ms ease-out;
  }
  .swatch.on .dot {
    box-shadow:
      0 0 0 2px var(--neutral),
      0 0 0 3.5px color-mix(in srgb, var(--text) 50%, transparent);
  }
  .preview {
    display: flex;
    align-items: center;
    min-height: 40px;
    padding: 0 10px;
    overflow-x: auto;
    border-radius: var(--radius-small);
    background: color-mix(in srgb, var(--text) 6%, transparent);
    scrollbar-width: none;
  }
  .strip {
    /* Centered while it fits; a longer one scrolls from its start instead of being cut on both ends. */
    margin: 0 auto;
    display: flex;
    align-items: center;
    gap: 12px;
    font-size: 12.5px;
    white-space: nowrap;
    /* A picture of the taskbar, which Windows draws in its own face, not the theme's. */
    font-family: "Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif;
  }
  .entry {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    transition: opacity 150ms ease-out;
  }
  .entry.sub {
    margin-left: -8px;
  }
  .entry.stale {
    opacity: 0.45;
  }
  .name {
    font-size: 11px;
    opacity: 0.7;
  }
  .divider {
    width: 1px;
    height: 14px;
    background: color-mix(in srgb, var(--text) 30%, transparent);
  }
  .gauge-bar {
    position: relative;
    width: 22px;
    height: 4px;
    border-radius: 2px;
    background: color-mix(in srgb, currentColor 30%, transparent);
    overflow: hidden;
  }
  .gauge-bar span {
    position: absolute;
    inset: 0 auto 0 0;
    border-radius: 2px;
    background: currentColor;
  }
  .ring circle {
    fill: none;
    stroke: currentColor;
    stroke-width: 2;
    stroke-linecap: round;
  }
  .ring .track {
    opacity: 0.3;
  }
  .note {
    padding: 0 4px;
    font-size: 11px;
    color: var(--secondary);
  }
  .reset {
    min-height: 32px;
    font-size: 11px;
    transition: color 150ms ease-out;
  }
  .reset:hover {
    color: var(--text);
  }
</style>
