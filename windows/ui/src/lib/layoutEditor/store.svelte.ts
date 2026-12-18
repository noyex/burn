import {
  DEFAULT_SHELF_SEMANTICS,
  LAYOUT_GRID_COLUMNS,
  addProfile as engineAddProfile,
  addScreen as engineAddScreen,
  addWidget as engineAddWidget,
  addWidgetsToGroup as engineAddWidgetsToGroup,
  allWidgetIds,
  applyLayoutChange,
  canRedoLayout,
  canUndoLayout,
  createDefaultLayoutDocument,
  createLayoutHistory,
  decodeNormalizedLayoutDocument,
  duplicateProfile as engineDuplicateProfile,
  duplicateScreen as engineDuplicateScreen,
  duplicateWidget as engineDuplicateWidget,
  encodeLayoutDocument,
  groupWidgets as engineGroupWidgets,
  moveGroup as engineMoveGroup,
  moveWidget as engineMoveWidget,
  nextStableId,
  packScreen,
  redoLayout,
  removeProfile as engineRemoveProfile,
  removeScreen as engineRemoveScreen,
  removeWidget as engineRemoveWidget,
  removeWidgetsFromGroup as engineRemoveWidgetsFromGroup,
  renameProfile as engineRenameProfile,
  renameScreen as engineRenameScreen,
  reorderScreens as engineReorderScreens,
  resetLayout,
  resetLayoutScreen,
  resetLayoutToBaseline,
  resizeWidget as engineResizeWidget,
  resolveResponsiveLayout,
  setActiveProfile as engineSetActiveProfile,
  setActiveScreen as engineSetActiveScreen,
  setWidgetHidden as engineSetWidgetHidden,
  transferWidget as engineTransferWidget,
  undoLayout,
  ungroup as engineUngroup,
  updateGroup as engineUpdateGroup,
  updateProfileTheme as engineUpdateProfileTheme,
  updateScreenGrid as engineUpdateScreenGrid,
  updateShelfSemantics as engineUpdateShelfSemantics,
  updateWidget as engineUpdateWidget,
  type LayoutDocument,
  type LayoutFrame,
  type LayoutHistoryState,
  type LayoutPackingMode,
  type LayoutProfile,
  type LayoutResponsiveResult,
  type LayoutRowUnit,
  type LayoutScreen,
  type LayoutSourceRef,
  type LayoutThemeReference,
  type LayoutViewportPreset,
  type LayoutWidget,
  type LegacyLayoutPlatform,
  type LegacyLayoutSnapshot,
  type ShelfSemantics,
} from "../layoutEngine";
import type { ProviderId, Settings, ThemeState } from "../types";
import {
  sanitizeSurfaceToken,
  writeClickActionToOptions,
  writeDisplayOptions,
} from "./actions";
import { createDefaultDataCatalog } from "./catalog";
import {
  DEFAULT_PANEL_WIDTH,
  clampPanelWidth,
  isNarrowViewport,
  viewportColumnsForWidth,
  viewportPresetForWidth,
} from "./geometry";
import {
  loadLayoutState,
  normalizeWorkspacePreferences,
} from "./persistence";
import type {
  LayoutClickAction,
  LayoutDataCatalog,
  LayoutIconId,
  LayoutLoadDiagnostics,
  LayoutPersistenceAdapter,
  LayoutSurfaceToken,
  LayoutWorkspacePreferences,
  WidgetDisplayOptions,
  WidgetLibraryTemplate,
} from "./types";

export interface LayoutEditorControllerOptions {
  /** Initial document (skips adapter load when provided directly). */
  initialDocument?: LayoutDocument;
  /** Optional baseline used by Reset actions. */
  baselineDocument?: LayoutDocument;
  /** Initial workspace preferences (panel width, hidden screens, defaults). */
  initialPreferences?: Partial<LayoutWorkspacePreferences>;
  /** Persistence adapter (localStorage, memory, or host Tauri IPC). */
  persistence?: LayoutPersistenceAdapter | null;
  /** Legacy settings fallback used when no persisted document exists. */
  legacySettings?: Settings;
  legacyConnectedProviders?: ProviderId[];
  legacyTheme?: Pick<ThemeState, "selected">;
  legacySnapshot?: LegacyLayoutSnapshot;
  platform?: LegacyLayoutPlatform;
  /** Data catalog for widget library, sources, metrics, tokens, and icons. */
  catalog?: LayoutDataCatalog;
  /** Invoked whenever the document or workspace preferences change. */
  onChange?: (document: LayoutDocument, preferences: LayoutWorkspacePreferences) => void;
  maxHistoryDepth?: number;
}

export interface WidgetConfigPatch {
  title?: string;
  /** Explicitly mark whether title overrides live source naming (for accounts/groups). */
  customTitle?: boolean;
  icon?: LayoutIconId | null;
  source?: LayoutSourceRef;
  metric?: string;
  display?: Partial<WidgetDisplayOptions>;
  surfaceToken?: LayoutSurfaceToken | null;
  /** Explicitly mark whether surfaceToken overrides live account/group color. */
  customSurfaceToken?: boolean;
  clickAction?: LayoutClickAction;
  locked?: boolean;
}

