<script lang="ts">
  import { onDestroy, onMount, tick } from "svelte";
  import { PROVIDER_NAME } from "../types";
  import { proxyProviders, proxyRequest, strategies } from "../proxy";
  import type { AccountChange, ProxyAccount, ProxyProvider, ProxyView, Routing, RoutingChange, Strategy } from "../proxy";
  import CommandChip from "./CommandChip.svelte";
  import Glyph from "./Glyph.svelte";
  import RoundButton from "./RoundButton.svelte";

  let { onBack, onLogin, onView }: { onBack: () => void; onLogin: (on: boolean) => void; onView?: (view: ProxyView) => void } = $props();
  let view = $state<ProxyView>();
  let routing = $state<Routing>();
  let models = $state<string[]>();
  let accountKey = $state<string>();
  const account = $derived(view?.accounts.find((item) => item.key === accountKey));
  let address = $state("");
  let executable = $state("");
  let config = $state("");
  let key = $state("");
  let priority = $state<number>();
  let weight = $state<number>();
  let ttl = $state("");
  let strategy = $state<Strategy>();
  let affinity = $state(false);
  let busy = $state(false);
  let message = $state("");
  let login = $state("");
  let loginTimer: ReturnType<typeof setTimeout>;
  let destroyed = false;
  let dialog: HTMLDialogElement;
  let pending = $state<{ title: string; details: string; run: () => Promise<void> }>();

  const status = {
    connected: "Connected",
    notRunning: "Not running",
    starting: "Starting",
    needsKey: "Add management key",
    keyRejected: "Key rejected",
    locked: "Management locked",
    managementOff: "Management off",
    error: "Connection error",
  };
  const strategyLabels: Record<Strategy, string> = {
    "round-robin": "Round robin",
    "weighted-round-robin": "Weighted round robin",
    "fill-first": "Fill first",
  };
  const baseURL = $derived(view?.endpoint ?? "http://127.0.0.1:8317");

  async function perform(action: () => Promise<void>) {
    if (busy) return;
    busy = true;
    message = "";
    try {
      await action();
    } catch (error) {
      message = String(error);
    } finally {
      busy = false;
    }
  }

  function useRouting(next: Routing) {
    routing = next;
    strategy = next.strategy ?? undefined;
    affinity = next.affinity;
    ttl = next.ttl ?? "";
  }

  async function loadRouting() {
    useRouting(await proxyRequest("routing", {}));
  }

  /// Routing is read on connect and on an explicit refresh; other changes keep the copy already read.
  async function show(next: ProxyView, readRouting = false) {
    const endpointChanged = next.endpoint !== view?.endpoint;
    view = next;
    onView?.(next);
    if (next.status !== "connected") routing = undefined;
    else if (readRouting || endpointChanged || !routing) await loadRouting();
  }

  const refresh = (specific = false) => perform(async () => {
    await show(await proxyRequest("refresh", { address: specific ? address : undefined, config: config || undefined }), true);
  });

  function saveKey(event: SubmitEvent) {
    event.preventDefault();
    if (busy || !key.trim()) return;
    const entered = key;
    key = "";
    void perform(async () => show(await proxyRequest("storeKey", { key: entered })));
  }

  async function confirm(title: string, details: string, run: () => Promise<void>) {
    pending = { title, details, run };
    await tick();
    dialog?.showModal();
  }

  function applyConfirmation() {
    const action = pending?.run;
    dialog.close();
    if (action) void perform(action);
  }

  function changeAccount(item: ProxyAccount, title: string, change: AccountChange) {
    const details = change.kind === "delete"
      ? `CLIProxyAPI will delete ${item.label}. Sign in again to restore access.`
      : `This changes ${item.label} for every client using this proxy.`;
    void confirm(title, details, async () => {
      await show(await proxyRequest("account", { key: item.key, change }));
      if (change.kind === "delete") { accountKey = undefined; models = undefined; }
    });
  }

  function changeRouting(title: string, change: RoutingChange) {
    const etag = routing?.etag ?? null;
    void confirm(title, "This affects every client using the proxy. Its first routing write may migrate the config to the v8 format.", async () => {
      try {
        // The answer is the routing read back after the write.
        useRouting(await proxyRequest("changeRouting", { change, etag }));
      } catch (error) {
        await loadRouting().catch(() => undefined);
        throw error;
      }
    });
  }

  function selectAccount(item: ProxyAccount) {
    accountKey = item.key;
    priority = item.priority ?? undefined;
    weight = item.weight ?? undefined;
    models = undefined;
  }

  function startLogin(provider: ProxyProvider, account?: ProxyAccount) {
    if (busy) return;
    onLogin(true);
    void perform(async () => {
      try {
        await proxyRequest("startLogin", { provider, key: account?.key });
      } catch (error) {
        onLogin(false);
        throw error;
      }
      if (destroyed) {
        await proxyRequest("cancelLogin", {});
        return;
      }
      login = PROVIDER_NAME[provider];
      loginTimer = setTimeout(pollLogin, 1500);
    });
  }

  async function pollLogin() {
    try {
      const status = await proxyRequest("pollLogin", {});
      if (destroyed || !login) return;
      if (status === "waiting") loginTimer = setTimeout(pollLogin, 1500);
      else {
        login = "";
        onLogin(false);
        await refresh();
      }
    } catch (error) {
      if (!destroyed && login) message = String(error);
      login = "";
      onLogin(false);
    }
  }

  async function cancelLogin() {
    clearTimeout(loginTimer);
    login = "";
    onLogin(false);
    await proxyRequest("cancelLogin", {});
  }

  function service(command: "start" | "stop" | "restart") {
    const verb = command[0].toUpperCase() + command.slice(1);
    void confirm(`${verb} CLIProxyAPI`, command === "start"
      ? "Burn will run the selected executable with the selected config."
      : "This interrupts clients using this instance of CLIProxyAPI.", async () => {
      if (command === "start") await show(await proxyRequest("start", { executable, config }));
      else await show(await proxyRequest(command, {}));
    });
  }

  onMount(() => { void refresh(); });
  onDestroy(() => {
    destroyed = true;
    onLogin(false);
    if (login) void cancelLogin().catch(() => undefined);
  });
