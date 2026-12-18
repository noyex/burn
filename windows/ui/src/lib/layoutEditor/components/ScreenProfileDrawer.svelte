<!--
  Screen, Profile & Panel Width manager:
  - Create, rename, reorder, show/hide, duplicate, remove, set default, and switch screens
  - Preserves Shelf screens cleanly
  - Create, rename, duplicate, remove, set default, and switch profiles
  - Adjust panel width presets + slider and run undoable Reset actions
-->
<script lang="ts">
  import type { LayoutPackingMode, LayoutRowUnit } from "../../layoutEngine";
  import BlockArt from "../../components/BlockArt.svelte";
  import Segmented from "../../components/Segmented.svelte";
  import Select from "../../components/Select.svelte";
  import { resolveScreenIcon } from "../catalog";
  import { MAX_PANEL_WIDTH, MIN_PANEL_WIDTH, PANEL_WIDTH_PRESETS } from "../geometry";
  import type { LayoutEditorController } from "../store.svelte";
  import type { LayoutIconId } from "../types";
  import type { BurnWorkspaceActions } from "../../burnFileIntegration";
  import LayoutGlyph from "./LayoutGlyph.svelte";

  let {
    controller,
    initialTab = "screens",
    availableThemes = [],
    burnActions,
    onClose,
  }: {
    controller: LayoutEditorController;
    initialTab?: "screens" | "profiles";
    availableThemes?: readonly { id: string; title: string }[];
    burnActions?: BurnWorkspaceActions;
    onClose: () => void;
  } = $props();

  let tab = $state<"screens" | "profiles">("screens");
  $effect(() => {
    tab = initialTab;
  });

  let newScreenName = $state("");
  let newScreenIcon = $state<LayoutIconId>("grid");
  let editingScreenId = $state<string | null>(null);
  let editingScreenName = $state("");

  let newProfileName = $state("");
  let cloneCurrentOnCreate = $state(true);
  let editingProfileId = $state<string | null>(null);
  let editingProfileName = $state("");

  const screenIcons: readonly LayoutIconId[] = ["grid", "gauge", "flame", "wallet", "cpu", "server", "star", "layers"];
  const hasShelfScreen = $derived(controller.screens.some((s) => s.kind === "shelf"));
  const profileThemeOptions = $derived.by(() => {
    const opts = [
      { id: "__inherit__", label: "App theme" },
      { id: "__default__", label: "Built-in Default" },
      ...availableThemes.map((t) => ({ id: t.id, label: t.title })),
    ];
    const current = controller.activeProfile.themeRef?.themeId;
    if (current && current !== "default" && !opts.some((o) => o.id === current)) {
      opts.push({ id: current, label: current });
    }
    return opts;
  });
  const activeProfileThemeValue = $derived.by(() => {
    const id = controller.activeProfile.themeRef?.themeId;
    if (!id) return "__inherit__";
    if (id === "default") return "__default__";
    return id;
  });

  function handleProfileThemeChange(value: string) {
    if (value === "__inherit__") {
      controller.setProfileTheme(controller.activeProfile.id, null);
    } else if (value === "__default__") {
      controller.setProfileTheme(controller.activeProfile.id, {
        ...controller.activeProfile.themeRef,
        themeId: "default",
      });
    } else {
      controller.setProfileTheme(controller.activeProfile.id, {
        ...controller.activeProfile.themeRef,
        themeId: value,
      });
    }
  }

  function createScreen() {
    const name = newScreenName.trim() || `Screen ${controller.screens.length + 1}`;
    const created = controller.addCustomScreen(name, { icon: newScreenIcon, kind: "grid", activate: true });
    if (created) newScreenName = "";
  }

  function createProfile() {
    const name = newProfileName.trim() || `Profile ${controller.profiles.length + 1}`;
    const created = controller.addProfile(name, { cloneActive: cloneCurrentOnCreate, activate: true });
    if (created) newProfileName = "";
  }
</script>

