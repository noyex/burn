// Mirrors the Rust types the app sends (`burn-app/src/model.rs`, `burn-core/src/model.rs`).

export type ProviderId = "claude" | "codex" | "cursor" | "antigravity";
export const PROVIDERS: ProviderId[] = ["claude", "codex", "cursor", "antigravity"];
export const PROVIDER_NAME: Record<ProviderId, string> = {
  claude: "Claude",
  codex: "Codex",
  cursor: "Cursor",
  antigravity: "Antigravity",
};
export const LOGIN_COMMAND: Record<ProviderId, string> = {
  claude: "claude auth login",
  codex: "codex login",
  cursor: "cursor-agent login",
  antigravity: "agy",
};

export interface LimitWindow {
  id: string;
  label: string;
  /** Used, 0...100 (may exceed 100). */
  percent: number;
  /** Epoch ms. */
  resetsAt: number | null;
  minor: boolean;
}

export interface ProviderLimits {
  provider: ProviderId;
  plan: string | null;
  windows: LimitWindow[];
  fetchedAt: number;
}

export type LimitState =
  | { state: "loading" }
  | { state: "loaded"; limits: ProviderLimits }
  | { state: "signedOut" }
  | { state: "failed"; message: string; last: ProviderLimits | null };

export type AccountID = string;

export interface Account {
  id: AccountID;
  sourceID: string;
  provider: ProviderId;
  label: string | null;
}

export interface AccountSnapshot {
  account: Account;
  state: LimitState;
}

export interface AccountPreferences {
  label?: string | null;
  showsInPanel?: boolean | null;
  showsInBar?: boolean | null;
  cardWindow?: string | null;
  barWindow?: string | null;
  hiddenCardWindows?: string[] | null;
}

export interface AccountGroup {
  id: string;
  name: string;
  accountIDs: AccountID[];
}

export interface AccountSettings {
  preferences: Partial<Record<AccountID, AccountPreferences>>;
  groups: AccountGroup[];
}

export type Period = "today" | "week" | "month" | "all";
export const PERIODS: Period[] = ["today", "week", "month", "all"];
export const PERIOD_TITLE: Record<Period, string> = { today: "Today", week: "7D", month: "30D", all: "All" };

export type BucketUnit = "hour" | "day" | "week";

export interface UsageBucket {
  start: number;
  cost: Partial<Record<ProviderId, number>>;
}

export interface UsageSummary {
  period: Period;
  cost: number;
  tokens: number;
  byProvider: Partial<Record<ProviderId, number>>;
  buckets: UsageBucket[];
  unit: BucketUnit;
}

export type PanelLayout = "auto" | "grid" | "list" | "custom";
export type PanelOrder = "manual" | "closestToLimit";
export type CardSize = "s" | "m" | "l";
export type CardColor = "coral" | "mono" | "lavender" | "sky";
export type Tab = "usage" | "shelf";

export type BarGauge = "none" | "bar" | "ring";
export type BarTone = "system" | "accent" | "coral" | "mono" | "lavender" | "sky";

/** How a taskbar entry looks (`burn-core/src/bar.rs`, `BarConfig.swift`). */
export interface BarLook {
  icon: boolean;
  /** The account's name before the number. */
  name: boolean;
  percent: boolean;
  gauge: BarGauge;
  tone: BarTone;
}

/** One custom taskbar entry: an account, or the most used account of a group, a provider or all. */
export interface BarItem {
  id: string;
  account?: AccountID | null;
  provider?: ProviderId | null;
  group?: string | null;
  /** A window id, or `highest`. */
  window: string;
  nickname?: string | null;
  /** Absent follows the bar's look. */
  look?: BarLook | null;
  lowOnly?: boolean | null;
  lowThreshold?: number | null;
  /** A divider goes before it. */
  startsGroup: boolean;
}

export interface BarConfig {
  customized: boolean;
  items: BarItem[];
  look: BarLook;
  lowOnly: boolean;
  /** Percent left at or under which low-only entries show. */
  lowThreshold: number;
  sortsByUsage: boolean;
}

/** One entry the taskbar widget draws (`burn-app/src/model.rs`). */
export interface WidgetEntry {
  provider: ProviderId;
  used: number;
  resetsAt: number | null;
  logo: boolean;
  /** A provider's further window, drawn as "/ 53%". */
  sub: boolean;
  name: string | null;
  percent: boolean;
  gauge: BarGauge;
  tone: BarTone;
  stale: boolean;
  divider: boolean;
}