export class LayoutEditorController {
  catalog = $state.raw<LayoutDataCatalog>(createDefaultDataCatalog());
  private readonly persistence: LayoutPersistenceAdapter | null;
  private readonly platform: LegacyLayoutPlatform;
  private readonly onChangeCallback?: (document: LayoutDocument, preferences: LayoutWorkspacePreferences) => void;

  history = $state.raw<LayoutHistoryState>(createLayoutHistory(createDefaultLayoutDocument("windows")));
  preferences = $state.raw<LayoutWorkspacePreferences>({
    panelWidth: DEFAULT_PANEL_WIDTH,
    hiddenScreenIdsByProfile: {},
    defaultScreenIdByProfile: {},
  });
  diagnostics = $state.raw<LayoutLoadDiagnostics>({ source: "default", warnings: [] });

  editing = $state(false);
  selectedWidgetId = $state<string | null>(null);
  selectedWidgetIds = $state.raw<string[]>([]);
  selectedGroupId = $state<string | null>(null);
  statusMessage = $state("");

  constructor(options: LayoutEditorControllerOptions = {}) {
    this.catalog = options.catalog ?? createDefaultDataCatalog();
    this.persistence = options.persistence ?? null;
    this.platform = options.platform ?? "windows";
    this.onChangeCallback = options.onChange;

    let document: LayoutDocument;
    let preferences: LayoutWorkspacePreferences;

    if (options.initialDocument) {
      document = options.initialDocument;
      preferences = normalizeWorkspacePreferences(options.initialPreferences, document);
      this.diagnostics = { source: "persisted", warnings: [] };
    } else {
      const loaded = loadLayoutState({
        adapter: this.persistence,
        legacySettings: options.legacySettings,
        legacyConnectedProviders: options.legacyConnectedProviders,
        legacyTheme: options.legacyTheme,
        legacySnapshot: options.legacySnapshot,
        platform: this.platform,
        defaultPanelWidth: options.initialPreferences?.panelWidth,
      });
      document = loaded.document;
      preferences = normalizeWorkspacePreferences(
        { ...loaded.preferences, ...options.initialPreferences },
        document,
      );
      this.diagnostics = loaded.diagnostics;
    }

    // Apply default profile & default screen on initial open if they exist and are visible.
    if (
      preferences.defaultProfileId &&
      document.profiles.some((p) => p.id === preferences.defaultProfileId)
    ) {
      document = engineSetActiveProfile(document, preferences.defaultProfileId);
    }
    const startProfile = document.profiles.find((p) => p.id === document.activeProfileId) ?? document.profiles[0];
    const defaultScreen = preferences.defaultScreenIdByProfile[startProfile.id];
    const hiddenSet = new Set(preferences.hiddenScreenIdsByProfile[startProfile.id] ?? []);
    if (defaultScreen && startProfile.screens.some((s) => s.id === defaultScreen) && !hiddenSet.has(defaultScreen)) {
      document = engineSetActiveScreen(document, startProfile.id, defaultScreen);
    }

    this.history = createLayoutHistory(document, {
      baseline: options.baselineDocument,
      maxDepth: options.maxHistoryDepth ?? 100,
    });
    this.preferences = normalizeWorkspacePreferences(preferences, this.history.current);
  }

  get document(): LayoutDocument {
    return this.history.current;
  }

  get profiles(): readonly LayoutProfile[] {
    return this.history.current.profiles;
  }

  get activeProfile(): LayoutProfile {
    return (
      this.history.current.profiles.find((p) => p.id === this.history.current.activeProfileId) ??
      this.history.current.profiles[0]
    );
  }

  get screens(): readonly LayoutScreen[] {
    return this.activeProfile.screens;
  }

  get hiddenScreenIds(): readonly string[] {
    return this.preferences.hiddenScreenIdsByProfile[this.activeProfile.id] ?? [];
  }

  get visibleScreens(): LayoutScreen[] {
    const hidden = new Set(this.hiddenScreenIds);
    const visible = this.activeProfile.screens.filter((s) => !hidden.has(s.id));
    return visible.length > 0 ? visible : this.activeProfile.screens.slice(0, 1);
  }

  get activeScreen(): LayoutScreen {
    const profile = this.activeProfile;
    return profile.screens.find((s) => s.id === profile.activeScreenId) ?? profile.screens[0];
  }

  get isShelfScreen(): boolean {
    return this.activeScreen.kind === "shelf";
  }

  get panelWidth(): number {
    return this.preferences.panelWidth;
  }

  get viewportPreset(): LayoutViewportPreset {
    return viewportPresetForWidth(this.preferences.panelWidth);
  }

  get viewportColumns(): number {
    return viewportColumnsForWidth(this.preferences.panelWidth);
  }

  get isNarrow(): boolean {
    return isNarrowViewport(this.preferences.panelWidth);
  }

  get responsiveLayout(): LayoutResponsiveResult {
    return resolveResponsiveLayout(this.activeScreen, this.viewportColumns);
  }

  get visibleWidgets(): LayoutWidget[] {
    return this.activeScreen.widgets.filter((w) => !w.hidden);
  }