</script>

<div class="proxy">
  <div class="header">
    <RoundButton icon="chevron-left" label="Back to Settings" onclick={onBack} />
    <h1>CLIProxyAPI</h1>
    <button class="action refresh" disabled={busy || !!login} onclick={() => refresh()}>Refresh</button>
  </div>

  <div class="connection" aria-live="polite">
    <strong>{view ? status[view.status] : "Looking for CLIProxyAPI…"}</strong>
    {#if view?.endpoint}<span>{view.endpoint}{view.version ? ` · v${view.version}` : ""}</span>{/if}
    {#if view?.message}<p>{view.message}</p>{/if}
  </div>
  {#if message}<p class="feedback" role="alert">{message}</p>{/if}

  {#if view?.endpoint && view.status !== "notRunning" && view.status !== "starting"}
    <details open={view.status !== "connected"}>
      <summary>Management key</summary>
      <form class="stack" onsubmit={saveKey}>
        <label>Management key <input type="password" bind:value={key} autocomplete="off" spellcheck={false} /></label>
        <div class="row">
          <button type="submit" class="action primary" disabled={busy || !!login || !key.trim()}>Save key</button>
          <button type="button" class="action" disabled={busy || !!login} onclick={() => confirm(
            "Forget key", "Burn will remove the saved key from Windows Credential Manager.",
            async () => show(await proxyRequest("forgetKey", {})),
          )}>Forget</button>
        </div>
        <p>Once connected, Burn asks each account's provider for its limits through the proxy, about every 10 minutes.</p>
      </form>
    </details>
  {/if}

  {#if view?.status === "connected"}
    <section>
      <h2>Accounts</h2>
      {#each view.accounts as item (item.key)}
        <button class="account" aria-expanded={accountKey === item.key} onclick={() => accountKey === item.key ? accountKey = undefined : selectAccount(item)}>
          <Glyph provider={item.provider} size={16} />
          <span><strong>{item.label}</strong><small>{PROVIDER_NAME[item.provider]}</small></span>
          <span class="account-status">{item.status}</span>
        </button>
        {#if account?.key === item.key}
          <div class="account-detail stack">
            <div class="row">
              {#if account.requiresSignIn}
                <button class="action primary" disabled={busy || !!login} onclick={() => startLogin(item.provider, item)}>Sign in again</button>
              {/if}
              <button class="action" disabled={busy} onclick={() => perform(async () => { models = await proxyRequest("models", { key: item.key }); })}>Load models</button>
            </div>
            {#if models}<p>{models.length ? models.join(", ") : "No models returned."}</p>{/if}
            <div class="row">
              <button class="action" disabled={busy || !!login} onclick={() => changeAccount(item, item.disabled ? "Enable account" : "Disable account", { kind: item.disabled ? "enable" : "disable" })}>{item.disabled ? "Enable" : "Disable"}</button>
              <button class="action" disabled={busy || !!login} onclick={() => changeAccount(item, "Reset cooldown", { kind: "resetCooldown" })}>Reset cooldown</button>
              <button class="action" disabled={busy || !!login} onclick={() => changeAccount(item, "Release pinned sessions", { kind: "releaseSessions" })}>Release sessions</button>
              <button class="action danger" disabled={busy || !!login} onclick={() => changeAccount(item, "Delete account", { kind: "delete" })}>Delete</button>
            </div>
            <form class="row" onsubmit={(event) => {
              event.preventDefault();
              changeAccount(item, "Save account routing", { kind: "priority", priority, weight });
            }}>
              <label>Priority <input class="number" type="number" bind:value={priority} /></label>
              <label>Weight <input class="number" type="number" min="0" max="1000000" bind:value={weight} /></label>
              <button class="action" disabled={busy || !!login || (priority == null && weight == null)}>Save</button>
            </form>
          </div>
        {/if}
      {:else}
        <p>No Claude, Codex or Antigravity accounts are connected.</p>
      {/each}
      {#if view.otherAccounts}<p>Other providers on this proxy: {view.otherAccounts}</p>{/if}
      {#if login}
        <div class="row" aria-live="polite">
          <span>Finish signing in to {login} in your browser.</span>
          <button class="action" onclick={() => perform(cancelLogin)}>Cancel</button>
        </div>
      {:else}
        <div class="row">
          {#each proxyProviders as provider}
            <button class="action" disabled={busy} onclick={() => startLogin(provider)}>Add {PROVIDER_NAME[provider]}</button>
          {/each}
        </div>
      {/if}
    </section>

    <details>
      <summary>Routing</summary>
      {#if routing}
        <div class="stack">
          <label>Strategy
            <select bind:value={strategy}>
              {#if !routing.strategy}<option value={undefined}>Choose strategy</option>{/if}
              {#each strategies as option}<option value={option}>{strategyLabels[option]}</option>{/each}
            </select>
          </label>
          <button class="action" disabled={busy || !strategy || routing.strategy === strategy} onclick={() => strategy && changeRouting("Save strategy", { kind: "strategy", value: strategy })}>Save strategy</button>
          <label class="inline"><input type="checkbox" bind:checked={affinity} /> Keep sessions on one account</label>
          <button class="action" disabled={busy || affinity === routing.affinity} onclick={() => changeRouting("Save session affinity", { kind: "affinity", value: affinity })}>Save affinity</button>
          <label>Session duration <input placeholder="30m" bind:value={ttl} /></label>
          <button class="action" disabled={busy || !ttl.trim() || ttl === routing.ttl} onclick={() => changeRouting("Save session duration", { kind: "ttl", value: ttl })}>Save duration</button>
        </div>
      {:else}
        <button class="action" disabled={busy} onclick={() => perform(loadRouting)}>Load routing</button>
      {/if}
    </details>
  {/if}

  <details open={view?.status === "notRunning" || view?.status === "managementOff"}>
    <summary>Local setup</summary>
    <div class="stack">
      <p>Download CLIProxyAPI v8 for Windows and copy <code>config.example.yaml</code> from the release. Set <code>server.host</code> to <code>"127.0.0.1"</code> (empty listens on every interface), keep TLS off and <code>management.allow-remote</code> false, and set <code>management.secret-key</code>. The proxy keeps only a hash of that key after it starts, so save the key first.</p>
      <CommandChip command="https://github.com/router-for-me/CLIProxyAPI/releases" />
      <form class="stack" onsubmit={(event) => { event.preventDefault(); void refresh(true); }}>
        <label>Local address <input placeholder="127.0.0.1:8317" bind:value={address} /></label>
        <label>Config path <input placeholder="C:\CLIProxyAPI\config.yaml" bind:value={config} /></label>
        <button class="action" disabled={busy || !!login}>{address.trim() ? "Connect" : "Find proxy"}</button>
      </form>
      {#if view?.managed}
        <div class="row">
          <button class="action" disabled={busy || !!login} onclick={() => service("restart")}>Restart</button>
          <button class="action" disabled={busy || !!login} onclick={() => service("stop")}>Stop</button>
        </div>
      {:else if view?.status !== "connected"}
        <label>Executable path <input placeholder="C:\CLIProxyAPI\cli-proxy-api.exe" bind:value={executable} /></label>
        <button class="action" disabled={busy || !!login || !executable.trim() || !config.trim()} onclick={() => service("start")}>Start proxy</button>
      {/if}
    </div>
  </details>

  <details>
    <summary>Connect CLI and T3 Code</summary>
    <div class="stack">
      <p>Use a client API key from the proxy config for requests. Choose a model listed under your proxy account.</p>
      <strong>Codex and T3 Code OpenAI-compatible provider</strong>
      <CommandChip command={`${baseURL}/v1`} />
      <p>In Codex, set the provider base URL and restart the session. In T3 Code, add an OpenAI-compatible provider and paste the URL and client key.</p>
      <strong>Claude Code</strong>
      <CommandChip command={`$env:ANTHROPIC_BASE_URL = "${baseURL}"`} />
      <CommandChip command={'$env:ANTHROPIC_AUTH_TOKEN = "<client-api-key>"'} />
    </div>
  </details>
</div>

<dialog bind:this={dialog} onclose={() => (pending = undefined)}>
  <h2>{pending?.title}</h2>
  <p>{pending?.details}</p>
  <form method="dialog" class="row">
    <button class="action">Cancel</button>
    <button class="action primary" type="button" onclick={applyConfirmation}>Confirm</button>
  </form>
</dialog>

<style>
  .proxy { display: grid; gap: 12px; color: var(--text); font: 13px var(--font); }
  .header, .row, .inline { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; }
  .refresh { margin-inline-start: auto; }
  h1, h2, p { margin: 0; }
  h1 { font: 700 16px var(--font-display); }
  h2 { font: 650 13px var(--font); }
  p, small, .connection span, .account-status { color: var(--secondary); }
  p { line-height: 1.4; overflow-wrap: anywhere; }
  .feedback, .danger { color: var(--danger); }
  .connection, .stack, section { display: grid; gap: 7px; }
  section { gap: 4px; }
  section > .row { margin-top: 6px; }
  details { border-top: 1px solid var(--hairline); }
  summary { cursor: pointer; min-height: 40px; align-content: center; }
  details > .stack { padding-bottom: 5px; }
  .action, input, select {
    min-height: 32px;
    padding: 4px 10px;
    border: 1px solid var(--hairline);
    border-radius: var(--pill);
    background: var(--surface);
    color: var(--text);
    font: inherit;
  }
  .action { cursor: pointer; }
  .action:hover:not(:disabled) { background: var(--neutral); }
  .action:disabled { opacity: 0.55; cursor: default; }
  .primary, .primary:hover:not(:disabled) { background: var(--accent); color: var(--accent-ink); }
  .danger { color: var(--danger); }
  label { display: grid; gap: 3px; }
  input, select { box-sizing: border-box; max-width: 100%; }
  input[type="checkbox"] { accent-color: var(--accent); }
  .number { width: 75px; }
  .account {
    min-height: 45px;
    display: grid;
    grid-template-columns: auto minmax(0, 1fr) auto;
    align-items: center;
    gap: 8px;
    padding: 4px 6px;
    border: 0;
    border-bottom: 1px solid var(--hairline);
    background: transparent;
    color: inherit;
    text-align: start;
    font: inherit;
    cursor: pointer;
  }
  .account:hover { background: var(--neutral); }
  .account span, .account small { display: block; overflow-wrap: anywhere; }
  .account-detail { padding: 4px 6px 6px; }
  dialog {
    width: min(280px, 85%);
    max-height: 85%;
    padding: 14px;
    border: 1px solid var(--hairline);
    border-radius: var(--radius);
    background: var(--surface);
    color: var(--text);
    font: 13px var(--font);
  }
  dialog > * + * { margin-top: 9px; }
  dialog .row { justify-content: flex-end; }
  dialog::backdrop { background: color-mix(in srgb, var(--text) 20%, transparent); }
</style>
