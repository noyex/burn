import {
  DEFAULT_SHELF_SEMANTICS,
  DEFAULT_WIDGET_CONSTRAINTS,
  LAYOUT_GRID_COLUMNS,
  LAYOUT_SCHEMA_VERSION,
  LAYOUT_VIEWPORT_COLUMNS,
  LayoutError,
  decodeLayoutDocument,
  framesIntersect,
  isThemeReferenceEmpty,
  type LayoutDocument,
  type LayoutFrame,
  type LayoutPackingMode,
  type LayoutPlacement,
  type LayoutProfile,
  type LayoutResponsiveResult,
  type LayoutRowUnit,
  type LayoutScreen,
  type LayoutSizeConstraints,
  type LayoutThemeReference,
  type LayoutValidationIssue,
  type LayoutViewportPreset,
  type LayoutWidget,
  type LayoutWidgetGroup,
  type ShelfSemantics,
} from "./document";

function clamp(value: number, low: number, high: number): number {
  return Math.min(Math.max(value, low), high);
}

/** Lexicographical UTF-16 comparison matching `LayoutEngine.compareIds` in Swift. */
export function compareIds(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

export function compareReadingOrder(a: LayoutWidget, b: LayoutWidget): number {
  if (a.frame.y !== b.frame.y) return a.frame.y - b.frame.y;
  if (a.frame.x !== b.frame.x) return a.frame.x - b.frame.x;
  return compareIds(a.id, b.id);
}

export function nextStableId(base: string, existingIds: ReadonlySet<string>): string {
  if (!existingIds.has(base)) return base;
  let suffix = 2;
  while (existingIds.has(`${base}-${suffix}`)) {
    suffix += 1;
  }
  return `${base}-${suffix}`;
}

export function allWidgetIds(document: LayoutDocument): Set<string> {
  const ids = new Set<string>();
  for (const profile of document.profiles) {
    for (const screen of profile.screens) {
      for (const widget of screen.widgets) {
        ids.add(widget.id);
      }
    }
  }
  return ids;
}

function cloneDocument(document: LayoutDocument): LayoutDocument {
  return structuredClone(document);
}

export function effectiveConstraints(
  widget: LayoutWidget,
  columns = LAYOUT_GRID_COLUMNS,
): LayoutSizeConstraints {
  const gridCols = clamp(columns, 1, LAYOUT_GRID_COLUMNS);
  const base = widget.constraints ?? DEFAULT_WIDGET_CONSTRAINTS[widget.kind];
  const minW = clamp(base.minW, 1, gridCols);
  const minH = Math.max(1, base.minH);
  const out: LayoutSizeConstraints = { minW, minH };
  if (base.maxW !== undefined) out.maxW = clamp(base.maxW, minW, gridCols);
  if (base.maxH !== undefined) out.maxH = Math.max(minH, base.maxH);
  return out;
}

export function clampFrame(
  frame: LayoutFrame,
  constraints: LayoutSizeConstraints,
  columns = LAYOUT_GRID_COLUMNS,
): LayoutFrame {
  const gridCols = clamp(columns, 1, LAYOUT_GRID_COLUMNS);
  const minW = clamp(constraints.minW, 1, gridCols);
  const maxW = clamp(constraints.maxW ?? gridCols, minW, gridCols);
  const w = clamp(frame.w, minW, maxW);

  const minH = Math.max(1, constraints.minH);
  const h =
    constraints.maxH !== undefined
      ? clamp(frame.h, minH, Math.max(minH, constraints.maxH))
      : Math.max(minH, frame.h);

  const x = clamp(frame.x, 0, gridCols - w);
  const y = Math.max(0, frame.y);
  return { x, y, w, h };
}

export function normalizeShelf(shelf?: ShelfSemantics): ShelfSemantics {
  const base = shelf ?? DEFAULT_SHELF_SEMANTICS;
  const compactColumns = Math.max(1, base.compactColumns);
  const expandedColumns = Math.max(compactColumns, base.expandedColumns);
  const retentionDays = Math.max(0, base.retentionDays);
  return {
    expanded: base.expanded,
    compactColumns,
    expandedColumns,
    retentionDays,
    captureEnabled: base.captureEnabled,
    showFooterActions: base.showFooterActions,
  };
}

export function visibleWidgetsInReadingOrder(screen: LayoutScreen): LayoutWidget[] {
  return screen.widgets.filter((w) => !w.hidden).sort(compareReadingOrder);
}

export function findFirstOpenSlot(
  occupied: readonly LayoutFrame[],
  width: number,
  height: number,
  columns = LAYOUT_GRID_COLUMNS,
): LayoutFrame {
  const cols = Math.max(1, columns);
  const w = clamp(width, 1, cols);
  const h = Math.max(1, height);
  for (let y = 0; ; y += 1) {
    for (let x = 0; x <= cols - w; x += 1) {
      const candidate: LayoutFrame = { x, y, w, h };
      if (!occupied.some((f) => framesIntersect(f, candidate))) {
        return candidate;
      }
    }
  }
}

/** Deterministically clamps frames, eliminates overlaps, and compacts vertically when configured. */
export function packScreen(screen: LayoutScreen, pinnedWidgetIds: readonly string[] = []): LayoutScreen {
  const next = structuredClone(screen);
  if (next.kind === "shelf") {
    next.widgets = [];
    next.groups = [];
    next.shelf = normalizeShelf(next.shelf);
    return next;
  }

  next.grid.columns = LAYOUT_GRID_COLUMNS;

  const clampedById = new Map<string, LayoutWidget>();
  for (const widget of next.widgets) {
    const constraints = effectiveConstraints(widget, LAYOUT_GRID_COLUMNS);
    const clamped: LayoutWidget = {
      ...widget,
      frame: clampFrame(widget.frame, constraints, LAYOUT_GRID_COLUMNS),
    };
    clampedById.set(clamped.id, clamped);
  }

  const visible: LayoutWidget[] = [];
  for (const widget of next.widgets) {
    const clamped = clampedById.get(widget.id);
    if (clamped && !clamped.hidden) visible.push(clamped);
  }

  const pinnedOrdered: LayoutWidget[] = [];
  const seenPinned = new Set<string>();
  for (const id of pinnedWidgetIds) {
    if (seenPinned.has(id)) continue;
    const widget = clampedById.get(id);
    if (widget && !widget.hidden) {
      pinnedOrdered.push(widget);
      seenPinned.add(id);
    }
  }
  const unpinnedOrdered = visible.filter((w) => !seenPinned.has(w.id)).sort(compareReadingOrder);

  // Phase 1: deterministic push-down to resolve every overlap.
  const placed: LayoutWidget[] = [];
  for (const sourceWidget of [...pinnedOrdered, ...unpinnedOrdered]) {
    const widget: LayoutWidget = { ...sourceWidget, frame: { ...sourceWidget.frame } };
    for (;;) {
      let pushY = widget.frame.y;
      let collided = false;
      for (const existing of placed) {
        if (framesIntersect(existing.frame, widget.frame)) {
          collided = true;
          const bottom = existing.frame.y + existing.frame.h;
          if (bottom > pushY) pushY = bottom;
        }
      }
      if (!collided) break;
      widget.frame.y = pushY;
    }
    placed.push(widget);
  }

  // Phase 2: deterministic vertical compaction when enabled.
  let finalPlaced: LayoutWidget[];
  if (next.grid.packing === "vertical") {
    const sorted = [...placed].sort(compareReadingOrder);
    const compacted: LayoutWidget[] = [];
    for (const sourceWidget of sorted) {
      const widget: LayoutWidget = { ...sourceWidget, frame: { ...sourceWidget.frame } };
      let candidateY = 0;
      for (;;) {
        const probe: LayoutFrame = {
          x: widget.frame.x,
          y: candidateY,
          w: widget.frame.w,
          h: widget.frame.h,
        };
        let nextY = candidateY;
        let collided = false;
        for (const existing of compacted) {
          if (framesIntersect(existing.frame, probe)) {
            collided = true;
            const bottom = existing.frame.y + existing.frame.h;
            if (bottom > nextY) nextY = bottom;
          }
        }
        if (!collided) break;
        candidateY = nextY;
      }
      widget.frame.y = candidateY;
      compacted.push(widget);
    }
    finalPlaced = compacted;
  } else {
    finalPlaced = placed;
  }

  for (const widget of finalPlaced) {
    clampedById.set(widget.id, widget);
  }

  next.widgets = next.widgets.map((w) => clampedById.get(w.id) ?? w);
  return next;
}

/** Projects a canonical 12-column screen onto a target column count or viewport preset without mutating it. */
export function resolveResponsiveLayout(
  screen: LayoutScreen,
  columnsOrPreset: number | LayoutViewportPreset,
): LayoutResponsiveResult {
  const rawColumns =
    typeof columnsOrPreset === "number" ? columnsOrPreset : LAYOUT_VIEWPORT_COLUMNS[columnsOrPreset];
  const targetColumns = clamp(Math.trunc(rawColumns), 1, LAYOUT_GRID_COLUMNS);

  if (screen.kind === "shelf") {
    return { columns: targetColumns, totalRows: 0, placements: [], hiddenWidgetIds: [] };
  }

  const packed = packScreen(screen);
  const hiddenWidgetIds = packed.widgets.filter((w) => w.hidden).map((w) => w.id);
  const visible = visibleWidgetsInReadingOrder(packed);

  if (targetColumns === LAYOUT_GRID_COLUMNS) {
    const placements: LayoutPlacement[] = visible.map((w) => ({ widgetId: w.id, frame: { ...w.frame } }));
    const totalRows = placements.reduce((max, p) => Math.max(max, p.frame.y + p.frame.h), 0);
    return { columns: targetColumns, totalRows, placements, hiddenWidgetIds };
  }

  const placements: LayoutPlacement[] = [];
  const occupied: LayoutFrame[] = [];

  for (const widget of visible) {
    const constraints = effectiveConstraints(widget, LAYOUT_GRID_COLUMNS);
    const minW = Math.min(constraints.minW, targetColumns);
    const maxW = clamp(constraints.maxW ?? targetColumns, minW, targetColumns);
    // Integer half-up scaling matches Swift's `(w * targetColumns + 6) / 12` exactly.
    const scaledW = Math.max(
      1,
      Math.trunc((widget.frame.w * targetColumns + LAYOUT_GRID_COLUMNS / 2) / LAYOUT_GRID_COLUMNS),
    );
    const targetW = clamp(scaledW, minW, maxW);

    const targetH =
      constraints.maxH !== undefined
        ? clamp(widget.frame.h, constraints.minH, Math.max(constraints.minH, constraints.maxH))
        : Math.max(constraints.minH, widget.frame.h);

    const slot = findFirstOpenSlot(occupied, targetW, targetH, targetColumns);
    occupied.push(slot);
    placements.push({ widgetId: widget.id, frame: slot });
  }

  const totalRows = occupied.reduce((max, f) => Math.max(max, f.y + f.h), 0);
  return { columns: targetColumns, totalRows, placements, hiddenWidgetIds };
}

export function validateLayoutDocument(document: LayoutDocument): LayoutValidationIssue[] {
  const issues: LayoutValidationIssue[] = [];

  if (document.schemaVersion !== LAYOUT_SCHEMA_VERSION) {
    issues.push({
      code: "unsupported_schema_version",
      path: "schemaVersion",
      message: `Expected schemaVersion ${LAYOUT_SCHEMA_VERSION}, got ${document.schemaVersion}.`,
    });
  }
  if (document.documentId.trim().length === 0) {
    issues.push({
      code: "empty_document_id",
      path: "documentId",
      message: "documentId must not be empty.",
    });
  }
  if (document.profiles.length === 0) {
    issues.push({
      code: "empty_profiles",
      path: "profiles",
      message: "Document must contain at least one profile.",
    });
    return issues;
  }

  const seenProfileIds = new Set<string>();
  const seenWidgetIds = new Set<string>();

  document.profiles.forEach((profile, pIndex) => {
    const pPath = `profiles[${pIndex}]`;
    if (seenProfileIds.has(profile.id)) {
      issues.push({
        code: "duplicate_profile_id",
        path: `${pPath}.id`,
        message: `Duplicate profile id '${profile.id}'.`,
      });
    } else {
      seenProfileIds.add(profile.id);
    }

    if (profile.screens.length === 0) {
      issues.push({
        code: "empty_screens",
        path: `${pPath}.screens`,
        message: `Profile '${profile.id}' must contain at least one screen.`,
      });
      return;
    }

    if (!profile.screens.some((s) => s.id === profile.activeScreenId)) {
      issues.push({
        code: "missing_active_screen",
        path: `${pPath}.activeScreenId`,
        message: `activeScreenId '${profile.activeScreenId}' does not exist in profile '${profile.id}'.`,
      });
    }

    const seenScreenIds = new Set<string>();
    profile.screens.forEach((screen, sIndex) => {
      const sPath = `${pPath}.screens[${sIndex}]`;
      if (seenScreenIds.has(screen.id)) {
        issues.push({
          code: "duplicate_screen_id",
          path: `${sPath}.id`,
          message: `Duplicate screen id '${screen.id}' in profile '${profile.id}'.`,
        });
      } else {
        seenScreenIds.add(screen.id);
      }

      if (screen.kind === "shelf") {
        if (!screen.shelf) {
          issues.push({
            code: "missing_shelf_semantics",
            path: `${sPath}.shelf`,
            message: `Shelf screen '${screen.id}' is missing shelf semantics.`,
          });
        } else if (
          screen.shelf.compactColumns < 1 ||
          screen.shelf.expandedColumns < screen.shelf.compactColumns ||
          screen.shelf.retentionDays < 0
        ) {
          issues.push({
            code: "invalid_shelf_semantics",
            path: `${sPath}.shelf`,
            message: `Shelf screen '${screen.id}' has invalid column or retention settings.`,
          });
        }
        if (screen.widgets.length > 0) {
          issues.push({
            code: "shelf_has_widgets",
            path: `${sPath}.widgets`,
            message: `Shelf screen '${screen.id}' cannot contain grid widgets.`,
          });
        }
        if (screen.groups.length > 0) {
          issues.push({
            code: "shelf_has_groups",
            path: `${sPath}.groups`,
            message: `Shelf screen '${screen.id}' cannot contain widget groups.`,
          });
        }
        return;
      }

      if (screen.grid.columns !== LAYOUT_GRID_COLUMNS) {
        issues.push({
          code: "invalid_grid_columns",
          path: `${sPath}.grid.columns`,
          message: `Grid screen '${screen.id}' must use ${LAYOUT_GRID_COLUMNS} columns.`,
        });
      }

      const screenWidgetIds = new Set<string>();
      const visibleWidgets: LayoutWidget[] = [];

      screen.widgets.forEach((widget, wIndex) => {
        const wPath = `${sPath}.widgets[${wIndex}]`;
        if (seenWidgetIds.has(widget.id)) {
          issues.push({
            code: "duplicate_widget_id",
            path: `${wPath}.id`,
            message: `Duplicate widget id '${widget.id}'.`,
          });
        } else {
          seenWidgetIds.add(widget.id);
        }
        screenWidgetIds.add(widget.id);

        const constraints = effectiveConstraints(widget);
        if (widget.frame.x < 0 || widget.frame.y < 0 || widget.frame.x + widget.frame.w > LAYOUT_GRID_COLUMNS) {
          issues.push({
            code: "frame_out_of_bounds",
            path: `${wPath}.frame`,
            message: `Widget '${widget.id}' frame exceeds 12-column grid bounds.`,
          });
        }
        if (widget.frame.w < constraints.minW || widget.frame.h < constraints.minH) {
          issues.push({
            code: "frame_below_minimum",
            path: `${wPath}.frame`,
            message: `Widget '${widget.id}' is smaller than minimum size ${constraints.minW}x${constraints.minH}.`,
          });
        }
        if (constraints.maxW !== undefined && widget.frame.w > constraints.maxW) {
          issues.push({
            code: "frame_above_maximum",
            path: `${wPath}.frame`,
            message: `Widget '${widget.id}' exceeds maximum width ${constraints.maxW}.`,
          });
        }
        if (constraints.maxH !== undefined && widget.frame.h > constraints.maxH) {
          issues.push({
            code: "frame_above_maximum",
            path: `${wPath}.frame`,
            message: `Widget '${widget.id}' exceeds maximum height ${constraints.maxH}.`,
          });
        }

        if (!widget.hidden) visibleWidgets.push(widget);
      });

      for (let i = 0; i < visibleWidgets.length; i += 1) {
        for (let j = i + 1; j < visibleWidgets.length; j += 1) {
          if (framesIntersect(visibleWidgets[i].frame, visibleWidgets[j].frame)) {
            issues.push({
              code: "overlapping_widgets",
              path: `${sPath}.widgets`,
              message: `Visible widgets '${visibleWidgets[i].id}' and '${visibleWidgets[j].id}' overlap.`,
            });
          }
        }
      }

      const seenGroupIds = new Set<string>();
      const assignedWidgets = new Set<string>();
      screen.groups.forEach((group, gIndex) => {
        const gPath = `${sPath}.groups[${gIndex}]`;
        if (seenGroupIds.has(group.id)) {
          issues.push({
            code: "duplicate_group_id",
            path: `${gPath}.id`,
            message: `Duplicate group id '${group.id}' on screen '${screen.id}'.`,
          });
        } else {
          seenGroupIds.add(group.id);
        }
        if (group.widgetIds.length === 0) {
          issues.push({
            code: "empty_group",
            path: `${gPath}.widgetIds`,
            message: `Group '${group.id}' has no member widgets.`,
          });
        }
        for (const memberId of group.widgetIds) {
          if (!screenWidgetIds.has(memberId)) {
            issues.push({
              code: "dangling_group_member",
              path: `${gPath}.widgetIds`,
              message: `Group '${group.id}' references missing widget '${memberId}'.`,
            });
          }
          if (assignedWidgets.has(memberId)) {
            issues.push({
              code: "widget_in_multiple_groups",
              path: `${gPath}.widgetIds`,
              message: `Widget '${memberId}' belongs to more than one group on screen '${screen.id}'.`,
            });
          } else {
            assignedWidgets.add(memberId);
          }
        }
      });
    });
  });

  if (!document.profiles.some((p) => p.id === document.activeProfileId)) {
    issues.push({
      code: "missing_active_profile",
      path: "activeProfileId",
      message: `activeProfileId '${document.activeProfileId}' does not exist.`,
    });
  }

  return issues;
}

export function normalizeLayoutDocument(document: LayoutDocument): LayoutDocument {
  const next = cloneDocument(document);
  next.schemaVersion = LAYOUT_SCHEMA_VERSION;
  if (next.documentId.trim().length === 0) {
    next.documentId = "layout-default";
  }
  if (next.profiles.length === 0) {
    return {
      schemaVersion: LAYOUT_SCHEMA_VERSION,
      documentId: next.documentId,
      activeProfileId: "profile-default",
      profiles: [
        {
          id: "profile-default",
          name: "Default",
          activeScreenId: "screen-main",
          screens: [
            {
              id: "screen-main",
              name: "Main",
              kind: "grid",
              builtInRole: "dashboard",
              grid: { columns: LAYOUT_GRID_COLUMNS, packing: "vertical", rowUnit: "standard" },
              widgets: [],
              groups: [],
            },
          ],
        },
      ],
    };
  }

  const usedProfileIds = new Set<string>();
  const usedWidgetIds = new Set<string>();

  next.profiles = next.profiles.map((profile) => {
    const profileId = nextStableId(profile.id || "profile", usedProfileIds);
    usedProfileIds.add(profileId);
    const updatedProfile: LayoutProfile = { ...profile, id: profileId };

    if (updatedProfile.screens.length === 0) {
      updatedProfile.screens = [
        {
          id: "screen-main",
          name: "Main",
          kind: "grid",
          builtInRole: "dashboard",
          grid: { columns: LAYOUT_GRID_COLUMNS, packing: "vertical", rowUnit: "standard" },
          widgets: [],
          groups: [],
        },
      ];
    }

    const usedScreenIds = new Set<string>();
    updatedProfile.screens = updatedProfile.screens.map((screen) => {
      const screenId = nextStableId(screen.id || "screen", usedScreenIds);
      usedScreenIds.add(screenId);
      const updatedScreen: LayoutScreen = { ...screen, id: screenId };

      if (updatedScreen.kind === "shelf") {
        updatedScreen.widgets = [];
        updatedScreen.groups = [];
        updatedScreen.shelf = normalizeShelf(updatedScreen.shelf);
        return updatedScreen;
      }

      updatedScreen.grid = { ...updatedScreen.grid, columns: LAYOUT_GRID_COLUMNS };

      const remappedIds = new Map<string, string>();
      updatedScreen.widgets = updatedScreen.widgets.map((widget) => {
        const oldId = widget.id;
        const newId = nextStableId(oldId || "widget", usedWidgetIds);
        usedWidgetIds.add(newId);
        if (!remappedIds.has(oldId)) remappedIds.set(oldId, newId);
        const out: LayoutWidget = { ...widget, id: newId };
        if (out.constraints !== undefined) {
          out.constraints = effectiveConstraints(out);
        }
        return out;
      });

      const validWidgetIds = new Set(updatedScreen.widgets.map((w) => w.id));
      const usedGroupIds = new Set<string>();
      const claimedWidgets = new Set<string>();
      const cleanedGroups: LayoutWidgetGroup[] = [];

      for (const group of updatedScreen.groups) {
        const gid = nextStableId(group.id || "group", usedGroupIds);
        usedGroupIds.add(gid);
        const members: string[] = [];
        for (const rawId of group.widgetIds) {
          const resolved = remappedIds.get(rawId) ?? rawId;
          if (validWidgetIds.has(resolved) && !claimedWidgets.has(resolved)) {
            claimedWidgets.add(resolved);
            members.push(resolved);
          }
        }
        if (members.length > 0) {
          cleanedGroups.push({ ...group, id: gid, widgetIds: members });
        }
      }

      updatedScreen.groups = cleanedGroups;
      return packScreen(updatedScreen);
    });

    if (!updatedProfile.screens.some((s) => s.id === updatedProfile.activeScreenId)) {
      updatedProfile.activeScreenId = updatedProfile.screens[0].id;
    }
    return updatedProfile;
  });

  if (!next.profiles.some((p) => p.id === next.activeProfileId)) {
    next.activeProfileId = next.profiles[0].id;
  }

  return next;
}

export function decodeNormalizedLayoutDocument(json: string): LayoutDocument {
  return normalizeLayoutDocument(decodeLayoutDocument(json));
}

function mergeTheme(
  base: LayoutThemeReference | undefined,
  override: LayoutThemeReference | undefined,
): LayoutThemeReference | undefined {
  if (!override) return base;
  if (!base) return { ...override };
  const merged: LayoutThemeReference = {};
  const themeId = override.themeId ?? base.themeId;
  const appearance = override.appearance ?? base.appearance;
  const surfaceToken = override.surfaceToken ?? base.surfaceToken;
  if (themeId !== undefined) merged.themeId = themeId;
  if (appearance !== undefined) merged.appearance = appearance;
  if (surfaceToken !== undefined) merged.surfaceToken = surfaceToken;
  return merged;
}

/** Resolves effective theme reference fields cascading: widget -> group -> screen -> profile. */
export function resolveThemeReference(
  document: LayoutDocument,
  profileId: string,
  screenId?: string,
  widgetId?: string,
): LayoutThemeReference | undefined {
  const profile = document.profiles.find((p) => p.id === profileId);
  if (!profile) return undefined;
  let resolved = profile.themeRef ? { ...profile.themeRef } : undefined;
  if (screenId) {
    const screen = profile.screens.find((s) => s.id === screenId);
    if (screen) {
      resolved = mergeTheme(resolved, screen.themeRef);
      if (widgetId) {
        const group = screen.groups.find((g) => g.widgetIds.includes(widgetId));
        if (group) resolved = mergeTheme(resolved, group.themeRef);
        const widget = screen.widgets.find((w) => w.id === widgetId);
        if (widget) resolved = mergeTheme(resolved, widget.themeRef);
      }
    }
  }
  return isThemeReferenceEmpty(resolved) ? undefined : resolved;
}

function detachWidgetFromGroups(widgetId: string, screen: LayoutScreen): void {
  screen.groups = screen.groups
    .map((group) => ({ ...group, widgetIds: group.widgetIds.filter((id) => id !== widgetId) }))
    .filter((group) => group.widgetIds.length > 0);
}

function mutateProfile(
  document: LayoutDocument,
  profileId: string,
  fn: (profile: LayoutProfile) => void,
): LayoutDocument {
  const next = cloneDocument(document);
  const profile = next.profiles.find((p) => p.id === profileId);
  if (!profile) throw new LayoutError("profileNotFound", `Layout profile not found: ${profileId}.`);
  fn(profile);
  return next;
}

function mutateScreen(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  fn: (screen: LayoutScreen) => LayoutScreen | void,
): LayoutDocument {
  return mutateProfile(document, profileId, (profile) => {
    const index = profile.screens.findIndex((s) => s.id === screenId);
    if (index < 0) throw new LayoutError("screenNotFound", `Layout screen not found: ${screenId}.`);
    const replacement = fn(profile.screens[index]);
    if (replacement) profile.screens[index] = replacement;
  });
}

function mutateGridScreen(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  fn: (screen: LayoutScreen) => LayoutScreen | void,
): LayoutDocument {
  return mutateScreen(document, profileId, screenId, (screen) => {
    if (screen.kind !== "grid") {
      throw new LayoutError(
        "incompatibleScreenKind",
        `Screen ${screenId} has kind ${screen.kind}, expected grid.`,
      );
    }
    return fn(screen);
  });
}

// MARK: - Widget Operations

export function addWidget(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  widget: LayoutWidget,
  options?: { autoPlace?: boolean },
): LayoutDocument {
  if (allWidgetIds(document).has(widget.id)) {
    throw new LayoutError("duplicateId", `Duplicate layout identifier: ${widget.id}.`);
  }
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const added = structuredClone(widget);
    const constraints = effectiveConstraints(added);
    let clamped = clampFrame(added.frame, constraints);
    if (options?.autoPlace && !added.hidden) {
      const occupied = screen.widgets.filter((w) => !w.hidden).map((w) => w.frame);
      clamped = findFirstOpenSlot(occupied, clamped.w, clamped.h);
    }
    added.frame = clamped;
    screen.widgets.push(added);
    return packScreen(screen, added.hidden ? [] : [added.id]);
  });
}

