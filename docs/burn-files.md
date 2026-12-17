# Portable `.burn` files

A `.burn` file packages one shareable Burn customization so it can move cleanly between macOS and Windows:

- `theme`: a standalone Burn 2.0 theme (compatible with `docs/themes.md` from PR #48).
- `layout`: a multi-profile 12-column layout (`activeProfileId` + `profiles`).
- `profile`: a single workspace profile, optionally bundled with its theme (`themeRef.themeId = "burn:embedded"`).
- `tileStyle`: styling for one tile (`surfaceToken`, `appearance`, and/or a theme scope `layer`).

| Property | Value |
|---|---|
| Extension | `.burn` |
| macOS UTI | `app.burn.portable` (conforms to `public.json`) |
| MIME type | `application/vnd.burn+json` |
| Encoding | UTF-8 canonical JSON (UTF-16 sorted keys, 2-space indent, trailing newline) |
| Current version | `1` |

Implementations:

- macOS (Swift): `Sources/Burn/Portable/`
- Windows UI (TypeScript): `windows/ui/src/lib/burnFile/`
- Shared fixtures: `fixtures/burn/`

## Envelope format

Every `.burn` file is a single JSON object:

```json
{
  "format": "burn",
  "version": 1,
  "kind": "profile",
  "name": "Focus Desk",
  "accounts": [
    { "id": "account-1", "kind": "account", "provider": "codex" }
  ],
  "profile": { "...": "..." },
  "theme": { "...": "..." }
}
```

Allowed top-level keys:

| Key | Required | Allowed on | Description |
|---|---|---|---|
| `format` | Yes | All | Must equal `"burn"`. |
| `version` | Yes | All | Integer format version (`1`). Newer versions fail with `unsupportedVersion` and must remain untouched on disk. |
| `kind` | Yes | All | One of `theme`, `layout`, `profile`, `tileStyle`. |
| `name` | No | All | Human display name (shareable label, max 64 UTF-16 units). |
| `accounts` | No | `layout`, `profile` | Anonymous account and account-group placeholders referenced by widgets. |
| `theme` | `theme` only (optional on `profile`) | `theme`, `profile` | Sanitized Burn 2.0 theme JSON. |
| `layout` | `layout` only | `layout` | `{ "activeProfileId": string, "profiles": LayoutProfile[] }`. |
| `profile` | `profile` only | `profile` | Single `LayoutProfile` object. |
| `tileStyle` | `tileStyle` only | `tileStyle` | `{ "surfaceToken"?, "appearance"?, "layer"? }`. |

Unknown envelope keys are dropped and recorded as `droppedKey` issues.

## Security, privacy, and bounds

### Hard bounds (fatal errors)

| Limit | Value | Error code |
|---|---|---|
| Maximum file size | 512 KB (`524288` bytes) | `tooLarge` |
| Maximum JSON nesting depth | `32` (checked before parsing) | `tooDeep` |
| Profiles per layout | `16` | `limitExceeded` |
| Screens per profile | `16` | `limitExceeded` |
| Widgets per screen | `128` | `limitExceeded` |
| Groups per screen | `32` | `limitExceeded` |
| Accounts in `accounts` | `64` | `limitExceeded` |
| Override entries per theme scope | `64` | `limitExceeded` |
| Max label / id length | `64` UTF-16 code units | sanitized (`replacedName` / `renamedId` / `invalidValue`) |
| Max options per widget | `32` | `droppedOption` |
| Max list items (`hiddenWindows`, `stats`, `reset`) | `32` | `droppedOption` / `invalidValue` |
| Max gradient colors | `8` (min `2`) | `invalidValue` |
| Max font fallbacks | `4` | `invalidValue` |

### Privacy guarantees on export

Default exports never contain secrets, OAuth tokens, emails, personal account labels, local account or group ids, user file paths, shell commands, remote URLs, or usage/spend history:

1. **Accounts and group member qualifiers (#59):** `source.domain == "account"` and `"accountGroup"` replace local `targetId` values (including raw ids like `claude/alice@example.com`) with stable anonymous placeholders (`account-1`, `account-group-1`). When an account widget is a group member tile (`domain: "account"` with `source.qualifier` holding the local group id), `qualifier` is anonymized using the same `account-group-*` placeholder table so group summaries and member tiles stay linked.
2. **Account widget ids and legacy instance overrides (#52, #60):** Account and group widgets always receive fresh anonymous ids (`widget-account-1`, `widget-group-1`) on export so canonical slugged ids (`w-usage-account-...`) never leak personal text. When exporting a `profile` with an embedded `theme`, matching `overrides.widget-instances` entries (including legacy `account:<id>`, `group:<id>`, and `member:<group>:<account>` keys) are remapped to the exported anonymous widget id. Any unmatched personal or legacy instance override key is stripped (and always stripped in standalone `theme` exports).
3. **Titles and labels:** Titles on `account` and `accountGroup` widgets are always stripped (`droppedTitle`). Any label containing `@`, `://`, `\`, `..`, leading `/` or `~`, drive paths (`C:\`), blocked URI schemes (`javascript:`, `data:`, `file:`, `mailto:`), or control/bidi characters is rejected or replaced.
4. **Device settings:** Shelf `retentionDays` and `captureEnabled` never travel in `.burn` files (`deviceSettings`); the receiving machine's local Shelf settings apply on import.
5. **Images and fonts:** Theme `backgrounds.<slot>.image` entries are always stripped (`droppedImage`) because they reference local files or external paths. Font lists drop paths and URLs while keeping safe family names.
6. **Strict widget option allowlist:** Only known visual options (`compactHeader`, `hideTitle`, `showProgress`, `showReset`, `showBadge`, `showSparkline`, `showHeader`, `customSurfaceToken`, `customTitle` on non-account widgets, `icon`, `metric`, `display`, `density`, `legacySize`, `orderMode`, `buckets`, `hiddenWindows`, `stats`) and safe local navigation click actions (`click`: `refresh`, `copy`, `details`, `screen:<id>`; `clickActionType`: `none`, `refreshSource`, `copySummary`, `toggleExpanded`, `openSettings` with allowlisted section, `openScreen` pointing to an in-profile screen) are accepted. Arbitrary commands, scripts, `link:...` URLs, `openKnownUrl`, paths, and unknown option keys are always dropped (`droppedOption`).
7. **System overview scopes (#61):** `source.scope` accepts either a single safe id or up to 8 comma-separated safe ids (such as `cpu,memory,disk`).

### Non-destructive import and disk rules

- **Preview before apply:** Inspection (`BurnPortableCodec.inspect` / `inspectBurnFile`) is pure and returns a `BurnImportPreview` with counts, theme sections, issues, and `requiredAccountMappings`.
- **Explicit account remapping:** Importers never auto-bind placeholders to local accounts. Every entry in `requiredAccountMappings` (both `account` and `accountGroup` slots, including group member `qualifier` slots) must be explicitly bound in `BurnAccountMapping`; missing entries throw `unmappedAccount` and unknown local ids throw `unknownLocalAccount`.
- **No overwrites:** Imported themes pick a non-colliding lowercase id (never clobbering built-in themes or existing user themes). Imported profiles append with a unique profile id. Disk export helpers write to a sibling name (`name-2.burn`) by default and refuse to overwrite any existing `.burn` file whose version is newer than `1`.

## Error and issue codes

Fatal errors (`BurnFileError.Code` / `BurnFileErrorCode`):

`tooLarge`, `tooDeep`, `invalidJSON`, `notBurnFile`, `unsupportedVersion`, `invalidEnvelope`, `invalidPayload`, `limitExceeded`, `emptyPayload`, `unmappedAccount`, `unknownLocalAccount`.

Sanitizer diagnostics (`BurnFileIssue.Code` / `BurnFileIssueCode`):

`droppedKey`, `invalidValue`, `clamped`, `droppedImage`, `droppedTitle`, `replacedName`, `renamedId`, `anonymizedAccount`, `droppedOption`, `deviceSettings`, `unusedAccount`.

## Integration API for UI and native file handlers

In **Settings → Portable .burn files**, import a file or export a theme, layout, or profile. Theme Studio also exports its current draft. In **Edit layout**, open the tile inspector to export or apply a tile style. Double-clicking a local `.burn` file opens the same preview as the file picker.

The preview shows omissions and asks for a local account or group for every placeholder. Layout imports append profiles. A profile with a bundled theme links to a new theme file, and a tile style with a theme override links a new theme copy to the target profile. Exports choose a numbered sibling if the filename is already in use.

The following examples describe the codec and native integration points.

### macOS integration (Swift)

1. **Register `.burn` in `Info.plist`:**
   - Add `UTExportedTypeDeclarations` for `UTTypeIdentifier = "app.burn.portable"`, `UTTypeConformsTo = ["public.json"]`, `UTTypeTagSpecification = { "public.filename-extension": ["burn"], "public.mime-type": ["application/vnd.burn+json"] }`.
   - Add `CFBundleDocumentTypes` referencing `app.burn.portable` and route `application(_:open:)` to the import sheet controller.

2. **Export from editor / Theme Studio / Settings:**
   ```swift
   let result = try BurnPortableCodec.exportProfile(
       activeProfile,
       themeData: activeThemeFileData, // optional
       name: activeProfile.name,
       localAccountProviders: localProviderByAccountId // optional ["claude/a@b": "claude"]
   )
   // Save via NSSavePanel (allowedContentTypes: [UTType("app.burn.portable")!]):
   let writtenURL = try BurnPortableFileStore.writeExport(result, to: chosenURL, allowOverwrite: false)
   ```
   Equivalent entry points: `exportTheme(_:name:)`, `exportLayout(_:name:localAccountProviders:)`, `exportTileStyle(surfaceToken:appearance:layerData:name:)`.

3. **Import with preview and explicit remapping:**
   ```swift
   // Step 1: Pure read + inspect (checks 512 KB bound before reading into memory).
   let decoded = try BurnPortableFileStore.readFile(at: fileURL)

   // Step 2: Present decoded.preview in an import confirmation sheet.
   // If decoded.preview.requiresAccountMapping is true, render a picker for each descriptor
   // in decoded.preview.requiredAccountMappings filtered by descriptor.kind and descriptor.provider.

   // Step 3: Materialize after user confirms.
   let plan = try BurnPortableImporter.materializeProfile(
       decoded,
       into: currentLayoutDocument,
       existingThemeIds: installedThemeIds,
       accountMapping: userSelectedMapping,
       availableLocalAccounts: localAccountInventory,
       activate: true
   )

   // Step 4: Persist safely (using #59 hooks so pending editor saves cannot clobber the import).
   if let themePlan = plan.embeddedTheme {
       try BurnPortableFileStore.saveThemeSafely(themePlan, in: ThemeStore.directory)
   }
   try appModel.applyImportedLayout(plan.document, activateProfileId: plan.importedProfileId)
   ```
   For `tileStyle` imports: call `BurnPortableImporter.materializeTileStyle(decoded, targetProfileId:targetScreenId:targetWidgetId:into:)`, save `plan.document`, and if `plan.widgetInstanceOverride != nil`, merge it into `overrides["widget-instances"][plan.targetWidgetId]` in the active user theme (creating a user copy if a built-in theme is active).

### Windows integration (TypeScript + Tauri host)

1. **Tauri host file commands (Rust):**
   - Register `.burn` file association in the Windows installer / Tauri config and expose size-capped read (`<= 512 * 1024` bytes) and non-destructive write commands.
   - Before writing over an existing path, inspect existing bytes via `assertSafeWriteTarget(existingBytes, { allowOverwrite })` (or check `probeBurnFileVersion` so future-version `.burn` files are never overwritten) and pick sibling filenames with `nonCollidingFileName`.

2. **Export from `PanelWorkspaceHost` / Theme Studio (`windows/ui/src/lib/burnFile`):**
   ```ts
   import {
     exportProfileBurnFile,
     exportLayoutBurnFile,
     exportThemeBurnFile,
     exportTileStyleBurnFile,
   } from "$lib/burnFile";

   const exported = exportProfileBurnFile(activeProfile, {
     theme: activeThemeDocument,
     name: activeProfile.name,
     localAccountProviders,
   });
   // Write exported.text via Tauri save dialog using .burn extension.
   ```

3. **Import preview, remapping, and materialization:**
   ```ts
   import {
     inspectBurnFile,
     materializeProfileImport,
     materializeLayoutImport,
     materializeThemeImport,
     materializeTileStyleImport,
   } from "$lib/burnFile";

   const decoded = inspectBurnFile(fileBytes);
   // Render decoded.preview (counts, themeSections, issues, requiredAccountMappings).
   // Collect explicit BurnAccountMapping from user selections against snap accounts and groups.

   const plan = materializeProfileImport(decoded, currentDocument, {
     existingThemeIds,
     accountMapping: userMapping,
     availableLocalAccounts,
     activate: true,
   });
   // If plan.embeddedTheme exists, save `${plan.embeddedTheme.suggestedThemeId}.json` via theme store.
   // Persist plan.document to the layout persistence adapter and refresh PanelWorkspaceHost.
   ```
   For `tileStyle` imports: call `materializeTileStyleImport(decoded, { profileId, screenId, widgetId }, currentDocument)`, persist `plan.document`, and if `plan.widgetInstanceOverride` is defined, apply it to `overrides["widget-instances"][plan.targetWidgetId]` via the #52/#60 Theme Studio scoped override API.