  get hiddenWidgets(): LayoutWidget[] {
    return this.activeScreen.widgets.filter((w) => w.hidden);
  }

  get selectedWidget(): LayoutWidget | null {
    if (!this.selectedWidgetId) return null;
    return this.activeScreen.widgets.find((w) => w.id === this.selectedWidgetId) ?? null;
  }

  get canUndo(): boolean {
    return canUndoLayout(this.history);
  }

  get canRedo(): boolean {
    return canRedoLayout(this.history);
  }

  get defaultProfileId(): string {
    return this.preferences.defaultProfileId ?? this.activeProfile.id;
  }

  get defaultScreenId(): string {
    return this.preferences.defaultScreenIdByProfile[this.activeProfile.id] ?? this.activeScreen.id;
  }

  private persistAndNotify(): void {
    const normalized = normalizeWorkspacePreferences(this.preferences, this.history.current);
    this.preferences = normalized;
    this.syncSelection();
    this.persistence?.save(this.history.current, normalized);
    this.onChangeCallback?.(this.history.current, normalized);
  }

  private syncSelection(): void {
    const validWidgets = new Set(this.activeScreen.widgets.filter((w) => !w.hidden).map((w) => w.id));
    if (this.selectedWidgetId && !validWidgets.has(this.selectedWidgetId)) {
      this.selectedWidgetId = null;
    }
    const filtered = this.selectedWidgetIds.filter((id) => validWidgets.has(id));
    if (filtered.length !== this.selectedWidgetIds.length) {
      this.selectedWidgetIds = filtered;
    }
    const validGroups = new Set(this.activeScreen.groups.map((g) => g.id));
    if (this.selectedGroupId && !validGroups.has(this.selectedGroupId)) {
      this.selectedGroupId = null;
    }
  }

  private commit(transform: (doc: LayoutDocument) => LayoutDocument, announcement?: string): boolean {
    const prev = this.history;
    const next = applyLayoutChange(prev, transform);
    if (next === prev) return false;
    this.history = next;
    if (announcement) this.statusMessage = announcement;
    this.persistAndNotify();
    return true;
  }

  /** Updates the live data catalog (for example when accounts or groups change in Burn). */
  setCatalog(next: LayoutDataCatalog): void {
    this.catalog = next;
  }

  /**
   * Reconciles the current document with external host state (e.g. account/group updates or
   * legacy settings changes) without pushing spurious undo entries.
   */
  reconcileDocument(transform: (doc: LayoutDocument) => LayoutDocument, options?: { persist?: boolean }): boolean {
    const current = this.history.current;
    const next = transform(current);
    if (next === current || encodeLayoutDocument(next, false) === encodeLayoutDocument(current, false)) {
      return false;
    }
    this.history = { ...this.history, current: next };
    if (options?.persist ?? true) {
      this.persistAndNotify();
    } else {
      this.preferences = normalizeWorkspacePreferences(this.preferences, next);
      this.syncSelection();
    }
    return true;
  }

  private announce(message: string): void {
    this.statusMessage = message;
  }

  // MARK: - Editing & Selection

  setEditing(active: boolean): void {
    this.editing = active;
    if (!active) {
      this.clearSelection();
    }
    this.announce(active ? "Layout edit mode enabled" : "Layout edit mode closed");
  }

  toggleEditing(): void {
    this.setEditing(!this.editing);
  }

  selectWidget(widgetId: string | null, options?: { toggleMulti?: boolean }): void {
    if (!widgetId) {
      this.clearSelection();
      return;
    }
    if (options?.toggleMulti) {
      if (this.selectedWidgetIds.includes(widgetId)) {
        const next = this.selectedWidgetIds.filter((id) => id !== widgetId);
        this.selectedWidgetIds = next;
        this.selectedWidgetId = next.at(-1) ?? null;
      } else {
        this.selectedWidgetIds = [...this.selectedWidgetIds, widgetId];
        this.selectedWidgetId = widgetId;
      }
    } else {
      this.selectedWidgetId = widgetId;
      this.selectedWidgetIds = [widgetId];
    }
    this.selectedGroupId = null;
  }

  selectGroup(groupId: string | null): void {
    this.selectedGroupId = groupId;
    if (groupId) {
      const group = this.activeScreen.groups.find((g) => g.id === groupId);
      this.selectedWidgetIds = group ? [...group.widgetIds] : [];
      this.selectedWidgetId = null;
    }
  }

  clearSelection(): void {
    this.selectedWidgetId = null;
    this.selectedWidgetIds = [];
    this.selectedGroupId = null;
  }

  // MARK: - Widget Operations