export function removeWidget(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  widgetId: string,
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const index = screen.widgets.findIndex((w) => w.id === widgetId);
    if (index < 0) throw new LayoutError("widgetNotFound", `Layout widget not found: ${widgetId}.`);
    screen.widgets.splice(index, 1);
    detachWidgetFromGroups(widgetId, screen);
    return packScreen(screen);
  });
}

export function updateWidget(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  widgetId: string,
  mutate: (widget: LayoutWidget) => void,
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const index = screen.widgets.findIndex((w) => w.id === widgetId);
    if (index < 0) throw new LayoutError("widgetNotFound", `Layout widget not found: ${widgetId}.`);
    const updated = structuredClone(screen.widgets[index]);
    mutate(updated);
    updated.id = widgetId;
    screen.widgets[index] = updated;
    return packScreen(screen, updated.hidden ? [] : [widgetId]);
  });
}

export function moveWidget(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  widgetId: string,
  x: number,
  y: number,
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const widget = screen.widgets.find((w) => w.id === widgetId);
    if (!widget) throw new LayoutError("widgetNotFound", `Layout widget not found: ${widgetId}.`);
    if (widget.locked) throw new LayoutError("widgetLocked", `Widget ${widgetId} is locked.`);
    const constraints = effectiveConstraints(widget);
    widget.frame = clampFrame({ x, y, w: widget.frame.w, h: widget.frame.h }, constraints);
    return packScreen(screen, widget.hidden ? [] : [widgetId]);
  });
}

