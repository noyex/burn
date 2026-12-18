<!--
  Renders any Burn 2.0 LayoutWidget with live Burn panel components (`ProviderBlock`, `IssueRow`,
  `AccountTile`, `AccountGroupTile`, `SpendBlock`, live Usage Breakdown, honest System/Proxy slots,
  and `DefaultWidgetContent`) inside its exact scoped theme context.
-->
<script lang="ts">
  import { accountTileId, accountViews, missingAccountName } from "../accountTiles";
  import { money, tokens } from "../format";
  import { cardWindow, hasCard, pickWindow } from "../layout";
  import { BRAND } from "../level";
  import { hiddenCardWindows } from "../settings";
  import {
    DefaultWidgetContent,
    LayoutGlyph,
    type WidgetRenderContext,
  } from "../layoutEditor";
  import {
    LOGIN_COMMAND,
    PROVIDERS,
    PROVIDER_NAME,
    limitsOf,
    type CardColor,
    type CardSize,
    type Period,
    type ProviderId,
    type Snapshot,
  } from "../types";
  import AccountGroupTile from "../components/AccountGroupTile.svelte";
  import AccountMark from "../components/AccountMark.svelte";
  import AccountTile from "../components/AccountTile.svelte";
  import BlockArt from "../components/BlockArt.svelte";
  import CommandChip from "../components/CommandChip.svelte";
  import Glyph from "../components/Glyph.svelte";
  import IssueRow from "../components/IssueRow.svelte";
  import ProviderBlock from "../components/ProviderBlock.svelte";
  import ScopedTheme from "../components/ScopedTheme.svelte";
  import SpendBlock from "../components/SpendBlock.svelte";
  import SystemMetricCard from "./SystemMetricCard.svelte";
  import {
    isKnownGroupLayout,
    mapAccountIconToLayoutIcon,
    resolveGroupMembers,
    type PanelExternalDataProvider,
  } from "./catalog";
  import {
    resolveWidgetInstanceScope,
    resolveWidgetTypeScope,
  } from "./scopes";

  let {
    ctx,
    snap,
    hostData,
    onPeriod,
    onManageAccounts,
    onOpenGroupDetail,
  }: {
    ctx: WidgetRenderContext;
    snap: Snapshot;
    hostData?: PanelExternalDataProvider;
    onPeriod: (period: Period) => void;
    onManageAccounts?: () => void;
    onOpenGroupDetail?: (groupId: string) => void;
  } = $props();

  const CARD_COLOR_SET = new Set<string>(["coral", "mono", "lavender", "sky"]);

  const typeScope = $derived(resolveWidgetTypeScope(ctx.widget.kind));
  const instanceScope = $derived(resolveWidgetInstanceScope(ctx.widget));
  const hasExplicitSurface = $derived(ctx.widget.options?.customSurfaceToken === true);
  const customTitle = $derived(
    ctx.widget.options?.customTitle === true && ctx.widget.title?.trim()
      ? ctx.widget.title.trim()
      : undefined,
  );

  // Provider resolution
  const providerId = $derived<ProviderId | null>(
    ctx.widget.source.domain === "provider" && PROVIDERS.includes(ctx.widget.source.targetId as ProviderId)
      ? (ctx.widget.source.targetId as ProviderId)
      : null,
  );

  const providerCardSize = $derived.by<CardSize>(() => {
    if (ctx.frame.h <= 1 || ctx.canonicalFrame.h <= 1 || ctx.display.density === "minimal") return "s";
    if (ctx.canonicalFrame.w >= 9 && ctx.canonicalFrame.h >= 3) return "l";
    if (ctx.widget.options?.legacySize === "l" && ctx.canonicalFrame.w >= 9) return "l";
    return "m";
  });

  const providerCardColor = $derived.by<CardColor>(() => {
    if (CARD_COLOR_SET.has(ctx.surfaceToken)) return ctx.surfaceToken as CardColor;
    if (providerId) return snap.settings.cardColors[providerId] ?? BRAND[providerId];
    return "coral";
  });

  // Live account & group lookup from #57
  const allAccounts = $derived(accountViews(snap));
  const liveAccount = $derived(
    ctx.widget.source.domain === "account"
      ? (allAccounts.find((a) => a.snapshot.account.id === ctx.widget.source.targetId) ?? null)
      : null,
  );
  const effectiveAccount = $derived.by(() => {
    if (!liveAccount) return null;
    const scope = ctx.widget.source.scope;
    const limits = limitsOf(liveAccount.snapshot.state);
    if (!limits || !scope || scope === "account-default") return liveAccount;
    const picked = pickWindow(scope, limits);
    if (!picked || picked.id === liveAccount.main?.id) return liveAccount;
    return {
      ...liveAccount,
      main: picked,
      windows: [picked, ...liveAccount.windows.filter((w) => w.id !== picked.id)],
    };
  });

  const liveGroup = $derived(
    ctx.widget.source.domain === "accountGroup"
      ? (snap.settings.accountSettings.groups.find((g) => g.id === ctx.widget.source.targetId) ?? null)
      : null,
  );
  const liveGroupMembers = $derived(liveGroup ? resolveGroupMembers(snap, liveGroup) : []);
  const groupLayoutOverride = $derived(
    isKnownGroupLayout(ctx.widget.source.scope) ? ctx.widget.source.scope : undefined,
  );

  const offlineAccountPref = $derived(
    ctx.widget.source.domain === "account"
      ? snap.settings.accountSettings.preferences[ctx.widget.source.targetId]
      : undefined,
  );
  const offlineAccountProvider = $derived<ProviderId | undefined>(
    ctx.widget.source.domain === "account"
      ? PROVIDERS.find((p) => ctx.widget.source.targetId.startsWith(`${p}/`))
      : undefined,
  );
  const offlineAccountName = $derived(
    customTitle ??
      (ctx.widget.source.domain === "account"
        ? missingAccountName(snap.settings, ctx.widget.source.targetId)
        : ctx.widget.title ?? "Account"),
  );
  const offlineAccountSurface = $derived(
    hasExplicitSurface
      ? ctx.surfaceToken
      : (offlineAccountPref?.color ?? (offlineAccountProvider ? snap.settings.cardColors[offlineAccountProvider] ?? BRAND[offlineAccountProvider] : "neutral")),
  );
  const offlineAccountUsesInk = $derived(
    offlineAccountSurface === "coral" ||
      offlineAccountSurface === "mono" ||
      offlineAccountSurface === "lavender" ||
      offlineAccountSurface === "sky" ||
      offlineAccountSurface === "accent",
  );

  // Usage breakdown data
  const usageRows = $derived.by(() => {
    const usage = snap.usage;
    if (!usage || usage.cost <= 0) return [];
    return PROVIDERS.filter((p) => (usage.byProvider[p] ?? 0) > 0)
      .map((p) => ({
        provider: p,
        cost: usage.byProvider[p] ?? 0,
        share: Math.round(((usage.byProvider[p] ?? 0) / usage.cost) * 100),
      }))
      .sort((a, b) => b.cost - a.cost);
  });

  // External telemetry checks (honest unavailable state when no provider is wired)
  const externalSystemReading = $derived(
    ctx.widget.source.domain === "system"
      ? (hostData?.resolveSystemMetric?.(ctx.widget.source.targetId, ctx.widget.source.scope) ?? null)
      : null,
  );
  const externalProxyReading = $derived(
    ctx.widget.source.domain === "proxy"
      ? (hostData?.resolveProxyStatus?.(ctx.widget.source.targetId, ctx.widget.source.scope) ?? null)
      : null,
  );
