//! What the widget shows, independent of how it is drawn. Mirrors the Mac menu bar
//! (`MenuBarImage` in StatusItemController.swift).

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Provider {
    Claude,
    Codex,
    Cursor,
    Antigravity,
}

impl Provider {
    pub fn name(self) -> &'static str {
        match self {
            Provider::Claude => "Claude",
            Provider::Codex => "Codex",
            Provider::Cursor => "Cursor",
            Provider::Antigravity => "Antigravity",
        }
    }
}

/// What an entry draws between its name and its number.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Gauge {
    #[default]
    None,
    Bar,
    Ring,
}

/// The theme token an entry is colored with; `System` keeps the taskbar's own text color.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Tone {
    #[default]
    System,
    Accent,
    Coral,
    Mono,
    Lavender,
    Sky,
}

impl Tone {
    /// Its slot in `LevelColors::tones`; `System` has none.
    pub fn index(self) -> Option<usize> {
        match self {
            Tone::System => None,
            Tone::Accent => Some(0),
            Tone::Coral => Some(1),
            Tone::Mono => Some(2),
            Tone::Lavender => Some(3),
            Tone::Sky => Some(4),
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    pub provider: Provider,
    /// Percent of the limit used, 0–100.
    pub used: f64,
    /// Seconds until the limit resets.
    pub resets_in: Option<u64>,
    /// Drawn with the provider's logo.
    pub logo: bool,
    /// Follows the previous entry as "/ 53%": a provider's further windows.
    pub sub: bool,
    /// The account's name, before the number.
    pub name: Option<String>,
    /// Shows the share left as a number.
    pub percent: bool,
    pub gauge: Gauge,
    pub tone: Tone,
    /// The number is from an earlier read: drawn faded.
    pub stale: bool,
    /// A divider goes before it.
    pub divider: bool,
}

impl Entry {
    /// A provider's entry as the widget has always drawn it: logo and number.
    pub fn new(provider: Provider, used: f64, resets_in: Option<u64>) -> Entry {
        Entry {
            provider,
            used,
            resets_in,
            logo: true,
            sub: false,
            name: None,
            percent: true,
            gauge: Gauge::None,
            tone: Tone::System,
            stale: false,
            divider: false,
        }
    }

    /// Share left, 0–1, for the gauge.
    pub fn fraction_left(&self) -> f32 {
        ((100.0 - self.used).clamp(0.0, 100.0).round() / 100.0) as f32
    }

    /// The text after the gauge: "58%", "/ 58%" for a further window, or nothing.
    pub fn text(&self) -> String {
        match (self.percent, self.sub) {
            (false, _) => String::new(),
            (true, false) => label(self),
            (true, true) => format!("/ {}", label(self)),
        }
    }

    /// True when two entries render identically on the taskbar (ignores `resets_in` ticking
    /// when it is not drawn, and sub-percent noise that rounds to the same value).
    pub fn display_eq(&self, other: &Entry) -> bool {
        self.provider == other.provider
            && self.logo == other.logo
            && self.sub == other.sub
            && self.name == other.name
            && self.percent == other.percent
            && self.gauge == other.gauge
            && self.tone == other.tone
            && self.stale == other.stale
            && self.divider == other.divider
            && self.fraction_left() == other.fraction_left()
            && Level::from_used(self.used) == Level::from_used(other.used)
            && self.text() == other.text()
    }
}

/// Colors (`0xRRGGBB`) a theme puts on the percentage in place of the built-in orange and red.
/// `None` keeps the built-in color.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct LevelColors {
    pub warn: Option<u32>,
    pub full: Option<u32>,
    /// `accent`, `coral`, `mono`, `lavender` and `sky`, for entries the user colored (`Tone::index`).
    pub tones: [Option<u32>; 5],
}

/// `LevelColors` for the light and the dark taskbar, which are themed separately.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct AlertColors {
    pub light: LevelColors,
    pub dark: LevelColors,
}

/// Same thresholds as the Mac app: orange at 20% left, red at 0%.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Level {
    Normal,
    Warn,
    Full,
}

pub const WARN_PERCENT: f64 = 80.0;

impl Level {
    pub fn from_used(used: f64) -> Level {
        // From the rounded share left, so an entry reading "0%" is always Full.
        let left = (100.0 - used).clamp(0.0, 100.0).round();
        if left <= 0.0 {
            Level::Full
        } else if left <= 100.0 - WARN_PERCENT {
            Level::Warn
        } else {
            Level::Normal
        }
    }
}

pub fn remaining(used: f64) -> String {
    format!("{}%", (100.0 - used).clamp(0.0, 100.0).round() as i64)
}

/// Compact reset time for the taskbar: "now", "45m", "3h", "2d".
pub fn short_reset(secs: u64) -> String {
    match secs {
        0 => "now".into(),
        s if s < 3600 => format!("{}m", (s / 60).max(1)),
        s if s < 86_400 => format!("{}h", s / 3600),
        s => format!("{}d", s / 86_400),
    }
}

/// "2h 10m" style, for the panel.
pub fn reset(secs: u64) -> String {
    match secs {
        0 => "now".into(),
        s if s < 3600 => format!("{}m", (s / 60).max(1)),
        s if s < 86_400 => {
            let (h, m) = (s / 3600, (s % 3600) / 60);
            if m == 0 { format!("{h}h") } else { format!("{h}h {m}m") }
        }
        s => format!("{}d", s / 86_400),
    }
}

/// The taskbar label of one entry: "58%", or "0% · 2h" once the limit is used up.
pub fn label(entry: &Entry) -> String {
    let mut text = remaining(entry.used);
    if Level::from_used(entry.used) == Level::Full
        && let Some(secs) = entry.resets_in
    {
        text.push_str(" · ");
        text.push_str(&short_reset(secs));
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn levels_match_the_mac_thresholds() {
        assert_eq!(Level::from_used(42.0), Level::Normal);
        assert_eq!(Level::from_used(80.0), Level::Warn);
        assert_eq!(Level::from_used(79.4), Level::Normal);
        assert_eq!(Level::from_used(99.6), Level::Full);
        assert_eq!(Level::from_used(120.0), Level::Full);
    }

    #[test]
    fn labels() {
        let full = Entry::new(Provider::Claude, 100.0, Some(7_800));
        assert_eq!(label(&full), "0% · 2h");
        let normal = Entry::new(Provider::Codex, 42.4, Some(60));
        assert_eq!(label(&normal), "58%");
        assert_eq!(Entry { sub: true, ..normal.clone() }.text(), "/ 58%");
        assert_eq!(Entry { percent: false, ..normal.clone() }.text(), "");
        assert_eq!(normal.fraction_left(), 0.58);
        assert_eq!(short_reset(59), "1m");
        assert_eq!(reset(7_800), "2h 10m");
        assert_eq!(reset(7_200), "2h");

        let a = Entry::new(Provider::Claude, 42.1, Some(3_600));
        let b = Entry::new(Provider::Claude, 42.2, Some(3_540));
        assert!(a.display_eq(&b));
        let full_a = Entry::new(Provider::Claude, 100.0, Some(7_200));
        let full_b = Entry::new(Provider::Claude, 100.0, Some(3_600));
        assert!(!full_a.display_eq(&full_b));
    }
}