  addWidgetFromTemplate(
    template: WidgetLibraryTemplate,
    options?: { screenId?: string; frame?: LayoutFrame },
  ): string | null {
    const targetScreenId = options?.screenId ?? this.activeScreen.id;
    const targetScreen = this.activeProfile.screens.find((s) => s.id === targetScreenId);
    if (!targetScreen || targetScreen.kind !== "grid") return null;

    const existing = allWidgetIds(this.document);
    const id = nextStableId(`w-${template.kind}-${template.source.targetId}`, existing);

    const widgetOptions: Record<string, string | number | boolean | string[]> = {};
    writeDisplayOptions(widgetOptions, {
      icon: template.icon,
      ...template.defaultOptions,
    });
    if (template.defaultClickAction) {
      writeClickActionToOptions(widgetOptions, template.defaultClickAction, this.activeProfile.screens);
    }

    const followSourceStyle = template.source.domain === "account" || template.source.domain === "accountGroup";
    const widget: LayoutWidget = {
      id,
      kind: template.kind,
      title: template.title,
      source: { ...template.source },
      frame: options?.frame ?? { x: 0, y: 0, w: template.defaultSize.w, h: template.defaultSize.h },
      hidden: false,
      locked: false,
      ...(followSourceStyle ? {} : { themeRef: { surfaceToken: template.surfaceToken } }),
      ...(Object.keys(widgetOptions).length > 0 ? { options: widgetOptions } : {}),
    };

    const changed = this.commit(
      (doc) =>
        engineAddWidget(doc, this.activeProfile.id, targetScreenId, widget, {
          autoPlace: options?.frame === undefined,
        }),
      `Added ${template.title}`,
    );

    if (changed) {
      this.selectWidget(id);
      return id;
    }
    return null;
  }

  previewMoveWidget(widgetId: string, x: number, y: number): LayoutScreen {
    try {
      const nextDoc = engineMoveWidget(this.document, this.activeProfile.id, this.activeScreen.id, widgetId, x, y);
      const profile = nextDoc.profiles.find((p) => p.id === this.activeProfile.id);
      const screen = profile?.screens.find((s) => s.id === this.activeScreen.id);
      return screen ?? this.activeScreen;
    } catch {
      return this.activeScreen;
    }
  }

  moveWidget(widgetId: string, x: number, y: number): boolean {
    const widget = this.activeScreen.widgets.find((w) => w.id === widgetId);
    if (!widget || widget.locked) return false;
    return this.commit(
      (doc) => engineMoveWidget(doc, this.activeProfile.id, this.activeScreen.id, widgetId, x, y),
      `Moved ${widget.title ?? widget.id}`,
    );
  }

  nudgeWidget(widgetId: string, dx: number, dy: number): boolean {
    const widget = this.activeScreen.widgets.find((w) => w.id === widgetId);
    if (!widget || widget.locked) return false;
    return this.moveWidget(widgetId, widget.frame.x + dx, Math.max(0, widget.frame.y + dy));
  }

  previewResizeWidget(widgetId: string, w: number, h: number): LayoutScreen {
    try {
      const nextDoc = engineResizeWidget(this.document, this.activeProfile.id, this.activeScreen.id, widgetId, w, h);
      const profile = nextDoc.profiles.find((p) => p.id === this.activeProfile.id);
      const screen = profile?.screens.find((s) => s.id === this.activeScreen.id);
      return screen ?? this.activeScreen;
    } catch {
      return this.activeScreen;
    }
  }

  resizeWidget(widgetId: string, w: number, h: number, position?: { x?: number; y?: number }): boolean {
    const widget = this.activeScreen.widgets.find((item) => item.id === widgetId);
    if (!widget || widget.locked) return false;
    return this.commit(
      (doc) => engineResizeWidget(doc, this.activeProfile.id, this.activeScreen.id, widgetId, w, h, position),
      `Resized ${widget.title ?? widget.id} to ${w}x${h}`,
    );
  }

  stepResizeWidget(widgetId: string, dw: number, dh: number): boolean {
    const widget = this.activeScreen.widgets.find((item) => item.id === widgetId);
    if (!widget || widget.locked) return false;
    return this.resizeWidget(widgetId, widget.frame.w + dw, widget.frame.h + dh);
  }

  updateWidgetConfig(widgetId: string, patch: WidgetConfigPatch): boolean {
    const screens = this.activeProfile.screens;
    return this.commit((doc) =>
      engineUpdateWidget(doc, this.activeProfile.id, this.activeScreen.id, widgetId, (widget) => {
        if (patch.title !== undefined) {
          const trimmed = patch.title.trim();
          if (trimmed.length > 0) widget.title = trimmed;
          else delete widget.title;
        }
        if (patch.source !== undefined) {
          widget.source = { ...patch.source };
        }
        if (patch.metric !== undefined) {
          const scope = patch.metric.trim();
          if (scope.length > 0) widget.source = { ...widget.source, scope };
          else {
            const { scope: _removed, ...rest } = widget.source;
            widget.source = rest;
          }
        }
        if (patch.locked !== undefined) {
          widget.locked = patch.locked;
        }
        if (patch.surfaceToken !== undefined) {
          if (patch.surfaceToken === null) {
            if (widget.themeRef) {
              const { surfaceToken: _removed, ...rest } = widget.themeRef;
              widget.themeRef = Object.keys(rest).length > 0 ? rest : undefined;
            }
          } else {
            const safeToken = sanitizeSurfaceToken(patch.surfaceToken);
            widget.themeRef = { ...widget.themeRef, surfaceToken: safeToken };
          }
        }

        const nextOptions = { ...(widget.options ?? {}) };
        let touchedOptions = false;
        if (patch.customTitle !== undefined) {
          if (patch.customTitle) nextOptions.customTitle = true;
          else delete nextOptions.customTitle;
          touchedOptions = true;
        }
        if (patch.customSurfaceToken !== undefined) {
          if (patch.customSurfaceToken) nextOptions.customSurfaceToken = true;
          else delete nextOptions.customSurfaceToken;
          touchedOptions = true;
        }
        if (patch.icon !== undefined) {
          writeDisplayOptions(nextOptions, { icon: patch.icon ?? undefined });
          touchedOptions = true;
        }
        if (patch.display !== undefined) {
          writeDisplayOptions(nextOptions, patch.display);
          touchedOptions = true;
        }
        if (patch.clickAction !== undefined) {
          writeClickActionToOptions(nextOptions, patch.clickAction, screens);
          touchedOptions = true;
        }
        if (touchedOptions) {
          widget.options = Object.keys(nextOptions).length > 0 ? nextOptions : undefined;
        }
      }),
      "Updated widget",
    );
  }

