<!--
  Portable `.burn` import preview and confirmation panel.
  100% themeable via Burn CSS variables (zero color literals).
  Always previews before applying, requires explicit account/group remapping, surfaces omissions,
  and never mutates local layouts or themes until the user explicitly confirms.
-->
<script lang="ts">
  import type { BurnAccountDescriptor, BurnFileKind } from "../burnFile";
  import type { LayoutDocument } from "../layoutEngine";
  import type { Snapshot } from "../types";
  import BlockArt from "../components/BlockArt.svelte";
  import Icons from "../components/Icons.svelte";
  import Select from "../components/Select.svelte";
  import Switch from "../components/Switch.svelte";
  import {
    buildLocalAccountChoices,
    canApplyBurnImport,
    matchingLocalChoices,
    summarizeBurnIssues,
    type BurnImportFailure,
    type BurnLocalAccountChoice,
    type BurnTileTarget,
    type PendingBurnImport,
  } from "./controller";

  let {
    pending,
    failure,
    document,
    snap,
    busy = false,
    onUpdatePending,
    onConfirm,
    onCancel,
  }: {
    pending: PendingBurnImport | null;
    failure: BurnImportFailure | null;
    document: LayoutDocument;
    snap: Snapshot;
    busy?: boolean;
    onUpdatePending: (next: PendingBurnImport) => void;
    onConfirm: () => void;
    onCancel: () => void;
  } = $props();

  const localChoices = $derived(buildLocalAccountChoices(snap));
  const preview = $derived(pending?.decoded.preview ?? null);
  const omissions = $derived(preview ? summarizeBurnIssues(preview.issues, "import") : []);
  const canApply = $derived(pending ? canApplyBurnImport(pending, document, snap) && !busy : false);

  const selectedProfileId = $derived(pending?.targetTile?.profileId ?? document.activeProfileId);
  const selectedProfile = $derived(
    document.profiles.find((p) => p.id === selectedProfileId) ?? document.profiles[0] ?? null,
  );
  const gridScreens = $derived(
    (selectedProfile?.screens ?? []).filter((s) => s.kind === "grid" && s.widgets.length > 0),
  );
  const selectedScreen = $derived(
    gridScreens.find((s) => s.id === pending?.targetTile?.screenId) ?? gridScreens[0] ?? null,
  );
  const targetWidgets = $derived(selectedScreen?.widgets ?? []);

  function kindTitle(kind: BurnFileKind): string {
    switch (kind) {
      case "theme":
        return "theme";
      case "layout":
        return "layout";
      case "profile":
        return "profile";
      case "tileStyle":
        return "tile style";
    }
  }

  function applyButtonTitle(kind: BurnFileKind): string {
    switch (kind) {
      case "theme":
        return "Import theme";
      case "layout":
        return "Import layout";
      case "profile":
        return "Import profile";
      case "tileStyle":
        return "Apply tile style";
    }
  }

  function summaryDetails(): string[] {
    if (!preview) return [];
    switch (preview.kind) {
      case "theme":
        return preview.themeSections.length > 0
          ? [`Sections: ${preview.themeSections.join(", ")}`]
          : ["Theme settings"];
      case "layout":
        return [
          `${preview.profileCount} ${preview.profileCount === 1 ? "profile" : "profiles"}`,
          `${preview.screenCount} ${preview.screenCount === 1 ? "screen" : "screens"}`,
          `${preview.widgetCount} ${preview.widgetCount === 1 ? "widget" : "widgets"}`,
        ];
      case "profile": {
        const parts = [
          `${preview.screenCount} ${preview.screenCount === 1 ? "screen" : "screens"}`,
          `${preview.widgetCount} ${preview.widgetCount === 1 ? "widget" : "widgets"}`,
        ];
        if (preview.groupCount > 0) {
          parts.push(`${preview.groupCount} ${preview.groupCount === 1 ? "group" : "groups"}`);
        }
        return parts;
      }
      case "tileStyle": {
        const s = preview.tileStyleSummary;
        if (!s) return [];
        const parts: string[] = [];
        if (s.surfaceToken) parts.push(`Surface: ${s.surfaceToken}`);
        if (s.appearance) parts.push(`Appearance: ${s.appearance}`);
        if (s.hasLayer) {
          parts.push(s.layerSections.length > 0 ? `Overrides: ${s.layerSections.join(", ")}` : "Overrides: custom layer");
        }
        return parts;
      }
    }
  }

  function choiceLabel(choice: BurnLocalAccountChoice): string {
    if (choice.subtitle && choice.subtitle.toLowerCase() !== choice.title.toLowerCase()) {
      return `${choice.title} (${choice.subtitle})`;
    }
    return choice.title;
  }

  function setMapping(descriptor: BurnAccountDescriptor, localId: string) {
    if (!pending) return;
    const nextAccounts = { ...pending.accountMapping.accounts };
    const nextGroups = { ...pending.accountMapping.accountGroups };
    if (descriptor.kind === "account") {
      if (localId) nextAccounts[descriptor.id] = localId;
      else delete nextAccounts[descriptor.id];
    } else {
      if (localId) nextGroups[descriptor.id] = localId;
      else delete nextGroups[descriptor.id];
    }
    onUpdatePending({
      ...pending,
      accountMapping: { accounts: nextAccounts, accountGroups: nextGroups },
      applyError: null,
    });
  }

  function setActivateImported(activate: boolean) {
    if (!pending) return;
    onUpdatePending({ ...pending, activateImported: activate });
  }

  function setTargetTile(target: BurnTileTarget | null) {
    if (!pending) return;
    onUpdatePending({ ...pending, targetTile: target, applyError: null });
  }

  function handleTargetProfileChange(profileId: string) {
    const profile = document.profiles.find((p) => p.id === profileId);
    const screen = profile?.screens.find((s) => s.kind === "grid" && s.widgets.length > 0);
    const widget = screen?.widgets[0];
    if (profile && screen && widget) {
      setTargetTile({ profileId: profile.id, screenId: screen.id, widgetId: widget.id });
    } else {
      setTargetTile(null);
    }
  }

  function handleTargetScreenChange(screenId: string) {
    if (!selectedProfile) return;
    const screen = selectedProfile.screens.find((s) => s.id === screenId);
    const widget = screen?.widgets[0];
    if (screen && widget) {
      setTargetTile({ profileId: selectedProfile.id, screenId: screen.id, widgetId: widget.id });
    } else {
      setTargetTile(null);
    }
  }

  function handleTargetWidgetChange(widgetId: string) {
    if (!selectedProfile || !selectedScreen || !widgetId) {
      setTargetTile(null);
      return;
    }
    setTargetTile({ profileId: selectedProfile.id, screenId: selectedScreen.id, widgetId });
  }
