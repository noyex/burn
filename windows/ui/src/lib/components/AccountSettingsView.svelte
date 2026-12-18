<script lang="ts">
  import { accountViews, fallbackAccountName, missingAccountName } from "../accountTiles";
  import { cardWindowId, windowOptions } from "../settings";
  import {
    limitsOf, PROVIDER_NAME, type AccountGroup, type AccountGroupLayout, type AccountIcon, type AccountID,
    type AccountPreferences, type AccountSettings, type Snapshot,
  } from "../types";
  import AccountMark from "./AccountMark.svelte";
  import BlockArt from "./BlockArt.svelte";
  import Icons from "./Icons.svelte";
  import RoundButton from "./RoundButton.svelte";
  import Select from "./Select.svelte";

  let { snap, onSave, onBack }: {
    snap: Snapshot;
    onSave: (settings: AccountSettings) => Promise<void>;
    onBack: () => void;
  } = $props();

  type Editor = { kind: "group"; draft: AccountGroup } | { kind: "account"; id: AccountID; draft: AccountPreferences };
  let editor = $state<Editor | null>(null);
  let saving = $state(false);
  let error = $state(false);
  const settings = $derived(snap.settings.accountSettings);
  const accounts = $derived(accountViews(snap));
  const byId = $derived(new Map(accounts.map((account) => [account.snapshot.account.id, account])));
  const selected = $derived(editor?.kind === "account" ? byId.get(editor.id) : null);
  const groupId = $derived(editor?.kind === "group" ? editor.draft.id : null);
  const savedGroup = $derived(settings.groups.find((g) => g.id === groupId));
  const COLORS = ["coral", "mono", "lavender", "sky"] as const;
  const ICONS = [
    { id: "default", label: "Default" }, { id: "person", label: "Person" },
    { id: "briefcase", label: "Briefcase" }, { id: "star", label: "Star" },
  ];
  const LAYOUTS = [
    { id: "separate", label: "Separate tiles" }, { id: "stacked", label: "Stacked" },
    { id: "compact", label: "Compact" }, { id: "combined", label: "Combined availability" },
  ];
  const VISIBILITY = [
    { id: "default", label: "Provider default" }, { id: "true", label: "Shown" }, { id: "false", label: "Hidden" },
  ];
  const cap = (v: string) => v[0].toUpperCase() + v.slice(1);

  function editGroup(group?: AccountGroup) {
    error = false;
    editor = { kind: "group", draft: group ? { ...group, accountIDs: [...new Set(group.accountIDs)] } : {
      id: crypto.randomUUID(), name: "", accountIDs: [], layout: "stacked",
    } };
  }

  function setMember(group: AccountGroup, id: AccountID, checked: boolean) {
    group.accountIDs = checked
      ? (group.accountIDs.includes(id) ? group.accountIDs : [...group.accountIDs, id])
      : group.accountIDs.filter((member) => member !== id);
  }

  function editAccount(id: AccountID) {
    error = false;
    editor = { kind: "account", id, draft: { ...settings.preferences[id] } };
  }

  async function persist(next: AccountSettings) {
    if (saving) return;
    saving = true;
    error = false;
    try {
      await onSave(next);
      editor = null;
    } catch {
      error = true;
    } finally {
      saving = false;
    }
  }

  function save() {
    if (!editor) return;
    if (editor.kind === "group") {
      const { name, id, accountIDs } = editor.draft;
      if (!name.trim() || !accountIDs.length) return;
      const group = { ...editor.draft, name: name.trim() };
      const groups = settings.groups.some((g) => g.id === id)
        ? settings.groups.map((g) => g.id === id ? group : g)
        : [...settings.groups, group];
      return persist({ ...settings, groups });
    }
    return persist({ ...settings, preferences: {
      ...settings.preferences,
      [editor.id]: { ...editor.draft, label: editor.draft.label?.trim() || null },
    } });
  }
</script>