  duplicateWidget(widgetId: string): string | null {
    let createdId: string | null = null;
    const changed = this.commit((doc) => {
      const result = engineDuplicateWidget(doc, this.activeProfile.id, this.activeScreen.id, widgetId);
      createdId = result.duplicatedWidgetId;
      return result.document;
    }, "Duplicated widget");
    if (changed && createdId) {
      this.selectWidget(createdId);
      return createdId;
    }
    return null;
  }

  hideWidget(widgetId: string): boolean {
    const changed = this.commit(
      (doc) => engineSetWidgetHidden(doc, this.activeProfile.id, this.activeScreen.id, widgetId, true),
      "Hidden widget",
    );
    if (changed && this.selectedWidgetId === widgetId) {
      this.selectedWidgetId = null;
    }
    return changed;
  }

  restoreWidget(widgetId: string): boolean {
    const changed = this.commit(
      (doc) => engineSetWidgetHidden(doc, this.activeProfile.id, this.activeScreen.id, widgetId, false),
      "Restored widget",
    );
    if (changed) {
      this.selectWidget(widgetId);
    }
    return changed;
  }

  removeWidget(widgetId: string): boolean {
    return this.commit(
      (doc) => engineRemoveWidget(doc, this.activeProfile.id, this.activeScreen.id, widgetId),
      "Removed widget",
    );
  }

  transferWidget(widgetId: string, toProfileId: string, toScreenId: string): boolean {
    return this.commit(
      (doc) =>
        engineTransferWidget(doc, {
          widgetId,
          fromProfileId: this.activeProfile.id,
          fromScreenId: this.activeScreen.id,
          toProfileId,
          toScreenId,
        }),
      "Transferred widget",
    );
  }

  // MARK: - Group Operations

  groupWidgets(widgetIds: readonly string[], name: string): string | null {
    const trimmed = name.trim() || `Group ${this.activeScreen.groups.length + 1}`;
    let createdId: string | null = null;
    const changed = this.commit((doc) => {
      const result = engineGroupWidgets(doc, this.activeProfile.id, this.activeScreen.id, widgetIds, trimmed);
      createdId = result.groupId;
      return result.document;
    }, `Created group ${trimmed}`);
    if (changed && createdId) {
      this.selectGroup(createdId);
      return createdId;
    }
    return null;
  }

  groupSelectedWidgets(name?: string): string | null {
    if (this.selectedWidgetIds.length === 0) return null;
    return this.groupWidgets(this.selectedWidgetIds, name ?? `Group ${this.activeScreen.groups.length + 1}`);
  }

  ungroup(groupId: string): boolean {
    return this.commit(
      (doc) => engineUngroup(doc, this.activeProfile.id, this.activeScreen.id, groupId),
      "Ungrouped widgets",
    );
  }

  addWidgetToGroup(groupId: string, widgetId: string): boolean {
    return this.commit(
      (doc) => engineAddWidgetsToGroup(doc, this.activeProfile.id, this.activeScreen.id, groupId, [widgetId]),
      "Added widget to group",
    );
  }

  removeWidgetFromGroup(groupId: string, widgetId: string): boolean {
    return this.commit(
      (doc) => engineRemoveWidgetsFromGroup(doc, this.activeProfile.id, this.activeScreen.id, groupId, [widgetId]),
      "Removed widget from group",
    );
  }

  renameGroup(groupId: string, name: string): boolean {
    const trimmed = name.trim();
    if (!trimmed) return false;
    return this.commit(
      (doc) => engineUpdateGroup(doc, this.activeProfile.id, this.activeScreen.id, groupId, { name: trimmed }),
      `Renamed group to ${trimmed}`,
    );
  }

  toggleGroupCollapsed(groupId: string): boolean {
    const group = this.activeScreen.groups.find((g) => g.id === groupId);
    if (!group) return false;
    return this.commit(
      (doc) =>
        engineUpdateGroup(doc, this.activeProfile.id, this.activeScreen.id, groupId, {
          collapsed: !group.collapsed,
        }),
      group.collapsed ? `Expanded ${group.name}` : `Collapsed ${group.name}`,
    );
  }

