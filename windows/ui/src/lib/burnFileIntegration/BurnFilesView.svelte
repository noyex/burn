<!--
  Settings subpage for portable `.burn` export and import on Windows.
  100% themeable via Burn CSS variables (zero color literals).
-->
<script lang="ts">
  import BlockArt from "../components/BlockArt.svelte";
  import type { LayoutProfile } from "../layoutEngine";
  import type { Snapshot } from "../types";
  import Icons from "../components/Icons.svelte";
  import RoundButton from "../components/RoundButton.svelte";
  import Select from "../components/Select.svelte";
  import Switch from "../components/Switch.svelte";
  import type { BurnOutcomeNotice } from "./controller";

  let {
    snap,
    selectedTheme,
    activeProfile,
    profileCount,
    notice,
    error,
    onImportPicker,
    onExportTheme,
    onExportProfile,
    onExportLayout,
    onBack,
  }: {
    snap: Snapshot;
    selectedTheme: string | null;
    activeProfile: LayoutProfile;
    profileCount: number;
    notice: BurnOutcomeNotice | null;
    error: string | null;
    onImportPicker: () => void;
    onExportTheme: (themeId: string) => void;
    onExportProfile: (profile: LayoutProfile, includeTheme: boolean) => void;
    onExportLayout: () => void;
    onBack: () => void;
  } = $props();

  let includeThemeWithProfile = $state(true);
  let themeExportId = $state("");

  const exportableThemes = $derived(
    snap.theme.available.map((t) => ({ id: t.id, label: t.title })),
  );

  $effect(() => {
    if (!themeExportId || !exportableThemes.some((t) => t.id === themeExportId)) {
      themeExportId =
        (selectedTheme && exportableThemes.some((t) => t.id === selectedTheme)
          ? selectedTheme
          : exportableThemes[0]?.id) ?? "";
    }
  });
</script>

<div class="burn-files">
  <div class="header">
    <RoundButton icon="chevron-left" label="Back" onclick={onBack} />
    <h1>Portable .burn files</h1>
  </div>

  <p class="intro">
    Share themes, profiles, layouts, or tile styles between Windows and macOS. Personal IDs, local
    images, and external links are stripped automatically.
  </p>

  <h2>Import</h2>
  <div class="group">
    <BlockArt fill="neutral" />
    <div class="item">
      <button type="button" class="row link" onclick={onImportPicker}>
        <span class="icon-lead"><Icons name="upload" size={11} /></span>
        <span class="label">Import .burn file…</span>
        <span class="secondary"><Icons name="chevron-right" size={10} /></span>
      </button>
    </div>
  </div>

  <h2>Export</h2>
  <div class="group">
    <BlockArt fill="neutral" />
    <div class="item row">
      <span class="label">Theme</span>
      <div class="inline-controls">
        {#if exportableThemes.length > 0}
          <Select
            label="Theme to export"
            value={themeExportId}
            options={exportableThemes}
            onChange={(id) => (themeExportId = id)}
          />
        {/if}
        <button
          type="button"
          class="pill-button"
          disabled={!themeExportId}
          onclick={() => themeExportId && onExportTheme(themeExportId)}
        >
          Export
        </button>
      </div>
    </div>

    <div class="item row tall">
      <div class="col">
        <span class="label">Profile: {activeProfile.name}</span>
        <span class="sub">{includeThemeWithProfile ? "Includes active theme" : "Layout profile only"}</span>
      </div>
      <button
        type="button"
        class="pill-button"
        onclick={() => onExportProfile(activeProfile, includeThemeWithProfile)}
      >
        Export
      </button>
    </div>

    <div class="item">
      <button
        type="button"
        class="row toggle-btn"
        role="switch"
        aria-checked={includeThemeWithProfile}
        onclick={() => (includeThemeWithProfile = !includeThemeWithProfile)}
      >
        <span class="label">Bundle theme with profile</span>
        <Switch on={includeThemeWithProfile} />
      </button>
    </div>

    <div class="item row tall">
      <div class="col">
        <span class="label">Full layout</span>
        <span class="sub">{profileCount} {profileCount === 1 ? "profile" : "profiles"}</span>
      </div>
      <button type="button" class="pill-button" onclick={onExportLayout}>Export</button>
    </div>
  </div>

  <p class="hint">
    To export or apply an individual tile style, open Edit layout and configure a tile.
  </p>

  {#if error}
    <p class="error-text">{error}</p>
  {/if}

  {#if notice}
    <div class="notice-card" role="status">
      <BlockArt fill="neutral" />
      <p class="notice-title">{notice.title}</p>
      {#if notice.omissions.length > 0}
        <ul class="omission-list">
          {#each notice.omissions as line, idx (idx)}
            <li>{line}</li>
          {/each}
        </ul>
      {/if}
    </div>
  {/if}
</div>

<style>
  .burn-files {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
    font-size: 12px;
  }
  .header {
    display: flex;
    align-items: center;
    gap: 10px;
    padding-bottom: 4px;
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
    padding: 4px 0 0 4px;
    margin: 0;
  }
  .intro,
  .hint {
    margin: 0;
    padding: 0 4px;
    font-size: 11px;
    color: var(--secondary);
    line-height: 1.35;
  }
  .group {
    position: relative;
    isolation: isolate;
    background: var(--neutral);
    border-radius: var(--radius-small);
    padding: 4px 10px;
  }
  .item + .item {
    border-top: 1px solid var(--hairline);
  }
  .row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    min-height: 32px;
    width: 100%;
  }
  .tall {
    padding: 4px 0;
  }
  .link,
  .toggle-btn {
    text-align: left;
    color: var(--text);
  }
  .icon-lead {
    color: var(--secondary);
    display: inline-flex;
  }
  .label {
    color: var(--text);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .link .label {
    flex: 1;
  }
  .col {
    display: flex;
    flex-direction: column;
    gap: 1px;
    min-width: 0;
  }
  .sub {
    font-size: 10.5px;
    color: var(--secondary);
  }
  .secondary {
    color: var(--secondary);
    display: inline-flex;
    align-items: center;
  }
  .inline-controls {
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .error-text {
    margin: 0;
    padding: 0 4px;
    font-size: 11px;
    color: var(--danger);
  }
  .notice-card {
    position: relative;
    isolation: isolate;
    display: flex;
    flex-direction: column;
    gap: 4px;
    padding: 10px;
    border-radius: var(--radius-small);
    background: var(--neutral);
  }
  .notice-title {
    margin: 0;
    font-size: 11.5px;
    font-weight: 700;
    color: var(--text);
  }
  .omission-list {
    margin: 0;
    padding-left: 16px;
    display: flex;
    flex-direction: column;
    gap: 3px;
    font-size: 10.5px;
    color: var(--secondary);
    line-height: 1.35;
  }
</style>
