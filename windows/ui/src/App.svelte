<!-- The panel (PopoverView.swift): Burn 2.0 layout workspace, live provider/account/spend cards, Theme Studio, and footer. -->
<script lang="ts">
  import { onMount } from "svelte";
  import {
    contentResized,
    deleteCreatedTheme,
    getState,
    hidePanel,
    installUpdate,
    isTauri,
    onPanel,
    onState,
    onBurnFileOpened,
    pickBurnFile,
    previewThemeJson,
    quit,
    readThemeJson,
    saveBurnFile,
    saveThemeNew,
    setAccountSettings,
    setBarConfig,
    setLaunchAtLogin,
    setPeriod,
    setSettings,
    setTheme,
    shelfCopy,
    shelfDelete,
    takePendingBurnFile,
  } from "./lib/api";
  import { BURN_FILE_FORMAT } from "./lib/burnFile";
  import {
    BurnImportModal,
    applyPendingBurnImport,
    createBurnImportQueue,
    prepareLayoutBurnExport,
    prepareProfileBurnExport,
    prepareThemeBurnExport,
    prepareTileStyleBurnExport,
    suggestedBurnFileName,
    summarizeBurnIssues,
    type BurnImportFailure,
    type BurnOutcomeNotice,
    type BurnTileTarget,
    type BurnWorkspaceActions,
    type PendingBurnImport,
  } from "./lib/burnFileIntegration";
  import type { LayoutProfile, LayoutWidget } from "./lib/layoutEngine";
  import type { ThemeDocument } from "./lib/themeStudio";
  import { appearance, setAppearanceMode } from "./lib/appearance.svelte";
  import { clock, setClockActive } from "./lib/clock.svelte";
  import { demoCurrentThemeState, demoLookOf, demoTheme, demoUsage, refreshDemoBar } from "./lib/demo";
  import { synced } from "./lib/format";
  import {
    createLayoutEditorController,
    createLocalStorageLayoutAdapter,
    createMemoryLayoutAdapter,
    loadLayoutState,
    type LayoutEditorController,
  } from "./lib/layoutEditor";
  import { pageIn, pageOut, previewIn } from "./lib/motion";
  import {
    PanelWorkspaceHost,
    buildLivePanelCatalog,
    buildThemeStudioScopeCatalog,
    createInitialPanelDocument,
    reconcileSnapshotWithDocument,
    syncSettingsChangeToDocument,
  } from "./lib/panelHost";
  import { setPatternsActive } from "./lib/patternCanvas";
  import { resolveProxyStatusReading } from "./lib/proxyMetrics";
  import { setShelfExpanded, setTab } from "./lib/settings";
  import { computeSystemRequest } from "./lib/systemMetrics";
  import { createReactiveSystemMetrics } from "./lib/systemMetricsStore.svelte";
  import { applyTheme } from "./lib/theme.svelte";
  import { tip } from "./lib/tip.svelte";
  import type {
    AccountSettings,
    BarConfig,
    Period,
    ProviderId,
    ProxyView,
    Settings,
    ShelfItem,
    Snapshot,
    ThemeLook,
  } from "./lib/types";
  import BlockArt from "./lib/components/BlockArt.svelte";
  import RoundButton from "./lib/components/RoundButton.svelte";
  import SettingsView from "./lib/components/SettingsView.svelte";
  import ShareButton from "./lib/components/ShareButton.svelte";
  import Tip from "./lib/components/Tip.svelte";

  let snap = $state<Snapshot | null>(null);
  let controller = $state<LayoutEditorController | null>(null);
  /** True while the panel window is open; drives on-demand system sampling. */
  let panelOpen = $state(false);
  /** False while the panel is closed, so the content animates in on every open. */
  let visible = $state(false);
  /** Last cached proxy view updated inside browser demo settings (in Tauri, `snap.proxy` is authoritative). */
  let demoProxyOverride = $state<ProxyView | null>(null);
  /** Shared on-demand Windows system metrics sampler + cached CLIProxyAPI status via PanelExternalDataProvider. */
  const systemMetrics = createReactiveSystemMetrics();
  const hostData = systemMetrics.asProvider({
    currentSnapshot: () => snap,
    resolveProxyStatus: (targetId, scope) =>
      resolveProxyStatusReading(isTauri ? snap?.proxy : (demoProxyOverride ?? snap?.proxy), targetId, scope),
  });
  let root: HTMLDivElement | undefined = $state();
  let content: HTMLDivElement | undefined = $state();
  let view = $state<"workspace" | "settings">("workspace");
  /** The provider page open in settings. */
  let settingsProvider = $state<ProviderId | null>(null);
  let showingProxy = $state(false);
  let proxyLogin = $state(false);
  /** The theme page is open; the panel stands next to it as a live preview. */
  let pickingTheme = $state(false);
  let pickingAccounts = $state(false);
  let showingBurnFiles = $state(false);
  /** Portable `.burn` import preview / error / export status state. */
  // The portable importer clones its payload. Keep decoded JSON free of reactive proxies.
  let pendingBurnImport = $state.raw<PendingBurnImport | null>(null);
  let burnImportFailure = $state<BurnImportFailure | null>(null);
  let burnImportBusy = $state(false);
  let burnNotice = $state<BurnOutcomeNotice | null>(null);
  let burnError = $state<string | null>(null);
  let burnFileInput: HTMLInputElement | undefined = $state();
  let browserImportTargetTile = $state<BurnTileTarget | null>(null);
  /** Paths of the selected screenshots. */
  let selection = $state<string[]>([]);
  let confirmingClear = $state(false);
  let copiedSelection = $state(false);
  let actionToast = $state<string | null>(null);
  let clearTimer: ReturnType<typeof setTimeout> | undefined;
  let copiedTimer: ReturnType<typeof setTimeout> | undefined;
  let toastTimer: ReturnType<typeof setTimeout> | undefined;

  const USAGE_WIDTH = 304;
  const STUDIO_WIDTH = 328;
  const PREVIEW_GAP = 14;
  const EXPANDED_WIDTH = 644;

  const isShelfScreen = $derived(controller?.isShelfScreen ?? false);
  const shelfExpanded = $derived(
    controller?.isShelfScreen
      ? (controller.activeScreen.shelf?.expanded ?? snap?.settings.shelfExpanded ?? false)
      : (snap?.settings.shelfExpanded ?? false),
  );
  const isEditing = $derived(controller?.editing ?? false);
  const workspaceWidth = $derived.by(() => {
    const base = controller?.panelWidth ?? USAGE_WIDTH;
    if (isShelfScreen && shelfExpanded) return Math.max(base, EXPANDED_WIDTH);
    return base;
  });
  const previewWidth = $derived(Math.min(workspaceWidth, 440));
  const burnImportOpen = $derived(pendingBurnImport !== null || burnImportFailure !== null);
  const previewShown = $derived(view === "settings" && pickingTheme);
  const contentWidth = $derived(
    burnImportOpen
      ? 340
      : view === "settings"
        ? previewShown
          ? STUDIO_WIDTH + previewWidth + PREVIEW_GAP
          : USAGE_WIDTH
        : workspaceWidth,
  );

  const workspaceRow = $derived(!isShelfScreen && !isEditing);
  const shelfRow = $derived(isShelfScreen && !isEditing);
  const editRow = $derived(isEditing);
  const selectedItems = $derived<ShelfItem[]>(snap ? snap.shelf.filter((i) => selection.includes(i.path)) : []);

  const scopeCatalog = $derived(
    controller && snap ? buildThemeStudioScopeCatalog(controller.document, snap) : undefined,
  );

  /** Shows the change right away, syncs canonical layout widgets, and hands settings to the app. */
  function commit(next: Settings) {
    if (!snap) return;
    const prev = snap.settings;
    snap = { ...snap, settings: next };
    setSettings(next);
    if (controller) {
      controller.reconcileDocument((doc) =>
        reconcileSnapshotWithDocument(syncSettingsChangeToDocument(doc, prev, next), snap!),
      );
      controller.setCatalog(buildLivePanelCatalog(snap, controller.document, hostData));
    }
  }

  async function commitAccountSettings(next: AccountSettings) {
    await setAccountSettings(next);
    if (!snap) return;
    const withSettings: Snapshot = {
      ...snap,
      settings: { ...snap.settings, accountSettings: next },
    };
    const updated = isTauri ? withSettings : refreshDemoBar(withSettings);
    snap = updated;
    if (controller) {
      controller.reconcileDocument((doc) => reconcileSnapshotWithDocument(doc, updated));
      controller.setCatalog(buildLivePanelCatalog(updated, controller.document, hostData));
    }
  }

  function openSettingsSection(section: "general" | "providers" | "accounts" | "themes" | "layout" = "general") {
    controller?.setEditing(false);
    settingsProvider = null;
    pickingTheme = section === "themes";
    pickingAccounts = section === "accounts";
    view = "settings";
  }

  function manageAccounts() {
    openSettingsSection("accounts");
  }

  function startEditing() {
    view = "workspace";
    pickingTheme = false;
    pickingAccounts = false;
    settingsProvider = null;
    controller?.setEditing(true);
  }

  function flashAction(message: string) {
    actionToast = message;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => (actionToast = null), 2200);
  }

  /** The custom taskbar widget is saved on its own; the preview comes back in the next snapshot. */
  function commitBar(next: BarConfig) {
    if (!snap) return;
    const updated = { ...snap, settings: { ...snap.settings, bar: next } };
    snap = isTauri ? updated : refreshDemoBar(updated);
    if (isTauri) setBarConfig(next);
  }

  // MARK: - Portable .burn Export & Import

  const burnImportQueue = createBurnImportQueue({
    takePending: takePendingBurnFile,
    isBusy: () => burnImportBusy,
    onChange: (state) => {
      pendingBurnImport = state.pending;
      burnImportFailure = state.failure;
    },
  });

  function openBurnContent(content: string, fileName: string, targetTile: BurnTileTarget | null = null) {
    burnError = null;
    burnImportQueue.openContent(content, fileName, targetTile);
  }

  function openBurnPayload(payload: { fileName: string; content: string | null; error: string | null }, targetTile: BurnTileTarget | null = null) {
    burnError = null;
    burnImportQueue.openPayload(payload, targetTile);
  }

  function drainPendingOsBurnFile() {
    return burnImportQueue.drain();
  }

  async function handleImportBurnPicker(targetTile: BurnTileTarget | null = null) {
    burnError = null;
    if (isTauri) {
      try {
        const payload = await pickBurnFile();
        if (payload) openBurnPayload(payload, targetTile);
      } catch (err) {
        burnError = err instanceof Error ? err.message : "Could not open .burn file picker.";
      }
      return;
    }
    browserImportTargetTile = targetTile;
    burnFileInput?.click();
  }

  async function onBrowserBurnFilePicked(e: Event) {
    const input = e.currentTarget as HTMLInputElement;
    const file = input.files?.[0];
    input.value = "";
    const target = browserImportTargetTile;
    browserImportTargetTile = null;
    if (!file) return;
    if (file.size > BURN_FILE_FORMAT.maxBytes) {
      burnImportQueue.openFailure(file.name, `File is larger than ${BURN_FILE_FORMAT.maxBytes} bytes.`);
      return;
    }
    const text = await file.text();
    openBurnContent(text, file.name, target);
  }

  async function runBurnExport(
    fallbackStem: string,
    build: () => Promise<ReturnType<typeof prepareLayoutBurnExport>>,
  ) {
    burnError = null;
    try {
      const result = await build();
      const suggested = suggestedBurnFileName(result.document.name, fallbackStem);
      const saved = await saveBurnFile(suggested, result.text);
      if (!saved) return;
      const omissions = summarizeBurnIssues(result.issues, "export");
      burnNotice = { title: `Exported ${saved.fileName}`, omissions };
      const suffix = omissions.length > 0 ? ` (${omissions.length} omitted)` : "";
      flashAction(`Exported ${saved.fileName}${suffix}`);
    } catch (err) {
      const message = err instanceof Error ? err.message : "Could not export .burn file.";
      burnError = message;
      flashAction(message);
    }
  }

  async function handleExportBurnThemeDoc(doc: ThemeDocument, name?: string) {
    await runBurnExport(name ?? "burn-theme", async () => prepareThemeBurnExport(doc, name));
  }

  async function handleExportBurnThemeById(themeId: string) {
    await runBurnExport(themeId, async () => {
      const doc = await readThemeJson(themeId);
      const title = snap?.theme.available.find((t) => t.id === themeId)?.title ?? themeId;
      return prepareThemeBurnExport(doc, title);
    });
  }

  async function handleExportBurnLayout() {
    if (!controller || !snap) return;
    const doc = controller.document;
    const currentSnap = snap;
    await runBurnExport("burn-layout", async () => prepareLayoutBurnExport(doc, currentSnap));
  }

  async function handleExportBurnProfile(profile: LayoutProfile, includeTheme: boolean) {
    if (!snap) return;
    const currentSnap = snap;
    await runBurnExport(profile.name, async () => {
      let themeDoc: ThemeDocument | null = null;
      if (includeTheme) {
        const themeId = profile.themeRef?.themeId ?? selectedTheme;
        if (themeId && themeId !== "default") {
          themeDoc = await readThemeJson(themeId);
        }
      }
      return prepareProfileBurnExport(profile, themeDoc, currentSnap, profile.name);
    });
  }

  async function handleExportBurnTileStyle(widget: LayoutWidget) {
    const themeId = controller?.activeProfile.themeRef?.themeId ?? selectedTheme;
    const fallbackToken = widget.kind === "spendSummary" ? "accent" : "neutral";
    await runBurnExport("tile-style", async () => {
      let activeDoc: ThemeDocument | null = null;
      if (themeId) {
        try {
          activeDoc = await readThemeJson(themeId);
        } catch {
          activeDoc = null;
        }
      }
      return prepareTileStyleBurnExport(widget, activeDoc, fallbackToken);
    });
  }

  function handleCancelBurnImport() {
    if (burnImportBusy) return;
    void burnImportQueue.cancel();
  }

  async function handleConfirmBurnImport() {
    const current = pendingBurnImport;
    if (!current || !controller || !snap || burnImportBusy) return;
    burnImportBusy = true;
    let applied = false;
    try {
      const initialSnap = snap;
      const notice = await applyPendingBurnImport(current, {
        controller,
        snap: initialSnap,
        getSnap: () => snap ?? initialSnap,
        selectedThemeId: selectedTheme,
        readThemeJson,
        saveThemeNew,
        deleteTheme: deleteCreatedTheme,
        onThemeSaved: handleThemeSaved,
      });
      applied = true;
      burnNotice = notice;
      flashAction(notice.title);
    } catch (err) {
      burnImportQueue.updatePending({
        ...current,
        applyError: err instanceof Error ? err.message : "Could not import .burn file.",
      });
    } finally {
      burnImportBusy = false;
      if (applied) {
        void burnImportQueue.completeCurrent();
      }
    }
  }

  const burnWorkspaceActions: BurnWorkspaceActions = {
    exportLayout: () => {
      void handleExportBurnLayout();
    },
    exportProfile: (profile, includeTheme) => {
      void handleExportBurnProfile(profile, includeTheme);
    },
    exportTileStyle: (widget) => {
      void handleExportBurnTileStyle(widget);
    },
    importBurnFile: (targetTile = null) => {
      void handleImportBurnPicker(targetTile);
    },
  };

  /** The theme just picked, until the app reports it: snapshots sent meanwhile still name the old one. */
  let pickedTheme = $state<string | null | undefined>(undefined);
  /** Temporary live preview look from Theme Studio hover or draft editing. */
  let previewLook = $state<ThemeLook | null>(null);
  /** Optional profile-level theme look when the active profile overrides the app theme. */
  let profileLook = $state<ThemeLook | null>(null);
  const profileLookCache = new Map<string, ThemeLook>();
  let profileLookSeq = 0;

  const selectedTheme = $derived(snap && pickedTheme !== undefined ? pickedTheme : (snap?.theme.selected ?? null));
  const activeProfileThemeRefId = $derived(controller?.activeProfile.themeRef?.themeId?.trim() || null);

  /** Marks the pick at once; the look follows when the app has read the file. */
  function pickTheme(id: string | null) {
    if (!snap) return;
    previewLook = null;
    if (isTauri) {
      pickedTheme = id;
      setTheme(id).catch(() => (pickedTheme = undefined));
    } else {
      snap = { ...snap, theme: demoTheme(id) };
    }
  }

  function handleThemeSaved(id: string) {
    if (!snap) return;
    previewLook = null;
    profileLookCache.clear();
    if (isTauri) {
      pickedTheme = id;
    } else {
      snap = { ...snap, theme: demoCurrentThemeState() };
    }
  }

  function handleStudioScopeFocus(focus: { screenId?: string; widgetInstanceId?: string }) {
    if (!controller || !focus.screenId) return;
    if (controller.screens.some((s) => s.id === focus.screenId)) {
      controller.switchScreen(focus.screenId);
    }
  }

  // Keep Day / Night / System appearance synced with settings.
  let appearanceUrlLocked = typeof location !== "undefined" && new URLSearchParams(location.search).has("appearance");
  $effect(() => {
    const mode = snap?.settings.appearance;
    if (!mode) return;
    if (appearanceUrlLocked) {
      appearanceUrlLocked = false;
      if (!isTauri && snap) snap = { ...snap, settings: { ...snap.settings, appearance: appearance.mode } };
      return;
    }
    setAppearanceMode(mode);
  });

  // Resolve profile-level theme override whenever switching profiles or editing profile theme.
  $effect(() => {
    const themeRefId = activeProfileThemeRefId;
    const seq = ++profileLookSeq;
    if (!themeRefId) {
      profileLook = null;
      return;
    }
    const targetId = themeRefId === "default" ? null : themeRefId;
    if (!isTauri) {
      profileLook = demoLookOf(targetId);
      return;
    }
    const cacheKey = targetId ?? "__default__";
    const cached = profileLookCache.get(cacheKey);
    if (cached) {
      profileLook = cached;
      return;
    }
    readThemeJson(targetId)
      .then((raw) => previewThemeJson(raw, targetId))
      .then((preview) => {
        profileLookCache.set(cacheKey, preview.look);
        if (seq === profileLookSeq) profileLook = preview.look;
      })
      .catch(() => {
        if (seq === profileLookSeq) profileLook = null;
      });
  });

  // Clear temporary hover/draft preview whenever leaving the theme view.
  $effect(() => {
    if (!previewShown && previewLook !== null) previewLook = null;
  });

  // Colors, shape, fonts and extended styling of the active, profile, or previewed theme.
  const activeLook = $derived((burnImportOpen ? null : previewLook) ?? profileLook ?? snap?.theme.look ?? null);
  const lookKey = $derived(activeLook ? JSON.stringify(activeLook) : null);
  $effect(() => {
    if (lookKey) applyTheme(JSON.parse(lookKey), appearance.dark);
  });

  // Only sample native system metrics while the panel is open and the active screen shows visible system widgets.
  $effect(() => {
    const activeVisible = panelOpen && (view === "workspace" || previewShown);
    systemMetrics.setRequest(computeSystemRequest(controller?.activeScreen, activeVisible));
  });

  function launchAtLogin(on: boolean) {
    if (!snap) return;
    snap = { ...snap, launchAtLogin: on };
    setLaunchAtLogin(on);
  }

  // Pruned or cleared screenshots must not stay selected.
  $effect(() => {
    if (!snap) return;
    const paths = new Set(snap.shelf.map((i) => i.path));
    if (selection.some((p) => !paths.has(p))) selection = selection.filter((p) => paths.has(p));
  });

  const toggleShelfItem = (path: string) =>
    (selection = selection.includes(path) ? selection.filter((p) => p !== path) : [...selection, path]);

  function removeShelf(paths?: string[]) {
    if (!snap) return;
    snap = { ...snap, shelf: paths ? snap.shelf.filter((i) => !paths.includes(i.path)) : [] };
    shelfDelete(paths);
  }

  function clearAll() {
    if (!confirmingClear) {
      confirmingClear = true;
      clearTimeout(clearTimer);
      clearTimer = setTimeout(() => (confirmingClear = false), 3000);
      return;
    }
    clearTimeout(clearTimer);
    confirmingClear = false;
    removeShelf();
  }

  async function copySelection() {
    if (!(await shelfCopy(selectedItems.map((i) => i.path)))) return;
    copiedSelection = true;
    clearTimeout(copiedTimer);
    copiedTimer = setTimeout(() => (copiedSelection = false), 1200);
  }

  const copyOne = (item: ShelfItem) => shelfCopy([item.path]);

  function choosePeriod(p: Period) {
    if (!snap) return;
    snap = { ...snap, period: p, ...(isTauri ? {} : { usage: demoUsage(p) }) };
    if (isTauri) setPeriod(p);
  }

  function syncActiveTabSetting(ctrl: LayoutEditorController) {
    if (!snap) return;
    const desiredTab = ctrl.isShelfScreen ? "shelf" : "usage";
    if (snap.settings.tab !== desiredTab) {
      const nextSettings = setTab(snap.settings, desiredTab);
      snap = { ...snap, settings: nextSettings };
      setSettings(nextSettings);
    }
  }

  function createHostController(initialSnap: Snapshot): LayoutEditorController {
    const params = typeof location !== "undefined" ? new URLSearchParams(location.search) : new URLSearchParams();
    const adapter = isTauri ? createLocalStorageLayoutAdapter() : createMemoryLayoutAdapter();
    const baseline = createInitialPanelDocument(initialSnap);

    // Try persisted document first; otherwise start from the full migrated Windows document.
    const persisted = loadLayoutState({ adapter });
    const hasPersisted = persisted.diagnostics.source === "persisted";
    const initialDocument = reconcileSnapshotWithDocument(
      hasPersisted ? persisted.document : baseline,
      initialSnap,
    );

    const urlWidth = Number(params.get("width"));
    const initialPrefs = hasPersisted
      ? persisted.preferences
      : Number.isFinite(urlWidth) && urlWidth >= 260
        ? { panelWidth: urlWidth }
        : undefined;

    const ctrl = createLayoutEditorController({
      initialDocument,
      baselineDocument: baseline,
      initialPreferences: initialPrefs,
      persistence: adapter,
      catalog: buildLivePanelCatalog(initialSnap, initialDocument, hostData),
      onChange: () => {
        syncActiveTabSetting(ctrl);
      },
    });
    return ctrl;
  }

  onMount(() => {
    let cancelled = false;
    let unlistenBurnOpen: (() => void) | undefined;
    (async () => {
      // Labels are measured (segmented control, panel size): wait for the brand font first.
      await document.fonts.ready;
      let lastCatalogSig = "";
      const limitMeta = (state: Snapshot["limits"][ProviderId]) => {
        if (!state) return null;
        if (state.state === "loaded" || state.state === "failed") {
          const lim = state.state === "loaded" ? state.limits : state.last;
          return [state.state, lim?.plan ?? null, lim?.windows.map((w) => [w.id, w.label]) ?? null];
        }
        return [state.state];
      };
      const catalogSignature = (s: Snapshot) =>
        JSON.stringify({
          period: s.period,
          cardColors: s.settings.cardColors,
          cardWindows: s.settings.cardWindows,
          providerOrder: s.settings.providerOrder,
          panelHidden: s.settings.panelHidden,
          retention: s.settings.shelfRetentionDays,
          accountSettings: s.settings.accountSettings,
          connected: s.connected,
          limits: Object.entries(s.limits).map(([p, st]) => [p, limitMeta(st)]),
          accounts: Object.entries(s.accounts).map(([id, entry]) => [
            id,
            entry?.account.provider ?? null,
            entry?.account.label ?? null,
            entry?.account.sourceID ?? null,
            entry?.account.lastUsedAt != null,
            entry ? limitMeta(entry.state) : null,
          ]),
          proxy: s.proxy?.status ?? null,
        });

      const first = await getState();
      if (cancelled) return;
      snap = first;
      lastCatalogSig = catalogSignature(first);
      const ctrl = createHostController(first);
      controller = ctrl;
      let reconciledDocument = ctrl.document;

      await onState((s) => {
        if (s.theme.selected === pickedTheme) pickedTheme = undefined;
        snap = s;
        if (controller) {
          const nextSig = catalogSignature(s);
          // Reset, undo and import can replace the layout without changing account metadata.
          if (nextSig !== lastCatalogSig || controller.document !== reconciledDocument) {
            lastCatalogSig = nextSig;
            controller.reconcileDocument((doc) => reconcileSnapshotWithDocument(doc, s));
            controller.setCatalog(buildLivePanelCatalog(s, controller.document, hostData));
            reconciledDocument = controller.document;
          }
        }
      });

      unlistenBurnOpen = await onBurnFileOpened(() => {
        void drainPendingOsBurnFile();
      });
      await drainPendingOsBurnFile();

      await onPanel(
        () => {
          clock.now = Date.now();
          setClockActive(true);
          panelOpen = true;
          setPatternsActive(true);
          visible = false;
          requestAnimationFrame(() => requestAnimationFrame(() => (visible = true)));
        },
        () => {
          panelOpen = false;
          setClockActive(false);
          systemMetrics.stop();
          setPatternsActive(false);
          visible = false;
          // Close editing/settings cleanly while preserving the active profile & screen layout.
          controller?.setEditing(false);
          // The OAuth browser takes focus. Keep the proxy page mounted until sign-in finishes.
          if (!showingProxy || !proxyLogin) {
            view = "workspace";
            settingsProvider = null;
            pickingTheme = false;
            previewLook = null;
            pickingAccounts = false;
            showingProxy = false;
          }
          selection = [];
          confirmingClear = false;
        },
      );

      // Development & QA aid for screenshots: `#settings`, `#settings/theme`, `#settings/accounts`,
      // `#settings/proxy`, `#settings/burn-files`, `#edit`, `#dashboard`, `#system`, `#shelf`.
      const [start, page] = location.hash.slice(1).split("/");
      if (start === "settings") {
        view = "settings";
        if (page === "theme") pickingTheme = true;
        else if (page === "accounts") pickingAccounts = true;
        else if (page === "proxy") showingProxy = true;
        else if (page === "burn-files") showingBurnFiles = true;
        else settingsProvider = (page as ProviderId) || null;
      } else if (start === "edit") {
        ctrl.setEditing(true);
      } else if (start === "shelf") {
        ctrl.switchScreen("screen-shelf");
      } else if (start === "dashboard") {
        ctrl.switchScreen("screen-dashboard");
      } else if (start === "system") {
        ctrl.switchScreen("screen-system");
      }
    })();

    const onKey = (e: KeyboardEvent) => {
      if (e.defaultPrevented) return;
      if (e.key === "Escape" && !document.querySelector("dialog[open]")) {
        if (burnImportOpen) {
          handleCancelBurnImport();
        } else if (view === "settings") {
          if (pickingTheme) pickingTheme = false;
          else if (showingBurnFiles) showingBurnFiles = false;
          else if (pickingAccounts) pickingAccounts = false;
          else if (showingProxy) showingProxy = false;
          else if (settingsProvider) settingsProvider = null;
          else view = "workspace";
        } else if (controller?.editing) {
          // LayoutWorkspace handles Escape progressively (drawer -> selection -> exit editing).
          return;
        } else {
          hidePanel();
        }
      }
    };
    window.addEventListener("keydown", onKey);
    return () => {
      cancelled = true;
      unlistenBurnOpen?.();
      panelOpen = false;
      setClockActive(false);
      systemMetrics.stop();
      clearTimeout(clearTimer);
      clearTimeout(copiedTimer);
      clearTimeout(toastTimer);
      window.removeEventListener("keydown", onKey);
    };
  });

  // The window is sized to the content, so it never covers more of the desktop than it shows.
  $effect(() => {
    if (!root || !content) return;
    const el = root;
    const observer = new ResizeObserver(() => contentResized(el.offsetWidth, el.scrollHeight));
    observer.observe(el);
    observer.observe(content);
    return () => observer.disconnect();
  });