/** What a custom entry would show, ignoring "only when low". */
export interface BarPreview {
  accountId: AccountID;
  provider: ProviderId;
  name: string | null;
  windowLabel: string;
  percent: number;
  stale: boolean;
}

export interface Settings {
  widgetHidden: ProviderId[];
  widgetWindows: Partial<Record<ProviderId, string>>;
  panelHidden: ProviderId[];
  cardSizes: Partial<Record<ProviderId, CardSize>>;
  cardColors: Partial<Record<ProviderId, CardColor>>;
  cardWindows: Partial<Record<ProviderId, string>>;
  /** Small windows switched off on each card. */
  hiddenCardWindows: Partial<Record<ProviderId, string[]>>;
  providerOrder: ProviderId[];
  panelLayout: PanelLayout;
  panelOrder: PanelOrder;
  showsSpending: boolean;
  tab: Tab;
  shelfExpanded: boolean;
  shelfRetentionDays: number;
  trayOnly: boolean;
  accountSettings: AccountSettings;
  /** The user's own taskbar widget; the per-provider choices apply until it is customized. */
  bar: BarConfig;
}

/** A copied screenshot in the shelf folder; `thumb` is a downscaled PNG that may not exist yet. */
export interface ShelfItem {
  path: string;
  thumb: string;
  /** Epoch ms. */
  date: number;
  width: number;
  height: number;
}

/** A color as CSS: `#RRGGBB`, `#RRGGBBAA`, or `var(--token)` when it follows another token. */
export type ThemePaint = string;

/** What a theme draws on a block over its fill (`docs/themes.md`, "Block backgrounds"). */
export interface ThemeBackground {
  gradient?: { colors: ThemePaint[]; angle: number };
  /** `version` changes when the file does, so the picture reloads. */
  image?: { path: string; opacity: number; version: number };
  pattern?: {
    type: "dots" | "grid" | "lines" | "wave" | "level" | "halftone" | "rain";
    color: ThemePaint;
    /** Wave crests, the level surface, rain heads; absent means `color`. */
    highlight?: ThemePaint;
    opacity: number;
    spacing: number;
    size: number;
    fade: "top" | "bottom" | null;
  };
}

/** The active theme: only what it changes, laid over the defaults in `theme.css`. */
export interface ThemeLook {
  /** Token key to color, for each appearance. */
  light: Record<string, string>;
  dark: Record<string, string>;
  radius: number;
  gap: number;
  pill: number;
  textFont: string | null;
  displayFont: string | null;
  /** By the token of the block's fill. */
  backgrounds: Record<string, ThemeBackground>;
}

/** Up to three colors that tell a theme apart, per appearance. */
export interface ThemeSwatch {
  light: string[];
  dark: string[];
}

export interface ThemeEntry {
  /** File name without `.json`. */
  id: string;
  title: string;
  builtIn: boolean;
  swatch: ThemeSwatch;
}

/** Mirrors `burn-core/src/theme.rs` `ThemeState`. */
export interface ThemeState {
  /** Null is the built-in look. */
  selected: string | null;
  title: string;
  available: ThemeEntry[];
  defaultSwatch: ThemeSwatch;
  /** What's wrong with the selected theme. */
  issues: string[];
  folder: string;
  /** Prompts the user pastes to a coding agent. */
  agentPrompt: string;
  ideasPrompt: string;
  look: ThemeLook;
}

export interface Snapshot {
  connected: ProviderId[];
  limits: Partial<Record<ProviderId, LimitState>>;
  accounts: Partial<Record<AccountID, AccountSnapshot>>;
  usage: UsageSummary | null;
  usageError: string | null;
  period: Period;
  lastSync: number | null;
  syncing: boolean;
  importPercent: number | null;
  hasUsage: boolean;
  /** Newest first. */
  shelf: ShelfItem[];
  settings: Settings;
  theme: ThemeState;
  /** Whether Windows starts Burn at login. */
  launchAtLogin: boolean;
  version: string;
  /** Version of a newer release, when there is one. */
  update: string | null;
  /** The update is downloading and installing. */
  updating: boolean;
  /** What the taskbar widget shows now. */
  widget: WidgetEntry[];
  /** What each custom entry would show, by entry id; missing when it has no data. */
  barPreview: Partial<Record<string, BarPreview>>;
}

export function limitsOf(s: LimitState | undefined): ProviderLimits | null {
  if (!s) return null;
  if (s.state === "loaded") return s.limits;
  if (s.state === "failed") return s.last;
  return null;
}