export function resizeWidget(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  widgetId: string,
  w: number,
  h: number,
  position?: { x?: number; y?: number },
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const widget = screen.widgets.find((item) => item.id === widgetId);
    if (!widget) throw new LayoutError("widgetNotFound", `Layout widget not found: ${widgetId}.`);
    if (widget.locked) throw new LayoutError("widgetLocked", `Widget ${widgetId} is locked.`);
    const constraints = effectiveConstraints(widget);
    widget.frame = clampFrame(
      {
        x: position?.x ?? widget.frame.x,
        y: position?.y ?? widget.frame.y,
        w,
        h,
      },
      constraints,
    );
    return packScreen(screen, widget.hidden ? [] : [widgetId]);
  });
}

export function duplicateWidget(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  widgetId: string,
  options?: { newWidgetId?: string; joinSourceGroup?: boolean },
): { document: LayoutDocument; duplicatedWidgetId: string } {
  const existingIds = allWidgetIds(document);
  let copyId: string;
  if (options?.newWidgetId !== undefined) {
    if (existingIds.has(options.newWidgetId)) {
      throw new LayoutError("duplicateId", `Duplicate layout identifier: ${options.newWidgetId}.`);
    }
    copyId = options.newWidgetId;
  } else {
    copyId = nextStableId(`${widgetId}-copy`, existingIds);
  }

  const joinSourceGroup = options?.joinSourceGroup ?? true;

  const updated = mutateGridScreen(document, profileId, screenId, (screen) => {
    const original = screen.widgets.find((w) => w.id === widgetId);
    if (!original) throw new LayoutError("widgetNotFound", `Layout widget not found: ${widgetId}.`);

    const visibleFrames = screen.widgets.filter((w) => !w.hidden).map((w) => w.frame);
    const rightCandidate: LayoutFrame = {
      x: original.frame.x + original.frame.w,
      y: original.frame.y,
      w: original.frame.w,
      h: original.frame.h,
    };
    const copyFrame: LayoutFrame =
      rightCandidate.x + rightCandidate.w <= LAYOUT_GRID_COLUMNS &&
      !visibleFrames.some((f) => framesIntersect(f, rightCandidate))
        ? rightCandidate
        : {
            x: original.frame.x,
            y: original.frame.y + original.frame.h,
            w: original.frame.w,
            h: original.frame.h,
          };

    const duplicate: LayoutWidget = {
      ...structuredClone(original),
      id: copyId,
      frame: copyFrame,
      hidden: false,
      locked: false,
    };
    screen.widgets.push(duplicate);

    if (joinSourceGroup) {
      const group = screen.groups.find((g) => g.widgetIds.includes(widgetId));
      if (group) {
        const pos = group.widgetIds.indexOf(widgetId);
        group.widgetIds.splice(pos + 1, 0, copyId);
      }
    }

    const pinned = original.hidden ? [copyId] : [original.id, copyId];
    return packScreen(screen, pinned);
  });

  return { document: updated, duplicatedWidgetId: copyId };
}