</script>

<section class="block import-panel" aria-label="Import .burn file preview">
  <BlockArt fill="surface" />

  {#if failure}
    <div class="header">
      <span class="danger-icon"><Icons name="alert-circle" size={14} /></span>
      <div class="title-col">
        <h1>Could not open file</h1>
        <span class="sub">{failure.sourceFileName}</span>
      </div>
      <button type="button" class="close-btn" aria-label="Close" onclick={onCancel}>
        <Icons name="close" size={10} />
      </button>
    </div>

    <div class="card">
      <BlockArt fill="neutral" />
      <p class="body-text">{failure.message}</p>
    </div>

    <div class="actions">
      <span class="grow"></span>
      <button type="button" class="pill-button prominent" onclick={onCancel}>Close</button>
    </div>
  {:else if pending && preview}
    <div class="header">
      <div class="title-col">
        <h1>Import {kindTitle(preview.kind)}</h1>
        <span class="sub">{pending.sourceFileName}</span>
      </div>
      <button type="button" class="close-btn" aria-label="Cancel import" onclick={onCancel}>
        <Icons name="close" size={10} />
      </button>
    </div>

    <div class="scroll">
      <div class="card">
        <BlockArt fill="neutral" />
        <div class="card-head">
          <span class="card-title">{preview.name}</span>
          <span class="sub">v{preview.version}</span>
        </div>
        {#if summaryDetails().length > 0}
          <p class="meta">{summaryDetails().join(" · ")}</p>
        {/if}
        {#if preview.includesEmbeddedTheme}
          <p class="note-strong">Includes bundled theme (saved as a new user theme file).</p>
        {:else if preview.kind === "layout"}
          <p class="meta">Adds profiles to your current layout.</p>
        {:else if preview.kind === "theme"}
          <p class="meta">Saved as a new user theme. Existing themes are never overwritten.</p>
        {/if}
      </div>

      {#if preview.kind === "tileStyle"}
        <div class="section">
          <h2>Target tile</h2>
          <div class="card">
            <BlockArt fill="neutral" />
            {#if selectedProfile && gridScreens.length > 0}
              <div class="row">
                <span class="label">Profile</span>
                <Select
                  label="Target profile"
                  value={selectedProfile.id}
                  options={document.profiles.map((p) => ({ id: p.id, label: p.name }))}
                  onChange={handleTargetProfileChange}
                />
              </div>
              {#if selectedScreen}
                <div class="row">
                  <span class="label">Screen</span>
                  <Select
                    label="Target screen"
                    value={selectedScreen.id}
                    options={gridScreens.map((s) => ({ id: s.id, label: s.name }))}
                    onChange={handleTargetScreenChange}
                  />
                </div>
                <div class="row">
                  <span class="label">Tile</span>
                  <Select
                    label="Target tile"
                    value={pending.targetTile?.widgetId ?? ""}
                    options={[
                      { id: "", label: "Select a tile…" },
                      ...targetWidgets.map((w) => ({ id: w.id, label: w.title ?? w.source.targetId })),
                    ]}
                    onChange={handleTargetWidgetChange}
                  />
                </div>
              {/if}
            {:else}
              <p class="error-text">No configurable tiles exist in the current layout.</p>
            {/if}
          </div>
        </div>
      {/if}

      {#if preview.requiresAccountMapping}
        <div class="section">
          <h2>Account & group mapping</h2>
          <div class="card">
            <BlockArt fill="neutral" />
            <p class="meta">
              Choose which local account or group each anonymous placeholder maps to. Nothing is bound automatically.
            </p>
            {#each preview.requiredAccountMappings as descriptor (`${descriptor.kind}:${descriptor.id}`)}
              {@const matching = matchingLocalChoices(descriptor, localChoices)}
              {@const current =
                descriptor.kind === "account"
                  ? (pending.accountMapping.accounts[descriptor.id] ?? "")
                  : (pending.accountMapping.accountGroups[descriptor.id] ?? "")}
              <div class="mapping-row">
                <div class="mapping-info">
                  <span class="mapping-id">
                    {descriptor.id}{descriptor.provider ? ` (${descriptor.provider})` : ""}
                  </span>
                  <span class="sub">
                    {descriptor.kind === "account" ? "Account" : "Group"} · {descriptor.widgetCount}
                    {descriptor.widgetCount === 1 ? "widget" : "widgets"}
                  </span>
                </div>
                {#if matching.length === 0}
                  <span class="error-text">
                    {descriptor.kind === "account" ? "No local accounts" : "No local groups"}
                  </span>
                {:else}
                  <Select
                    label={`Map ${descriptor.id}`}
                    value={current}
                    options={[
                      { id: "", label: descriptor.kind === "account" ? "Select account…" : "Select group…" },
                      ...matching.map((c) => ({ id: c.id, label: choiceLabel(c) })),
                    ]}
                    onChange={(val) => setMapping(descriptor, val)}
                  />
                {/if}
              </div>
            {/each}
          </div>
        </div>
      {/if}

      {#if preview.kind === "theme" || preview.kind === "profile" || preview.kind === "layout"}
        <div class="card">
          <BlockArt fill="neutral" />
          <button
            type="button"
            class="toggle-row"
            role="switch"
            aria-checked={pending.activateImported}
            onclick={() => setActivateImported(!pending.activateImported)}
          >
            <span>
              {preview.kind === "theme" ? "Switch to imported theme now" : "Switch to imported profile now"}
            </span>
            <Switch on={pending.activateImported} />
          </button>
        </div>
      {/if}

      {#if omissions.length > 0}
        <div class="section">
          <h2>Omitted or kept local</h2>
          <div class="card">
            <BlockArt fill="neutral" />
            <ul class="omission-list">
              {#each omissions as line, idx (idx)}
                <li>{line}</li>
              {/each}
            </ul>
          </div>
        </div>
      {/if}

      {#if pending.applyError}
        <p class="error-text">{pending.applyError}</p>
      {/if}
    </div>

    <div class="actions">
      <button type="button" class="pill-button" disabled={busy} onclick={onCancel}>Cancel</button>
      <span class="grow"></span>
      <button type="button" class="pill-button prominent" disabled={!canApply} onclick={onConfirm}>
        {busy ? "Importing…" : applyButtonTitle(preview.kind)}
      </button>
    </div>
  {/if}
</section>

<style>
  .import-panel {
    display: flex;
    flex-direction: column;
    gap: 10px;
    background: color-mix(in srgb, var(--surface) calc(var(--surface-opacity) * 100%), transparent);
    color: var(--text);
    font-size: 12px;
  }
  .header {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .danger-icon {
    color: var(--danger);
    display: inline-flex;
  }
  .close-btn {
    position: relative;
    display: grid;
    place-items: center;
    width: 24px;
    height: 24px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--secondary);
  }
  .close-btn::after {
    content: "";
    position: absolute;
    inset: -6px;
  }
  .close-btn:hover {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .title-col {
    display: flex;
    flex-direction: column;
    gap: 1px;
    min-width: 0;
    flex: 1;
  }
  h1 {
    font-size: 14px;
    font-weight: 700;
    margin: 0;
  }
  h2 {
    font-size: 10px;
    font-weight: 700;
    letter-spacing: 0.4px;
    text-transform: uppercase;
    color: var(--secondary);
    margin: 0 0 4px 4px;
  }
  .sub {
    font-size: 10.5px;
    color: var(--secondary);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .scroll {
    display: flex;
    flex-direction: column;
    gap: 10px;
    max-height: 380px;
    overflow-y: auto;
    padding-right: 2px;
  }
  .section {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .card {
    position: relative;
    isolation: isolate;
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 10px;
    border-radius: var(--radius-small);
    background: var(--neutral);
  }
  .card-head {
    display: flex;
    align-items: baseline;
    justify-content: space-between;
    gap: 8px;
  }
  .card-title {
    font-size: 13px;
    font-weight: 700;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .body-text {
    margin: 0;
    font-size: 11.5px;
    color: var(--secondary);
    line-height: 1.4;
  }
  .meta {
    margin: 0;
    font-size: 11px;
    color: var(--secondary);
    line-height: 1.35;
  }
  .note-strong {
    margin: 0;
    font-size: 11px;
    color: var(--text);
    line-height: 1.35;
  }
  .row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    min-height: 28px;
  }
  .label {
    font-size: 11.5px;
    color: var(--text);
  }
  .mapping-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    padding-top: 6px;
    border-top: 1px solid var(--hairline);
  }
  .mapping-info {
    display: flex;
    flex-direction: column;
    gap: 1px;
    min-width: 0;
  }
  .mapping-id {
    font-size: 11.5px;
    font-weight: 700;
    color: var(--text);
  }
  .toggle-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    width: 100%;
    text-align: left;
    font-size: 12px;
    color: var(--text);
  }
  .omission-list {
    margin: 0;
    padding-left: 16px;
    display: flex;
    flex-direction: column;
    gap: 4px;
    font-size: 11px;
    color: var(--secondary);
    line-height: 1.35;
  }
  .error-text {
    margin: 0;
    font-size: 11px;
    color: var(--danger);
    line-height: 1.35;
  }
  .actions {
    display: flex;
    align-items: center;
    gap: 8px;
    padding-top: 2px;
  }
  .grow {
    flex: 1;
  }
</style>