{#snippet appearance(draft: AccountGroup | AccountPreferences)}
  <div class="row">
    <span>Color</span>
    <div class="swatches" role="group" aria-label="Color">
      {#each [null, ...COLORS] as color (color)}
        {@const selected = (draft.color ?? null) === color}
        <button type="button" class="swatch" aria-pressed={selected} aria-label={color ? cap(color) : "Default color"} title={color ? cap(color) : "Default color"} onclick={() => (draft.color = color)}>
          <span class="dot" style:--swatch-fill="var(--{color ?? 'raised'})" style:--swatch-ink="var(--{color ? `${color}-ink` : 'text'})">
            {#if selected}<Icons name="check" size={9} />{/if}
          </span>
        </button>
      {/each}
    </div>
  </div>
  <div class="row">
    <span>Icon</span>
    <Select label="Icon" value={draft.icon ?? "default"} options={ICONS} onChange={(v) => (draft.icon = v as AccountIcon)} />
  </div>
{/snippet}

<div class="accounts-settings">
  <div class="header">
    <RoundButton icon="chevron-left" label="Back" onclick={() => { if (!saving) editor ? (editor = null) : onBack(); }} />
    <h1>{editor?.kind === "group" ? (savedGroup ? "Edit group" : "New group") : editor?.kind === "account" ? "Edit account" : "Accounts"}</h1>
    {#if !editor && accounts.length}
      <button class="pill-button new" onclick={() => editGroup()}>New group</button>
    {/if}
  </div>

  {#if editor}
    {@const draft = editor.draft}
    <form onsubmit={(e) => { e.preventDefault(); save(); }}>
      <div class="block fields">
        <BlockArt fill="neutral" />
        {#if editor.kind === "group"}
          {@const group = editor.draft}
          <label class="row">Name <input bind:value={group.name} maxlength="80" required /></label>
          <div class="row">
            <span>Layout</span>
            <Select label="Group layout" value={group.layout ?? "stacked"} options={LAYOUTS} onChange={(v) => (group.layout = v as AccountGroupLayout)} />
          </div>
        {:else}
          {@const pref = editor.draft}
          <label class="row">Name <input bind:value={pref.label} placeholder={selected ? fallbackAccountName(selected.snapshot) : "Account"} maxlength="80" /></label>
          <div class="row">
            <span>In Usage</span>
            <Select label="Show account in Usage" value={pref.showsInPanel == null ? "default" : String(pref.showsInPanel)} options={VISIBILITY}
              onChange={(v) => (pref.showsInPanel = v === "default" ? null : v === "true")} />
          </div>
          {#if selected}
            {@const provider = selected.snapshot.account.provider}
            {@const options = windowOptions(limitsOf(selected.snapshot.state)?.windows ?? [], pref.cardWindow ?? cardWindowId(snap.settings, provider))}
            {#if options}
              <div class="row">
                <span>Main limit</span>
                <Select label="Main limit" value={pref.cardWindow == null ? "default" : options.value}
                  options={[...VISIBILITY.slice(0, 1), ...options.options]} onChange={(v) => (pref.cardWindow = v === "default" ? null : v)} />
              </div>
            {/if}
          {/if}
        {/if}
        {@render appearance(draft)}
      </div>

      {#if editor.kind === "group"}
        {@const group = editor.draft}
        <fieldset class="block fields">
          <BlockArt fill="neutral" />
          <legend class="sr-only">Group members</legend>
          {#each [...new Set([...accounts.map((account) => account.snapshot.account.id), ...(savedGroup?.accountIDs ?? []).filter((id) => !byId.has(id))])] as id (id)}
            {@const account = byId.get(id)}
            <label class="row member">
              <input type="checkbox" checked={group.accountIDs.includes(id)} onchange={(e) => setMember(group, id, e.currentTarget.checked)} />
              <span class="names">
                <strong>{account?.name ?? missingAccountName(snap.settings, id)}</strong>
                <span class="muted">{account ? PROVIDER_NAME[account.snapshot.account.provider] : "Offline"}</span>
              </span>
            </label>
          {/each}
        </fieldset>
      {/if}

      {#if error}<p role="alert">Couldn’t save account settings. Try again.</p>{/if}
      <div class="actions">
        {#if savedGroup}
          <button type="button" class="pill-button destructive" disabled={saving} onclick={() => persist({ ...settings, groups: settings.groups.filter((g) => g.id !== savedGroup?.id) })}>Delete group</button>
        {/if}
        <button type="submit" class="pill-button prominent save" disabled={saving || (editor.kind === "group" && (!editor.draft.name.trim() || !editor.draft.accountIDs.length))}>
          {saving ? "Saving…" : "Save"}
        </button>
      </div>
    </form>
  {:else}
    {#if settings.groups.length}
      <div class="block fields">
        <BlockArt fill="neutral" />
        {#each settings.groups as group (group.id)}
          <button class="row entry" onclick={() => editGroup(group)}>
            <AccountMark icon={group.icon ?? "default"} />
            <span class="names">
              <strong>{group.name.trim() || "Account group"}</strong>
              <span class="muted">{group.accountIDs.length} {group.accountIDs.length === 1 ? "account" : "accounts"}</span>
            </span>
            <Icons name="chevron-right" size={9} />
          </button>
        {/each}
      </div>
    {/if}
    {#if accounts.length}
      <div class="block fields">
        <BlockArt fill="neutral" />
        {#each accounts as account (account.snapshot.account.id)}
          {@const { id, provider } = account.snapshot.account}
          <button class="row entry" onclick={() => editAccount(id)}>
            <AccountMark icon={account.icon} {provider} />
            <span class="names">
              <strong>{account.name}</strong>
              <span class="muted">{PROVIDER_NAME[provider]}{account.plan ? ` · ${account.plan}` : ""}{account.status !== "Connected" ? ` · ${account.status}` : ""}</span>
            </span>
            <Icons name="chevron-right" size={9} />
          </button>
        {/each}
      </div>
    {:else}
      <p class="muted">Connected accounts will appear here.</p>
    {/if}
  {/if}
</div>

<style>
  .accounts-settings, form { display: flex; flex-direction: column; gap: var(--gap); }
  .header, .row, .actions, .swatches { display: flex; align-items: center; gap: 8px; }
  .header { gap: 10px; padding-bottom: 4px; }
  h1 { font-size: 14px; font-weight: 700; }
  .new, .save { margin-left: auto; }
  .fields {
    min-width: 0;
    border: 0;
    padding: 0 12px;
    background: var(--neutral);
    box-shadow: none;
  }
  .row { justify-content: space-between; min-height: 40px; }
  .row + .row { border-top: 1px solid color-mix(in srgb, var(--text) 10%, transparent); }
  .entry { width: 100%; text-align: left; }
  .names { display: grid; flex: 1; gap: 2px; padding-block: 4px; min-width: 0; overflow-wrap: anywhere; }
  .muted { color: var(--secondary); font-size: 11px; }
  .swatches { gap: 0; }
  .swatch { display: grid; place-items: center; width: 32px; height: 40px; }
  .dot {
    display: grid;
    place-items: center;
    width: 20px;
    height: 20px;
    border-radius: var(--pill);
    box-shadow: inset 0 0 0 1px var(--hairline);
    background: var(--swatch-fill);
    color: var(--swatch-ink);
  }
  .swatch[aria-pressed="true"] .dot { outline: 1px solid var(--text); outline-offset: 2px; }
  input:not([type="checkbox"]) {
    min-width: 0;
    width: 65%;
    padding: 6px 9px;
    border: 0;
    border-radius: var(--radius-small);
    font: inherit;
    color: var(--text);
    background: var(--surface);
    user-select: text;
  }
  input::placeholder { color: var(--secondary); }
  input[type="checkbox"] { accent-color: var(--text); }
  input:focus-visible { outline: 2px solid var(--text); outline-offset: 1px; }
  .member { cursor: pointer; }
  .actions { min-height: 40px; }
  button:disabled { opacity: 0.5; cursor: default; }
  [role="alert"] { color: var(--danger); }
  .sr-only { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
</style>