export function setWidgetHidden(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  widgetId: string,
  hidden: boolean,
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const widget = screen.widgets.find((w) => w.id === widgetId);
    if (!widget) throw new LayoutError("widgetNotFound", `Layout widget not found: ${widgetId}.`);
    if (widget.hidden === hidden) return screen;
    widget.hidden = hidden;
    return packScreen(screen, hidden ? [] : [widgetId]);
  });
}

export function transferWidget(
  document: LayoutDocument,
  params: {
    widgetId: string;
    fromProfileId: string;
    fromScreenId: string;
    toProfileId: string;
    toScreenId: string;
    targetPosition?: { x: number; y: number };
  },
): LayoutDocument {
  const { widgetId, fromProfileId, fromScreenId, toProfileId, toScreenId, targetPosition } = params;
  const next = cloneDocument(document);

  const srcProfile = next.profiles.find((p) => p.id === fromProfileId);
  if (!srcProfile) throw new LayoutError("profileNotFound", `Layout profile not found: ${fromProfileId}.`);
  const srcScreenIdx = srcProfile.screens.findIndex((s) => s.id === fromScreenId);
  if (srcScreenIdx < 0) throw new LayoutError("screenNotFound", `Layout screen not found: ${fromScreenId}.`);
  const srcScreen = srcProfile.screens[srcScreenIdx];
  if (srcScreen.kind !== "grid") {
    throw new LayoutError("incompatibleScreenKind", `Screen ${fromScreenId} is not a grid screen.`);
  }

  const dstProfile = next.profiles.find((p) => p.id === toProfileId);
  if (!dstProfile) throw new LayoutError("profileNotFound", `Layout profile not found: ${toProfileId}.`);
  const dstScreenIdx = dstProfile.screens.findIndex((s) => s.id === toScreenId);
  if (dstScreenIdx < 0) throw new LayoutError("screenNotFound", `Layout screen not found: ${toScreenId}.`);
  const dstScreen = dstProfile.screens[dstScreenIdx];
  if (dstScreen.kind !== "grid") {
    throw new LayoutError("incompatibleScreenKind", `Screen ${toScreenId} is not a grid screen.`);
  }

  const widgetIdx = srcScreen.widgets.findIndex((w) => w.id === widgetId);
  if (widgetIdx < 0) throw new LayoutError("widgetNotFound", `Layout widget not found: ${widgetId}.`);

  if (fromProfileId === toProfileId && fromScreenId === toScreenId) {
    if (targetPosition) {
      return moveWidget(next, fromProfileId, fromScreenId, widgetId, targetPosition.x, targetPosition.y);
    }
    return next;
  }

  const [movedWidget] = srcScreen.widgets.splice(widgetIdx, 1);
  detachWidgetFromGroups(widgetId, srcScreen);
  srcProfile.screens[srcScreenIdx] = packScreen(srcScreen);

  const constraints = effectiveConstraints(movedWidget);
  if (targetPosition) {
    movedWidget.frame = clampFrame(
      { x: targetPosition.x, y: targetPosition.y, w: movedWidget.frame.w, h: movedWidget.frame.h },
      constraints,
    );
  } else {
    const clamped = clampFrame(movedWidget.frame, constraints);
    if (!movedWidget.hidden) {
      const occupied = dstScreen.widgets.filter((w) => !w.hidden).map((w) => w.frame);
      movedWidget.frame = findFirstOpenSlot(occupied, clamped.w, clamped.h);
    } else {
      movedWidget.frame = clamped;
    }
  }

  dstScreen.widgets.push(movedWidget);
  dstProfile.screens[dstScreenIdx] = packScreen(dstScreen, movedWidget.hidden ? [] : [movedWidget.id]);
  return next;
}