</script>

<div class="root" class:panel-scroll={pickingAccounts || isEditing || view === "workspace"} bind:this={root}>
  {#if snap && controller}
    <div class="content" class:visible style:width="{contentWidth}px" bind:this={content}>
      <div class="stage">
        {#if burnImportOpen}
          <div class="page" in:pageIn out:pageOut>
            <BurnImportModal
              pending={pendingBurnImport}
              failure={burnImportFailure}
              document={controller.document}
              {snap}
              busy={burnImportBusy}
              onUpdatePending={(next) => burnImportQueue.updatePending(next)}
              onConfirm={() => void handleConfirmBurnImport()}
              onCancel={handleCancelBurnImport}
            />
          </div>
        {/if}
        {#if view === "settings"}
          <div class="page beside" class:covered={burnImportOpen} inert={burnImportOpen} in:pageIn out:pageOut>
            <div class="block settings" class:studio-wide={previewShown}>
              <BlockArt fill="surface" />
              <SettingsView
                {snap}
                bind:provider={settingsProvider}
                bind:pickingTheme
                bind:pickingAccounts
                bind:showingProxy
                bind:showingBurnFiles
                onProxyLogin={(on) => (proxyLogin = on)}
                onProxyView={(view) => {
                  if (!isTauri) {
                    demoProxyOverride = view;
                    if (controller && snap) {
                      controller.setCatalog(buildLivePanelCatalog(snap, controller.document, hostData));
                    }
                  }
                }}
                {selectedTheme}
                {scopeCatalog}
                activeProfile={controller.activeProfile}
                profileCount={controller.profiles.length}
                {burnNotice}
                {burnError}
                onImportBurnPicker={() => void handleImportBurnPicker(null)}
                onExportBurnThemeById={(id) => void handleExportBurnThemeById(id)}
                onExportBurnThemeDoc={(doc, name) => void handleExportBurnThemeDoc(doc, name)}
                onOpenBurnFile={(text, name) => openBurnContent(text, name)}
                onExportBurnProfile={(profile, includeTheme) => void handleExportBurnProfile(profile, includeTheme)}
                onExportBurnLayout={() => void handleExportBurnLayout()}
                {commit}
                onAccountSettings={commitAccountSettings}
                {commitBar}
                onTheme={pickTheme}
                onPreviewLook={(l) => (previewLook = l)}
                onScopeFocus={handleStudioScopeFocus}
                onThemeSaved={handleThemeSaved}
                onLaunch={launchAtLogin}
                onBack={() => (view = "workspace")}
                onArrange={startEditing}
                onQuit={quit}
              />
            </div>
            {#if previewShown}
              <!-- Live panel preview beside Theme Studio (switches screen automatically with Studio scope). -->
              <div class="page preview" style:width="{previewWidth}px" inert aria-hidden="true" in:previewIn>
                <PanelWorkspaceHost
                  {controller}
                  {snap}
                  {hostData}
                  {selection}
                  shelfWidth={previewWidth}
                  previewOnly={true}
                  onPeriod={() => {}}
                  onToggleShelfItem={() => {}}
                  onCopyShelfItem={async () => false}
                  onToggleShelfExpanded={() => {}}
                  onOpenSettings={() => {}}
                  onManageAccounts={() => {}}
                />
              </div>
            {/if}
          </div>
        {:else if !burnImportOpen}
          <div class="page" in:pageIn out:pageOut>
            <PanelWorkspaceHost
              {controller}
              {snap}
              {hostData}
              {selection}
              shelfWidth={workspaceWidth}
              burnActions={burnWorkspaceActions}
              onPeriod={choosePeriod}
              onToggleShelfItem={toggleShelfItem}
              onCopyShelfItem={copyOne}
              onToggleShelfExpanded={(expanded) => commit(setShelfExpanded(snap!.settings, expanded))}
              onOpenSettings={openSettingsSection}
              onManageAccounts={manageAccounts}
              onActionFeedback={flashAction}
            />

            {#snippet trailing(updateShown: boolean)}
              {#if snap!.update && updateShown}
                <button
                  class="pill-button prominent"
                  disabled={snap!.updating}
                  onclick={installUpdate}
                  use:tip={`Update to Burn ${snap!.update}`}
                >
                  {snap!.updating ? "Updating…" : "Update"}
                </button>
              {/if}
              <RoundButton icon="gear" label="Settings" onclick={() => openSettingsSection("general")} />
            {/snippet}

            <footer class="footer reveal" style:--i={3}>
              <div class="row-in" class:off={!workspaceRow} inert={!workspaceRow}>
                <span class="status grow" class:hidden={!actionToast && !snap.hasUsage}>
                  {actionToast ?? (snap.syncing ? "Syncing…" : synced(snap.lastSync, clock.now))}
                </span>
                {#if snap.usage && snap.usage.cost > 0}<ShareButton period={snap.period} />{/if}
                {@render trailing(true)}
              </div>
              <div class="row-in" class:off={!shelfRow} inert={!shelfRow}>
                <span class="status grow">{selection.length > 0 ? `${selection.length} selected` : ""}</span>
                {#if selection.length > 0}
                  <button class="pill-button" onclick={() => (selection = [])}>Deselect</button>
                  <button class="pill-button prominent copy" onclick={copySelection}>
                    {copiedSelection ? "Copied" : `Copy ${selection.length}`}
                  </button>
                {:else if snap.shelf.length > 0}
                  <button class="pill-button" class:destructive={confirmingClear} onclick={clearAll}>
                    {confirmingClear ? "Clear all?" : "Clear"}
                  </button>
                {/if}
                <!-- Kept out of the way while screenshots are selected; the footer is full then. -->
                {@render trailing(selection.length === 0)}
              </div>
              <div class="row-in" class:off={!editRow} inert={!editRow}>
                <span class="status grow">{actionToast ?? "Drag, resize, or press Esc when done"}</span>
                {@render trailing(false)}
              </div>
            </footer>
          </div>
        {/if}
      </div>
    </div>
  {/if}
  <input
    bind:this={burnFileInput}
    class="sr-only"
    type="file"
    accept=".burn,application/vnd.burn+json"
    onchange={onBrowserBurnFilePicked}
  />
  <Tip />
</div>

<style>
  /* Room around the blocks for their shadows (Bento.shadowInset), and on top for edit chrome. */
  .root {
    width: fit-content;
    min-width: 332px;
    padding: 12px 14px 18px;
  }
  .panel-scroll {
    max-height: 100vh;
    overflow: hidden auto;
    scrollbar-width: thin;
  }
  .content {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
    transform-origin: bottom center;
    transform: scale(0.96);
    opacity: 0;
  }
  .content.visible {
    transform: none;
    opacity: 1;
    transition:
      transform 200ms var(--ease-out),
      opacity 200ms var(--ease-out);
  }
  .stage {
    position: relative;
  }
  .page {
    display: flex;
    flex-direction: column;
    gap: var(--gap);
  }
  .page.covered {
    display: none;
  }
  .settings {
    background: color-mix(in srgb, var(--surface) calc(var(--surface-opacity) * 100%), transparent);
  }
  /* Settings, and the panel next to it while a theme is being picked. */
  .beside {
    flex-direction: row;
    align-items: flex-start;
    gap: 14px;
  }
  .beside > * {
    flex: none;
    width: 304px;
  }
  .beside > .studio-wide {
    width: 328px;
  }
  :global(.reveal) {
    opacity: 0;
    transform: translateY(6px);
  }
  .visible :global(.reveal) {
    opacity: 1;
    transform: none;
    transition:
      opacity 220ms var(--ease-out),
      transform 220ms var(--ease-out);
    transition-delay: calc(var(--i, 0) * 30ms);
  }
  .footer {
    display: grid;
    min-height: 36px;
    margin-top: 2px;
    padding: 4px 4px 4px 12px;
    border-radius: var(--pill);
    background: color-mix(in srgb, var(--surface) calc(var(--surface-opacity) * 100%), transparent);
    box-shadow: var(--block-shadow);
    border: var(--border-width) var(--border-style) var(--border-color);
    backdrop-filter: var(--block-backdrop);
    -webkit-backdrop-filter: var(--block-backdrop);
    font-size: calc(11px * var(--type-scale));
  }
  /* Rows sit in the same cell and crossfade, so the footer never changes size. */
  .row-in {
    grid-area: 1 / 1;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: var(--gap);
    transition: opacity 150ms ease-out;
  }
  .row-in.off {
    opacity: 0;
    pointer-events: none;
  }
  .status {
    color: var(--secondary);
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .grow {
    flex: 1;
    min-width: 0;
  }
  .copy {
    min-width: 64px;
  }
  .status.hidden {
    opacity: 0;
  }
</style>