</script>

<ScopedTheme
  widgetType={typeScope.widgetType}
  widgetTypeFallback={typeScope.widgetTypeFallback}
  widgetInstance={instanceScope.widgetInstance}
  widgetInstanceFallback={instanceScope.widgetInstanceFallback}
>
  {#if (ctx.widget.kind === "providerCard" || ctx.widget.kind === "providerTile") && providerId}
    {@const connected = snap.connected.includes(providerId)}
    {@const limitState = snap.limits[providerId] ?? { state: "loading" as const }}
    {@const limits = limitsOf(limitState)}
    {#if !connected}
      <div class="block status-card neutral-fill">
        <BlockArt fill="neutral" />
        <div class="status-head">
          <Glyph provider={providerId} size={12} />
          <strong>{customTitle ?? PROVIDER_NAME[providerId]}</strong>
          <span class="status-pill">Not signed in</span>
        </div>
        {#if !ctx.compact}
          <CommandChip command={LOGIN_COMMAND[providerId]} />
        {/if}
      </div>
    {:else if hasCard(snap, providerId)}
      {@const primary = limits
        ? ctx.widget.source.scope && ctx.widget.source.scope !== "default"
          ? pickWindow(ctx.widget.source.scope, limits)
          : cardWindow(snap, limits)
        : null}
      {@const hiddenWins = Array.isArray(ctx.widget.options?.hiddenWindows)
        ? (ctx.widget.options.hiddenWindows as string[])
        : hiddenCardWindows(snap.settings, providerId)}
      <ProviderBlock
        provider={providerId}
        state={limitState}
        {primary}
        size={providerCardSize}
        color={providerCardColor}
        surfaceOverride={CARD_COLOR_SET.has(ctx.surfaceToken) ? undefined : ctx.surfaceToken}
        usesInkVar={ctx.usesInkVar}
        hidden={hiddenWins}
        {customTitle}
        inheritScope={true}
      />
    {:else}
      <div class="issue-wrap">
        <IssueRow provider={providerId} state={limitState} />
      </div>
    {/if}
  {:else if ctx.widget.kind === "accountCard" || ctx.widget.source.domain === "account"}
    {#if effectiveAccount?.main}
      <!-- One account reads like a provider card: big number, meter, sized by its cell. -->
      {@const provider = effectiveAccount.snapshot.account.provider}
      {@const pref = snap.settings.accountSettings.preferences[effectiveAccount.snapshot.account.id]}
      <ProviderBlock
        {provider}
        state={effectiveAccount.snapshot.state}
        primary={effectiveAccount.main}
        size={providerCardSize}
        color={effectiveAccount.color}
        surfaceOverride={hasExplicitSurface ? ctx.surfaceToken : undefined}
        usesInkVar={ctx.usesInkVar}
        hidden={pref?.hiddenCardWindows ?? hiddenCardWindows(snap.settings, provider)}
        customTitle={customTitle ?? effectiveAccount.name}
        inheritScope={true}
      />
    {:else if effectiveAccount}
      <AccountTile
        account={effectiveAccount}
        variant={ctx.frame.h <= 1 || ctx.display.density === "minimal" ? "compact" : "tile"}
        topLevel={true}
        surfaceOverride={hasExplicitSurface ? ctx.surfaceToken : undefined}
        usesInkVar={ctx.usesInkVar}
        titleOverride={customTitle}
        fillHeight={true}
      />
    {:else}
      <!-- Offline account keeps its exact widget ID, placement, and managed style. -->
      <div
        class="block status-card offline-account"
        style:--fill="var(--{offlineAccountSurface})"
        style:--ink={offlineAccountUsesInk ? `var(--${offlineAccountSurface}-ink)` : "var(--text)"}
        data-usage-tile={accountTileId(ctx.widget.source.targetId)}
        data-account-id={ctx.widget.source.targetId}
        data-offline="true"
        role="group"
        aria-label={offlineAccountName}
      >
        <BlockArt fill={offlineAccountSurface} />
        <div class="status-head">
          <span class="offline-mark">
            <AccountMark icon={offlineAccountPref?.icon ?? "default"} provider={offlineAccountProvider} />
          </span>
          <span class="status-names">
            <strong>{offlineAccountName}</strong>
            <span class="muted">{offlineAccountProvider ? PROVIDER_NAME[offlineAccountProvider] : "Account"} · Offline</span>
          </span>
          <span class="status-pill">Offline</span>
        </div>
      </div>
    {/if}
  {:else if ctx.widget.kind === "accountGroupSummary" || ctx.widget.source.domain === "accountGroup"}
    {#if liveGroup}
      <AccountGroupTile
        group={liveGroup}
        members={liveGroupMembers}
        surfaceOverride={hasExplicitSurface ? ctx.surfaceToken : undefined}
        usesInkVar={ctx.usesInkVar}
        titleOverride={customTitle}
        layoutOverride={groupLayoutOverride}
        fillHeight={true}
        onOpenDetail={ctx.editing ? undefined : onOpenGroupDetail}
      />
    {:else}
      <!-- Preserves placement if a referenced group was removed or is unavailable. -->
      <div class="block status-card neutral-fill" data-offline="true">
        <BlockArt fill="neutral" />
        <div class="status-head">
          <LayoutGlyph name={mapAccountIconToLayoutIcon("default", "users")} size={14} />
          <span class="status-names">
            <strong>{customTitle ?? ctx.widget.title ?? "Account group"}</strong>
            <span class="muted">Group unavailable</span>
          </span>
        </div>
        {#if onManageAccounts && !ctx.editing}
          <button type="button" class="pill-button" onclick={onManageAccounts}>Manage accounts</button>
        {/if}
      </div>
    {/if}
  {:else if ctx.widget.kind === "spendSummary" || ctx.widget.source.domain === "spend"}
    {#if snap.hasUsage}
      <SpendBlock
        usage={snap.usage}
        error={snap.usageError}
        period={snap.period}
        {onPeriod}
        {customTitle}
        inheritScope={true}
      />
    {:else if snap.importPercent != null}
      <div class="block importing-card">
        <BlockArt fill="accent" />
        <span class="import-title">{customTitle ?? "Spent"}</span>
        <span class="import-sub">Importing usage from local session logs…</span>
        <div class="progress"><div style:width="{snap.importPercent}%"></div></div>
      </div>
    {:else}
      <div class="block status-card accent-fill">
        <BlockArt fill="accent" />
        <div class="status-head">
          <strong>{customTitle ?? "Spent"}</strong>
        </div>
        <span class="muted">{snap.usageError ?? "No session spend recorded yet"}</span>
      </div>
    {/if}
  {:else if ctx.widget.kind === "usageBreakdown" || ctx.widget.source.domain === "usage"}
    <div
      class="block breakdown-card"
      style:--fill="var(--{ctx.surfaceToken})"
      style:--ink={ctx.usesInkVar ? `var(--${ctx.surfaceToken}-ink)` : "var(--text)"}
    >
      <BlockArt fill={ctx.surfaceToken} />
      <div class="status-head">
        <strong>{customTitle ?? ctx.widget.title ?? "Usage Breakdown"}</strong>
        {#if snap.usage}
          <span class="muted tabular">{tokens(snap.usage.tokens)} tokens</span>
        {/if}
      </div>
      {#if usageRows.length > 0}
        <div class="breakdown-list">
          {#each usageRows as row (row.provider)}
            <div class="breakdown-row">
              <span class="breakdown-name">
                <Glyph provider={row.provider} size={11} />
                <span>{PROVIDER_NAME[row.provider]}</span>
              </span>
              <span class="breakdown-val tabular">{money(row.cost)} · {row.share}%</span>
            </div>
            <div class="breakdown-bar" aria-hidden="true">
              <div class="breakdown-fill" style:width="{row.share}%"></div>
            </div>
          {/each}
        </div>
      {:else}
        <span class="muted">{snap.usageError ?? "No token usage recorded for this period"}</span>
      {/if}
    </div>
  {:else if ctx.widget.source.domain === "system"}
    <SystemMetricCard {ctx} reading={externalSystemReading} title={customTitle ?? ctx.widget.title} />
  {:else if ctx.widget.source.domain === "proxy" && !externalProxyReading}
    <div
      class="block status-card telemetry-empty"
      style:--fill="var(--{ctx.surfaceToken})"
      style:--ink={ctx.usesInkVar ? `var(--${ctx.surfaceToken}-ink)` : "var(--text)"}
      data-telemetry-unavailable="proxy"
    >
      <BlockArt fill={ctx.surfaceToken} />
      <div class="status-head">
        <LayoutGlyph name={ctx.display.icon ?? "server"} size={13} />
        <strong>{customTitle ?? ctx.widget.title ?? "CLI Proxy"}</strong>
      </div>
      <div class="telemetry-val tabular">--</div>
      <span class="muted wrap">Not connected</span>
    </div>
  {:else}
    <DefaultWidgetContent {ctx} />
  {/if}
</ScopedTheme>

<style>
  .issue-wrap {
    height: 100%;
    display: flex;
    flex-direction: column;
    justify-content: center;
  }
  .status-card {
    display: flex;
    flex-direction: column;
    justify-content: space-between;
    gap: 6px;
    height: 100%;
    width: 100%;
    overflow: hidden;
  }
  .neutral-fill {
    background: color-mix(in srgb, var(--neutral) calc(var(--surface-opacity) * 100%), transparent);
    color: var(--text);
  }
  .accent-fill {
    background: color-mix(in srgb, var(--accent) calc(var(--surface-opacity) * 100%), transparent);
    color: var(--accent-ink);
  }
  .offline-account,
  .breakdown-card,
  .telemetry-empty {
    background: color-mix(in srgb, var(--fill) calc(var(--surface-opacity) * 100%), transparent);
    color: var(--ink);
  }
  .status-head {
    display: flex;
    align-items: center;
    gap: 7px;
    min-width: 0;
  }
  .status-head strong {
    font-size: calc(12px * var(--type-scale));
    font-weight: var(--font-weight-strong);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .status-names {
    display: flex;
    flex-direction: column;
    min-width: 0;
    flex: 1;
    line-height: 1.25;
  }
  .offline-mark {
    display: grid;
    place-items: center;
    width: 24px;
    height: 24px;
    flex: none;
    border-radius: var(--radius-small);
    background: color-mix(in srgb, currentColor 12%, transparent);
  }
  .status-pill {
    margin-left: auto;
    font-size: calc(10px * var(--type-scale));
    font-weight: var(--font-weight-strong);
    padding: 1px 6px;
    border-radius: var(--pill);
    background: color-mix(in srgb, currentColor 14%, transparent);
    white-space: nowrap;
  }
  .muted {
    font-size: calc(10.5px * var(--type-scale));
    opacity: 0.72;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .muted.wrap {
    white-space: normal;
    line-height: 1.25;
  }
  .telemetry-val {
    font-family: var(--font-display);
    font-weight: var(--font-display-weight);
    font-size: calc(24px * var(--display-scale));
    line-height: 1;
    opacity: 0.5;
  }
  .importing-card {
    display: flex;
    flex-direction: column;
    justify-content: center;
    gap: var(--item-gap);
    height: 100%;
    background: color-mix(in srgb, var(--accent) calc(var(--surface-opacity) * 100%), transparent);
    color: var(--accent-ink);
    font-size: calc(11px * var(--type-scale));
  }
  .import-title {
    font-weight: var(--font-weight-strong);
  }
  .import-sub {
    opacity: 0.8;
  }
  .progress {
    height: var(--meter-thickness);
    border-radius: var(--meter-radius);
    background: color-mix(in srgb, var(--meter-track) calc(var(--meter-track-opacity) * 100%), transparent);
    overflow: hidden;
  }
  .progress div {
    height: 100%;
    background: var(--meter-fill);
    transition: width var(--motion-slow) var(--ease-out);
  }
  .breakdown-card {
    display: flex;
    flex-direction: column;
    gap: 7px;
    height: 100%;
    overflow: hidden auto;
    scrollbar-width: thin;
  }
  .breakdown-list {
    display: flex;
    flex-direction: column;
    gap: 5px;
  }
  .breakdown-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    font-size: calc(11px * var(--type-scale));
  }
  .breakdown-name {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    font-weight: var(--font-weight-strong);
  }
  .breakdown-val {
    opacity: 0.8;
  }
  .breakdown-bar {
    height: 4px;
    border-radius: var(--pill);
    background: color-mix(in srgb, currentColor 16%, transparent);
    overflow: hidden;
  }
  .breakdown-fill {
    height: 100%;
    border-radius: var(--pill);
    background: currentColor;
  }
</style>