// MARK: - Group Operations

export function groupWidgets(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  widgetIds: readonly string[],
  name: string,
  options?: { groupId?: string; themeRef?: LayoutThemeReference },
): { document: LayoutDocument; groupId: string } {
  const trimmedName = name.trim();
  if (trimmedName.length === 0) {
    throw new LayoutError("invalidName", "Group name must not be empty.");
  }
  const uniqueMembers: string[] = [];
  const seen = new Set<string>();
  for (const id of widgetIds) {
    if (!seen.has(id)) {
      seen.add(id);
      uniqueMembers.push(id);
    }
  }
  if (uniqueMembers.length === 0) {
    throw new LayoutError("invalidGroupMembers", "At least one widget id is required to form a group.");
  }

  let assignedGroupId = "";
  const updated = mutateGridScreen(document, profileId, screenId, (screen) => {
    const validIds = new Set(screen.widgets.map((w) => w.id));
    for (const id of uniqueMembers) {
      if (!validIds.has(id)) throw new LayoutError("widgetNotFound", `Layout widget not found: ${id}.`);
    }

    const existingGroupIds = new Set(screen.groups.map((g) => g.id));
    if (options?.groupId !== undefined) {
      if (existingGroupIds.has(options.groupId)) {
        throw new LayoutError("duplicateId", `Duplicate layout identifier: ${options.groupId}.`);
      }
      assignedGroupId = options.groupId;
    } else {
      assignedGroupId = nextStableId("group", existingGroupIds);
    }

    for (const id of uniqueMembers) {
      detachWidgetFromGroups(id, screen);
    }

    const group: LayoutWidgetGroup = {
      id: assignedGroupId,
      name: trimmedName,
      widgetIds: uniqueMembers,
      collapsed: false,
    };
    if (options?.themeRef && !isThemeReferenceEmpty(options.themeRef)) {
      group.themeRef = { ...options.themeRef };
    }
    screen.groups.push(group);
  });

  return { document: updated, groupId: assignedGroupId };
}