  setGroupSurfaceToken(groupId: string, token: LayoutSurfaceToken | null): boolean {
    return this.commit(
      (doc) =>
        engineUpdateGroup(doc, this.activeProfile.id, this.activeScreen.id, groupId, {
          themeRef: token ? { surfaceToken: sanitizeSurfaceToken(token) } : null,
        }),
      "Updated group styling",
    );
  }

  moveGroup(groupId: string, deltaX: number, deltaY: number): boolean {
    return this.commit(
      (doc) => engineMoveGroup(doc, this.activeProfile.id, this.activeScreen.id, groupId, deltaX, deltaY),
      "Moved group",
    );
  }

  // MARK: - Screen Operations

  switchScreen(screenId: string): boolean {
    if (this.activeScreen.id === screenId) return false;
    if (!this.activeProfile.screens.some((s) => s.id === screenId)) return false;
    const nextDoc = engineSetActiveScreen(this.document, this.activeProfile.id, screenId);
    this.history = { ...this.history, current: nextDoc };
    this.clearSelection();
    this.persistAndNotify();
    return true;
  }

  addCustomScreen(
    name: string,
    options?: { icon?: LayoutIconId; kind?: "grid" | "shelf"; activate?: boolean },
  ): string | null {
    const trimmed = name.trim();
    if (!trimmed) return null;
    const kind = options?.kind ?? "grid";
    const existingIds = new Set(this.activeProfile.screens.map((s) => s.id));
    const slug = trimmed
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-|-$/g, "") || "screen";
    const screenId = nextStableId(`screen-${slug}`, existingIds);

    const screen: LayoutScreen =
      kind === "shelf"
        ? {
            id: screenId,
            name: trimmed,
            kind: "shelf",
            icon: options?.icon ?? "shelf",
            grid: { columns: LAYOUT_GRID_COLUMNS, packing: "none", rowUnit: "standard" },
            widgets: [],
            groups: [],
            shelf: { ...DEFAULT_SHELF_SEMANTICS },
          }
        : {
            id: screenId,
            name: trimmed,
            kind: "grid",
            icon: options?.icon ?? "grid",
            grid: { columns: LAYOUT_GRID_COLUMNS, packing: "vertical", rowUnit: "standard" },
            widgets: [],
            groups: [],
          };