<section class="block drawer" aria-label="Screens and profiles">
  <BlockArt fill="surface" />

  <header class="head">
    <Segmented
      tone="neutral"
      options={["screens", "profiles"]}
      selected={tab}
      label={(v) => (v === "screens" ? "Screens" : "Profiles & Width")}
      onSelect={(v) => (tab = v)}
      ariaLabel="Manager section"
    />
    <button type="button" class="icon-btn" aria-label="Close manager" onclick={onClose}>
      <LayoutGlyph name="close" size={12} />
    </button>
  </header>

  {#if tab === "screens"}
    <div class="section-list">
      {#each controller.screens as screen, index (screen.id)}
        {@const visible = controller.isScreenVisible(screen.id)}
        {@const isDefault = controller.defaultScreenId === screen.id}
        {@const isActive = controller.activeScreen.id === screen.id}
        {@const canHide = !visible || controller.visibleScreens.length > 1}
        <div class="item-row" class:active={isActive}>
          <button
            type="button"
            class="item-main"
            onclick={() => controller.switchScreen(screen.id)}
          >
            <LayoutGlyph name={resolveScreenIcon(screen)} size={13} />
            {#if editingScreenId === screen.id}
              <!-- svelte-ignore a11y_autofocus -->
              <input
                class="inline-input"
                type="text"
                bind:value={editingScreenName}
                autofocus
                onclick={(e) => e.stopPropagation()}
                onblur={() => {
                  if (editingScreenName.trim()) controller.renameScreen(screen.id, editingScreenName);
                  editingScreenId = null;
                }}
                onkeydown={(e) => {
                  e.stopPropagation();
                  if (e.key === "Enter") {
                    if (editingScreenName.trim()) controller.renameScreen(screen.id, editingScreenName);
                    editingScreenId = null;
                  }
                  if (e.key === "Escape") editingScreenId = null;
                }}
              />
            {:else}
              <span class="item-name">{screen.name}</span>
            {/if}
            {#if screen.kind === "shelf"}
              <span class="tag">Shelf</span>
            {/if}
          </button>

          <div class="row-actions">
            <button
              type="button"
              class="tiny-btn"
              disabled={index === 0}
              aria-label="Move {screen.name} up"
              onclick={() => controller.moveScreenBy(screen.id, -1)}
            >
              <LayoutGlyph name="arrow-up" size={11} />
            </button>
            <button
              type="button"
              class="tiny-btn"
              disabled={index === controller.screens.length - 1}
              aria-label="Move {screen.name} down"
              onclick={() => controller.moveScreenBy(screen.id, 1)}
            >
              <LayoutGlyph name="arrow-down" size={11} />
            </button>
            <button
              type="button"
              class="tiny-btn"
              class:marked={isDefault}
              aria-label="Set {screen.name} as default screen"
              aria-pressed={isDefault}
              onclick={() => controller.setDefaultScreen(screen.id)}
            >
              <LayoutGlyph name="star" size={11} />
            </button>
            <button
              type="button"
              class="tiny-btn"
              disabled={!canHide}
              aria-label={visible ? `Hide ${screen.name}` : `Show ${screen.name}`}
              aria-pressed={visible}
              onclick={() => controller.setScreenVisible(screen.id, !visible)}
            >
              <LayoutGlyph name={visible ? "eye" : "eye-off"} size={11} />
            </button>
            <button
              type="button"
              class="tiny-btn"
              aria-label="Rename {screen.name}"
              onclick={() => {
                editingScreenId = screen.id;
                editingScreenName = screen.name;
              }}
            >
              <LayoutGlyph name="edit" size={11} />
            </button>
            <button
              type="button"
              class="tiny-btn"
              aria-label="Duplicate {screen.name}"
              onclick={() => controller.duplicateScreen(screen.id)}
            >
              <LayoutGlyph name="copy" size={11} />
            </button>
            <button
              type="button"
              class="tiny-btn danger"
              disabled={controller.screens.length <= 1}
              aria-label="Remove {screen.name}"
              onclick={() => controller.removeScreen(screen.id)}
            >
              <LayoutGlyph name="trash" size={11} />
            </button>
          </div>
        </div>
      {/each}
    </div>

    <div class="create-box">
      <div class="create-row">
        <input
          class="text-input"
          type="text"
          placeholder="New screen name"
          aria-label="New screen name"
          bind:value={newScreenName}
          onkeydown={(e) => {
            if (e.key === "Enter") createScreen();
          }}
        />
        <button type="button" class="pill-button prominent" onclick={createScreen}>Add</button>
      </div>
      <div class="icon-strip" role="radiogroup" aria-label="New screen icon">
        {#each screenIcons as ic (ic)}
          <button
            type="button"
            class="tiny-btn"
            class:marked={newScreenIcon === ic}
            role="radio"
            aria-checked={newScreenIcon === ic}
            aria-label={ic}
            onclick={() => (newScreenIcon = ic)}
          >
            <LayoutGlyph name={ic} size={12} />
          </button>
        {/each}
        {#if !hasShelfScreen}
          <button
            type="button"
            class="pill-button"
            onclick={() => controller.addCustomScreen("Shelf", { icon: "shelf", kind: "shelf", activate: true })}
          >
            + Shelf
          </button>
        {/if}
      </div>
    </div>

    {#if !controller.isShelfScreen}
      <div class="sub-box">
        <div class="setting-row">
          <span class="label">Packing</span>
          <Segmented
            tone="neutral"
            options={["vertical", "none"] as LayoutPackingMode[]}
            selected={controller.activeScreen.grid.packing}
            label={(v) => (v === "vertical" ? "Compact" : "Free")}
            onSelect={(packing) => controller.updateScreenGrid(controller.activeScreen.id, { packing })}
            ariaLabel="Screen packing mode"
          />
        </div>
        <div class="setting-row">
          <span class="label">Row height</span>
          <Segmented
            tone="neutral"
            options={["standard", "compact"] as LayoutRowUnit[]}
            selected={controller.activeScreen.grid.rowUnit}
            label={(v) => (v === "standard" ? "Standard" : "Compact")}
            onSelect={(rowUnit) => controller.updateScreenGrid(controller.activeScreen.id, { rowUnit })}
            ariaLabel="Row height"
          />
        </div>
      </div>
    {/if}
  {:else}
    <!-- Panel Width -->
    <div class="sub-box">
      <div class="setting-row">
        <span class="label">Panel width</span>
        <span class="width-readout tabular">{controller.panelWidth}px · {controller.viewportColumns} cols</span>
      </div>
      <div class="preset-row">
        {#each PANEL_WIDTH_PRESETS as preset (preset.id)}
          <button
            type="button"
            class="pill-button"
            class:prominent={controller.panelWidth === preset.width}
            onclick={() => controller.setPanelWidth(preset.width)}
          >
            {preset.label}
          </button>
        {/each}
      </div>
      <input
        class="width-slider"
        type="range"
        min={MIN_PANEL_WIDTH}
        max={MAX_PANEL_WIDTH}
        step={4}
        aria-label="Panel width in pixels"
        value={controller.panelWidth}
        oninput={(e) => controller.setPanelWidth(Number(e.currentTarget.value))}
      />
    </div>

    <!-- Profiles -->
    <div class="section-list">
      {#each controller.profiles as profile (profile.id)}
        {@const isActive = controller.activeProfile.id === profile.id}
        {@const isDefault = controller.defaultProfileId === profile.id}
        <div class="item-row" class:active={isActive}>
          <button
            type="button"
            class="item-main"
            onclick={() => controller.switchProfile(profile.id)}
          >
            <LayoutGlyph name="layers" size={13} />
            {#if editingProfileId === profile.id}
              <!-- svelte-ignore a11y_autofocus -->
              <input
                class="inline-input"
                type="text"
                bind:value={editingProfileName}
                autofocus
                onclick={(e) => e.stopPropagation()}
                onblur={() => {
                  if (editingProfileName.trim()) controller.renameProfile(profile.id, editingProfileName);
                  editingProfileId = null;
                }}
                onkeydown={(e) => {
                  e.stopPropagation();
                  if (e.key === "Enter") {
                    if (editingProfileName.trim()) controller.renameProfile(profile.id, editingProfileName);
                    editingProfileId = null;
                  }
                  if (e.key === "Escape") editingProfileId = null;
                }}
              />
            {:else}
              <span class="item-name">{profile.name}</span>
            {/if}
            <span class="tag tabular">{profile.screens.length}</span>
          </button>

          <div class="row-actions">
            <button
              type="button"
              class="tiny-btn"
              class:marked={isDefault}
              aria-label="Set {profile.name} as default profile"
              aria-pressed={isDefault}
              onclick={() => controller.setDefaultProfile(profile.id)}
            >
              <LayoutGlyph name="star" size={11} />
            </button>
            <button
              type="button"
              class="tiny-btn"
              aria-label="Rename {profile.name}"
              onclick={() => {
                editingProfileId = profile.id;
                editingProfileName = profile.name;
              }}
            >
              <LayoutGlyph name="edit" size={11} />
            </button>
            <button
              type="button"
              class="tiny-btn"
              aria-label="Duplicate {profile.name}"
              onclick={() => controller.duplicateProfile(profile.id)}
            >
              <LayoutGlyph name="copy" size={11} />
            </button>
            <button
              type="button"
              class="tiny-btn danger"
              disabled={controller.profiles.length <= 1}
              aria-label="Remove {profile.name}"
              onclick={() => controller.removeProfile(profile.id)}
            >
              <LayoutGlyph name="trash" size={11} />
            </button>
          </div>
        </div>
      {/each}
    </div>

    <div class="create-box">
      <div class="create-row">
        <input
          class="text-input"
          type="text"
          placeholder="New profile name"
          aria-label="New profile name"
          bind:value={newProfileName}
          onkeydown={(e) => {
            if (e.key === "Enter") createProfile();
          }}
        />
        <button type="button" class="pill-button prominent" onclick={createProfile}>Create</button>
      </div>
      <div class="setting-row">
        <span class="label">Start from</span>
        <Segmented
          tone="neutral"
          options={["clone", "blank"]}
          selected={cloneCurrentOnCreate ? "clone" : "blank"}
          label={(v) => (v === "clone" ? "Current profile" : "Blank + Shelf")}
          onSelect={(v) => (cloneCurrentOnCreate = v === "clone")}
          ariaLabel="New profile template"
        />
      </div>
    </div>

    <!-- Active Profile Theme -->
    <div class="sub-box">
      <div class="setting-row">
        <span class="label">Profile theme ({controller.activeProfile.name})</span>
        <Select
          label="Profile theme"
          value={activeProfileThemeValue}
          options={profileThemeOptions}
          onChange={handleProfileThemeChange}
        />
      </div>
    </div>

    {#if burnActions}
      <!-- Portable .burn Export & Import -->
      <div class="sub-box">
        <span class="label">Portable .burn files</span>
        <div class="preset-row">
          <button
            type="button"
            class="pill-button"
            onclick={() => burnActions.importBurnFile(null)}
          >
            Import .burn…
          </button>
          <button
            type="button"
            class="pill-button"
            onclick={() => burnActions.exportProfile(controller.activeProfile, true)}
          >
            Export profile + theme
          </button>
          <button
            type="button"
            class="pill-button"
            onclick={() => burnActions.exportProfile(controller.activeProfile, false)}
          >
            Export profile
          </button>
          <button
            type="button"
            class="pill-button"
            onclick={() => burnActions.exportLayout()}
          >
            Export layout
          </button>
        </div>
      </div>
    {/if}

    <!-- Undoable Reset -->
    <div class="sub-box">
      <span class="label">Reset (undoable with Ctrl+Z)</span>
      <div class="preset-row">
        <button type="button" class="pill-button" onclick={() => controller.resetActiveScreen()}>
          Reset screen
        </button>
        <button type="button" class="pill-button" onclick={() => controller.resetAllToBaseline()}>
          Reset baseline
        </button>
        <button type="button" class="pill-button destructive" onclick={() => controller.resetToFactoryDefault()}>
          Factory defaults
        </button>
      </div>
    </div>
  {/if}
</section>

<style>
  .drawer {
    display: flex;
    flex-direction: column;
    gap: 10px;
    background: var(--surface);
    color: var(--text);
  }
  .head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
  }
  .icon-btn {
    position: relative;
    display: grid;
    place-items: center;
    width: 26px;
    height: 26px;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--secondary);
  }
  .icon-btn::after {
    content: "";
    position: absolute;
    inset: -6px;
  }
  .icon-btn:hover {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .section-list {
    display: flex;
    flex-direction: column;
    gap: 4px;
    max-height: 200px;
    overflow-y: auto;
  }
  .item-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 6px;
    padding: 4px 6px;
    border-radius: var(--radius-small);
    background: color-mix(in srgb, var(--text) 4%, transparent);
    flex-wrap: wrap;
  }
  .item-row.active {
    background: var(--neutral);
    box-shadow: inset 0 0 0 1px var(--hairline);
  }
  .item-main {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    min-height: 26px;
    min-width: 0;
    flex: 1;
    text-align: left;
    font-size: 11.5px;
    font-weight: 700;
  }
  .item-name {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .inline-input {
    width: 110px;
    padding: 2px 6px;
    border: 0;
    border-radius: var(--radius-small);
    background: var(--raised);
    color: var(--text);
    font: inherit;
    font-size: 11.5px;
  }
  .tag {
    font-size: 9.5px;
    padding: 1px 6px;
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--secondary);
    font-weight: 500;
  }
  .row-actions {
    display: inline-flex;
    align-items: center;
    gap: 2px;
  }
  .tiny-btn {
    display: grid;
    place-items: center;
    width: 24px;
    height: 24px;
    border-radius: var(--pill);
    color: var(--secondary);
    transition: background 120ms ease-out, color 120ms ease-out;
  }
  .tiny-btn:hover:not(:disabled) {
    background: var(--neutral-hover);
    color: var(--text);
  }
  .tiny-btn.marked {
    background: var(--text);
    color: var(--base);
  }
  .tiny-btn.danger:hover:not(:disabled) {
    color: var(--danger);
  }
  .tiny-btn:disabled {
    opacity: 0.3;
    cursor: default;
  }
  .create-box,
  .sub-box {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding-top: 8px;
    border-top: 1px solid var(--hairline);
  }
  .create-row {
    display: flex;
    align-items: center;
    gap: 6px;
  }
  .text-input {
    flex: 1;
    min-width: 0;
    height: 28px;
    padding: 0 10px;
    border: 0;
    border-radius: var(--pill);
    background: var(--neutral);
    color: var(--text);
    font: inherit;
    font-size: 11.5px;
  }
  .text-input:focus {
    outline: 1.5px solid var(--text);
  }
  .icon-strip {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px;
  }
  .setting-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
  }
  .label {
    font-size: 11px;
    color: var(--secondary);
  }
  .width-readout {
    font-size: 11px;
    font-weight: 700;
  }
  .preset-row {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
  }
  .width-slider {
    width: 100%;
    accent-color: var(--text);
    cursor: pointer;
  }
</style>