export function ungroup(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  groupId: string,
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const index = screen.groups.findIndex((g) => g.id === groupId);
    if (index < 0) throw new LayoutError("groupNotFound", `Layout group not found: ${groupId}.`);
    screen.groups.splice(index, 1);
  });
}

export function addWidgetsToGroup(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  groupId: string,
  widgetIds: readonly string[],
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    if (!screen.groups.some((g) => g.id === groupId)) {
      throw new LayoutError("groupNotFound", `Layout group not found: ${groupId}.`);
    }
    const validIds = new Set(screen.widgets.map((w) => w.id));
    const uniqueAdditions: string[] = [];
    const seen = new Set<string>();
    for (const id of widgetIds) {
      if (!validIds.has(id)) throw new LayoutError("widgetNotFound", `Layout widget not found: ${id}.`);
      if (!seen.has(id)) {
        seen.add(id);
        uniqueAdditions.push(id);
      }
    }

    screen.groups = screen.groups
      .map((group) =>
        group.id === groupId
          ? group
          : { ...group, widgetIds: group.widgetIds.filter((id) => !seen.has(id)) },
      )
      .filter((group) => group.id === groupId || group.widgetIds.length > 0);

    const target = screen.groups.find((g) => g.id === groupId);
    if (!target) throw new LayoutError("groupNotFound", `Layout group not found: ${groupId}.`);
    for (const id of uniqueAdditions) {
      if (!target.widgetIds.includes(id)) target.widgetIds.push(id);
    }
  });
}

export function removeWidgetsFromGroup(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  groupId: string,
  widgetIds: readonly string[],
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const index = screen.groups.findIndex((g) => g.id === groupId);
    if (index < 0) throw new LayoutError("groupNotFound", `Layout group not found: ${groupId}.`);
    const toRemove = new Set(widgetIds);
    screen.groups[index].widgetIds = screen.groups[index].widgetIds.filter((id) => !toRemove.has(id));
    if (screen.groups[index].widgetIds.length === 0) {
      screen.groups.splice(index, 1);
    }
  });
}

export function updateGroup(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  groupId: string,
  patch: { name?: string; collapsed?: boolean; themeRef?: LayoutThemeReference | null },
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const group = screen.groups.find((g) => g.id === groupId);
    if (!group) throw new LayoutError("groupNotFound", `Layout group not found: ${groupId}.`);
    if (patch.name !== undefined) {
      const trimmed = patch.name.trim();
      if (trimmed.length === 0) throw new LayoutError("invalidName", "Group name must not be empty.");
      group.name = trimmed;
    }
    if (patch.collapsed !== undefined) {
      group.collapsed = patch.collapsed;
    }
    if (patch.themeRef !== undefined) {
      if (patch.themeRef === null || isThemeReferenceEmpty(patch.themeRef)) {
        delete group.themeRef;
      } else {
        group.themeRef = { ...patch.themeRef };
      }
    }
  });
}