    const changed = this.commit(
      (doc) => engineAddScreen(doc, this.activeProfile.id, screen, { activate: options?.activate ?? true }),
      `Created screen ${trimmed}`,
    );
    return changed ? screenId : null;
  }

  renameScreen(screenId: string, name: string): boolean {
    const trimmed = name.trim();
    if (!trimmed) return false;
    return this.commit(
      (doc) => engineRenameScreen(doc, this.activeProfile.id, screenId, trimmed),
      `Renamed screen to ${trimmed}`,
    );
  }

  setScreenIcon(screenId: string, icon: LayoutIconId): boolean {
    return this.commit((doc) => {
      const next = structuredClone(doc);
      const profile = next.profiles.find((p) => p.id === this.activeProfile.id);
      const screen = profile?.screens.find((s) => s.id === screenId);
      if (screen) screen.icon = icon;
      return next;
    }, "Updated screen icon");
  }

  reorderScreens(screenIds: readonly string[]): boolean {
    return this.commit(
      (doc) => engineReorderScreens(doc, this.activeProfile.id, screenIds),
      "Reordered screens",
    );
  }

  moveScreenBy(screenId: string, delta: -1 | 1): boolean {
    const ids = this.activeProfile.screens.map((s) => s.id);
    const index = ids.indexOf(screenId);
    const target = index + delta;
    if (index < 0 || target < 0 || target >= ids.length) return false;
    const next = [...ids];
    const [item] = next.splice(index, 1);
    next.splice(target, 0, item);
    return this.reorderScreens(next);
  }

  isScreenVisible(screenId: string): boolean {
    return !this.hiddenScreenIds.includes(screenId);
  }

  setScreenVisible(screenId: string, visible: boolean): boolean {
    const profileId = this.activeProfile.id;
    const currentHidden = new Set(this.hiddenScreenIds);
    if (visible) {
      if (!currentHidden.has(screenId)) return false;
      currentHidden.delete(screenId);
    } else {
      const visibleCount = this.activeProfile.screens.filter((s) => !currentHidden.has(s.id)).length;
      if (visibleCount <= 1) return false;
      currentHidden.add(screenId);
    }

    const nextHidden = Array.from(currentHidden);
    this.preferences = normalizeWorkspacePreferences(
      {
        ...this.preferences,
        hiddenScreenIdsByProfile: {
          ...this.preferences.hiddenScreenIdsByProfile,
          [profileId]: nextHidden,
        },
      },
      this.document,
    );

    if (!visible && this.activeScreen.id === screenId) {
      const fallback = this.activeProfile.screens.find((s) => !currentHidden.has(s.id));
      if (fallback) {
        const nextDoc = engineSetActiveScreen(this.document, profileId, fallback.id);
        this.history = { ...this.history, current: nextDoc };
      }
    }
    this.announce(visible ? "Screen shown" : "Screen hidden");
    this.persistAndNotify();
    return true;
  }

  setDefaultScreen(screenId: string): boolean {
    const profileId = this.activeProfile.id;
    if (!this.activeProfile.screens.some((s) => s.id === screenId)) return false;
    // Making a screen default also makes it visible.
    const nextHidden = this.hiddenScreenIds.filter((id) => id !== screenId);
    this.preferences = normalizeWorkspacePreferences(
      {
        ...this.preferences,
        hiddenScreenIdsByProfile: {
          ...this.preferences.hiddenScreenIdsByProfile,
          [profileId]: nextHidden,
        },
        defaultScreenIdByProfile: {
          ...this.preferences.defaultScreenIdByProfile,
          [profileId]: screenId,
        },
      },
      this.document,
    );
    this.announce("Updated default screen");
    this.persistAndNotify();
    return true;
  }

  duplicateScreen(screenId: string): string | null {
    let createdId: string | null = null;
    const changed = this.commit((doc) => {
      const result = engineDuplicateScreen(doc, this.activeProfile.id, screenId, { activate: true });
      createdId = result.screenId;
      return result.document;
    }, "Duplicated screen");
    return changed ? createdId : null;
  }

  removeScreen(screenId: string): boolean {
    if (this.activeProfile.screens.length <= 1) return false;
    return this.commit(
      (doc) => engineRemoveScreen(doc, this.activeProfile.id, screenId),
      "Removed screen",
    );
  }

  updateScreenGrid(screenId: string, patch: { packing?: LayoutPackingMode; rowUnit?: LayoutRowUnit }): boolean {
    return this.commit(
      (doc) => engineUpdateScreenGrid(doc, this.activeProfile.id, screenId, patch),
      "Updated grid settings",
    );
  }

  updateShelf(screenId: string, mutate: (shelf: ShelfSemantics) => void): boolean {
    return this.commit(
      (doc) => engineUpdateShelfSemantics(doc, this.activeProfile.id, screenId, mutate),
      "Updated Shelf settings",
    );
  }

  // MARK: - Profile Operations

  switchProfile(profileId: string): boolean {
    if (this.activeProfile.id === profileId) return false;
    if (!this.document.profiles.some((p) => p.id === profileId)) return false;
    let nextDoc = engineSetActiveProfile(this.document, profileId);
    const targetProfile = nextDoc.profiles.find((p) => p.id === profileId);
    if (targetProfile) {
      const preferredScreen = this.preferences.defaultScreenIdByProfile[profileId];
      const hidden = new Set(this.preferences.hiddenScreenIdsByProfile[profileId] ?? []);
      if (preferredScreen && targetProfile.screens.some((s) => s.id === preferredScreen) && !hidden.has(preferredScreen)) {
        nextDoc = engineSetActiveScreen(nextDoc, profileId, preferredScreen);
      }
    }
    this.history = { ...this.history, current: nextDoc };
    this.clearSelection();
    this.persistAndNotify();
    return true;
  }

  addProfile(name: string, options?: { cloneActive?: boolean; activate?: boolean }): string | null {
    const trimmed = name.trim();
    if (!trimmed) return null;

    if (options?.cloneActive) {
      let createdId: string | null = null;
      const changed = this.commit((doc) => {
        const result = engineDuplicateProfile(doc, this.activeProfile.id, {
          newName: trimmed,
          activate: options.activate ?? true,
        });
        createdId = result.profileId;
        return result.document;
      }, `Created profile ${trimmed}`);
      return changed ? createdId : null;
    }

    const existingIds = new Set(this.document.profiles.map((p) => p.id));
    const slug = trimmed
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-|-$/g, "") || "profile";
    const profileId = nextStableId(`profile-${slug}`, existingIds);

    const newProfile: LayoutProfile = {
      id: profileId,
      name: trimmed,
      activeScreenId: "screen-main",
      screens: [
        packScreen({
          id: "screen-main",
          name: "Main",
          kind: "grid",
          icon: "grid",
          grid: { columns: LAYOUT_GRID_COLUMNS, packing: "vertical", rowUnit: "standard" },
          widgets: [],
          groups: [],
        }),
        {
          id: "screen-shelf",
          name: "Shelf",
          kind: "shelf",
          builtInRole: "shelf",
          icon: "shelf",
          grid: { columns: LAYOUT_GRID_COLUMNS, packing: "none", rowUnit: "standard" },
          widgets: [],
          groups: [],
          shelf: { ...DEFAULT_SHELF_SEMANTICS },
        },
      ],
    };

    const changed = this.commit(
      (doc) => engineAddProfile(doc, newProfile, { activate: options?.activate ?? true }),
      `Created profile ${trimmed}`,
    );
    return changed ? profileId : null;
  }

  renameProfile(profileId: string, name: string): boolean {
    const trimmed = name.trim();
    if (!trimmed) return false;
    return this.commit(
      (doc) => engineRenameProfile(doc, profileId, trimmed),
      `Renamed profile to ${trimmed}`,
    );
  }

  duplicateProfile(profileId: string): string | null {
    let createdId: string | null = null;
    const changed = this.commit((doc) => {
      const result = engineDuplicateProfile(doc, profileId, { activate: true });
      createdId = result.profileId;
      return result.document;
    }, "Duplicated profile");
    return changed ? createdId : null;
  }

  removeProfile(profileId: string): boolean {
    if (this.document.profiles.length <= 1) return false;
    return this.commit((doc) => engineRemoveProfile(doc, profileId), "Removed profile");
  }

  setDefaultProfile(profileId: string): boolean {
    if (!this.document.profiles.some((p) => p.id === profileId)) return false;
    this.preferences = normalizeWorkspacePreferences(
      { ...this.preferences, defaultProfileId: profileId },
      this.document,
    );
    this.announce("Updated default profile");
    this.persistAndNotify();
    return true;
  }

  setProfileTheme(profileId: string, themeRef: LayoutThemeReference | null): boolean {
    if (!this.document.profiles.some((p) => p.id === profileId)) return false;
    return this.commit(
      (doc) => engineUpdateProfileTheme(doc, profileId, themeRef),
      themeRef?.themeId ? `Linked profile theme ${themeRef.themeId}` : "Profile follows app theme",
    );
  }

  // MARK: - Panel Width

  setPanelWidth(width: number): void {
    const clamped = clampPanelWidth(width);
    if (clamped === this.preferences.panelWidth) return;
    this.preferences = { ...this.preferences, panelWidth: clamped };
    this.persistAndNotify();
  }

  togglePanelWidth(): void {
    this.setPanelWidth(this.preferences.panelWidth >= 560 ? DEFAULT_PANEL_WIDTH : 644);
  }

  // MARK: - History & Reset

  undo(): boolean {
    if (!this.canUndo) return false;
    this.history = undoLayout(this.history);
    this.announce("Undid last layout change");
    this.persistAndNotify();
    return true;
  }

  redo(): boolean {
    if (!this.canRedo) return false;
    this.history = redoLayout(this.history);
    this.announce("Redid layout change");
    this.persistAndNotify();
    return true;
  }

  resetActiveScreen(): boolean {
    try {
      const next = resetLayoutScreen(this.history, this.activeProfile.id, this.activeScreen.id);
      if (next === this.history) return false;
      this.history = next;
      this.announce(`Reset ${this.activeScreen.name}`);
      this.persistAndNotify();
      return true;
    } catch {
      // Custom screen not present in baseline: clear widgets and groups safely while preserving Shelf.
      if (this.activeScreen.kind === "shelf") {
        return this.updateShelf(this.activeScreen.id, (shelf) => {
          Object.assign(shelf, DEFAULT_SHELF_SEMANTICS);
        });
      }
      return this.commit((doc) => {
        const next = structuredClone(doc);
        const profile = next.profiles.find((p) => p.id === this.activeProfile.id);
        const screen = profile?.screens.find((s) => s.id === this.activeScreen.id);
        if (screen) {
          screen.widgets = [];
          screen.groups = [];
        }
        return next;
      }, `Cleared ${this.activeScreen.name}`);
    }
  }

  resetAllToBaseline(): boolean {
    const next = resetLayoutToBaseline(this.history);
    if (next === this.history) return false;
    this.history = next;
    this.announce("Reset layout to baseline");
    this.persistAndNotify();
    return true;
  }

  resetToFactoryDefault(): boolean {
    const factory = createDefaultLayoutDocument(this.platform);
    const next = resetLayout(this.history, factory);
    if (next === this.history) return false;
    this.history = next;
    this.preferences = normalizeWorkspacePreferences(
      { panelWidth: DEFAULT_PANEL_WIDTH },
      this.history.current,
    );
    this.announce("Reset layout to factory defaults");
    this.persistAndNotify();
    return true;
  }

  // MARK: - Portable JSON Import/Export

  exportLayoutJson(pretty = true): string {
    return encodeLayoutDocument(this.document, pretty);
  }

  importLayoutJson(json: string): boolean {
    const decoded = decodeNormalizedLayoutDocument(json);
    const next = resetLayout(this.history, decoded);
    if (next === this.history) return false;
    this.history = next;
    this.announce("Imported layout document");
    this.persistAndNotify();
    return true;
  }

  /**
   * Atomically applies an explicitly confirmed `.burn` import into layout history and persists
   * synchronously in one step so no stale edit or autosave can clobber the imported document.
   */
  applyImportedDocument(
    document: LayoutDocument,
    options?: { activateProfileId?: string; announcement?: string },
  ): boolean {
    let targetDoc = document;
    if (options?.activateProfileId && targetDoc.profiles.some((p) => p.id === options.activateProfileId)) {
      targetDoc = engineSetActiveProfile(targetDoc, options.activateProfileId);
    }
    const next = resetLayout(this.history, targetDoc);
    const preferences = normalizeWorkspacePreferences(this.preferences, next.current);
    this.persistence?.save(next.current, preferences);
    this.history = next;
    this.preferences = preferences;
    this.clearSelection();
    if (options?.announcement) this.announce(options.announcement);
    this.onChangeCallback?.(next.current, preferences);
    return true;
  }
}

export function createLayoutEditorController(
  options: LayoutEditorControllerOptions = {},
): LayoutEditorController {
  return new LayoutEditorController(options);
}