export function moveGroup(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  groupId: string,
  deltaX: number,
  deltaY: number,
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    const group = screen.groups.find((g) => g.id === groupId);
    if (!group) throw new LayoutError("groupNotFound", `Layout group not found: ${groupId}.`);
    const memberSet = new Set(group.widgetIds);
    const visibleMembers = screen.widgets.filter((w) => memberSet.has(w.id) && !w.hidden);
    if (visibleMembers.length === 0) return screen;

    const locked = visibleMembers.find((w) => w.locked);
    if (locked) throw new LayoutError("widgetLocked", `Widget ${locked.id} is locked.`);

    const minX = Math.min(...visibleMembers.map((w) => w.frame.x));
    const maxRight = Math.max(...visibleMembers.map((w) => w.frame.x + w.frame.w));
    const minY = Math.min(...visibleMembers.map((w) => w.frame.y));

    const clampedDX = clamp(deltaX, -minX, LAYOUT_GRID_COLUMNS - maxRight);
    const clampedDY = Math.max(deltaY, -minY);

    for (const widget of screen.widgets) {
      if (memberSet.has(widget.id) && !widget.hidden) {
        widget.frame.x += clampedDX;
        widget.frame.y += clampedDY;
      }
    }

    const pinnedIds = screen.widgets
      .filter((w) => memberSet.has(w.id) && !w.hidden)
      .sort(compareReadingOrder)
      .map((w) => w.id);

    return packScreen(screen, pinnedIds);
  });
}

// MARK: - Screen Operations

export function addScreen(
  document: LayoutDocument,
  profileId: string,
  screen: LayoutScreen,
  options?: { activate?: boolean },
): LayoutDocument {
  const trimmed = screen.name.trim();
  if (trimmed.length === 0) throw new LayoutError("invalidName", "Screen name must not be empty.");
  const existingWidgets = allWidgetIds(document);
  for (const widget of screen.widgets) {
    if (existingWidgets.has(widget.id)) {
      throw new LayoutError("duplicateId", `Duplicate layout identifier: ${widget.id}.`);
    }
  }
  return mutateProfile(document, profileId, (profile) => {
    if (profile.screens.some((s) => s.id === screen.id)) {
      throw new LayoutError("duplicateId", `Duplicate layout identifier: ${screen.id}.`);
    }
    const prepared = packScreen({ ...structuredClone(screen), name: trimmed });
    profile.screens.push(prepared);
    if (options?.activate) profile.activeScreenId = prepared.id;
  });
}

export function removeScreen(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
): LayoutDocument {
  return mutateProfile(document, profileId, (profile) => {
    const index = profile.screens.findIndex((s) => s.id === screenId);
    if (index < 0) throw new LayoutError("screenNotFound", `Layout screen not found: ${screenId}.`);
    if (profile.screens.length <= 1) {
      throw new LayoutError("emptyScreens", `Profile ${profileId} must keep at least one screen.`);
    }
    profile.screens.splice(index, 1);
    if (profile.activeScreenId === screenId) {
      profile.activeScreenId = profile.screens[Math.min(index, profile.screens.length - 1)].id;
    }
  });
}

export function renameScreen(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  name: string,
): LayoutDocument {
  const trimmed = name.trim();
  if (trimmed.length === 0) throw new LayoutError("invalidName", "Screen name must not be empty.");
  return mutateScreen(document, profileId, screenId, (screen) => {
    screen.name = trimmed;
  });
}

export function reorderScreens(
  document: LayoutDocument,
  profileId: string,
  screenIds: readonly string[],
): LayoutDocument {
  return mutateProfile(document, profileId, (profile) => {
    const byId = new Map(profile.screens.map((s) => [s.id, s]));
    const ordered: LayoutScreen[] = [];
    const seen = new Set<string>();
    for (const id of screenIds) {
      if (seen.has(id)) continue;
      const screen = byId.get(id);
      if (!screen) throw new LayoutError("screenNotFound", `Layout screen not found: ${id}.`);
      seen.add(id);
      ordered.push(screen);
    }
    for (const screen of profile.screens) {
      if (!seen.has(screen.id)) ordered.push(screen);
    }
    profile.screens = ordered;
  });
}

export function setActiveScreen(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
): LayoutDocument {
  return mutateProfile(document, profileId, (profile) => {
    if (!profile.screens.some((s) => s.id === screenId)) {
      throw new LayoutError("screenNotFound", `Layout screen not found: ${screenId}.`);
    }
    profile.activeScreenId = screenId;
  });
}

export function duplicateScreen(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  options?: { newName?: string; newScreenId?: string; activate?: boolean },
): { document: LayoutDocument; screenId: string } {
  const usedWidgetIds = allWidgetIds(document);
  let createdScreenId = "";

  const updated = mutateProfile(document, profileId, (profile) => {
    const source = profile.screens.find((s) => s.id === screenId);
    if (!source) throw new LayoutError("screenNotFound", `Layout screen not found: ${screenId}.`);

    const existingScreenIds = new Set(profile.screens.map((s) => s.id));
    if (options?.newScreenId !== undefined) {
      if (existingScreenIds.has(options.newScreenId)) {
        throw new LayoutError("duplicateId", `Duplicate layout identifier: ${options.newScreenId}.`);
      }
      createdScreenId = options.newScreenId;
    } else {
      createdScreenId = nextStableId(`${screenId}-copy`, existingScreenIds);
    }

    const targetName = (options?.newName ?? `${source.name} Copy`).trim();
    if (targetName.length === 0) throw new LayoutError("invalidName", "Screen name must not be empty.");

    const widgetRemap = new Map<string, string>();
    const clonedWidgets = source.widgets.map((widget) => {
      const copy = structuredClone(widget);
      const nextId = nextStableId(`${widget.id}-copy`, usedWidgetIds);
      usedWidgetIds.add(nextId);
      widgetRemap.set(widget.id, nextId);
      copy.id = nextId;
      return copy;
    });

    const usedGroupIds = new Set<string>();
    const clonedGroups = source.groups.map((group) => {
      const copy = structuredClone(group);
      copy.id = nextStableId(`${group.id}-copy`, usedGroupIds);
      usedGroupIds.add(copy.id);
      copy.widgetIds = group.widgetIds
        .map((id) => widgetRemap.get(id))
        .filter((id): id is string => id !== undefined);
      return copy;
    });

    const cloned: LayoutScreen = {
      id: createdScreenId,
      name: targetName,
      kind: source.kind,
      grid: { ...source.grid },
      widgets: clonedWidgets,
      groups: clonedGroups,
    };
    if (source.icon !== undefined) cloned.icon = source.icon;
    if (source.themeRef !== undefined) cloned.themeRef = { ...source.themeRef };
    if (source.kind === "shelf") cloned.shelf = normalizeShelf(source.shelf);
    else if (source.shelf !== undefined) cloned.shelf = { ...source.shelf };

    profile.screens.push(packScreen(cloned));
    if (options?.activate) profile.activeScreenId = createdScreenId;
  });

  return { document: updated, screenId: createdScreenId };
}

export function updateScreenTheme(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  themeRef: LayoutThemeReference | null,
): LayoutDocument {
  return mutateScreen(document, profileId, screenId, (screen) => {
    if (themeRef === null || isThemeReferenceEmpty(themeRef)) {
      delete screen.themeRef;
    } else {
      screen.themeRef = { ...themeRef };
    }
  });
}

export function updateScreenGrid(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  patch: { packing?: LayoutPackingMode; rowUnit?: LayoutRowUnit },
): LayoutDocument {
  return mutateGridScreen(document, profileId, screenId, (screen) => {
    if (patch.packing !== undefined) screen.grid.packing = patch.packing;
    if (patch.rowUnit !== undefined) screen.grid.rowUnit = patch.rowUnit;
    return packScreen(screen);
  });
}

export function updateShelfSemantics(
  document: LayoutDocument,
  profileId: string,
  screenId: string,
  mutate: (shelf: ShelfSemantics) => void,
): LayoutDocument {
  return mutateScreen(document, profileId, screenId, (screen) => {
    if (screen.kind !== "shelf") {
      throw new LayoutError(
        "incompatibleScreenKind",
        `Screen ${screenId} has kind ${screen.kind}, expected shelf.`,
      );
    }
    const semantics = normalizeShelf(screen.shelf);
    mutate(semantics);
    screen.shelf = normalizeShelf(semantics);
  });
}

// MARK: - Profile Operations

export function addProfile(
  document: LayoutDocument,
  profile: LayoutProfile,
  options?: { activate?: boolean },
): LayoutDocument {
  const trimmed = profile.name.trim();
  if (trimmed.length === 0) throw new LayoutError("invalidName", "Profile name must not be empty.");
  if (profile.screens.length === 0) {
    throw new LayoutError("emptyScreens", `Profile ${profile.id} must keep at least one screen.`);
  }
  if (document.profiles.some((p) => p.id === profile.id)) {
    throw new LayoutError("duplicateId", `Duplicate layout identifier: ${profile.id}.`);
  }
  const existingWidgets = allWidgetIds(document);
  for (const screen of profile.screens) {
    for (const widget of screen.widgets) {
      if (existingWidgets.has(widget.id)) {
        throw new LayoutError("duplicateId", `Duplicate layout identifier: ${widget.id}.`);
      }
    }
  }
  const next = cloneDocument(document);
  const added = structuredClone(profile);
  added.name = trimmed;
  added.screens = added.screens.map((s) => packScreen(s));
  if (!added.screens.some((s) => s.id === added.activeScreenId)) {
    added.activeScreenId = added.screens[0].id;
  }
  next.profiles.push(added);
  if (options?.activate) next.activeProfileId = added.id;
  return next;
}

export function removeProfile(document: LayoutDocument, profileId: string): LayoutDocument {
  const index = document.profiles.findIndex((p) => p.id === profileId);
  if (index < 0) throw new LayoutError("profileNotFound", `Layout profile not found: ${profileId}.`);
  if (document.profiles.length <= 1) {
    throw new LayoutError("emptyProfiles", "A layout document must keep at least one profile.");
  }
  const next = cloneDocument(document);
  next.profiles.splice(index, 1);
  if (next.activeProfileId === profileId) {
    next.activeProfileId = next.profiles[Math.min(index, next.profiles.length - 1)].id;
  }
  return next;
}

export function renameProfile(
  document: LayoutDocument,
  profileId: string,
  name: string,
): LayoutDocument {
  const trimmed = name.trim();
  if (trimmed.length === 0) throw new LayoutError("invalidName", "Profile name must not be empty.");
  return mutateProfile(document, profileId, (profile) => {
    profile.name = trimmed;
  });
}

export function duplicateProfile(
  document: LayoutDocument,
  profileId: string,
  options?: { newName?: string; newProfileId?: string; activate?: boolean },
): { document: LayoutDocument; profileId: string } {
  const source = document.profiles.find((p) => p.id === profileId);
  if (!source) throw new LayoutError("profileNotFound", `Layout profile not found: ${profileId}.`);

  const existingProfileIds = new Set(document.profiles.map((p) => p.id));
  let copyProfileId: string;
  if (options?.newProfileId !== undefined) {
    if (existingProfileIds.has(options.newProfileId)) {
      throw new LayoutError("duplicateId", `Duplicate layout identifier: ${options.newProfileId}.`);
    }
    copyProfileId = options.newProfileId;
  } else {
    copyProfileId = nextStableId(`${profileId}-copy`, existingProfileIds);
  }

  const targetName = (options?.newName ?? `${source.name} Copy`).trim();
  if (targetName.length === 0) throw new LayoutError("invalidName", "Profile name must not be empty.");

  const usedWidgetIds = allWidgetIds(document);
  const clonedScreens = source.screens.map((screen) => {
    const widgetRemap = new Map<string, string>();
    const widgets = screen.widgets.map((widget) => {
      const copy = structuredClone(widget);
      const nextId = nextStableId(`${widget.id}-copy`, usedWidgetIds);
      usedWidgetIds.add(nextId);
      widgetRemap.set(widget.id, nextId);
      copy.id = nextId;
      return copy;
    });
    const groups = screen.groups.map((group) => ({
      ...structuredClone(group),
      widgetIds: group.widgetIds
        .map((id) => widgetRemap.get(id))
        .filter((id): id is string => id !== undefined),
    }));
    const clonedScreen: LayoutScreen = {
      id: screen.id,
      name: screen.name,
      kind: screen.kind,
      grid: { ...screen.grid },
      widgets,
      groups,
    };
    if (screen.builtInRole !== undefined) clonedScreen.builtInRole = screen.builtInRole;
    if (screen.icon !== undefined) clonedScreen.icon = screen.icon;
    if (screen.themeRef !== undefined) clonedScreen.themeRef = { ...screen.themeRef };
    if (screen.kind === "shelf") clonedScreen.shelf = normalizeShelf(screen.shelf);
    else if (screen.shelf !== undefined) clonedScreen.shelf = { ...screen.shelf };
    return clonedScreen;
  });

  const clonedProfile: LayoutProfile = {
    id: copyProfileId,
    name: targetName,
    activeScreenId: source.activeScreenId,
    screens: clonedScreens,
  };
  if (source.themeRef !== undefined) clonedProfile.themeRef = { ...source.themeRef };

  const next = cloneDocument(document);
  next.profiles.push(clonedProfile);
  if (options?.activate) next.activeProfileId = copyProfileId;
  return { document: next, profileId: copyProfileId };
}

export function setActiveProfile(document: LayoutDocument, profileId: string): LayoutDocument {
  if (!document.profiles.some((p) => p.id === profileId)) {
    throw new LayoutError("profileNotFound", `Layout profile not found: ${profileId}.`);
  }
  const next = cloneDocument(document);
  next.activeProfileId = profileId;
  return next;
}

export function updateProfileTheme(
  document: LayoutDocument,
  profileId: string,
  themeRef: LayoutThemeReference | null,
): LayoutDocument {
  return mutateProfile(document, profileId, (profile) => {
    if (themeRef === null || isThemeReferenceEmpty(themeRef)) {
      delete profile.themeRef;
    } else {
      profile.themeRef = { ...themeRef };
    }
  });
}
