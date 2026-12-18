//! Themes: a port of `ThemeSpec.swift` and the file handling of `ThemeStore.swift`.
//!
//! A theme file is laid over the built-in look. Whatever it leaves out keeps its built-in value,
//! so a theme written for an older Burn keeps working when new tokens appear. The token keys are a
//! public contract shared with the Mac app and `docs/themes.md`: never rename or remove one.

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fmt;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, UNIX_EPOCH};

/// An sRGB color with alpha, written in themes as `#RGB`, `#RRGGBB` or `#RRGGBBAA`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rgba {
    pub r: f64,
    pub g: f64,
    pub b: f64,
    pub a: f64,
}

impl Rgba {
    pub fn from_hex(hex: u32) -> Rgba {
        let channel = |shift: u32| f64::from((hex >> shift) & 0xFF) / 255.0;
        Rgba { r: channel(16), g: channel(8), b: channel(0), a: 1.0 }
    }

    pub fn with_alpha(self, a: f64) -> Rgba {
        Rgba { a, ..self }
    }

    pub fn parse(text: &str) -> Option<Rgba> {
        let digits = text.trim_matches(|c| c == ' ' || c == '\t').strip_prefix('#')?;
        if !digits.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let expanded: String;
        let digits = if digits.len() == 3 {
            expanded = digits.chars().flat_map(|c| [c, c]).collect();
            expanded.as_str()
        } else {
            digits
        };
        match digits.len() {
            6 => Some(Rgba::from_hex(u32::from_str_radix(digits, 16).ok()?)),
            8 => {
                let value = u64::from_str_radix(digits, 16).ok()?;
                Some(Rgba::from_hex((value >> 8) as u32).with_alpha((value & 0xFF) as f64 / 255.0))
            }
            _ => None,
        }
    }

    /// `#RRGGBB`, or `#RRGGBBAA` when not opaque. Uppercase.
    pub fn hex(&self) -> String {
        let byte = |c: f64| format!("{:02X}", (c * 255.0).round() as i64);
        let mut out = format!("#{}{}{}", byte(self.r), byte(self.g), byte(self.b));
        if self.a < 1.0 {
            out.push_str(&byte(self.a));
        }
        out
    }

    /// WCAG relative luminance.
    pub fn luminance(&self) -> f64 {
        let linear = |c: f64| if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) };
        0.2126 * linear(self.r) + 0.7152 * linear(self.g) + 0.0722 * linear(self.b)
    }

    pub fn is_light(&self) -> bool {
        self.luminance() > 0.5
    }

    /// Near-black or white, whichever reads better on this fill.
    pub fn readable_ink(&self) -> Rgba {
        let dark = Rgba::from_hex(0x141414);
        let on_dark = (self.luminance() + 0.05) / (dark.luminance() + 0.05);
        let on_white = 1.05 / (self.luminance() + 0.05);
        if on_dark >= on_white { dark } else { Rgba::from_hex(0xFFFFFF) }
    }
}

/// Every color a theme can set. The key is the name in theme files and the CSS variable in the
/// panel.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Token {
    Base,
    Neutral,
    NeutralHover,
    Raised,
    Text,
    Secondary,
    Surface,
    Switcher,
    SwitcherInk,
    Hairline,
    Shadow,
    Accent,
    AccentInk,
    Coral,
    CoralInk,
    Mono,
    MonoInk,
    Lavender,
    LavenderInk,
    Sky,
    SkyInk,
    WarnOnLight,
    FullOnLight,
    WarnOnDark,
    FullOnDark,
    Danger,
    MenuBarWarn,
    MenuBarFull,
    Selection,
}

impl Token {
    pub const ALL: [Token; 29] = [
        Token::Base,
        Token::Neutral,
        Token::NeutralHover,
        Token::Raised,
        Token::Text,
        Token::Secondary,
        Token::Surface,
        Token::Switcher,
        Token::SwitcherInk,
        Token::Hairline,
        Token::Shadow,
        Token::Accent,
        Token::AccentInk,
        Token::Coral,
        Token::CoralInk,
        Token::Mono,
        Token::MonoInk,
        Token::Lavender,
        Token::LavenderInk,
        Token::Sky,
        Token::SkyInk,
        Token::WarnOnLight,
        Token::FullOnLight,
        Token::WarnOnDark,
        Token::FullOnDark,
        Token::Danger,
        Token::MenuBarWarn,
        Token::MenuBarFull,
        Token::Selection,
    ];

    /// Fills whose text color is derived when a theme changes the fill but not the ink.
    pub const INK_PAIRS: [(Token, Token); 6] = [
        (Token::Accent, Token::AccentInk),
        (Token::Switcher, Token::SwitcherInk),
        (Token::Coral, Token::CoralInk),
        (Token::Mono, Token::MonoInk),
        (Token::Lavender, Token::LavenderInk),
        (Token::Sky, Token::SkyInk),
    ];

    pub fn key(self) -> &'static str {
        match self {
            Token::Base => "base",
            Token::Neutral => "neutral",
            Token::NeutralHover => "neutral-hover",
            Token::Raised => "raised",
            Token::Text => "text",
            Token::Secondary => "secondary",
            Token::Surface => "surface",
            Token::Switcher => "switcher",
            Token::SwitcherInk => "switcher-ink",
            Token::Hairline => "hairline",
            Token::Shadow => "shadow",
            Token::Accent => "accent",
            Token::AccentInk => "accent-ink",
            Token::Coral => "coral",
            Token::CoralInk => "coral-ink",
            Token::Mono => "mono",
            Token::MonoInk => "mono-ink",
            Token::Lavender => "lavender",
            Token::LavenderInk => "lavender-ink",
            Token::Sky => "sky",
            Token::SkyInk => "sky-ink",
            Token::WarnOnLight => "warn-on-light",
            Token::FullOnLight => "full-on-light",
            Token::WarnOnDark => "warn-on-dark",
            Token::FullOnDark => "full-on-dark",
            Token::Danger => "danger",
            Token::MenuBarWarn => "menubar-warn",
            Token::MenuBarFull => "menubar-full",
            Token::Selection => "selection",
        }
    }

    pub fn from_key(key: &str) -> Option<Token> {
        Token::ALL.into_iter().find(|t| t.key() == key)
    }

    /// Built-in value; `None` means "the system color" (taskbar alerts, the selection ring).
    pub fn standard(self, dark: bool) -> Option<Rgba> {
        let pick = |light: u32, dark_hex: u32| Rgba::from_hex(if dark { dark_hex } else { light });
        let hex = Rgba::from_hex;
        Some(match self {
            Token::Base => pick(0xF7F5F2, 0x161514),
            Token::Neutral => pick(0xECE9E4, 0x252321),
            Token::NeutralHover => pick(0xE3DFD9, 0x302D2B),
            Token::Raised => pick(0xFFFFFF, 0x3D3936),
            Token::Text => pick(0x1C1A17, 0xF2EFEA),
            Token::Secondary => pick(0x7A746C, 0x9C958C),
            Token::Surface => pick(0xFBFAF8, 0x1F1D1B),
            Token::Switcher => pick(0x1C1A17, 0x2E2B28),
            Token::SwitcherInk => hex(0xFFFFFF),
            Token::Hairline => {
                if dark {
                    hex(0xFFFFFF).with_alpha(0.08)
                } else {
                    hex(0x000000).with_alpha(0.04)
                }
            }
            Token::Shadow => hex(0x000000).with_alpha(if dark { 0.4 } else { 0.16 }),
            Token::Accent => hex(0xDFF26B),
            Token::AccentInk => hex(0x1A1D06),
            Token::Coral => hex(0xD97757),
            Token::CoralInk => hex(0xFFFFFF),
            Token::Mono => pick(0x141414, 0xF2F1EE),
            Token::MonoInk => pick(0xFFFFFF, 0x141414),
            Token::Lavender => hex(0xC9C5FF),
            Token::LavenderInk => hex(0x1B1840),
            Token::Sky => hex(0xB4DDF7),
            Token::SkyInk => hex(0x0C2C42),
            Token::WarnOnLight => hex(0xC25E00),
            Token::FullOnLight => hex(0xD92D20),
            Token::WarnOnDark => hex(0xFFB340),
            Token::FullOnDark => hex(0xFF6B5E),
            Token::Danger => pick(0xFF3B30, 0xFF453A),
            Token::MenuBarWarn | Token::MenuBarFull | Token::Selection => return None,
        })
    }
}

/// A color written out, or another token's color so it follows light and dark.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Paint {
    Color(Rgba),
    Token(Token),
}

impl Paint {
    pub fn parse(text: &str) -> Option<Paint> {
        if let Some(color) = Rgba::parse(text) {
            return Some(Paint::Color(color));
        }
        // Tokens that default to a system color have nothing to paint with.
        Token::from_key(text).filter(|t| t.standard(false).is_some()).map(Paint::Token)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Gradient {
    pub colors: Vec<Paint>,
    /// Degrees, as in CSS: 0 runs bottom to top, 90 left to right, 180 top to bottom.
    pub angle: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PatternKind {
    Dots,
    Grid,
    Lines,
    /// Animated: rows of dots rolling like a wave seen from above.
    Wave,
    /// Animated: the block filled up to what's left of its limit, with a moving surface.
    Level,
    /// Animated: a dot grid whose dots swell and shrink in drifting patches.
    Halftone,
    /// Animated: drops of dots falling down columns, leaving a fading trail.
    Rain,
}

impl PatternKind {
    /// Every kind, in the order the "unknown type" message lists them.
    const ALL: [PatternKind; 7] = [
        PatternKind::Dots,
        PatternKind::Grid,
        PatternKind::Lines,
        PatternKind::Wave,
        PatternKind::Level,
        PatternKind::Halftone,
        PatternKind::Rain,
    ];

    /// Kinds that move while the panel is open.
    pub fn is_animated(self) -> bool {
        matches!(self, PatternKind::Wave | PatternKind::Level | PatternKind::Halftone | PatternKind::Rain)
    }

    fn from_key(key: &str) -> Option<PatternKind> {
        PatternKind::ALL.into_iter().find(|kind| kind.key() == key)
    }

    fn key(self) -> &'static str {
        match self {
            PatternKind::Dots => "dots",
            PatternKind::Grid => "grid",
            PatternKind::Lines => "lines",
            PatternKind::Wave => "wave",
            PatternKind::Level => "level",
            PatternKind::Halftone => "halftone",
            PatternKind::Rain => "rain",
        }
    }
}

/// Edge a pattern fades out toward.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Fade {
    Top,
    Bottom,
}

impl Fade {
    fn from_key(key: &str) -> Option<Fade> {
        match key {
            "top" => Some(Fade::Top),
            "bottom" => Some(Fade::Bottom),
            _ => None,
        }
    }

    fn key(self) -> &'static str {
        match self {
            Fade::Top => "top",
            Fade::Bottom => "bottom",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Pattern {
    pub kind: PatternKind,
    pub color: Paint,
    /// Wave crests, the level's surface and the heads of rain drops; `None` uses `color`.
    pub highlight: Option<Paint>,
    pub opacity: f64,
    /// Distance between marks, and how thick each one is, in points.
    pub spacing: f64,
    pub size: f64,
    pub fade: Option<Fade>,
}

impl Pattern {
    pub fn new(kind: PatternKind, color: Paint) -> Pattern {
        Pattern { kind, color, highlight: None, opacity: 0.25, spacing: 8.0, size: 1.5, fade: None }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Image {
    /// A file in the folder of the theme file.
    pub file: String,
    pub opacity: f64,
}

/// What a theme draws on a block on top of its fill color.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct BlockBackground {
    pub gradient: Option<Gradient>,
    pub image: Option<Image>,
    pub pattern: Option<Pattern>,
}

impl BlockBackground {
    /// Blocks that can carry a background, with the ink a pattern defaults to. Sorted by key.
    const SLOTS: [(Token, Token); 7] = [
        (Token::Accent, Token::AccentInk),
        (Token::Coral, Token::CoralInk),
        (Token::Lavender, Token::LavenderInk),
        (Token::Mono, Token::MonoInk),
        (Token::Neutral, Token::Text),
        (Token::Sky, Token::SkyInk),
        (Token::Surface, Token::Text),
    ];

    /// The ink a pattern on this block defaults to; `None` when the block can't carry a background.
    pub fn slot_ink(slot: Token) -> Option<Token> {
        Self::SLOTS.iter().find(|(s, _)| *s == slot).map(|(_, ink)| *ink)
    }
}

pub const RADIUS_RANGE: (f64, f64) = (0.0, 24.0);
pub const GAP_RANGE: (f64, f64) = (2.0, 12.0);
pub const PILL_RANGE: (f64, f64) = (0.0, 999.0);
pub const TYPOGRAPHY_SCALE_RANGE: (f64, f64) = (0.75, 1.5);
pub const TYPOGRAPHY_DISPLAY_SCALE_RANGE: (f64, f64) = (0.75, 1.6);
pub const SPACING_PADDING_RANGE: (f64, f64) = (4.0, 28.0);
pub const SPACING_ITEM_GAP_RANGE: (f64, f64) = (2.0, 20.0);
pub const BORDER_WIDTH_RANGE: (f64, f64) = (0.0, 4.0);
pub const BORDER_OPACITY_RANGE: (f64, f64) = (0.0, 1.0);
pub const SHADOW_RADIUS_RANGE: (f64, f64) = (0.0, 48.0);
pub const SHADOW_Y_RANGE: (f64, f64) = (-16.0, 24.0);
pub const SHADOW_OPACITY_RANGE: (f64, f64) = (0.0, 1.0);
pub const EFFECTS_BLUR_RANGE: (f64, f64) = (0.0, 40.0);
pub const EFFECTS_OPACITY_RANGE: (f64, f64) = (0.2, 1.0);
pub const MOTION_DURATION_SCALE_RANGE: (f64, f64) = (0.0, 2.0);
pub const METER_THICKNESS_RANGE: (f64, f64) = (2.0, 20.0);
pub const METER_RADIUS_RANGE: (f64, f64) = (0.0, 999.0);
pub const METER_TRACK_OPACITY_RANGE: (f64, f64) = (0.0, 1.0);

// MARK: opaque scope identifiers

fn is_valid_scope_identifier(raw: &str) -> bool {
    if raw.is_empty() {
        return false;
    }
    if raw.chars().next().is_some_and(char::is_whitespace) || raw.chars().next_back().is_some_and(char::is_whitespace) {
        return false;
    }
    raw.chars().all(|c| {
        let code = c as u32;
        code >= 0x20 && code != 0x7F
    })
}

macro_rules! opaque_scope_id {
    ($(#[$meta:meta])* $name:ident) => {
        $(#[$meta])*
        #[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
        #[serde(transparent)]
        pub struct $name(pub String);

        impl $name {
            pub fn new(raw: impl Into<String>) -> Self {
                Self(raw.into())
            }

            pub fn as_str(&self) -> &str {
                &self.0
            }

            pub fn is_valid(&self) -> bool {
                is_valid_scope_identifier(&self.0)
            }

            pub fn is_valid_str(raw: &str) -> bool {
                is_valid_scope_identifier(raw)
            }
        }

        impl From<&str> for $name {
            fn from(value: &str) -> Self {
                Self(value.to_string())
            }
        }

        impl From<String> for $name {
            fn from(value: String) -> Self {
                Self(value)
            }
        }

        impl fmt::Display for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str(&self.0)
            }
        }
    };
}

opaque_scope_id!(
    /// Opaque screen identifier for scoped theme overrides, decoupled from layout definitions.
    ScreenId
);
opaque_scope_id!(
    /// Opaque widget type identifier for scoped theme overrides, decoupled from widget catalogs.
    WidgetTypeId
);
opaque_scope_id!(
    /// Opaque widget instance identifier for scoped theme overrides, decoupled from layout storage.
    WidgetInstanceId
);

/// A single layer in the theme override hierarchy: global > screen > widget type > widget instance.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum ThemeScope {
    Global,
    Screen(ScreenId),
    WidgetType(WidgetTypeId),
    WidgetInstance(WidgetInstanceId),
}

impl ThemeScope {
    /// Resolution precedence where higher values override lower values.
    pub fn precedence(&self) -> u8 {
        match self {
            ThemeScope::Global => 0,
            ThemeScope::Screen(_) => 1,
            ThemeScope::WidgetType(_) => 2,
            ThemeScope::WidgetInstance(_) => 3,
        }
    }

    pub fn json_path_prefix(&self) -> String {
        match self {
            ThemeScope::Global => String::new(),
            ThemeScope::Screen(id) => format!("overrides.screens.{id}"),
            ThemeScope::WidgetType(id) => format!("overrides.widget-types.{id}"),
            ThemeScope::WidgetInstance(id) => format!("overrides.widget-instances.{id}"),
        }
    }
}

/// Target context used to resolve effective theme values across scopes.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash)]
pub struct ScopeContext {
    pub screen: Option<ScreenId>,
    pub widget_type: Option<WidgetTypeId>,
    pub widget_instance: Option<WidgetInstanceId>,
}

impl ScopeContext {
    pub fn global() -> Self {
        Self::default()
    }

    pub fn with_screen(mut self, screen: impl Into<ScreenId>) -> Self {
        self.screen = Some(screen.into());
        self
    }

    pub fn with_widget_type(mut self, widget_type: impl Into<WidgetTypeId>) -> Self {
        self.widget_type = Some(widget_type.into());
        self
    }

    pub fn with_widget_instance(mut self, widget_instance: impl Into<WidgetInstanceId>) -> Self {
        self.widget_instance = Some(widget_instance.into());
        self
    }

    /// Active scopes ordered from lowest to highest precedence (later wins).
    pub fn resolution_chain(&self) -> Vec<ThemeScope> {
        let mut chain = vec![ThemeScope::Global];
        if let Some(screen) = &self.screen {
            chain.push(ThemeScope::Screen(screen.clone()));
        }
        if let Some(widget_type) = &self.widget_type {
            chain.push(ThemeScope::WidgetType(widget_type.clone()));
        }
        if let Some(widget_instance) = &self.widget_instance {
            chain.push(ThemeScope::WidgetInstance(widget_instance.clone()));
        }
        chain
    }
}

/// Provenance of a resolved style value, for visual editors and debugging.
#[derive(Clone, Debug, Default, PartialEq, Eq, Hash)]
pub enum ValueOrigin {
    #[default]
    BuiltIn,
    Scope(ThemeScope),
}

// MARK: extended theme styling

/// Corner radii and outer block spacing. Mirrors `ResolvedTheme.radius`, `gap` and `pill`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ShapeStyle {
    pub radius: f64,
    pub gap: f64,
    pub pill: f64,
}

impl Default for ShapeStyle {
    fn default() -> Self {
        Self { radius: 14.0, gap: 6.0, pill: 999.0 }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum FontWeight {
    Regular,
    #[default]
    Medium,
    Semibold,
    Bold,
}

impl FontWeight {
    const ALL: [FontWeight; 4] = [FontWeight::Regular, FontWeight::Medium, FontWeight::Semibold, FontWeight::Bold];

    pub fn key(self) -> &'static str {
        match self {
            FontWeight::Regular => "regular",
            FontWeight::Medium => "medium",
            FontWeight::Semibold => "semibold",
            FontWeight::Bold => "bold",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.key() == key)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum DisplayFontWeight {
    Medium,
    Semibold,
    Bold,
    #[default]
    Heavy,
}

impl DisplayFontWeight {
    const ALL: [DisplayFontWeight; 4] =
        [DisplayFontWeight::Medium, DisplayFontWeight::Semibold, DisplayFontWeight::Bold, DisplayFontWeight::Heavy];

    pub fn key(self) -> &'static str {
        match self {
            DisplayFontWeight::Medium => "medium",
            DisplayFontWeight::Semibold => "semibold",
            DisplayFontWeight::Bold => "bold",
            DisplayFontWeight::Heavy => "heavy",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.key() == key)
    }
}

/// Optional typography scale, weight and numeral controls.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TypographyStyle {
    pub scale: f64,
    pub display_scale: f64,
    pub weight: FontWeight,
    pub display_weight: DisplayFontWeight,
    pub tabular_numbers: bool,
}

impl Default for TypographyStyle {
    fn default() -> Self {
        Self {
            scale: 1.0,
            display_scale: 1.0,
            weight: FontWeight::Medium,
            display_weight: DisplayFontWeight::Heavy,
            tabular_numbers: true,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct TypographyOverride {
    pub scale: Option<f64>,
    pub display_scale: Option<f64>,
    pub weight: Option<FontWeight>,
    pub display_weight: Option<DisplayFontWeight>,
    pub tabular_numbers: Option<bool>,
}

impl TypographyOverride {
    pub fn is_empty(&self) -> bool {
        self.scale.is_none()
            && self.display_scale.is_none()
            && self.weight.is_none()
            && self.display_weight.is_none()
            && self.tabular_numbers.is_none()
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Density {
    Compact,
    #[default]
    Comfortable,
    Spacious,
}

impl Density {
    const ALL: [Density; 3] = [Density::Compact, Density::Comfortable, Density::Spacious];

    pub fn key(self) -> &'static str {
        match self {
            Density::Compact => "compact",
            Density::Comfortable => "comfortable",
            Density::Spacious => "spacious",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.key() == key)
    }
}

/// Optional block padding and visual density controls.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SpacingStyle {
    pub density: Density,
    pub padding: f64,
    pub item_gap: f64,
}

impl Default for SpacingStyle {
    fn default() -> Self {
        Self { density: Density::Comfortable, padding: 12.0, item_gap: 8.0 }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct SpacingOverride {
    pub density: Option<Density>,
    pub padding: Option<f64>,
    pub item_gap: Option<f64>,
}

impl SpacingOverride {
    pub fn is_empty(&self) -> bool {
        self.density.is_none() && self.padding.is_none() && self.item_gap.is_none()
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum BorderLineStyle {
    None,
    #[default]
    Solid,
    Dashed,
}

impl BorderLineStyle {
    const ALL: [BorderLineStyle; 3] = [BorderLineStyle::None, BorderLineStyle::Solid, BorderLineStyle::Dashed];

    pub fn key(self) -> &'static str {
        match self {
            BorderLineStyle::None => "none",
            BorderLineStyle::Solid => "solid",
            BorderLineStyle::Dashed => "dashed",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.key() == key)
    }
}

/// Optional block border styling.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct BorderStyle {
    pub width: f64,
    pub style: BorderLineStyle,
    pub color: Paint,
    pub opacity: f64,
}

impl Default for BorderStyle {
    fn default() -> Self {
        Self { width: 0.5, style: BorderLineStyle::Solid, color: Paint::Token(Token::Hairline), opacity: 1.0 }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct BorderOverride {
    pub width: Option<f64>,
    pub style: Option<BorderLineStyle>,
    pub color: Option<Paint>,
    pub opacity: Option<f64>,
}

impl BorderOverride {
    pub fn is_empty(&self) -> bool {
        self.width.is_none() && self.style.is_none() && self.color.is_none() && self.opacity.is_none()
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ShadowLevel {
    None,
    Subtle,
    #[default]
    Medium,
    Strong,
}

impl ShadowLevel {
    const ALL: [ShadowLevel; 4] = [ShadowLevel::None, ShadowLevel::Subtle, ShadowLevel::Medium, ShadowLevel::Strong];

    pub fn key(self) -> &'static str {
        match self {
            ShadowLevel::None => "none",
            ShadowLevel::Subtle => "subtle",
            ShadowLevel::Medium => "medium",
            ShadowLevel::Strong => "strong",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.key() == key)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum SurfaceMaterial {
    #[default]
    Solid,
    Translucent,
    Glass,
}

impl SurfaceMaterial {
    const ALL: [SurfaceMaterial; 3] = [SurfaceMaterial::Solid, SurfaceMaterial::Translucent, SurfaceMaterial::Glass];

    pub fn key(self) -> &'static str {
        match self {
            SurfaceMaterial::Solid => "solid",
            SurfaceMaterial::Translucent => "translucent",
            SurfaceMaterial::Glass => "glass",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.key() == key)
    }
}

/// Optional surface depth, shadow, material and translucency styling.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EffectsStyle {
    pub shadow: ShadowLevel,
    pub shadow_radius: f64,
    pub shadow_y: f64,
    pub shadow_opacity: f64,
    pub material: SurfaceMaterial,
    pub blur: f64,
    pub opacity: f64,
}

impl Default for EffectsStyle {
    fn default() -> Self {
        Self {
            shadow: ShadowLevel::Medium,
            shadow_radius: 20.0,
            shadow_y: 4.0,
            shadow_opacity: 1.0,
            material: SurfaceMaterial::Solid,
            blur: 0.0,
            opacity: 1.0,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct EffectsOverride {
    pub shadow: Option<ShadowLevel>,
    pub shadow_radius: Option<f64>,
    pub shadow_y: Option<f64>,
    pub shadow_opacity: Option<f64>,
    pub material: Option<SurfaceMaterial>,
    pub blur: Option<f64>,
    pub opacity: Option<f64>,
}

impl EffectsOverride {
    pub fn is_empty(&self) -> bool {
        self.shadow.is_none()
            && self.shadow_radius.is_none()
            && self.shadow_y.is_none()
            && self.shadow_opacity.is_none()
            && self.material.is_none()
            && self.blur.is_none()
            && self.opacity.is_none()
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum MotionPreset {
    None,
    Subtle,
    #[default]
    Standard,
    Snappy,
}

impl MotionPreset {
    const ALL: [MotionPreset; 4] =
        [MotionPreset::None, MotionPreset::Subtle, MotionPreset::Standard, MotionPreset::Snappy];

    pub fn key(self) -> &'static str {
        match self {
            MotionPreset::None => "none",
            MotionPreset::Subtle => "subtle",
            MotionPreset::Standard => "standard",
            MotionPreset::Snappy => "snappy",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.key() == key)
    }
}

/// Optional transition and animation controls.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MotionStyle {
    pub preset: MotionPreset,
    pub duration_scale: f64,
    pub animated_patterns: bool,
    pub respect_reduce_motion: bool,
}

impl Default for MotionStyle {
    fn default() -> Self {
        Self {
            preset: MotionPreset::Standard,
            duration_scale: 1.0,
            animated_patterns: true,
            respect_reduce_motion: true,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct MotionOverride {
    pub preset: Option<MotionPreset>,
    pub duration_scale: Option<f64>,
    pub animated_patterns: Option<bool>,
    pub respect_reduce_motion: Option<bool>,
}

impl MotionOverride {
    pub fn is_empty(&self) -> bool {
        self.preset.is_none()
            && self.duration_scale.is_none()
            && self.animated_patterns.is_none()
            && self.respect_reduce_motion.is_none()
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum MeterKind {
    #[default]
    Bar,
    Segmented,
    Ring,
    Minimal,
}

impl MeterKind {
    const ALL: [MeterKind; 4] = [MeterKind::Bar, MeterKind::Segmented, MeterKind::Ring, MeterKind::Minimal];

    pub fn key(self) -> &'static str {
        match self {
            MeterKind::Bar => "bar",
            MeterKind::Segmented => "segmented",
            MeterKind::Ring => "ring",
            MeterKind::Minimal => "minimal",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.key() == key)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ChartStyle {
    #[default]
    Bar,
    Line,
    Area,
    Spark,
}

impl ChartStyle {
    const ALL: [ChartStyle; 4] = [ChartStyle::Bar, ChartStyle::Line, ChartStyle::Area, ChartStyle::Spark];

    pub fn key(self) -> &'static str {
        match self {
            ChartStyle::Bar => "bar",
            ChartStyle::Line => "line",
            ChartStyle::Area => "area",
            ChartStyle::Spark => "spark",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.key() == key)
    }
}

/// Optional progress meter and usage chart styling.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MeterStyle {
    pub style: MeterKind,
    pub chart_style: ChartStyle,
    pub thickness: f64,
    pub radius: f64,
    pub track_opacity: f64,
    pub show_labels: bool,
    pub fill: Option<Paint>,
    pub track: Option<Paint>,
}

impl Default for MeterStyle {
    fn default() -> Self {
        Self {
            style: MeterKind::Bar,
            chart_style: ChartStyle::Bar,
            thickness: 6.0,
            radius: 999.0,
            track_opacity: 0.16,
            show_labels: true,
            fill: None,
            track: None,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct MeterOverride {
    pub style: Option<MeterKind>,
    pub chart_style: Option<ChartStyle>,
    pub thickness: Option<f64>,
    pub radius: Option<f64>,
    pub track_opacity: Option<f64>,
    pub show_labels: Option<bool>,
    pub fill: Option<Paint>,
    pub track: Option<Paint>,
}

impl MeterOverride {
    pub fn is_empty(&self) -> bool {
        self.style.is_none()
            && self.chart_style.is_none()
            && self.thickness.is_none()
            && self.radius.is_none()
            && self.track_opacity.is_none()
            && self.show_labels.is_none()
            && self.fill.is_none()
            && self.track.is_none()
    }
}

// MARK: scoped overrides and resets

/// Identifies a section, field, token or background layer to restore to Burn's built-in default.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum ResetTarget {
    All,
    Colors,
    Light,
    Dark,
    Color(Token),
    LightColor(Token),
    DarkColor(Token),
    Shape,
    ShapeRadius,
    ShapeGap,
    ShapePill,
    Fonts,
    FontsText,
    FontsDisplay,
    Backgrounds,
    Background(Token),
    BackgroundGradient(Token),
    BackgroundImage(Token),
    BackgroundPattern(Token),
    Typography,
    TypographyScale,
    TypographyDisplayScale,
    TypographyWeight,
    TypographyDisplayWeight,
    TypographyTabularNumbers,
    Spacing,
    SpacingDensity,
    SpacingPadding,
    SpacingItemGap,
    Borders,
    BordersWidth,
    BordersStyle,
    BordersColor,
    BordersOpacity,
    Effects,
    EffectsShadow,
    EffectsShadowRadius,
    EffectsShadowY,
    EffectsShadowOpacity,
    EffectsMaterial,
    EffectsBlur,
    EffectsOpacity,
    Motion,
    MotionPreset,
    MotionDurationScale,
    MotionAnimatedPatterns,
    MotionRespectReduceMotion,
    Meters,
    MetersStyle,
    MetersChartStyle,
    MetersThickness,
    MetersRadius,
    MetersTrackOpacity,
    MetersShowLabels,
    MetersFill,
    MetersTrack,
}

impl ResetTarget {
    pub fn parse(raw: &str) -> Option<Self> {
        Some(match raw {
            "all" => Self::All,
            "colors" => Self::Colors,
            "light" => Self::Light,
            "dark" => Self::Dark,
            "shape" => Self::Shape,
            "shape.radius" => Self::ShapeRadius,
            "shape.gap" => Self::ShapeGap,
            "shape.pill" => Self::ShapePill,
            "fonts" => Self::Fonts,
            "fonts.text" => Self::FontsText,
            "fonts.display" => Self::FontsDisplay,
            "backgrounds" => Self::Backgrounds,
            "typography" => Self::Typography,
            "typography.scale" => Self::TypographyScale,
            "typography.display-scale" => Self::TypographyDisplayScale,
            "typography.weight" => Self::TypographyWeight,
            "typography.display-weight" => Self::TypographyDisplayWeight,
            "typography.tabular-numbers" => Self::TypographyTabularNumbers,
            "spacing" => Self::Spacing,
            "spacing.density" => Self::SpacingDensity,
            "spacing.padding" => Self::SpacingPadding,
            "spacing.item-gap" => Self::SpacingItemGap,
            "borders" => Self::Borders,
            "borders.width" => Self::BordersWidth,
            "borders.style" => Self::BordersStyle,
            "borders.color" => Self::BordersColor,
            "borders.opacity" => Self::BordersOpacity,
            "effects" => Self::Effects,
            "effects.shadow" => Self::EffectsShadow,
            "effects.shadow-radius" => Self::EffectsShadowRadius,
            "effects.shadow-y" => Self::EffectsShadowY,
            "effects.shadow-opacity" => Self::EffectsShadowOpacity,
            "effects.material" => Self::EffectsMaterial,
            "effects.blur" => Self::EffectsBlur,
            "effects.opacity" => Self::EffectsOpacity,
            "motion" => Self::Motion,
            "motion.preset" => Self::MotionPreset,
            "motion.duration-scale" => Self::MotionDurationScale,
            "motion.animated-patterns" => Self::MotionAnimatedPatterns,
            "motion.respect-reduce-motion" => Self::MotionRespectReduceMotion,
            "meters" => Self::Meters,
            "meters.style" => Self::MetersStyle,
            "meters.chart-style" => Self::MetersChartStyle,
            "meters.thickness" => Self::MetersThickness,
            "meters.radius" => Self::MetersRadius,
            "meters.track-opacity" => Self::MetersTrackOpacity,
            "meters.show-labels" => Self::MetersShowLabels,
            "meters.fill" => Self::MetersFill,
            "meters.track" => Self::MetersTrack,
            _ => {
                let parts: Vec<&str> = raw.split('.').collect();
                match parts.as_slice() {
                    ["colors", name] => Self::Color(Token::from_key(name)?),
                    ["light", name] => Self::LightColor(Token::from_key(name)?),
                    ["dark", name] => Self::DarkColor(Token::from_key(name)?),
                    ["backgrounds", name] => {
                        let slot = Token::from_key(name)?;
                        BlockBackground::slot_ink(slot)?;
                        Self::Background(slot)
                    }
                    ["backgrounds", name, layer] => {
                        let slot = Token::from_key(name)?;
                        BlockBackground::slot_ink(slot)?;
                        match *layer {
                            "gradient" => Self::BackgroundGradient(slot),
                            "image" => Self::BackgroundImage(slot),
                            "pattern" => Self::BackgroundPattern(slot),
                            _ => return None,
                        }
                    }
                    _ => return None,
                }
            }
        })
    }

    pub fn key(self) -> String {
        match self {
            Self::All => "all".into(),
            Self::Colors => "colors".into(),
            Self::Light => "light".into(),
            Self::Dark => "dark".into(),
            Self::Color(t) => format!("colors.{}", t.key()),
            Self::LightColor(t) => format!("light.{}", t.key()),
            Self::DarkColor(t) => format!("dark.{}", t.key()),
            Self::Shape => "shape".into(),
            Self::ShapeRadius => "shape.radius".into(),
            Self::ShapeGap => "shape.gap".into(),
            Self::ShapePill => "shape.pill".into(),
            Self::Fonts => "fonts".into(),
            Self::FontsText => "fonts.text".into(),
            Self::FontsDisplay => "fonts.display".into(),
            Self::Backgrounds => "backgrounds".into(),
            Self::Background(slot) => format!("backgrounds.{}", slot.key()),
            Self::BackgroundGradient(slot) => format!("backgrounds.{}.gradient", slot.key()),
            Self::BackgroundImage(slot) => format!("backgrounds.{}.image", slot.key()),
            Self::BackgroundPattern(slot) => format!("backgrounds.{}.pattern", slot.key()),
            Self::Typography => "typography".into(),
            Self::TypographyScale => "typography.scale".into(),
            Self::TypographyDisplayScale => "typography.display-scale".into(),
            Self::TypographyWeight => "typography.weight".into(),
            Self::TypographyDisplayWeight => "typography.display-weight".into(),
            Self::TypographyTabularNumbers => "typography.tabular-numbers".into(),
            Self::Spacing => "spacing".into(),
            Self::SpacingDensity => "spacing.density".into(),
            Self::SpacingPadding => "spacing.padding".into(),
            Self::SpacingItemGap => "spacing.item-gap".into(),
            Self::Borders => "borders".into(),
            Self::BordersWidth => "borders.width".into(),
            Self::BordersStyle => "borders.style".into(),
            Self::BordersColor => "borders.color".into(),
            Self::BordersOpacity => "borders.opacity".into(),
            Self::Effects => "effects".into(),
            Self::EffectsShadow => "effects.shadow".into(),
            Self::EffectsShadowRadius => "effects.shadow-radius".into(),
            Self::EffectsShadowY => "effects.shadow-y".into(),
            Self::EffectsShadowOpacity => "effects.shadow-opacity".into(),
            Self::EffectsMaterial => "effects.material".into(),
            Self::EffectsBlur => "effects.blur".into(),
            Self::EffectsOpacity => "effects.opacity".into(),
            Self::Motion => "motion".into(),
            Self::MotionPreset => "motion.preset".into(),
            Self::MotionDurationScale => "motion.duration-scale".into(),
            Self::MotionAnimatedPatterns => "motion.animated-patterns".into(),
            Self::MotionRespectReduceMotion => "motion.respect-reduce-motion".into(),
            Self::Meters => "meters".into(),
            Self::MetersStyle => "meters.style".into(),
            Self::MetersChartStyle => "meters.chart-style".into(),
            Self::MetersThickness => "meters.thickness".into(),
            Self::MetersRadius => "meters.radius".into(),
            Self::MetersTrackOpacity => "meters.track-opacity".into(),
            Self::MetersShowLabels => "meters.show-labels".into(),
            Self::MetersFill => "meters.fill".into(),
            Self::MetersTrack => "meters.track".into(),
        }
    }
}

/// Style overrides applied at a single scope layer. Omitted fields inherit from enclosing scopes;
/// `resets` restore targeted fields or sections to Burn's built-in defaults before local fields apply.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ThemeOverride {
    pub resets: BTreeSet<ResetTarget>,
    pub light: BTreeMap<Token, Rgba>,
    pub dark: BTreeMap<Token, Rgba>,
    pub radius: Option<f64>,
    pub gap: Option<f64>,
    pub pill: Option<f64>,
    pub text_font: Option<String>,
    pub display_font: Option<String>,
    pub backgrounds: BTreeMap<Token, BlockBackground>,
    pub typography: TypographyOverride,
    pub spacing: SpacingOverride,
    pub borders: BorderOverride,
    pub effects: EffectsOverride,
    pub motion: MotionOverride,
    pub meters: MeterOverride,
}

impl ThemeOverride {
    pub fn is_empty(&self) -> bool {
        self.resets.is_empty()
            && self.light.is_empty()
            && self.dark.is_empty()
            && self.radius.is_none()
            && self.gap.is_none()
            && self.pill.is_none()
            && self.text_font.is_none()
            && self.display_font.is_none()
            && self.backgrounds.is_empty()
            && self.typography.is_empty()
            && self.spacing.is_empty()
            && self.borders.is_empty()
            && self.effects.is_empty()
            && self.motion.is_empty()
            && self.meters.is_empty()
    }
}

/// Scoped theme override tables keyed by opaque identifiers.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ThemeOverrides {
    pub screens: BTreeMap<ScreenId, ThemeOverride>,
    pub widget_types: BTreeMap<WidgetTypeId, ThemeOverride>,
    pub widget_instances: BTreeMap<WidgetInstanceId, ThemeOverride>,
}

impl ThemeOverrides {
    pub fn is_empty(&self) -> bool {
        self.screens.is_empty() && self.widget_types.is_empty() && self.widget_instances.is_empty()
    }

    pub fn get(&self, scope: &ThemeScope) -> Option<&ThemeOverride> {
        match scope {
            ThemeScope::Global => None,
            ThemeScope::Screen(id) => self.screens.get(id),
            ThemeScope::WidgetType(id) => self.widget_types.get(id),
            ThemeScope::WidgetInstance(id) => self.widget_instances.get(id),
        }
    }

    pub fn set(&mut self, scope: ThemeScope, value: Option<ThemeOverride>) {
        let value = value.filter(|v| !v.is_empty());
        match (scope, value) {
            (ThemeScope::Global, _) => {}
            (ThemeScope::Screen(id), Some(v)) => {
                self.screens.insert(id, v);
            }
            (ThemeScope::Screen(id), None) => {
                self.screens.remove(&id);
            }
            (ThemeScope::WidgetType(id), Some(v)) => {
                self.widget_types.insert(id, v);
            }
            (ThemeScope::WidgetType(id), None) => {
                self.widget_types.remove(&id);
            }
            (ThemeScope::WidgetInstance(id), Some(v)) => {
                self.widget_instances.insert(id, v);
            }
            (ThemeScope::WidgetInstance(id), None) => {
                self.widget_instances.remove(&id);
            }
        }
    }
}

// MARK: diagnostics and resolution provenance

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum DiagnosticSeverity {
    Warning,
    Error,
}

impl DiagnosticSeverity {
    pub fn key(self) -> &'static str {
        match self {
            DiagnosticSeverity::Warning => "warning",
            DiagnosticSeverity::Error => "error",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum DiagnosticCode {
    InvalidJson,
    InvalidRoot,
    UnknownKey,
    InvalidType,
    UnknownToken,
    InvalidColor,
    InvalidPaint,
    OutOfRange,
    InvalidEnum,
    MissingFont,
    InvalidFont,
    InvalidImagePath,
    MissingImage,
    InvalidGradient,
    InvalidBackgroundSlot,
    InvalidScopeId,
    InvalidResetTarget,
}

impl DiagnosticCode {
    pub fn key(self) -> &'static str {
        match self {
            DiagnosticCode::InvalidJson => "invalid-json",
            DiagnosticCode::InvalidRoot => "invalid-root",
            DiagnosticCode::UnknownKey => "unknown-key",
            DiagnosticCode::InvalidType => "invalid-type",
            DiagnosticCode::UnknownToken => "unknown-token",
            DiagnosticCode::InvalidColor => "invalid-color",
            DiagnosticCode::InvalidPaint => "invalid-paint",
            DiagnosticCode::OutOfRange => "out-of-range",
            DiagnosticCode::InvalidEnum => "invalid-enum",
            DiagnosticCode::MissingFont => "missing-font",
            DiagnosticCode::InvalidFont => "invalid-font",
            DiagnosticCode::InvalidImagePath => "invalid-image-path",
            DiagnosticCode::MissingImage => "missing-image",
            DiagnosticCode::InvalidGradient => "invalid-gradient",
            DiagnosticCode::InvalidBackgroundSlot => "invalid-background-slot",
            DiagnosticCode::InvalidScopeId => "invalid-scope-id",
            DiagnosticCode::InvalidResetTarget => "invalid-reset-target",
        }
    }
}

/// Structured validation or parsing diagnostic emitted for a theme.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Diagnostic {
    pub severity: DiagnosticSeverity,
    pub code: DiagnosticCode,
    pub path: String,
    pub scope: ThemeScope,
    pub message: String,
}

/// Outcome of parsing a theme file with both resolved values and structured diagnostics.
#[derive(Clone, Debug, PartialEq)]
pub struct ParseResult {
    pub theme: ResolvedTheme,
    pub diagnostics: Vec<Diagnostic>,
}

impl ParseResult {
    pub fn issues(&self) -> Vec<String> {
        self.diagnostics.iter().map(|d| d.message.clone()).collect()
    }

    pub fn has_errors(&self) -> bool {
        self.diagnostics.iter().any(|d| d.severity == DiagnosticSeverity::Error)
    }

    pub fn is_valid(&self) -> bool {
        self.diagnostics.is_empty()
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct BackgroundOrigins {
    pub gradient: ValueOrigin,
    pub image: ValueOrigin,
    pub pattern: ValueOrigin,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TypographyOrigins {
    pub scale: ValueOrigin,
    pub display_scale: ValueOrigin,
    pub weight: ValueOrigin,
    pub display_weight: ValueOrigin,
    pub tabular_numbers: ValueOrigin,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SpacingOrigins {
    pub density: ValueOrigin,
    pub padding: ValueOrigin,
    pub item_gap: ValueOrigin,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct BorderOrigins {
    pub width: ValueOrigin,
    pub style: ValueOrigin,
    pub color: ValueOrigin,
    pub opacity: ValueOrigin,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct EffectsOrigins {
    pub shadow: ValueOrigin,
    pub shadow_radius: ValueOrigin,
    pub shadow_y: ValueOrigin,
    pub shadow_opacity: ValueOrigin,
    pub material: ValueOrigin,
    pub blur: ValueOrigin,
    pub opacity: ValueOrigin,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MotionOrigins {
    pub preset: ValueOrigin,
    pub duration_scale: ValueOrigin,
    pub animated_patterns: ValueOrigin,
    pub respect_reduce_motion: ValueOrigin,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MeterOrigins {
    pub style: ValueOrigin,
    pub chart_style: ValueOrigin,
    pub thickness: ValueOrigin,
    pub radius: ValueOrigin,
    pub track_opacity: ValueOrigin,
    pub show_labels: ValueOrigin,
    pub fill: ValueOrigin,
    pub track: ValueOrigin,
}

/// Tracks which scope (or built-in default) produced each resolved style property.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ValueOrigins {
    pub light: BTreeMap<Token, ValueOrigin>,
    pub dark: BTreeMap<Token, ValueOrigin>,
    pub radius: ValueOrigin,
    pub gap: ValueOrigin,
    pub pill: ValueOrigin,
    pub text_font: ValueOrigin,
    pub display_font: ValueOrigin,
    pub backgrounds: BTreeMap<Token, BackgroundOrigins>,
    pub typography: TypographyOrigins,
    pub spacing: SpacingOrigins,
    pub borders: BorderOrigins,
    pub effects: EffectsOrigins,
    pub motion: MotionOrigins,
    pub meters: MeterOrigins,
}

impl ValueOrigins {
    pub fn color(&self, token: Token, dark: bool) -> ValueOrigin {
        let map = if dark { &self.dark } else { &self.light };
        map.get(&token).cloned().unwrap_or(ValueOrigin::BuiltIn)
    }
}

/// Flattened effective theme for a scope context paired with value provenance.
#[derive(Clone, Debug, PartialEq)]
pub struct ThemeResolution {
    pub context: ScopeContext,
    pub theme: ResolvedTheme,
    pub origins: ValueOrigins,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct GlobalExplicit {
    pub(crate) derived_light: BTreeSet<Token>,
    pub(crate) derived_dark: BTreeSet<Token>,
    pub(crate) display_font_inherited: bool,
    pub(crate) radius: bool,
    pub(crate) gap: bool,
    pub(crate) pill: bool,
    pub(crate) typography: BTreeSet<&'static str>,
    pub(crate) spacing: BTreeSet<&'static str>,
    pub(crate) borders: BTreeSet<&'static str>,
    pub(crate) effects: BTreeSet<&'static str>,
    pub(crate) motion: BTreeSet<&'static str>,
    pub(crate) meters: BTreeSet<&'static str>,
}

/// A theme file laid over the built-in look.
#[derive(Clone, Debug, PartialEq)]
pub struct ResolvedTheme {
    pub name: String,
    pub light: BTreeMap<Token, Rgba>,
    pub dark: BTreeMap<Token, Rgba>,
    pub radius: f64,
    pub gap: f64,
    /// Corner radius of buttons, pills and the tab switcher; the default is fully round.
    pub pill: f64,
    pub backgrounds: BTreeMap<Token, BlockBackground>,
    /// Font family for text and for the big numbers; `None` keeps the built-in font.
    pub text_font: Option<String>,
    pub display_font: Option<String>,
    pub typography: TypographyStyle,
    pub spacing: SpacingStyle,
    pub borders: BorderStyle,
    pub effects: EffectsStyle,
    pub motion: MotionStyle,
    pub meters: MeterStyle,
    pub overrides: ThemeOverrides,
    pub(crate) global_explicit: GlobalExplicit,
}

impl Default for ResolvedTheme {
    fn default() -> Self {
        ResolvedTheme {
            name: "Default".into(),
            light: BTreeMap::new(),
            dark: BTreeMap::new(),
            radius: 14.0,
            gap: 6.0,
            pill: 999.0,
            backgrounds: BTreeMap::new(),
            text_font: None,
            display_font: None,
            typography: TypographyStyle::default(),
            spacing: SpacingStyle::default(),
            borders: BorderStyle::default(),
            effects: EffectsStyle::default(),
            motion: MotionStyle::default(),
            meters: MeterStyle::default(),
            overrides: ThemeOverrides::default(),
            global_explicit: GlobalExplicit::default(),
        }
    }
}

impl ResolvedTheme {
    /// The built-in look.
    pub fn standard() -> ResolvedTheme {
        ResolvedTheme::default()
    }

    pub fn shape(&self) -> ShapeStyle {
        ShapeStyle { radius: self.radius, gap: self.gap, pill: self.pill }
    }

    pub fn color(&self, token: Token, dark: bool) -> Option<Rgba> {
        let set = if dark { &self.dark } else { &self.light };
        set.get(&token).copied().or_else(|| token.standard(dark))
    }

    /// Up to three colors that tell this theme from the others, most important first.
    pub fn swatch(&self, dark: bool) -> Vec<Rgba> {
        let resolve = |paint: &Paint| match paint {
            Paint::Color(c) => Some(*c),
            Paint::Token(t) => self.color(*t, dark),
        };
        let mut candidates = vec![self.color(Token::Coral, dark), self.color(Token::Accent, dark)];
        // A theme whose blocks share one fill is told apart by what it draws on them.
        for slot in [Token::Coral, Token::Accent] {
            if let Some(background) = self.backgrounds.get(&slot) {
                if let Some(pattern) = &background.pattern {
                    candidates.push(resolve(&pattern.color));
                }
                if let Some(gradient) = &background.gradient {
                    candidates.extend(gradient.colors.iter().map(resolve));
                }
            }
        }
        candidates.extend(
            [Token::Lavender, Token::Sky, Token::Mono, Token::Text, Token::Secondary].map(|t| self.color(t, dark)),
        );
        let mut picked: Vec<Rgba> = Vec::new();
        for candidate in candidates.into_iter().flatten() {
            if candidate.a > 0.5 && picked.len() < 3 {
                let distinct = picked.iter().all(|other| {
                    let (dr, dg, db) = (candidate.r - other.r, candidate.g - other.g, candidate.b - other.b);
                    (dr * dr + dg * dg + db * db).sqrt() > 0.12
                });
                if distinct {
                    picked.push(candidate);
                }
            }
        }
        if picked.is_empty() {
            picked.push(Rgba::from_hex(0x808080));
        }
        picked
    }

    /// Returns the override layer for a non-global scope, if any.
    pub fn override_for(&self, scope: &ThemeScope) -> Option<&ThemeOverride> {
        self.overrides.get(scope)
    }

    /// Returns a copy with `patch` stored at `scope` (`None` or empty clears the scope to inherit).
    pub fn with_override(&self, scope: ThemeScope, patch: Option<ThemeOverride>) -> ResolvedTheme {
        let mut copy = self.clone();
        copy.overrides.set(scope, patch);
        copy
    }

    /// Returns a copy with additional `targets` reset to built-in defaults in `scope`.
    pub fn with_resets(&self, scope: ThemeScope, targets: impl IntoIterator<Item = ResetTarget>) -> ResolvedTheme {
        if matches!(scope, ThemeScope::Global) {
            return self.clone();
        }
        let mut copy = self.clone();
        let mut layer = copy.overrides.get(&scope).cloned().unwrap_or_default();
        layer.resets.extend(targets);
        copy.overrides.set(scope, Some(layer));
        copy
    }

    /// Flattens this theme for a scope context in precedence order:
    /// global > screen > widget type > widget instance (later wins).
    pub fn resolve(&self, context: &ScopeContext) -> ResolvedTheme {
        self.resolve_with_origins(context).theme
    }

    /// Resolves effective theme values together with value provenance across active scopes.
    pub fn resolve_with_origins(&self, context: &ScopeContext) -> ThemeResolution {
        let mut resolved = self.clone();
        resolved.overrides = ThemeOverrides::default();
        let mut origins = self.initial_global_origins();

        let mut derived_light = self.global_explicit.derived_light.clone();
        let mut derived_dark = self.global_explicit.derived_dark.clone();
        let mut display_font_inherited = self.global_explicit.display_font_inherited;

        for scope in context.resolution_chain().into_iter().skip(1) {
            let Some(layer) = self.overrides.get(&scope) else { continue };
            if layer.is_empty() {
                continue;
            }
            apply_layer(
                layer,
                &scope,
                &mut resolved,
                &mut origins,
                &mut derived_light,
                &mut derived_dark,
                &mut display_font_inherited,
            );
        }

        resolved.global_explicit =
            GlobalExplicit { derived_light, derived_dark, display_font_inherited, ..GlobalExplicit::default() };
        ThemeResolution { context: context.clone(), theme: resolved, origins }
    }

    fn initial_global_origins(&self) -> ValueOrigins {
        let mut origins = ValueOrigins::default();
        let g = || ValueOrigin::Scope(ThemeScope::Global);
        let default_shape = ShapeStyle::default();
        let default_typo = TypographyStyle::default();
        let default_spacing = SpacingStyle::default();
        let default_borders = BorderStyle::default();
        let default_effects = EffectsStyle::default();
        let default_motion = MotionStyle::default();
        let default_meters = MeterStyle::default();

        for &token in self.light.keys() {
            origins.light.insert(token, g());
        }
        for &token in self.dark.keys() {
            origins.dark.insert(token, g());
        }
        if self.global_explicit.radius || self.radius != default_shape.radius {
            origins.radius = g();
        }
        if self.global_explicit.gap || self.gap != default_shape.gap {
            origins.gap = g();
        }
        if self.global_explicit.pill || self.pill != default_shape.pill {
            origins.pill = g();
        }
        if self.text_font.is_some() {
            origins.text_font = g();
        }
        if self.display_font.is_some() {
            origins.display_font = g();
        }
        for (&slot, bg) in &self.backgrounds {
            origins.backgrounds.insert(
                slot,
                BackgroundOrigins {
                    gradient: if bg.gradient.is_some() { g() } else { ValueOrigin::BuiltIn },
                    image: if bg.image.is_some() { g() } else { ValueOrigin::BuiltIn },
                    pattern: if bg.pattern.is_some() { g() } else { ValueOrigin::BuiltIn },
                },
            );
        }
        if self.global_explicit.typography.contains("scale") || self.typography.scale != default_typo.scale {
            origins.typography.scale = g();
        }
        if self.global_explicit.typography.contains("display-scale")
            || self.typography.display_scale != default_typo.display_scale
        {
            origins.typography.display_scale = g();
        }
        if self.global_explicit.typography.contains("weight") || self.typography.weight != default_typo.weight {
            origins.typography.weight = g();
        }
        if self.global_explicit.typography.contains("display-weight")
            || self.typography.display_weight != default_typo.display_weight
        {
            origins.typography.display_weight = g();
        }
        if self.global_explicit.typography.contains("tabular-numbers")
            || self.typography.tabular_numbers != default_typo.tabular_numbers
        {
            origins.typography.tabular_numbers = g();
        }
        if self.global_explicit.spacing.contains("density") || self.spacing.density != default_spacing.density {
            origins.spacing.density = g();
        }
        if self.global_explicit.spacing.contains("padding") || self.spacing.padding != default_spacing.padding {
            origins.spacing.padding = g();
        }
        if self.global_explicit.spacing.contains("item-gap") || self.spacing.item_gap != default_spacing.item_gap {
            origins.spacing.item_gap = g();
        }
        if self.global_explicit.borders.contains("width") || self.borders.width != default_borders.width {
            origins.borders.width = g();
        }
        if self.global_explicit.borders.contains("style") || self.borders.style != default_borders.style {
            origins.borders.style = g();
        }
        if self.global_explicit.borders.contains("color") || self.borders.color != default_borders.color {
            origins.borders.color = g();
        }
        if self.global_explicit.borders.contains("opacity") || self.borders.opacity != default_borders.opacity {
            origins.borders.opacity = g();
        }
        if self.global_explicit.effects.contains("shadow") || self.effects.shadow != default_effects.shadow {
            origins.effects.shadow = g();
        }
        if self.global_explicit.effects.contains("shadow-radius")
            || self.effects.shadow_radius != default_effects.shadow_radius
        {
            origins.effects.shadow_radius = g();
        }
        if self.global_explicit.effects.contains("shadow-y") || self.effects.shadow_y != default_effects.shadow_y {
            origins.effects.shadow_y = g();
        }
        if self.global_explicit.effects.contains("shadow-opacity")
            || self.effects.shadow_opacity != default_effects.shadow_opacity
        {
            origins.effects.shadow_opacity = g();
        }
        if self.global_explicit.effects.contains("material") || self.effects.material != default_effects.material {
            origins.effects.material = g();
        }
        if self.global_explicit.effects.contains("blur") || self.effects.blur != default_effects.blur {
            origins.effects.blur = g();
        }
        if self.global_explicit.effects.contains("opacity") || self.effects.opacity != default_effects.opacity {
            origins.effects.opacity = g();
        }
        if self.global_explicit.motion.contains("preset") || self.motion.preset != default_motion.preset {
            origins.motion.preset = g();
        }
        if self.global_explicit.motion.contains("duration-scale")
            || self.motion.duration_scale != default_motion.duration_scale
        {
            origins.motion.duration_scale = g();
        }
        if self.global_explicit.motion.contains("animated-patterns")
            || self.motion.animated_patterns != default_motion.animated_patterns
        {
            origins.motion.animated_patterns = g();
        }
        if self.global_explicit.motion.contains("respect-reduce-motion")
            || self.motion.respect_reduce_motion != default_motion.respect_reduce_motion
        {
            origins.motion.respect_reduce_motion = g();
        }
        if self.global_explicit.meters.contains("style") || self.meters.style != default_meters.style {
            origins.meters.style = g();
        }
        if self.global_explicit.meters.contains("chart-style") || self.meters.chart_style != default_meters.chart_style
        {
            origins.meters.chart_style = g();
        }
        if self.global_explicit.meters.contains("thickness") || self.meters.thickness != default_meters.thickness {
            origins.meters.thickness = g();
        }
        if self.global_explicit.meters.contains("radius") || self.meters.radius != default_meters.radius {
            origins.meters.radius = g();
        }
        if self.global_explicit.meters.contains("track-opacity")
            || self.meters.track_opacity != default_meters.track_opacity
        {
            origins.meters.track_opacity = g();
        }
        if self.global_explicit.meters.contains("show-labels") || self.meters.show_labels != default_meters.show_labels
        {
            origins.meters.show_labels = g();
        }
        if self.global_explicit.meters.contains("fill") || self.meters.fill.is_some() {
            origins.meters.fill = g();
        }
        if self.global_explicit.meters.contains("track") || self.meters.track.is_some() {
            origins.meters.track = g();
        }
        origins
    }

    /// Validates an in-memory theme (including programmatic edits from a visual editor).
    pub fn validate(&self) -> Vec<Diagnostic> {
        let mut diagnostics = Vec::new();
        let check_range =
            |diags: &mut Vec<Diagnostic>, value: f64, path: String, scope: &ThemeScope, range: (f64, f64)| {
                if !value.is_finite() || !(range.0..=range.1).contains(&value) {
                    let message = format!("{path}: {} is outside {}–{}.", short(value), short(range.0), short(range.1));
                    diags.push(Diagnostic {
                        severity: DiagnosticSeverity::Warning,
                        code: DiagnosticCode::OutOfRange,
                        path,
                        scope: scope.clone(),
                        message,
                    });
                }
            };
        let check_backgrounds =
            |diags: &mut Vec<Diagnostic>, map: &BTreeMap<Token, BlockBackground>, prefix: &str, scope: &ThemeScope| {
                let base = if prefix.is_empty() { "backgrounds".to_string() } else { format!("{prefix}.backgrounds") };
                let mut entries: Vec<(&Token, &BlockBackground)> = map.iter().collect();
                entries.sort_by_key(|(t, _)| t.key());
                for (&slot, bg) in entries {
                    let path = format!("{base}.{}", slot.key());
                    if BlockBackground::slot_ink(slot).is_none() {
                        let names: Vec<&str> = BlockBackground::SLOTS.iter().map(|(s, _)| s.key()).collect();
                        diags.push(Diagnostic {
                            severity: DiagnosticSeverity::Warning,
                            code: DiagnosticCode::InvalidBackgroundSlot,
                            path: path.clone(),
                            scope: scope.clone(),
                            message: format!("{path}: not a block. Use one of {}.", names.join(", ")),
                        });
                        continue;
                    }
                    if let Some(gradient) = &bg.gradient {
                        if gradient.colors.len() < 2 {
                            let cpath = format!("{path}.gradient.colors");
                            diags.push(Diagnostic {
                                severity: DiagnosticSeverity::Warning,
                                code: DiagnosticCode::InvalidGradient,
                                path: cpath.clone(),
                                scope: scope.clone(),
                                message: format!("{cpath}: needs two or more colors (#RRGGBB or token names)."),
                            });
                        }
                        check_range(diags, gradient.angle, format!("{path}.gradient.angle"), scope, (-360.0, 360.0));
                    }
                    if let Some(image) = &bg.image {
                        if !is_safe_image_file_name(&image.file) {
                            let fpath = format!("{path}.image.file");
                            diags.push(Diagnostic {
                                severity: DiagnosticSeverity::Warning,
                                code: DiagnosticCode::InvalidImagePath,
                                path: fpath.clone(),
                                scope: scope.clone(),
                                message: format!("{fpath}: must be the name of a file in the themes folder."),
                            });
                        }
                        check_range(diags, image.opacity, format!("{path}.image.opacity"), scope, (0.0, 1.0));
                    }
                    if let Some(pattern) = &bg.pattern {
                        check_range(diags, pattern.opacity, format!("{path}.pattern.opacity"), scope, (0.0, 1.0));
                        check_range(diags, pattern.spacing, format!("{path}.pattern.spacing"), scope, (3.0, 64.0));
                        check_range(diags, pattern.size, format!("{path}.pattern.size"), scope, (0.5, 16.0));
                    }
                }
            };

        let global = ThemeScope::Global;
        check_range(&mut diagnostics, self.radius, "shape.radius".into(), &global, RADIUS_RANGE);
        check_range(&mut diagnostics, self.gap, "shape.gap".into(), &global, GAP_RANGE);
        check_range(&mut diagnostics, self.pill, "shape.pill".into(), &global, PILL_RANGE);
        check_backgrounds(&mut diagnostics, &self.backgrounds, "", &global);
        check_range(
            &mut diagnostics,
            self.typography.scale,
            "typography.scale".into(),
            &global,
            TYPOGRAPHY_SCALE_RANGE,
        );
        check_range(
            &mut diagnostics,
            self.typography.display_scale,
            "typography.display-scale".into(),
            &global,
            TYPOGRAPHY_DISPLAY_SCALE_RANGE,
        );
        check_range(&mut diagnostics, self.spacing.padding, "spacing.padding".into(), &global, SPACING_PADDING_RANGE);
        check_range(
            &mut diagnostics,
            self.spacing.item_gap,
            "spacing.item-gap".into(),
            &global,
            SPACING_ITEM_GAP_RANGE,
        );
        check_range(&mut diagnostics, self.borders.width, "borders.width".into(), &global, BORDER_WIDTH_RANGE);
        check_range(&mut diagnostics, self.borders.opacity, "borders.opacity".into(), &global, BORDER_OPACITY_RANGE);
        check_range(
            &mut diagnostics,
            self.effects.shadow_radius,
            "effects.shadow-radius".into(),
            &global,
            SHADOW_RADIUS_RANGE,
        );
        check_range(&mut diagnostics, self.effects.shadow_y, "effects.shadow-y".into(), &global, SHADOW_Y_RANGE);
        check_range(
            &mut diagnostics,
            self.effects.shadow_opacity,
            "effects.shadow-opacity".into(),
            &global,
            SHADOW_OPACITY_RANGE,
        );
        check_range(&mut diagnostics, self.effects.blur, "effects.blur".into(), &global, EFFECTS_BLUR_RANGE);
        check_range(&mut diagnostics, self.effects.opacity, "effects.opacity".into(), &global, EFFECTS_OPACITY_RANGE);
        check_range(
            &mut diagnostics,
            self.motion.duration_scale,
            "motion.duration-scale".into(),
            &global,
            MOTION_DURATION_SCALE_RANGE,
        );
        check_range(&mut diagnostics, self.meters.thickness, "meters.thickness".into(), &global, METER_THICKNESS_RANGE);
        check_range(&mut diagnostics, self.meters.radius, "meters.radius".into(), &global, METER_RADIUS_RANGE);
        check_range(
            &mut diagnostics,
            self.meters.track_opacity,
            "meters.track-opacity".into(),
            &global,
            METER_TRACK_OPACITY_RANGE,
        );

        let check_override = |diags: &mut Vec<Diagnostic>,
                              layer: &ThemeOverride,
                              scope: &ThemeScope,
                              id_valid: bool| {
            let prefix = scope.json_path_prefix();
            if !id_valid {
                diags.push(Diagnostic {
                    severity: DiagnosticSeverity::Warning,
                    code: DiagnosticCode::InvalidScopeId,
                    path: prefix.clone(),
                    scope: scope.clone(),
                    message: format!(
                        "{prefix}: invalid identifier, must be non-empty without leading/trailing whitespace or control characters."
                    ),
                });
            }
            if let Some(v) = layer.radius {
                check_range(diags, v, format!("{prefix}.shape.radius"), scope, RADIUS_RANGE);
            }
            if let Some(v) = layer.gap {
                check_range(diags, v, format!("{prefix}.shape.gap"), scope, GAP_RANGE);
            }
            if let Some(v) = layer.pill {
                check_range(diags, v, format!("{prefix}.shape.pill"), scope, PILL_RANGE);
            }
            check_backgrounds(diags, &layer.backgrounds, &prefix, scope);
            if let Some(v) = layer.typography.scale {
                check_range(diags, v, format!("{prefix}.typography.scale"), scope, TYPOGRAPHY_SCALE_RANGE);
            }
            if let Some(v) = layer.typography.display_scale {
                check_range(
                    diags,
                    v,
                    format!("{prefix}.typography.display-scale"),
                    scope,
                    TYPOGRAPHY_DISPLAY_SCALE_RANGE,
                );
            }
            if let Some(v) = layer.spacing.padding {
                check_range(diags, v, format!("{prefix}.spacing.padding"), scope, SPACING_PADDING_RANGE);
            }
            if let Some(v) = layer.spacing.item_gap {
                check_range(diags, v, format!("{prefix}.spacing.item-gap"), scope, SPACING_ITEM_GAP_RANGE);
            }
            if let Some(v) = layer.borders.width {
                check_range(diags, v, format!("{prefix}.borders.width"), scope, BORDER_WIDTH_RANGE);
            }
            if let Some(v) = layer.borders.opacity {
                check_range(diags, v, format!("{prefix}.borders.opacity"), scope, BORDER_OPACITY_RANGE);
            }
            if let Some(v) = layer.effects.shadow_radius {
                check_range(diags, v, format!("{prefix}.effects.shadow-radius"), scope, SHADOW_RADIUS_RANGE);
            }
            if let Some(v) = layer.effects.shadow_y {
                check_range(diags, v, format!("{prefix}.effects.shadow-y"), scope, SHADOW_Y_RANGE);
            }
            if let Some(v) = layer.effects.shadow_opacity {
                check_range(diags, v, format!("{prefix}.effects.shadow-opacity"), scope, SHADOW_OPACITY_RANGE);
            }
            if let Some(v) = layer.effects.blur {
                check_range(diags, v, format!("{prefix}.effects.blur"), scope, EFFECTS_BLUR_RANGE);
            }
            if let Some(v) = layer.effects.opacity {
                check_range(diags, v, format!("{prefix}.effects.opacity"), scope, EFFECTS_OPACITY_RANGE);
            }
            if let Some(v) = layer.motion.duration_scale {
                check_range(diags, v, format!("{prefix}.motion.duration-scale"), scope, MOTION_DURATION_SCALE_RANGE);
            }
            if let Some(v) = layer.meters.thickness {
                check_range(diags, v, format!("{prefix}.meters.thickness"), scope, METER_THICKNESS_RANGE);
            }
            if let Some(v) = layer.meters.radius {
                check_range(diags, v, format!("{prefix}.meters.radius"), scope, METER_RADIUS_RANGE);
            }
            if let Some(v) = layer.meters.track_opacity {
                check_range(diags, v, format!("{prefix}.meters.track-opacity"), scope, METER_TRACK_OPACITY_RANGE);
            }
        };

        for (id, layer) in &self.overrides.screens {
            check_override(&mut diagnostics, layer, &ThemeScope::Screen(id.clone()), id.is_valid());
        }
        for (id, layer) in &self.overrides.widget_types {
            check_override(&mut diagnostics, layer, &ThemeScope::WidgetType(id.clone()), id.is_valid());
        }
        for (id, layer) in &self.overrides.widget_instances {
            check_override(&mut diagnostics, layer, &ThemeScope::WidgetInstance(id.clone()), id.is_valid());
        }

        diagnostics
    }

    /// Reads a theme file. Never fails: anything it can't use is skipped and reported in the
    /// issues, in the same order as the Mac app.
    pub fn parse(
        data: &[u8],
        fallback_name: &str,
        font_exists: &dyn Fn(&str) -> bool,
        image_exists: &dyn Fn(&str) -> bool,
    ) -> (ResolvedTheme, Vec<String>) {
        let result = Self::parse_detailed(data, fallback_name, font_exists, image_exists);
        let issues = result.issues();
        (result.theme, issues)
    }

    /// Reads a theme file and returns both the resolved theme and structured diagnostics.
    pub fn parse_detailed(
        data: &[u8],
        fallback_name: &str,
        font_exists: &dyn Fn(&str) -> bool,
        image_exists: &dyn Fn(&str) -> bool,
    ) -> ParseResult {
        let mut theme = ResolvedTheme { name: fallback_name.to_string(), ..ResolvedTheme::default() };
        let decoded = decode(data);
        let data = &*decoded;
        let root = match serde_json::from_slice::<Value>(data) {
            Ok(Value::Object(object)) => object,
            Ok(Value::Array(_)) => {
                return ParseResult {
                    theme,
                    diagnostics: vec![Diagnostic {
                        severity: DiagnosticSeverity::Error,
                        code: DiagnosticCode::InvalidRoot,
                        path: String::new(),
                        scope: ThemeScope::Global,
                        message: "The file must be a JSON object.".into(),
                    }],
                };
            }
            Ok(_) => {
                return ParseResult {
                    theme,
                    diagnostics: vec![Diagnostic {
                        severity: DiagnosticSeverity::Error,
                        code: DiagnosticCode::InvalidJson,
                        path: String::new(),
                        scope: ThemeScope::Global,
                        message: "Not valid JSON: the top level must be an object or an array.".into(),
                    }],
                };
            }
            Err(error) => {
                return ParseResult {
                    theme,
                    diagnostics: vec![Diagnostic {
                        severity: DiagnosticSeverity::Error,
                        code: DiagnosticCode::InvalidJson,
                        path: String::new(),
                        scope: ThemeScope::Global,
                        message: format!("Not valid JSON: {error}"),
                    }],
                };
            }
        };
        let mut p = Parser { diagnostics: Vec::new() };

        const KNOWN: [&str; 14] = [
            "name",
            "colors",
            "light",
            "dark",
            "shape",
            "fonts",
            "backgrounds",
            "typography",
            "spacing",
            "borders",
            "effects",
            "motion",
            "meters",
            "overrides",
        ];
        for key in sorted_keys(&root) {
            if !KNOWN.contains(&key) {
                p.warn(DiagnosticCode::UnknownKey, key, &ThemeScope::Global, format!("Unknown key \"{key}\"."));
            }
        }
        if let Some(Value::String(name)) = root.get("name")
            && !name.is_empty()
        {
            theme.name = name.clone();
        }

        let global_patch = p.parse_style_layer(&root, "", &ThemeScope::Global, false, font_exists, image_exists);
        theme.light = global_patch.light;
        theme.dark = global_patch.dark;
        for (fill, ink) in Token::INK_PAIRS {
            if let Some(color) = theme.light.get(&fill).copied()
                && !theme.light.contains_key(&ink)
            {
                theme.light.insert(ink, color.readable_ink());
                theme.global_explicit.derived_light.insert(ink);
            }
            if let Some(color) = theme.dark.get(&fill).copied()
                && !theme.dark.contains_key(&ink)
            {
                theme.dark.insert(ink, color.readable_ink());
                theme.global_explicit.derived_dark.insert(ink);
            }
        }
        if let Some(v) = global_patch.radius {
            theme.radius = v;
            theme.global_explicit.radius = true;
        }
        if let Some(v) = global_patch.gap {
            theme.gap = v;
            theme.global_explicit.gap = true;
        }
        if let Some(v) = global_patch.pill {
            theme.pill = v;
            theme.global_explicit.pill = true;
        }
        theme.text_font = global_patch.text_font;
        if let Some(display) = global_patch.display_font {
            theme.display_font = Some(display);
            theme.global_explicit.display_font_inherited = false;
        } else if let Some(text) = &theme.text_font {
            theme.display_font = Some(text.clone());
            theme.global_explicit.display_font_inherited = true;
        }
        theme.backgrounds = global_patch.backgrounds;

        if let Some(v) = global_patch.typography.scale {
            theme.typography.scale = v;
            theme.global_explicit.typography.insert("scale");
        }
        if let Some(v) = global_patch.typography.display_scale {
            theme.typography.display_scale = v;
            theme.global_explicit.typography.insert("display-scale");
        }
        if let Some(v) = global_patch.typography.weight {
            theme.typography.weight = v;
            theme.global_explicit.typography.insert("weight");
        }
        if let Some(v) = global_patch.typography.display_weight {
            theme.typography.display_weight = v;
            theme.global_explicit.typography.insert("display-weight");
        }
        if let Some(v) = global_patch.typography.tabular_numbers {
            theme.typography.tabular_numbers = v;
            theme.global_explicit.typography.insert("tabular-numbers");
        }

        if let Some(v) = global_patch.spacing.density {
            theme.spacing.density = v;
            theme.global_explicit.spacing.insert("density");
        }
        if let Some(v) = global_patch.spacing.padding {
            theme.spacing.padding = v;
            theme.global_explicit.spacing.insert("padding");
        }
        if let Some(v) = global_patch.spacing.item_gap {
            theme.spacing.item_gap = v;
            theme.global_explicit.spacing.insert("item-gap");
        }

        if let Some(v) = global_patch.borders.width {
            theme.borders.width = v;
            theme.global_explicit.borders.insert("width");
        }
        if let Some(v) = global_patch.borders.style {
            theme.borders.style = v;
            theme.global_explicit.borders.insert("style");
        }
        if let Some(v) = global_patch.borders.color {
            theme.borders.color = v;
            theme.global_explicit.borders.insert("color");
        }
        if let Some(v) = global_patch.borders.opacity {
            theme.borders.opacity = v;
            theme.global_explicit.borders.insert("opacity");
        }

        if let Some(v) = global_patch.effects.shadow {
            theme.effects.shadow = v;
            theme.global_explicit.effects.insert("shadow");
        }
        if let Some(v) = global_patch.effects.shadow_radius {
            theme.effects.shadow_radius = v;
            theme.global_explicit.effects.insert("shadow-radius");
        }
        if let Some(v) = global_patch.effects.shadow_y {
            theme.effects.shadow_y = v;
            theme.global_explicit.effects.insert("shadow-y");
        }
        if let Some(v) = global_patch.effects.shadow_opacity {
            theme.effects.shadow_opacity = v;
            theme.global_explicit.effects.insert("shadow-opacity");
        }
        if let Some(v) = global_patch.effects.material {
            theme.effects.material = v;
            theme.global_explicit.effects.insert("material");
        }
        if let Some(v) = global_patch.effects.blur {
            theme.effects.blur = v;
            theme.global_explicit.effects.insert("blur");
        }
        if let Some(v) = global_patch.effects.opacity {
            theme.effects.opacity = v;
            theme.global_explicit.effects.insert("opacity");
        }

        if let Some(v) = global_patch.motion.preset {
            theme.motion.preset = v;
            theme.global_explicit.motion.insert("preset");
        }
        if let Some(v) = global_patch.motion.duration_scale {
            theme.motion.duration_scale = v;
            theme.global_explicit.motion.insert("duration-scale");
        }
        if let Some(v) = global_patch.motion.animated_patterns {
            theme.motion.animated_patterns = v;
            theme.global_explicit.motion.insert("animated-patterns");
        }
        if let Some(v) = global_patch.motion.respect_reduce_motion {
            theme.motion.respect_reduce_motion = v;
            theme.global_explicit.motion.insert("respect-reduce-motion");
        }

        if let Some(v) = global_patch.meters.style {
            theme.meters.style = v;
            theme.global_explicit.meters.insert("style");
        }
        if let Some(v) = global_patch.meters.chart_style {
            theme.meters.chart_style = v;
            theme.global_explicit.meters.insert("chart-style");
        }
        if let Some(v) = global_patch.meters.thickness {
            theme.meters.thickness = v;
            theme.global_explicit.meters.insert("thickness");
        }
        if let Some(v) = global_patch.meters.radius {
            theme.meters.radius = v;
            theme.global_explicit.meters.insert("radius");
        }
        if let Some(v) = global_patch.meters.track_opacity {
            theme.meters.track_opacity = v;
            theme.global_explicit.meters.insert("track-opacity");
        }
        if let Some(v) = global_patch.meters.show_labels {
            theme.meters.show_labels = v;
            theme.global_explicit.meters.insert("show-labels");
        }
        if let Some(v) = global_patch.meters.fill {
            theme.meters.fill = Some(v);
            theme.global_explicit.meters.insert("fill");
        }
        if let Some(v) = global_patch.meters.track {
            theme.meters.track = Some(v);
            theme.global_explicit.meters.insert("track");
        }

        theme.overrides = p.parse_overrides(&root, font_exists, image_exists);

        ParseResult { theme, diagnostics: p.diagnostics }
    }
}

fn is_safe_image_file_name(file: &str) -> bool {
    !file.is_empty() && !file.contains(['/', '\\', ':']) && !file.starts_with('.')
}

fn reset_color_token(
    token: Token,
    colors: &mut BTreeMap<Token, Rgba>,
    derived: &mut BTreeSet<Token>,
    origins: &mut BTreeMap<Token, ValueOrigin>,
) {
    colors.remove(&token);
    derived.remove(&token);
    origins.remove(&token);
    if let Some((_, ink)) = Token::INK_PAIRS.iter().find(|(fill, _)| *fill == token)
        && derived.contains(ink)
    {
        colors.remove(ink);
        derived.remove(ink);
        origins.remove(ink);
    }
}

fn apply_reset(
    target: ResetTarget,
    theme: &mut ResolvedTheme,
    origins: &mut ValueOrigins,
    derived_light: &mut BTreeSet<Token>,
    derived_dark: &mut BTreeSet<Token>,
    display_font_inherited: &mut bool,
) {
    let default_shape = ShapeStyle::default();
    let default_typo = TypographyStyle::default();
    let default_spacing = SpacingStyle::default();
    let default_borders = BorderStyle::default();
    let default_effects = EffectsStyle::default();
    let default_motion = MotionStyle::default();
    let default_meters = MeterStyle::default();

    match target {
        ResetTarget::All => {
            let name = theme.name.clone();
            *theme = ResolvedTheme { name, ..ResolvedTheme::default() };
            *origins = ValueOrigins::default();
            derived_light.clear();
            derived_dark.clear();
            *display_font_inherited = false;
        }
        ResetTarget::Colors => {
            theme.light.clear();
            theme.dark.clear();
            origins.light.clear();
            origins.dark.clear();
            derived_light.clear();
            derived_dark.clear();
        }
        ResetTarget::Light => {
            theme.light.clear();
            origins.light.clear();
            derived_light.clear();
        }
        ResetTarget::Dark => {
            theme.dark.clear();
            origins.dark.clear();
            derived_dark.clear();
        }
        ResetTarget::Color(token) => {
            reset_color_token(token, &mut theme.light, derived_light, &mut origins.light);
            reset_color_token(token, &mut theme.dark, derived_dark, &mut origins.dark);
        }
        ResetTarget::LightColor(token) => {
            reset_color_token(token, &mut theme.light, derived_light, &mut origins.light);
        }
        ResetTarget::DarkColor(token) => {
            reset_color_token(token, &mut theme.dark, derived_dark, &mut origins.dark);
        }
        ResetTarget::Shape => {
            theme.radius = default_shape.radius;
            theme.gap = default_shape.gap;
            theme.pill = default_shape.pill;
            origins.radius = ValueOrigin::BuiltIn;
            origins.gap = ValueOrigin::BuiltIn;
            origins.pill = ValueOrigin::BuiltIn;
        }
        ResetTarget::ShapeRadius => {
            theme.radius = default_shape.radius;
            origins.radius = ValueOrigin::BuiltIn;
        }
        ResetTarget::ShapeGap => {
            theme.gap = default_shape.gap;
            origins.gap = ValueOrigin::BuiltIn;
        }
        ResetTarget::ShapePill => {
            theme.pill = default_shape.pill;
            origins.pill = ValueOrigin::BuiltIn;
        }
        ResetTarget::Fonts => {
            theme.text_font = None;
            theme.display_font = None;
            origins.text_font = ValueOrigin::BuiltIn;
            origins.display_font = ValueOrigin::BuiltIn;
            *display_font_inherited = false;
        }
        ResetTarget::FontsText => {
            theme.text_font = None;
            origins.text_font = ValueOrigin::BuiltIn;
            if *display_font_inherited {
                theme.display_font = None;
                origins.display_font = ValueOrigin::BuiltIn;
                *display_font_inherited = false;
            }
        }
        ResetTarget::FontsDisplay => {
            theme.display_font = None;
            origins.display_font = ValueOrigin::BuiltIn;
            *display_font_inherited = false;
        }
        ResetTarget::Backgrounds => {
            theme.backgrounds.clear();
            origins.backgrounds.clear();
        }
        ResetTarget::Background(slot) => {
            theme.backgrounds.remove(&slot);
            origins.backgrounds.remove(&slot);
        }
        ResetTarget::BackgroundGradient(slot) => {
            if let Some(bg) = theme.backgrounds.get_mut(&slot) {
                bg.gradient = None;
                if *bg == BlockBackground::default() {
                    theme.backgrounds.remove(&slot);
                    origins.backgrounds.remove(&slot);
                } else if let Some(o) = origins.backgrounds.get_mut(&slot) {
                    o.gradient = ValueOrigin::BuiltIn;
                }
            }
        }
        ResetTarget::BackgroundImage(slot) => {
            if let Some(bg) = theme.backgrounds.get_mut(&slot) {
                bg.image = None;
                if *bg == BlockBackground::default() {
                    theme.backgrounds.remove(&slot);
                    origins.backgrounds.remove(&slot);
                } else if let Some(o) = origins.backgrounds.get_mut(&slot) {
                    o.image = ValueOrigin::BuiltIn;
                }
            }
        }
        ResetTarget::BackgroundPattern(slot) => {
            if let Some(bg) = theme.backgrounds.get_mut(&slot) {
                bg.pattern = None;
                if *bg == BlockBackground::default() {
                    theme.backgrounds.remove(&slot);
                    origins.backgrounds.remove(&slot);
                } else if let Some(o) = origins.backgrounds.get_mut(&slot) {
                    o.pattern = ValueOrigin::BuiltIn;
                }
            }
        }
        ResetTarget::Typography => {
            theme.typography = default_typo;
            origins.typography = TypographyOrigins::default();
        }
        ResetTarget::TypographyScale => {
            theme.typography.scale = default_typo.scale;
            origins.typography.scale = ValueOrigin::BuiltIn;
        }
        ResetTarget::TypographyDisplayScale => {
            theme.typography.display_scale = default_typo.display_scale;
            origins.typography.display_scale = ValueOrigin::BuiltIn;
        }
        ResetTarget::TypographyWeight => {
            theme.typography.weight = default_typo.weight;
            origins.typography.weight = ValueOrigin::BuiltIn;
        }
        ResetTarget::TypographyDisplayWeight => {
            theme.typography.display_weight = default_typo.display_weight;
            origins.typography.display_weight = ValueOrigin::BuiltIn;
        }
        ResetTarget::TypographyTabularNumbers => {
            theme.typography.tabular_numbers = default_typo.tabular_numbers;
            origins.typography.tabular_numbers = ValueOrigin::BuiltIn;
        }
        ResetTarget::Spacing => {
            theme.spacing = default_spacing;
            origins.spacing = SpacingOrigins::default();
        }
        ResetTarget::SpacingDensity => {
            theme.spacing.density = default_spacing.density;
            origins.spacing.density = ValueOrigin::BuiltIn;
        }
        ResetTarget::SpacingPadding => {
            theme.spacing.padding = default_spacing.padding;
            origins.spacing.padding = ValueOrigin::BuiltIn;
        }
        ResetTarget::SpacingItemGap => {
            theme.spacing.item_gap = default_spacing.item_gap;
            origins.spacing.item_gap = ValueOrigin::BuiltIn;
        }
        ResetTarget::Borders => {
            theme.borders = default_borders;
            origins.borders = BorderOrigins::default();
        }
        ResetTarget::BordersWidth => {
            theme.borders.width = default_borders.width;
            origins.borders.width = ValueOrigin::BuiltIn;
        }
        ResetTarget::BordersStyle => {
            theme.borders.style = default_borders.style;
            origins.borders.style = ValueOrigin::BuiltIn;
        }
        ResetTarget::BordersColor => {
            theme.borders.color = default_borders.color;
            origins.borders.color = ValueOrigin::BuiltIn;
        }
        ResetTarget::BordersOpacity => {
            theme.borders.opacity = default_borders.opacity;
            origins.borders.opacity = ValueOrigin::BuiltIn;
        }
        ResetTarget::Effects => {
            theme.effects = default_effects;
            origins.effects = EffectsOrigins::default();
        }
        ResetTarget::EffectsShadow => {
            theme.effects.shadow = default_effects.shadow;
            origins.effects.shadow = ValueOrigin::BuiltIn;
        }
        ResetTarget::EffectsShadowRadius => {
            theme.effects.shadow_radius = default_effects.shadow_radius;
            origins.effects.shadow_radius = ValueOrigin::BuiltIn;
        }
        ResetTarget::EffectsShadowY => {
            theme.effects.shadow_y = default_effects.shadow_y;
            origins.effects.shadow_y = ValueOrigin::BuiltIn;
        }
        ResetTarget::EffectsShadowOpacity => {
            theme.effects.shadow_opacity = default_effects.shadow_opacity;
            origins.effects.shadow_opacity = ValueOrigin::BuiltIn;
        }
        ResetTarget::EffectsMaterial => {
            theme.effects.material = default_effects.material;
            origins.effects.material = ValueOrigin::BuiltIn;
        }
        ResetTarget::EffectsBlur => {
            theme.effects.blur = default_effects.blur;
            origins.effects.blur = ValueOrigin::BuiltIn;
        }
        ResetTarget::EffectsOpacity => {
            theme.effects.opacity = default_effects.opacity;
            origins.effects.opacity = ValueOrigin::BuiltIn;
        }
        ResetTarget::Motion => {
            theme.motion = default_motion;
            origins.motion = MotionOrigins::default();
        }
        ResetTarget::MotionPreset => {
            theme.motion.preset = default_motion.preset;
            origins.motion.preset = ValueOrigin::BuiltIn;
        }
        ResetTarget::MotionDurationScale => {
            theme.motion.duration_scale = default_motion.duration_scale;
            origins.motion.duration_scale = ValueOrigin::BuiltIn;
        }
        ResetTarget::MotionAnimatedPatterns => {
            theme.motion.animated_patterns = default_motion.animated_patterns;
            origins.motion.animated_patterns = ValueOrigin::BuiltIn;
        }
        ResetTarget::MotionRespectReduceMotion => {
            theme.motion.respect_reduce_motion = default_motion.respect_reduce_motion;
            origins.motion.respect_reduce_motion = ValueOrigin::BuiltIn;
        }
        ResetTarget::Meters => {
            theme.meters = default_meters;
            origins.meters = MeterOrigins::default();
        }
        ResetTarget::MetersStyle => {
            theme.meters.style = default_meters.style;
            origins.meters.style = ValueOrigin::BuiltIn;
        }
        ResetTarget::MetersChartStyle => {
            theme.meters.chart_style = default_meters.chart_style;
            origins.meters.chart_style = ValueOrigin::BuiltIn;
        }
        ResetTarget::MetersThickness => {
            theme.meters.thickness = default_meters.thickness;
            origins.meters.thickness = ValueOrigin::BuiltIn;
        }
        ResetTarget::MetersRadius => {
            theme.meters.radius = default_meters.radius;
            origins.meters.radius = ValueOrigin::BuiltIn;
        }
        ResetTarget::MetersTrackOpacity => {
            theme.meters.track_opacity = default_meters.track_opacity;
            origins.meters.track_opacity = ValueOrigin::BuiltIn;
        }
        ResetTarget::MetersShowLabels => {
            theme.meters.show_labels = default_meters.show_labels;
            origins.meters.show_labels = ValueOrigin::BuiltIn;
        }
        ResetTarget::MetersFill => {
            theme.meters.fill = None;
            origins.meters.fill = ValueOrigin::BuiltIn;
        }
        ResetTarget::MetersTrack => {
            theme.meters.track = None;
            origins.meters.track = ValueOrigin::BuiltIn;
        }
    }
}

fn apply_layer(
    layer: &ThemeOverride,
    scope: &ThemeScope,
    theme: &mut ResolvedTheme,
    origins: &mut ValueOrigins,
    derived_light: &mut BTreeSet<Token>,
    derived_dark: &mut BTreeSet<Token>,
    display_font_inherited: &mut bool,
) {
    for &target in &layer.resets {
        apply_reset(target, theme, origins, derived_light, derived_dark, display_font_inherited);
    }

    let origin = || ValueOrigin::Scope(scope.clone());

    for (&token, &color) in &layer.light {
        theme.light.insert(token, color);
        derived_light.remove(&token);
        origins.light.insert(token, origin());
    }
    for (&token, &color) in &layer.dark {
        theme.dark.insert(token, color);
        derived_dark.remove(&token);
        origins.dark.insert(token, origin());
    }
    for (fill, ink) in Token::INK_PAIRS {
        if let Some(&color) = layer.light.get(&fill)
            && !layer.light.contains_key(&ink)
        {
            theme.light.insert(ink, color.readable_ink());
            derived_light.insert(ink);
            origins.light.insert(ink, origin());
        }
        if let Some(&color) = layer.dark.get(&fill)
            && !layer.dark.contains_key(&ink)
        {
            theme.dark.insert(ink, color.readable_ink());
            derived_dark.insert(ink);
            origins.dark.insert(ink, origin());
        }
    }

    if let Some(radius) = layer.radius {
        theme.radius = radius;
        origins.radius = origin();
    }
    if let Some(gap) = layer.gap {
        theme.gap = gap;
        origins.gap = origin();
    }
    if let Some(pill) = layer.pill {
        theme.pill = pill;
        origins.pill = origin();
    }

    if let Some(text_font) = &layer.text_font {
        theme.text_font = Some(text_font.clone());
        origins.text_font = origin();
        if layer.display_font.is_none() && (theme.display_font.is_none() || *display_font_inherited) {
            theme.display_font = Some(text_font.clone());
            origins.display_font = origin();
            *display_font_inherited = true;
        }
    }
    if let Some(display_font) = &layer.display_font {
        theme.display_font = Some(display_font.clone());
        origins.display_font = origin();
        *display_font_inherited = false;
    }

    for (&slot, patch) in &layer.backgrounds {
        let mut current = theme.backgrounds.get(&slot).cloned().unwrap_or_default();
        let mut bg_origins = origins.backgrounds.get(&slot).cloned().unwrap_or_default();
        if let Some(gradient) = &patch.gradient {
            current.gradient = Some(gradient.clone());
            bg_origins.gradient = origin();
        }
        if let Some(image) = &patch.image {
            current.image = Some(image.clone());
            bg_origins.image = origin();
        }
        if let Some(pattern) = &patch.pattern {
            current.pattern = Some(pattern.clone());
            bg_origins.pattern = origin();
        }
        if current != BlockBackground::default() {
            theme.backgrounds.insert(slot, current);
            origins.backgrounds.insert(slot, bg_origins);
        }
    }

    if let Some(v) = layer.typography.scale {
        theme.typography.scale = v;
        origins.typography.scale = origin();
    }
    if let Some(v) = layer.typography.display_scale {
        theme.typography.display_scale = v;
        origins.typography.display_scale = origin();
    }
    if let Some(v) = layer.typography.weight {
        theme.typography.weight = v;
        origins.typography.weight = origin();
    }
    if let Some(v) = layer.typography.display_weight {
        theme.typography.display_weight = v;
        origins.typography.display_weight = origin();
    }
    if let Some(v) = layer.typography.tabular_numbers {
        theme.typography.tabular_numbers = v;
        origins.typography.tabular_numbers = origin();
    }

    if let Some(v) = layer.spacing.density {
        theme.spacing.density = v;
        origins.spacing.density = origin();
    }
    if let Some(v) = layer.spacing.padding {
        theme.spacing.padding = v;
        origins.spacing.padding = origin();
    }
    if let Some(v) = layer.spacing.item_gap {
        theme.spacing.item_gap = v;
        origins.spacing.item_gap = origin();
    }

    if let Some(v) = layer.borders.width {
        theme.borders.width = v;
        origins.borders.width = origin();
    }
    if let Some(v) = layer.borders.style {
        theme.borders.style = v;
        origins.borders.style = origin();
    }
    if let Some(v) = layer.borders.color {
        theme.borders.color = v;
        origins.borders.color = origin();
    }
    if let Some(v) = layer.borders.opacity {
        theme.borders.opacity = v;
        origins.borders.opacity = origin();
    }

    if let Some(v) = layer.effects.shadow {
        theme.effects.shadow = v;
        origins.effects.shadow = origin();
    }
    if let Some(v) = layer.effects.shadow_radius {
        theme.effects.shadow_radius = v;
        origins.effects.shadow_radius = origin();
    }
    if let Some(v) = layer.effects.shadow_y {
        theme.effects.shadow_y = v;
        origins.effects.shadow_y = origin();
    }
    if let Some(v) = layer.effects.shadow_opacity {
        theme.effects.shadow_opacity = v;
        origins.effects.shadow_opacity = origin();
    }
    if let Some(v) = layer.effects.material {
        theme.effects.material = v;
        origins.effects.material = origin();
    }
    if let Some(v) = layer.effects.blur {
        theme.effects.blur = v;
        origins.effects.blur = origin();
    }
    if let Some(v) = layer.effects.opacity {
        theme.effects.opacity = v;
        origins.effects.opacity = origin();
    }

    if let Some(v) = layer.motion.preset {
        theme.motion.preset = v;
        origins.motion.preset = origin();
    }
    if let Some(v) = layer.motion.duration_scale {
        theme.motion.duration_scale = v;
        origins.motion.duration_scale = origin();
    }
    if let Some(v) = layer.motion.animated_patterns {
        theme.motion.animated_patterns = v;
        origins.motion.animated_patterns = origin();
    }
    if let Some(v) = layer.motion.respect_reduce_motion {
        theme.motion.respect_reduce_motion = v;
        origins.motion.respect_reduce_motion = origin();
    }

    if let Some(v) = layer.meters.style {
        theme.meters.style = v;
        origins.meters.style = origin();
    }
    if let Some(v) = layer.meters.chart_style {
        theme.meters.chart_style = v;
        origins.meters.chart_style = origin();
    }
    if let Some(v) = layer.meters.thickness {
        theme.meters.thickness = v;
        origins.meters.thickness = origin();
    }
    if let Some(v) = layer.meters.radius {
        theme.meters.radius = v;
        origins.meters.radius = origin();
    }
    if let Some(v) = layer.meters.track_opacity {
        theme.meters.track_opacity = v;
        origins.meters.track_opacity = origin();
    }
    if let Some(v) = layer.meters.show_labels {
        theme.meters.show_labels = v;
        origins.meters.show_labels = origin();
    }
    if let Some(v) = layer.meters.fill {
        theme.meters.fill = Some(v);
        origins.meters.fill = origin();
    }
    if let Some(v) = layer.meters.track {
        theme.meters.track = Some(v);
        origins.meters.track = origin();
    }
}

fn sorted_keys(object: &Map<String, Value>) -> Vec<&str> {
    let mut keys: Vec<&str> = object.keys().map(String::as_str).collect();
    keys.sort_unstable();
    keys
}

struct Parser {
    diagnostics: Vec<Diagnostic>,
}

impl Parser {
    fn warn(&mut self, code: DiagnosticCode, path: impl Into<String>, scope: &ThemeScope, message: String) {
        self.diagnostics.push(Diagnostic {
            severity: DiagnosticSeverity::Warning,
            code,
            path: path.into(),
            scope: scope.clone(),
            message,
        });
    }

    fn join(prefix: &str, segment: &str) -> String {
        if prefix.is_empty() { segment.to_string() } else { format!("{prefix}.{segment}") }
    }

    fn section_type_message(prefix: &str, section: &str, suffix: &str) -> String {
        if prefix.is_empty() { format!("\"{section}\" {suffix}") } else { format!("{prefix}.{section}: {suffix}") }
    }

    fn colors(
        &mut self,
        root: &Map<String, Value>,
        section: &str,
        prefix: &str,
        scope: &ThemeScope,
    ) -> BTreeMap<Token, Rgba> {
        let Some(raw) = root.get(section) else { return BTreeMap::new() };
        let section_path = Self::join(prefix, section);
        let Value::Object(entries) = raw else {
            self.warn(
                DiagnosticCode::InvalidType,
                section_path,
                scope,
                Self::section_type_message(prefix, section, "must be an object of token: color."),
            );
            return BTreeMap::new();
        };
        let mut result = BTreeMap::new();
        for key in sorted_keys(entries) {
            let entry_path = format!("{section_path}.{key}");
            let Some(token) = Token::from_key(key) else {
                self.warn(
                    DiagnosticCode::UnknownToken,
                    entry_path.clone(),
                    scope,
                    format!("{entry_path}: unknown token."),
                );
                continue;
            };
            match entries[key].as_str().and_then(Rgba::parse) {
                Some(color) => {
                    result.insert(token, color);
                }
                None => self.warn(
                    DiagnosticCode::InvalidColor,
                    entry_path.clone(),
                    scope,
                    format!("{entry_path}: not a color, use #RRGGBB or #RRGGBBAA."),
                ),
            }
        }
        result
    }

    /// A number from `object`, clamped to `range`; `None` when missing or not a number.
    fn number(
        &mut self,
        object: &Map<String, Value>,
        key: &str,
        path: &str,
        scope: &ThemeScope,
        range: (f64, f64),
    ) -> Option<f64> {
        let value = object.get(key)?;
        let full_path = format!("{path}.{key}");
        // JSON booleans are not numbers.
        let Some(number) = value.as_f64() else {
            self.warn(DiagnosticCode::InvalidType, full_path.clone(), scope, format!("{full_path}: must be a number."));
            return None;
        };
        let (low, high) = range;
        if !(low..=high).contains(&number) {
            self.warn(
                DiagnosticCode::OutOfRange,
                full_path.clone(),
                scope,
                format!("{full_path}: {} is outside {}–{}, clamped.", short(number), short(low), short(high)),
            );
        }
        Some(number.clamp(low, high))
    }

    fn boolean(&mut self, object: &Map<String, Value>, key: &str, path: &str, scope: &ThemeScope) -> Option<bool> {
        let value = object.get(key)?;
        let full_path = format!("{path}.{key}");
        if let Some(b) = value.as_bool() {
            Some(b)
        } else {
            self.warn(
                DiagnosticCode::InvalidType,
                full_path.clone(),
                scope,
                format!("{full_path}: must be true or false."),
            );
            None
        }
    }

    fn unknown_keys(&mut self, object: &Map<String, Value>, path: &str, scope: &ThemeScope, known: &[&str]) {
        for key in sorted_keys(object) {
            if !known.contains(&key) {
                let full_path = Self::join(path, key);
                self.warn(DiagnosticCode::UnknownKey, full_path.clone(), scope, format!("{full_path}: unknown key."));
            }
        }
    }

    fn paint(&mut self, object: &Map<String, Value>, key: &str, path: &str, scope: &ThemeScope) -> Option<Paint> {
        let value = object.get(key)?;
        let full_path = format!("{path}.{key}");
        let paint = value.as_str().and_then(Paint::parse);
        if paint.is_none() {
            self.warn(
                DiagnosticCode::InvalidPaint,
                full_path.clone(),
                scope,
                format!("{full_path}: use #RRGGBB, #RRGGBBAA or a token name."),
            );
        }
        paint
    }

    fn enum_value<T>(
        &mut self,
        object: &Map<String, Value>,
        key: &str,
        path: &str,
        scope: &ThemeScope,
        parse: fn(&str) -> Option<T>,
        choices: &[&str],
    ) -> Option<T> {
        let value = object.get(key)?;
        let full_path = format!("{path}.{key}");
        if let Some(parsed) = value.as_str().and_then(parse) {
            return Some(parsed);
        }
        let quoted: Vec<String> = choices.iter().map(|c| format!("\"{c}\"")).collect();
        let expected = match quoted.split_last() {
            Some((last, rest)) if !rest.is_empty() => format!("{} or {last}", rest.join(", ")),
            Some((only, _)) => only.clone(),
            None => String::new(),
        };
        self.warn(DiagnosticCode::InvalidEnum, full_path.clone(), scope, format!("{full_path}: use {expected}."));
        None
    }

    /// A font family name, or a list of them of which the first installed one is used.
    fn family(
        &mut self,
        fonts: &Map<String, Value>,
        key: &str,
        fonts_path: &str,
        scope: &ThemeScope,
        font_exists: &dyn Fn(&str) -> bool,
    ) -> Option<String> {
        let value = fonts.get(key)?;
        let full_path = format!("{fonts_path}.{key}");
        let names: Option<Vec<&str>> = match value {
            Value::String(name) if !name.is_empty() => Some(vec![name.as_str()]),
            Value::Array(list) if !list.is_empty() => {
                list.iter().map(|v| v.as_str().filter(|s| !s.is_empty())).collect()
            }
            _ => None,
        };
        let Some(names) = names else {
            self.warn(
                DiagnosticCode::InvalidFont,
                full_path.clone(),
                scope,
                format!("{full_path}: must be a font family name or a list of them."),
            );
            return None;
        };
        if let Some(found) = names.iter().find(|name| font_exists(name)) {
            return Some((*found).to_string());
        }
        if value.is_string() {
            self.warn(
                DiagnosticCode::MissingFont,
                full_path.clone(),
                scope,
                format!("{full_path}: \"{}\" is not installed on this computer.", names[0]),
            );
        } else {
            let quoted: Vec<String> = names.iter().map(|n| format!("\"{n}\"")).collect();
            self.warn(
                DiagnosticCode::MissingFont,
                full_path.clone(),
                scope,
                format!("{full_path}: none of {} is installed on this computer.", quoted.join(", ")),
            );
        }
        None
    }

    fn gradient(&mut self, block: &Map<String, Value>, path: &str, scope: &ThemeScope) -> Option<Gradient> {
        let raw = block.get("gradient")?;
        let at = format!("{path}.gradient");
        let Value::Object(gradient) = raw else {
            self.warn(DiagnosticCode::InvalidType, at.clone(), scope, format!("{at}: must be an object."));
            return None;
        };
        self.unknown_keys(gradient, &at, scope, &["colors", "angle"]);
        let list: &[Value] = match gradient.get("colors") {
            Some(Value::Array(list)) => list,
            _ => &[],
        };
        let colors: Vec<Paint> = list.iter().filter_map(|v| v.as_str().and_then(Paint::parse)).collect();
        if colors.len() >= 2 && colors.len() == list.len() {
            let angle = self.number(gradient, "angle", &at, scope, (-360.0, 360.0)).unwrap_or(180.0);
            Some(Gradient { colors, angle })
        } else {
            let cpath = format!("{at}.colors");
            self.warn(
                DiagnosticCode::InvalidGradient,
                cpath.clone(),
                scope,
                format!("{cpath}: needs two or more colors (#RRGGBB or token names)."),
            );
            None
        }
    }

    fn image(
        &mut self,
        block: &Map<String, Value>,
        path: &str,
        scope: &ThemeScope,
        image_exists: &dyn Fn(&str) -> bool,
    ) -> Option<Image> {
        let raw = block.get("image")?;
        let at = format!("{path}.image");
        let Value::Object(image) = raw else {
            self.warn(DiagnosticCode::InvalidType, at.clone(), scope, format!("{at}: must be an object."));
            return None;
        };
        self.unknown_keys(image, &at, scope, &["file", "opacity"]);
        let fpath = format!("{at}.file");
        match image.get("file").and_then(Value::as_str) {
            Some(file) if is_safe_image_file_name(file) => {
                if image_exists(file) {
                    let opacity = self.number(image, "opacity", &at, scope, (0.0, 1.0)).unwrap_or(1.0);
                    Some(Image { file: file.to_string(), opacity })
                } else {
                    self.warn(
                        DiagnosticCode::MissingImage,
                        fpath.clone(),
                        scope,
                        format!("{fpath}: \"{file}\" isn't in the themes folder."),
                    );
                    None
                }
            }
            _ => {
                self.warn(
                    DiagnosticCode::InvalidImagePath,
                    fpath.clone(),
                    scope,
                    format!("{fpath}: must be the name of a file in the themes folder."),
                );
                None
            }
        }
    }

    fn pattern(&mut self, block: &Map<String, Value>, path: &str, scope: &ThemeScope, ink: Token) -> Option<Pattern> {
        let raw = block.get("pattern")?;
        let at = format!("{path}.pattern");
        let Value::Object(pattern) = raw else {
            self.warn(DiagnosticCode::InvalidType, at.clone(), scope, format!("{at}: must be an object."));
            return None;
        };
        self.unknown_keys(pattern, &at, scope, &["type", "color", "highlight", "opacity", "spacing", "size", "fade"]);
        let Some(kind) = pattern.get("type").and_then(Value::as_str).and_then(PatternKind::from_key) else {
            let kinds: Vec<String> = PatternKind::ALL.iter().map(|k| format!("\"{}\"", k.key())).collect();
            let (last, rest) = kinds.split_last().expect("kinds is not empty");
            let tpath = format!("{at}.type");
            self.warn(
                DiagnosticCode::InvalidEnum,
                tpath.clone(),
                scope,
                format!("{tpath}: use {} or {last}.", rest.join(", ")),
            );
            return None;
        };
        let color = self.paint(pattern, "color", &at, scope).unwrap_or(Paint::Token(ink));
        let mut result = Pattern::new(kind, color);
        result.highlight = self.paint(pattern, "highlight", &at, scope);
        result.opacity = self.number(pattern, "opacity", &at, scope, (0.0, 1.0)).unwrap_or(result.opacity);
        result.spacing = self.number(pattern, "spacing", &at, scope, (3.0, 64.0)).unwrap_or(result.spacing);
        result.size = self.number(pattern, "size", &at, scope, (0.5, 16.0)).unwrap_or(result.size);
        if let Some(fade) = pattern.get("fade") {
            result.fade = fade.as_str().and_then(Fade::from_key);
            if result.fade.is_none() {
                let fpath = format!("{at}.fade");
                self.warn(
                    DiagnosticCode::InvalidEnum,
                    fpath.clone(),
                    scope,
                    format!("{fpath}: use \"top\" or \"bottom\"."),
                );
            }
        }
        Some(result)
    }

    fn parse_reset(&mut self, object: &Map<String, Value>, prefix: &str, scope: &ThemeScope) -> BTreeSet<ResetTarget> {
        let Some(raw) = object.get("reset") else { return BTreeSet::new() };
        let reset_path = Self::join(prefix, "reset");
        let mut targets = BTreeSet::new();
        match raw {
            Value::String(string) => {
                if let Some(target) = ResetTarget::parse(string) {
                    targets.insert(target);
                } else {
                    self.warn(
                        DiagnosticCode::InvalidResetTarget,
                        reset_path.clone(),
                        scope,
                        format!("{reset_path}: unknown reset target \"{string}\"."),
                    );
                }
            }
            Value::Array(list) => {
                for (index, item) in list.iter().enumerate() {
                    let item_path = format!("{reset_path}[{index}]");
                    let Some(string) = item.as_str() else {
                        self.warn(
                            DiagnosticCode::InvalidType,
                            item_path.clone(),
                            scope,
                            format!("{item_path}: must be a string."),
                        );
                        continue;
                    };
                    if let Some(target) = ResetTarget::parse(string) {
                        targets.insert(target);
                    } else {
                        self.warn(
                            DiagnosticCode::InvalidResetTarget,
                            item_path.clone(),
                            scope,
                            format!("{item_path}: unknown reset target \"{string}\"."),
                        );
                    }
                }
            }
            _ => {
                self.warn(
                    DiagnosticCode::InvalidType,
                    reset_path.clone(),
                    scope,
                    format!("{reset_path}: must be a reset target or a list of them."),
                );
            }
        }
        targets
    }

    fn parse_style_layer(
        &mut self,
        object: &Map<String, Value>,
        prefix: &str,
        scope: &ThemeScope,
        allow_reset: bool,
        font_exists: &dyn Fn(&str) -> bool,
        image_exists: &dyn Fn(&str) -> bool,
    ) -> ThemeOverride {
        let mut patch = ThemeOverride::default();

        if allow_reset {
            const KNOWN_SCOPE: [&str; 13] = [
                "reset",
                "colors",
                "light",
                "dark",
                "shape",
                "fonts",
                "backgrounds",
                "typography",
                "spacing",
                "borders",
                "effects",
                "motion",
                "meters",
            ];
            self.unknown_keys(object, prefix, scope, &KNOWN_SCOPE);
            patch.resets = self.parse_reset(object, prefix, scope);
        }

        let shared = self.colors(object, "colors", prefix, scope);
        patch.light = shared.clone();
        patch.light.extend(self.colors(object, "light", prefix, scope));
        patch.dark = shared;
        patch.dark.extend(self.colors(object, "dark", prefix, scope));

        if let Some(raw) = object.get("shape") {
            let at = Self::join(prefix, "shape");
            if let Value::Object(shape) = raw {
                self.unknown_keys(shape, &at, scope, &["radius", "gap", "pill"]);
                patch.radius = self.number(shape, "radius", &at, scope, RADIUS_RANGE);
                patch.gap = self.number(shape, "gap", &at, scope, GAP_RANGE);
                patch.pill = self.number(shape, "pill", &at, scope, PILL_RANGE);
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    at,
                    scope,
                    Self::section_type_message(prefix, "shape", "must be an object."),
                );
            }
        }

        if let Some(raw) = object.get("fonts") {
            let at = Self::join(prefix, "fonts");
            if let Value::Object(fonts) = raw {
                for key in sorted_keys(fonts) {
                    if key != "text" && key != "display" {
                        let full_path = format!("{at}.{key}");
                        self.warn(
                            DiagnosticCode::UnknownKey,
                            full_path.clone(),
                            scope,
                            format!("{full_path}: unknown key."),
                        );
                    }
                }
                patch.text_font = self.family(fonts, "text", &at, scope, font_exists);
                patch.display_font = self.family(fonts, "display", &at, scope, font_exists);
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    at,
                    scope,
                    Self::section_type_message(prefix, "fonts", "must be an object."),
                );
            }
        }

        if let Some(raw) = object.get("backgrounds") {
            let bg_root = Self::join(prefix, "backgrounds");
            if let Value::Object(blocks) = raw {
                for key in sorted_keys(blocks) {
                    let path = format!("{bg_root}.{key}");
                    let Some((slot, ink)) =
                        Token::from_key(key).and_then(|s| BlockBackground::slot_ink(s).map(|i| (s, i)))
                    else {
                        let names: Vec<&str> = BlockBackground::SLOTS.iter().map(|(s, _)| s.key()).collect();
                        self.warn(
                            DiagnosticCode::InvalidBackgroundSlot,
                            path.clone(),
                            scope,
                            format!("{path}: not a block. Use one of {}.", names.join(", ")),
                        );
                        continue;
                    };
                    let Value::Object(block) = &blocks[key] else {
                        self.warn(
                            DiagnosticCode::InvalidType,
                            path.clone(),
                            scope,
                            format!("{path}: must be an object."),
                        );
                        continue;
                    };
                    self.unknown_keys(block, &path, scope, &["gradient", "image", "pattern"]);
                    let background = BlockBackground {
                        gradient: self.gradient(block, &path, scope),
                        image: self.image(block, &path, scope, image_exists),
                        pattern: self.pattern(block, &path, scope, ink),
                    };
                    if background != BlockBackground::default() {
                        patch.backgrounds.insert(slot, background);
                    }
                }
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    bg_root,
                    scope,
                    Self::section_type_message(prefix, "backgrounds", "must be an object."),
                );
            }
        }

        if let Some(raw) = object.get("typography") {
            let at = Self::join(prefix, "typography");
            if let Value::Object(section) = raw {
                self.unknown_keys(
                    section,
                    &at,
                    scope,
                    &["scale", "display-scale", "weight", "display-weight", "tabular-numbers"],
                );
                patch.typography.scale = self.number(section, "scale", &at, scope, TYPOGRAPHY_SCALE_RANGE);
                patch.typography.display_scale =
                    self.number(section, "display-scale", &at, scope, TYPOGRAPHY_DISPLAY_SCALE_RANGE);
                patch.typography.weight = self.enum_value(
                    section,
                    "weight",
                    &at,
                    scope,
                    FontWeight::from_key,
                    &["regular", "medium", "semibold", "bold"],
                );
                patch.typography.display_weight = self.enum_value(
                    section,
                    "display-weight",
                    &at,
                    scope,
                    DisplayFontWeight::from_key,
                    &["medium", "semibold", "bold", "heavy"],
                );
                patch.typography.tabular_numbers = self.boolean(section, "tabular-numbers", &at, scope);
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    at,
                    scope,
                    Self::section_type_message(prefix, "typography", "must be an object."),
                );
            }
        }

        if let Some(raw) = object.get("spacing") {
            let at = Self::join(prefix, "spacing");
            if let Value::Object(section) = raw {
                self.unknown_keys(section, &at, scope, &["density", "padding", "item-gap"]);
                patch.spacing.density = self.enum_value(
                    section,
                    "density",
                    &at,
                    scope,
                    Density::from_key,
                    &["compact", "comfortable", "spacious"],
                );
                patch.spacing.padding = self.number(section, "padding", &at, scope, SPACING_PADDING_RANGE);
                patch.spacing.item_gap = self.number(section, "item-gap", &at, scope, SPACING_ITEM_GAP_RANGE);
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    at,
                    scope,
                    Self::section_type_message(prefix, "spacing", "must be an object."),
                );
            }
        }

        if let Some(raw) = object.get("borders") {
            let at = Self::join(prefix, "borders");
            if let Value::Object(section) = raw {
                self.unknown_keys(section, &at, scope, &["width", "style", "color", "opacity"]);
                patch.borders.width = self.number(section, "width", &at, scope, BORDER_WIDTH_RANGE);
                patch.borders.style = self.enum_value(
                    section,
                    "style",
                    &at,
                    scope,
                    BorderLineStyle::from_key,
                    &["none", "solid", "dashed"],
                );
                patch.borders.color = self.paint(section, "color", &at, scope);
                patch.borders.opacity = self.number(section, "opacity", &at, scope, BORDER_OPACITY_RANGE);
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    at,
                    scope,
                    Self::section_type_message(prefix, "borders", "must be an object."),
                );
            }
        }

        if let Some(raw) = object.get("effects") {
            let at = Self::join(prefix, "effects");
            if let Value::Object(section) = raw {
                self.unknown_keys(
                    section,
                    &at,
                    scope,
                    &["shadow", "shadow-radius", "shadow-y", "shadow-opacity", "material", "blur", "opacity"],
                );
                patch.effects.shadow = self.enum_value(
                    section,
                    "shadow",
                    &at,
                    scope,
                    ShadowLevel::from_key,
                    &["none", "subtle", "medium", "strong"],
                );
                patch.effects.shadow_radius = self.number(section, "shadow-radius", &at, scope, SHADOW_RADIUS_RANGE);
                patch.effects.shadow_y = self.number(section, "shadow-y", &at, scope, SHADOW_Y_RANGE);
                patch.effects.shadow_opacity = self.number(section, "shadow-opacity", &at, scope, SHADOW_OPACITY_RANGE);
                patch.effects.material = self.enum_value(
                    section,
                    "material",
                    &at,
                    scope,
                    SurfaceMaterial::from_key,
                    &["solid", "translucent", "glass"],
                );
                patch.effects.blur = self.number(section, "blur", &at, scope, EFFECTS_BLUR_RANGE);
                patch.effects.opacity = self.number(section, "opacity", &at, scope, EFFECTS_OPACITY_RANGE);
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    at,
                    scope,
                    Self::section_type_message(prefix, "effects", "must be an object."),
                );
            }
        }

        if let Some(raw) = object.get("motion") {
            let at = Self::join(prefix, "motion");
            if let Value::Object(section) = raw {
                self.unknown_keys(
                    section,
                    &at,
                    scope,
                    &["preset", "duration-scale", "animated-patterns", "respect-reduce-motion"],
                );
                patch.motion.preset = self.enum_value(
                    section,
                    "preset",
                    &at,
                    scope,
                    MotionPreset::from_key,
                    &["none", "subtle", "standard", "snappy"],
                );
                patch.motion.duration_scale =
                    self.number(section, "duration-scale", &at, scope, MOTION_DURATION_SCALE_RANGE);
                patch.motion.animated_patterns = self.boolean(section, "animated-patterns", &at, scope);
                patch.motion.respect_reduce_motion = self.boolean(section, "respect-reduce-motion", &at, scope);
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    at,
                    scope,
                    Self::section_type_message(prefix, "motion", "must be an object."),
                );
            }
        }

        if let Some(raw) = object.get("meters") {
            let at = Self::join(prefix, "meters");
            if let Value::Object(section) = raw {
                self.unknown_keys(
                    section,
                    &at,
                    scope,
                    &["style", "chart-style", "thickness", "radius", "track-opacity", "show-labels", "fill", "track"],
                );
                patch.meters.style = self.enum_value(
                    section,
                    "style",
                    &at,
                    scope,
                    MeterKind::from_key,
                    &["bar", "segmented", "ring", "minimal"],
                );
                patch.meters.chart_style = self.enum_value(
                    section,
                    "chart-style",
                    &at,
                    scope,
                    ChartStyle::from_key,
                    &["bar", "line", "area", "spark"],
                );
                patch.meters.thickness = self.number(section, "thickness", &at, scope, METER_THICKNESS_RANGE);
                patch.meters.radius = self.number(section, "radius", &at, scope, METER_RADIUS_RANGE);
                patch.meters.track_opacity =
                    self.number(section, "track-opacity", &at, scope, METER_TRACK_OPACITY_RANGE);
                patch.meters.show_labels = self.boolean(section, "show-labels", &at, scope);
                patch.meters.fill = self.paint(section, "fill", &at, scope);
                patch.meters.track = self.paint(section, "track", &at, scope);
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    at,
                    scope,
                    Self::section_type_message(prefix, "meters", "must be an object."),
                );
            }
        }

        patch
    }

    fn parse_overrides(
        &mut self,
        root: &Map<String, Value>,
        font_exists: &dyn Fn(&str) -> bool,
        image_exists: &dyn Fn(&str) -> bool,
    ) -> ThemeOverrides {
        let mut result = ThemeOverrides::default();
        let Some(raw) = root.get("overrides") else { return result };
        let Value::Object(overrides) = raw else {
            self.warn(
                DiagnosticCode::InvalidType,
                "overrides",
                &ThemeScope::Global,
                "\"overrides\" must be an object.".into(),
            );
            return result;
        };
        self.unknown_keys(
            overrides,
            "overrides",
            &ThemeScope::Global,
            &["screens", "widget-types", "widget-instances"],
        );

        if let Some(raw_screens) = overrides.get("screens") {
            if let Value::Object(entries) = raw_screens {
                for key in sorted_keys(entries) {
                    let path = format!("overrides.screens.{key}");
                    let id = ScreenId::from(key);
                    let scope = ThemeScope::Screen(id.clone());
                    if !id.is_valid() {
                        self.warn(
                            DiagnosticCode::InvalidScopeId,
                            path.clone(),
                            &scope,
                            format!(
                                "{path}: invalid identifier, must be non-empty without leading/trailing whitespace or control characters."
                            ),
                        );
                        continue;
                    }
                    let Value::Object(entry) = &entries[key] else {
                        self.warn(
                            DiagnosticCode::InvalidType,
                            path.clone(),
                            &scope,
                            format!("{path}: must be an object."),
                        );
                        continue;
                    };
                    let patch = self.parse_style_layer(entry, &path, &scope, true, font_exists, image_exists);
                    if !patch.is_empty() {
                        result.screens.insert(id, patch);
                    }
                }
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    "overrides.screens",
                    &ThemeScope::Global,
                    "overrides.screens: must be an object.".into(),
                );
            }
        }

        if let Some(raw_types) = overrides.get("widget-types") {
            if let Value::Object(entries) = raw_types {
                for key in sorted_keys(entries) {
                    let path = format!("overrides.widget-types.{key}");
                    let id = WidgetTypeId::from(key);
                    let scope = ThemeScope::WidgetType(id.clone());
                    if !id.is_valid() {
                        self.warn(
                            DiagnosticCode::InvalidScopeId,
                            path.clone(),
                            &scope,
                            format!(
                                "{path}: invalid identifier, must be non-empty without leading/trailing whitespace or control characters."
                            ),
                        );
                        continue;
                    }
                    let Value::Object(entry) = &entries[key] else {
                        self.warn(
                            DiagnosticCode::InvalidType,
                            path.clone(),
                            &scope,
                            format!("{path}: must be an object."),
                        );
                        continue;
                    };
                    let patch = self.parse_style_layer(entry, &path, &scope, true, font_exists, image_exists);
                    if !patch.is_empty() {
                        result.widget_types.insert(id, patch);
                    }
                }
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    "overrides.widget-types",
                    &ThemeScope::Global,
                    "overrides.widget-types: must be an object.".into(),
                );
            }
        }

        if let Some(raw_instances) = overrides.get("widget-instances") {
            if let Value::Object(entries) = raw_instances {
                for key in sorted_keys(entries) {
                    let path = format!("overrides.widget-instances.{key}");
                    let id = WidgetInstanceId::from(key);
                    let scope = ThemeScope::WidgetInstance(id.clone());
                    if !id.is_valid() {
                        self.warn(
                            DiagnosticCode::InvalidScopeId,
                            path.clone(),
                            &scope,
                            format!(
                                "{path}: invalid identifier, must be non-empty without leading/trailing whitespace or control characters."
                            ),
                        );
                        continue;
                    }
                    let Value::Object(entry) = &entries[key] else {
                        self.warn(
                            DiagnosticCode::InvalidType,
                            path.clone(),
                            &scope,
                            format!("{path}: must be an object."),
                        );
                        continue;
                    };
                    let patch = self.parse_style_layer(entry, &path, &scope, true, font_exists, image_exists);
                    if !patch.is_empty() {
                        result.widget_instances.insert(id, patch);
                    }
                }
            } else {
                self.warn(
                    DiagnosticCode::InvalidType,
                    "overrides.widget-instances",
                    &ThemeScope::Global,
                    "overrides.widget-instances: must be an object.".into(),
                );
            }
        }

        result
    }
}

/// C's `%g`: six significant digits, trailing zeros dropped, exponent form when very large or small.
fn short(value: f64) -> String {
    if !value.is_finite() {
        return if value.is_nan() {
            "nan".into()
        } else if value < 0.0 {
            "-inf".into()
        } else {
            "inf".into()
        };
    }
    if value == 0.0 {
        return "0".into();
    }
    let scientific = format!("{value:.5e}");
    let (mantissa, exponent) = scientific.split_once('e').unwrap_or((&scientific, "0"));
    let exponent: i32 = exponent.parse().unwrap_or(0);
    let trim = |s: &str| {
        if s.contains('.') { s.trim_end_matches('0').trim_end_matches('.').to_string() } else { s.to_string() }
    };
    if !(-4..6).contains(&exponent) {
        format!("{}e{}{:02}", trim(mantissa), if exponent < 0 { '-' } else { '+' }, exponent.abs())
    } else {
        trim(&format!("{:.*}", (5 - exponent) as usize, value))
    }
}

// MARK: fonts

/// The fonts installed on this computer. Scanning them takes a moment, so one scan is kept.
struct SystemFonts {
    db: Arc<resvg::usvg::fontdb::Database>,
    /// Lowercased family name to the name as the font spells it.
    families: HashMap<String, String>,
    scanned: Instant,
}

static SYSTEM_FONTS: Mutex<Option<SystemFonts>> = Mutex::new(None);
/// A name that isn't found triggers a new scan, so a font installed while Burn runs is picked
/// up, but not more often than this.
const RESCAN_AFTER: Duration = Duration::from_secs(5);

fn scan_fonts() -> SystemFonts {
    let mut db = resvg::usvg::fontdb::Database::new();
    db.load_system_fonts();
    let families =
        db.faces().flat_map(|face| face.families.iter().map(|(name, _)| (name.to_lowercase(), name.clone()))).collect();
    SystemFonts { db: Arc::new(db), families, scanned: Instant::now() }
}

fn with_system_fonts<T>(read: impl FnOnce(&mut SystemFonts) -> T) -> T {
    let mut fonts = SYSTEM_FONTS.lock().unwrap_or_else(|e| e.into_inner());
    read(fonts.get_or_insert_with(scan_fonts))
}

/// The installed font family `name` stands for, ignoring case, spelled the way the font spells
/// it. `None` when it isn't installed.
pub fn installed_family(name: &str) -> Option<String> {
    let key = name.to_lowercase();
    with_system_fonts(|fonts| {
        if !fonts.families.contains_key(&key) && fonts.scanned.elapsed() >= RESCAN_AFTER {
            *fonts = scan_fonts();
        }
        fonts.families.get(&key).cloned()
    })
}

/// Whether a font family is installed, ignoring case.
pub fn font_installed(name: &str) -> bool {
    installed_family(name).is_some()
}

/// Every installed system font family name, sorted case-insensitively and deduplicated.
pub fn installed_families() -> Vec<String> {
    with_system_fonts(|fonts| {
        let mut names: Vec<String> = fonts.families.values().cloned().collect();
        names.sort_by_cached_key(|n| n.to_lowercase());
        names.dedup_by(|a, b| a.eq_ignore_ascii_case(b));
        names
    })
}

/// Sanitizes an arbitrary theme name into a safe lowercase file stem without path characters.
pub fn slugify_theme_id(raw: &str) -> String {
    let mut out = String::new();
    let mut prev_dash = false;
    for ch in raw.trim().chars() {
        let lower = ch.to_ascii_lowercase();
        if lower.is_ascii_alphanumeric() || lower == '_' {
            out.push(lower);
            prev_dash = false;
        } else if !prev_dash && !out.is_empty() {
            out.push('-');
            prev_dash = true;
        }
    }
    let trimmed = out.trim_matches(['-', '_', '.']);
    if trimmed.is_empty() { "custom-theme".to_string() } else { trimmed.chars().take(64).collect() }
}

/// Decodes standard RFC 4648 base64 (ignoring ASCII whitespace) for small theme image uploads.
pub fn decode_base64(input: &str) -> Result<Vec<u8>, String> {
    let mut out = Vec::with_capacity(input.len() * 3 / 4);
    let mut buf: u32 = 0;
    let mut bits: u8 = 0;
    let mut saw_pad = false;
    for byte in input.bytes() {
        if byte.is_ascii_whitespace() {
            continue;
        }
        if byte == b'=' {
            saw_pad = true;
            continue;
        }
        if saw_pad {
            return Err("invalid base64 padding".into());
        }
        let val: u32 = match byte {
            b'A'..=b'Z' => (byte - b'A') as u32,
            b'a'..=b'z' => (byte - b'a' + 26) as u32,
            b'0'..=b'9' => (byte - b'0' + 52) as u32,
            b'+' => 62,
            b'/' => 63,
            _ => return Err("invalid base64 character".into()),
        };
        buf = (buf << 6) | val;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((buf >> bits) & 0xFF) as u8);
        }
    }
    Ok(out)
}

/// The database of installed fonts, for drawing with one of them.
pub fn system_fonts() -> Arc<resvg::usvg::fontdb::Database> {
    with_system_fonts(|fonts| fonts.db.clone())
}

/// A theme file or `active.txt` as text. Windows PowerShell writes UTF-16 with `>` and may add a
/// byte order mark; both are read like plain UTF-8. Anything else is passed on as it is.
fn decode(data: &[u8]) -> std::borrow::Cow<'_, [u8]> {
    use std::borrow::Cow;
    let utf16 = |bytes: &[u8], read: fn([u8; 2]) -> u16| {
        let units: Vec<u16> = bytes.as_chunks::<2>().0.iter().map(|pair| read(*pair)).collect();
        Cow::Owned(String::from_utf16_lossy(&units).into_bytes())
    };
    match data {
        [0xEF, 0xBB, 0xBF, rest @ ..] => Cow::Borrowed(rest),
        [0xFF, 0xFE, rest @ ..] => utf16(rest, u16::from_le_bytes),
        [0xFE, 0xFF, rest @ ..] => utf16(rest, u16::from_be_bytes),
        _ => Cow::Borrowed(data),
    }
}

// MARK: folder

const NOTE: &str = "<!-- Burn rewrites this file on every launch. Your themes are the .json files next to it. -->\n\n";
const MAX_IMAGE_BYTES: u64 = 25_000_000;

/// The folder of the themes that ship with the app: `built-in-themes` next to the executable
/// (where the installer puts it), in debug builds also the repo's `assets/Themes`.
pub fn built_in_dir() -> Option<PathBuf> {
    let beside = std::env::current_exe().ok().and_then(|exe| Some(exe.parent()?.join("built-in-themes")));
    if let Some(dir) = beside.filter(|dir| dir.is_dir()) {
        return Some(dir);
    }
    if cfg!(debug_assertions) {
        return Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../assets/Themes").canonicalize().ok();
    }
    None
}

/// The themes folders: the user's own and the one that ships with the app.
#[derive(Clone, Debug)]
pub struct ThemeDirs {
    pub user: PathBuf,
    pub built_in: Option<PathBuf>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Entry {
    /// File name without `.json`; what `active.txt` holds.
    pub id: String,
    /// The theme's own `name`, or the file name.
    pub title: String,
    pub built_in: bool,
    pub look: ResolvedTheme,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Loaded {
    pub theme: ResolvedTheme,
    pub available: Vec<Entry>,
    /// Name in `active.txt`; `None` is the built-in look.
    pub selected: Option<String>,
    /// What's wrong with the selected theme.
    pub issues: Vec<String>,
    /// Structured diagnostics for the selected theme.
    pub diagnostics: Vec<Diagnostic>,
    /// The folder of the active theme file, where its pictures live.
    pub theme_dir: Option<PathBuf>,
}

fn read_theme_detailed(path: &Path, font_exists: &dyn Fn(&str) -> bool) -> Option<ParseResult> {
    let data = fs::read(path).ok()?;
    let name = path.file_stem()?.to_string_lossy();
    let folder = path.parent().map(Path::to_path_buf).unwrap_or_default();
    Some(ResolvedTheme::parse_detailed(&data, &name, font_exists, &|file| folder.join(file).is_file()))
}

fn read_theme(path: &Path, font_exists: &dyn Fn(&str) -> bool) -> Option<(ResolvedTheme, Vec<String>)> {
    read_theme_detailed(path, font_exists).map(|parsed| (parsed.theme.clone(), parsed.issues()))
}

fn list(dir: &Path, built_in: bool, font_exists: &dyn Fn(&str) -> bool) -> Vec<Entry> {
    let Ok(read) = fs::read_dir(dir) else { return Vec::new() };
    let mut entries: Vec<Entry> = read
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|e| e == "json"))
        .filter_map(|path| {
            let id = path.file_stem()?.to_string_lossy().into_owned();
            let look = read_theme(&path, font_exists).map(|(theme, _)| theme);
            Some(Entry {
                title: look.as_ref().map_or_else(|| id.clone(), |t| t.name.clone()),
                id,
                built_in,
                look: look.unwrap_or_default(),
            })
        })
        .collect();
    entries.sort_by_cached_key(|e| (e.title.to_lowercase(), e.id.clone()));
    entries
}

impl ThemeDirs {
    /// The file a theme name stands for: the user's own, else the built-in one.
    pub fn file_for(&self, name: &str) -> PathBuf {
        let own = self.user.join(format!("{name}.json"));
        if !own.exists()
            && let Some(built_in) = &self.built_in
        {
            let shipped = built_in.join(format!("{name}.json"));
            if shipped.exists() {
                return shipped;
            }
        }
        own
    }

    fn guide_file(&self) -> PathBuf {
        self.user.join("README.md")
    }

    /// Lists both folders and loads the theme `active.txt` names.
    pub fn load(&self, font_exists: &dyn Fn(&str) -> bool) -> Loaded {
        let own = list(&self.user, false, font_exists);
        let shipped = self.built_in.as_deref().map(|d| list(d, true, font_exists)).unwrap_or_default();
        let mut available: Vec<Entry> =
            shipped.into_iter().filter(|t| !own.iter().any(|o| o.id.to_lowercase() == t.id.to_lowercase())).collect();
        available.extend(own);

        let mut name = fs::read(self.user.join("active.txt"))
            .ok()
            .map(|data| String::from_utf8_lossy(&decode(&data)).trim().to_string());
        if let Some(n) = &mut name
            && let Some(stem) = n.strip_suffix(".json")
        {
            *n = stem.to_string();
        }
        if name.as_deref() == Some("") {
            name = None;
        }
        // The file system ignores case; show the name the way the file spells it.
        if let Some(n) = &name
            && let Some(found) = available.iter().find(|e| e.id.to_lowercase() == n.to_lowercase())
        {
            name = Some(found.id.clone());
        }

        let mut theme = ResolvedTheme::standard();
        let mut issues = Vec::new();
        let mut diagnostics = Vec::new();
        let mut theme_dir = None;
        if let Some(n) = &name {
            // A name, never a path out of the themes folder.
            if n.contains(['/', '\\', ':']) || n.starts_with('.') {
                let message = "active.txt must hold a theme's file name, not a path.".to_string();
                issues.push(message.clone());
                diagnostics.push(Diagnostic {
                    severity: DiagnosticSeverity::Error,
                    code: DiagnosticCode::InvalidRoot,
                    path: "active.txt".into(),
                    scope: ThemeScope::Global,
                    message,
                });
            } else {
                let file = self.file_for(n);
                if let Some(parsed) = read_theme_detailed(&file, font_exists) {
                    issues = parsed.issues();
                    theme = parsed.theme;
                    diagnostics = parsed.diagnostics;
                    theme_dir = file.parent().map(Path::to_path_buf);
                } else {
                    let message = format!("Theme \"{n}\" isn't in the themes folder.");
                    issues.push(message.clone());
                    diagnostics.push(Diagnostic {
                        severity: DiagnosticSeverity::Error,
                        code: DiagnosticCode::InvalidRoot,
                        path: "active.txt".into(),
                        scope: ThemeScope::Global,
                        message,
                    });
                }
            }
        }
        Loaded { theme, available, selected: name, issues, diagnostics, theme_dir }
    }

    /// Turns a theme on (or the built-in look with `None`) by writing `active.txt` atomically.
    pub fn select(&self, name: Option<&str>) -> io::Result<()> {
        fs::create_dir_all(&self.user)?;
        let tmp = self.user.join("active.txt.tmp");
        fs::write(&tmp, name.unwrap_or(""))?;
        fs::rename(&tmp, self.user.join("active.txt"))
    }

    /// Writes `README.md`, the guide, when it differs from what is there.
    pub fn write_guide(&self, guide: &str) {
        let content = format!("{NOTE}{guide}");
        let file = self.guide_file();
        if fs::read_to_string(&file).is_ok_and(|current| current == content) || fs::create_dir_all(&self.user).is_err()
        {
            return;
        }
        let tmp = self.user.join("README.md.tmp");
        if fs::write(&tmp, &content).is_ok() {
            let _ = fs::rename(&tmp, &file);
        }
    }

    /// What a user pastes to their coding agent to have a theme made.
    pub fn agent_prompt(&self) -> String {
        format!(
            "Make me a theme for Burn, my taskbar app. First read \"{}\": it explains the format, how to turn \
             the theme on and how to check it. What I want: ",
            self.guide_file().display()
        )
    }

    /// For a user with no idea yet: the agent comes up with a few designs to pick from.
    pub fn ideas_prompt(&self) -> String {
        format!(
            "Design 4 themes for Burn, my taskbar app, each in a clearly different style. First read \"{}\": it \
             explains the format and how to check a theme. Write each one as a new file in the themes folder, never \
             over an existing one. Use colors, block backgrounds, shape and fonts, and check every file. Then \
             describe each theme in one line and turn on the one you like best. I'll try the rest in Burn \
             → Settings → Theme.",
            self.guide_file().display()
        )
    }

    /// `burn --check-theme <name or path>`: the exit code and the text to print (no trailing newline).
    pub fn check(&self, argument: Option<&str>, font_exists: &dyn Fn(&str) -> bool) -> (i32, String) {
        let Some(argument) = argument else {
            return (2, "Usage: burn --check-theme <theme name or path to .json>".into());
        };
        let is_path = argument.contains(['/', '\\']);
        let path = match argument.strip_suffix(".json") {
            // `midnight.json` is a file here, or else the theme of that name, as in `active.txt`.
            Some(name) if !is_path && !Path::new(argument).exists() => self.file_for(name),
            Some(_) => PathBuf::from(argument),
            None if is_path => PathBuf::from(argument),
            None => self.file_for(argument),
        };
        let Some((theme, issues)) = read_theme(&path, font_exists) else {
            return (2, format!("Can't read {}", path.display()));
        };
        if issues.is_empty() {
            return (0, format!("OK: \"{}\" has no problems.", theme.name));
        }
        let mut out =
            format!("\"{}\" has {} problem{}:", theme.name, issues.len(), if issues.len() == 1 { "" } else { "s" });
        for issue in &issues {
            out.push_str("\n- ");
            out.push_str(issue);
        }
        (1, out)
    }

    /// Reads the raw JSON document for an existing user or built-in theme, or `{}` for Default.
    pub fn read_raw_json(&self, id: Option<&str>) -> Result<Value, String> {
        let Some(id) = id else {
            return Ok(Value::Object(Map::new()));
        };
        if id.is_empty() || id.contains(['/', '\\', ':']) || id.starts_with('.') {
            return Err("invalid theme identifier".into());
        }
        let path = self.file_for(id);
        let data = fs::read(&path).map_err(|e| format!("couldn't read theme \"{id}\": {e}"))?;
        let decoded = decode(&data);
        let parsed: Value =
            serde_json::from_slice(&decoded).map_err(|e| format!("theme \"{id}\" isn't valid JSON: {e}"))?;
        if !parsed.is_object() {
            return Err(format!("theme \"{id}\" must be a JSON object"));
        }
        Ok(parsed)
    }

    /// Saves a theme JSON object as a brand-new file in the user's themes folder without ever
    /// overwriting an existing file (case-insensitively on Windows and macOS alike).
    pub fn save_new(&self, desired_id: &str, value: &Value) -> Result<SavedTheme, String> {
        use std::io::Write;
        if !value.is_object() {
            return Err("theme document must be a JSON object".into());
        }
        fs::create_dir_all(&self.user).map_err(|e| format!("couldn't create themes folder: {e}"))?;
        let base = slugify_theme_id(desired_id);
        let existing: BTreeSet<String> = fs::read_dir(&self.user)
            .ok()
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| e.file_name().into_string().ok().map(|s| s.to_lowercase()))
            .collect();
        let mut pretty = serde_json::to_string_pretty(value).map_err(|e| format!("couldn't serialize theme: {e}"))?;
        pretty.push('\n');

        let mut attempt = 1u32;
        loop {
            let id = if attempt == 1 { base.clone() } else { format!("{base}-{attempt}") };
            let file_name = format!("{id}.json");
            if existing.contains(&file_name.to_lowercase()) {
                attempt += 1;
                if attempt > 9999 {
                    return Err("couldn't allocate a unique theme filename".into());
                }
                continue;
            }
            let path = self.user.join(&file_name);
            match fs::OpenOptions::new().write(true).create_new(true).open(&path) {
                Ok(mut file) => {
                    file.write_all(pretty.as_bytes()).map_err(|e| format!("couldn't write theme: {e}"))?;
                    let title = value
                        .get("name")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(ToOwned::to_owned)
                        .unwrap_or_else(|| id.clone());
                    return Ok(SavedTheme { id, path, title });
                }
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
                    attempt += 1;
                    if attempt > 9999 {
                        return Err("couldn't allocate a unique theme filename".into());
                    }
                }
                Err(e) => return Err(format!("couldn't save theme: {e}")),
            }
        }
    }

    /// Removes a user theme file by its validated slug ID (never built-ins or paths outside `user`).
    pub fn delete_user_theme(&self, id: &str) -> Result<(), String> {
        let trimmed = id.trim();
        if trimmed.is_empty() || slugify_theme_id(trimmed) != trimmed {
            return Err("invalid theme identifier".into());
        }
        let path = self.user.join(format!("{trimmed}.json"));
        match fs::remove_file(&path) {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(format!("couldn't delete theme: {e}")),
        }
    }

    /// Duplicates an existing user or built-in theme (or Default) into a new user file.
    pub fn duplicate(&self, source_id: Option<&str>, desired_name: Option<&str>) -> Result<SavedTheme, String> {
        let mut value = self.read_raw_json(source_id)?;
        let obj = value.as_object_mut().ok_or_else(|| "theme document must be a JSON object".to_string())?;
        let base_title = obj
            .get("name")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .or_else(|| source_id.map(ToOwned::to_owned))
            .unwrap_or_else(|| "Default".to_string());
        let next_title = desired_name
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .unwrap_or_else(|| format!("{base_title} Copy"));
        obj.insert("name".into(), Value::String(next_title.clone()));
        let desired_slug = source_id.map(|id| format!("{id}-copy")).unwrap_or_else(|| next_title.clone());
        self.save_new(&desired_slug, &value)
    }

    /// Stores a local PNG or JPEG image in the user's themes folder without overwriting existing files.
    pub fn save_image(&self, file_name: &str, bytes: &[u8]) -> Result<SavedImage, String> {
        use std::io::Write;
        if bytes.is_empty() {
            return Err("image file is empty".into());
        }
        if bytes.len() as u64 > MAX_IMAGE_BYTES {
            return Err("image file exceeds the 25 MB limit".into());
        }
        let detected_ext = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
            "png"
        } else if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
            "jpg"
        } else {
            return Err("only PNG and JPEG images are supported".into());
        };
        let stem = Path::new(file_name)
            .file_stem()
            .and_then(|s| s.to_str())
            .map(slugify_theme_id)
            .unwrap_or_else(|| "background".into());
        fs::create_dir_all(&self.user).map_err(|e| format!("couldn't create themes folder: {e}"))?;
        let existing: BTreeSet<String> = fs::read_dir(&self.user)
            .ok()
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| e.file_name().into_string().ok().map(|s| s.to_lowercase()))
            .collect();

        let mut attempt = 1u32;
        loop {
            let candidate = if attempt == 1 {
                format!("{stem}.{detected_ext}")
            } else {
                format!("{stem}-{attempt}.{detected_ext}")
            };
            if existing.contains(&candidate.to_lowercase()) {
                attempt += 1;
                if attempt > 9999 {
                    return Err("couldn't allocate a unique image filename".into());
                }
                continue;
            }
            let path = self.user.join(&candidate);
            match fs::OpenOptions::new().write(true).create_new(true).open(&path) {
                Ok(mut file) => {
                    file.write_all(bytes).map_err(|e| format!("couldn't write image: {e}"))?;
                    let version = fs::metadata(&path)
                        .ok()
                        .and_then(|m| m.modified().ok())
                        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                        .map_or(0, |d| d.as_millis() as u64);
                    return Ok(SavedImage { file: candidate, path: path.to_string_lossy().into_owned(), version });
                }
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
                    attempt += 1;
                    if attempt > 9999 {
                        return Err("couldn't allocate a unique image filename".into());
                    }
                }
                Err(e) => return Err(format!("couldn't save image: {e}")),
            }
        }
    }

    /// Lists PNG and JPEG background images available in the user's themes folder.
    pub fn list_images(&self) -> Vec<String> {
        let Ok(entries) = fs::read_dir(&self.user) else { return Vec::new() };
        let mut names: Vec<String> = entries
            .flatten()
            .map(|e| e.path())
            .filter(|p| {
                p.is_file()
                    && p.extension()
                        .and_then(|e| e.to_str())
                        .is_some_and(|e| matches!(e.to_ascii_lowercase().as_str(), "png" | "jpg" | "jpeg"))
            })
            .filter_map(|p| p.file_name().and_then(|n| n.to_str()).map(ToOwned::to_owned))
            .collect();
        names.sort_by_cached_key(|n| n.to_lowercase());
        names
    }

    /// Parses an unsaved theme JSON document for live studio preview without touching disk.
    pub fn preview_json(
        &self,
        value: &Value,
        base_id: Option<&str>,
        font_exists: &dyn Fn(&str) -> bool,
    ) -> ThemePreviewState {
        let bytes = serde_json::to_vec(value).unwrap_or_default();
        let fallback = base_id.unwrap_or("Draft");
        let base_dir = base_id.and_then(|id| {
            let p = self.file_for(id);
            p.parent().map(Path::to_path_buf)
        });
        let parsed = ResolvedTheme::parse_detailed(&bytes, fallback, font_exists, &|file| {
            self.user.join(file).is_file() || base_dir.as_ref().is_some_and(|d| d.join(file).is_file())
        });
        let image_dir = |file: &str| -> Option<PathBuf> {
            if self.user.join(file).is_file() {
                Some(self.user.clone())
            } else if let Some(d) = &base_dir
                && d.join(file).is_file()
            {
                Some(d.clone())
            } else {
                None
            }
        };
        let look = look_state_with_resolver(&parsed.theme, &image_dir);
        let swatch = swatch_state(&parsed.theme);
        let issues = parsed.issues();
        let diagnostics = parsed.diagnostics.iter().map(diagnostic_state).collect();
        ThemePreviewState { look, swatch, issues, diagnostics }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedTheme {
    pub id: String,
    pub path: PathBuf,
    pub title: String,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedImage {
    pub file: String,
    pub path: String,
    pub version: u64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ThemeStudioMeta {
    pub installed_fonts: Vec<String>,
    pub images: Vec<String>,
}

// MARK: panel state

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SwatchState {
    pub light: Vec<String>,
    pub dark: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EntryState {
    pub id: String,
    pub title: String,
    pub built_in: bool,
    pub swatch: SwatchState,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct GradientState {
    pub colors: Vec<String>,
    pub angle: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct ImageState {
    pub path: String,
    pub opacity: f64,
    /// Modification time in ms, so a changed picture reloads.
    pub version: u64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PatternState {
    #[serde(rename = "type")]
    pub kind: String,
    pub color: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub highlight: Option<String>,
    pub opacity: f64,
    pub spacing: f64,
    pub size: f64,
    pub fade: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct BackgroundState {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gradient: Option<GradientState>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub image: Option<ImageState>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pattern: Option<PatternState>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TypographyState {
    pub scale: f64,
    pub display_scale: f64,
    pub weight: String,
    pub display_weight: String,
    pub tabular_numbers: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpacingState {
    pub density: String,
    pub padding: f64,
    pub item_gap: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BorderState {
    pub width: f64,
    pub style: String,
    pub color: String,
    pub opacity: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EffectsState {
    pub shadow: String,
    pub shadow_radius: f64,
    pub shadow_y: f64,
    pub shadow_opacity: f64,
    pub material: String,
    pub blur: f64,
    pub opacity: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MotionState {
    pub preset: String,
    pub duration_scale: f64,
    pub animated_patterns: bool,
    pub respect_reduce_motion: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MeterState {
    pub style: String,
    pub chart_style: String,
    pub thickness: f64,
    pub radius: f64,
    pub track_opacity: f64,
    pub show_labels: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fill: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub track: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TypographyOverrideState {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub scale: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub display_scale: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub weight: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub display_weight: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tabular_numbers: Option<bool>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpacingOverrideState {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub density: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub padding: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub item_gap: Option<f64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BorderOverrideState {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub width: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub style: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub color: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub opacity: Option<f64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EffectsOverrideState {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shadow: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shadow_radius: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shadow_y: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shadow_opacity: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub material: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub blur: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub opacity: Option<f64>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MotionOverrideState {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub preset: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub duration_scale: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub animated_patterns: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub respect_reduce_motion: Option<bool>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MeterOverrideState {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub style: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub chart_style: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub thickness: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub radius: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub track_opacity: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub show_labels: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fill: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub track: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ThemeOverrideState {
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub resets: Vec<String>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub light: BTreeMap<String, String>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub dark: BTreeMap<String, String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub radius: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gap: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pill: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text_font: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub display_font: Option<String>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub backgrounds: BTreeMap<String, BackgroundState>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub typography: Option<TypographyOverrideState>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub spacing: Option<SpacingOverrideState>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub borders: Option<BorderOverrideState>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub effects: Option<EffectsOverrideState>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub motion: Option<MotionOverrideState>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub meters: Option<MeterOverrideState>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ThemeOverridesState {
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub screens: BTreeMap<String, ThemeOverrideState>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub widget_types: BTreeMap<String, ThemeOverrideState>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub widget_instances: BTreeMap<String, ThemeOverrideState>,
}

impl ThemeOverridesState {
    fn is_empty(&self) -> bool {
        self.screens.is_empty() && self.widget_types.is_empty() && self.widget_instances.is_empty()
    }
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiagnosticState {
    pub severity: String,
    pub code: String,
    pub path: String,
    pub scope: String,
    pub message: String,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ThemePreviewState {
    pub look: LookState,
    pub swatch: SwatchState,
    pub issues: Vec<String>,
    pub diagnostics: Vec<DiagnosticState>,
}

/// The active theme as the panel's CSS needs it: colors as hex, extended styling and scoped overrides.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LookState {
    pub light: BTreeMap<String, String>,
    pub dark: BTreeMap<String, String>,
    pub radius: f64,
    pub gap: f64,
    pub pill: f64,
    pub text_font: Option<String>,
    pub display_font: Option<String>,
    pub backgrounds: BTreeMap<String, BackgroundState>,
    pub typography: TypographyState,
    pub spacing: SpacingState,
    pub borders: BorderState,
    pub effects: EffectsState,
    pub motion: MotionState,
    pub meters: MeterState,
    #[serde(skip_serializing_if = "ThemeOverridesState::is_empty")]
    pub overrides: ThemeOverridesState,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ThemeState {
    pub selected: Option<String>,
    pub title: String,
    pub available: Vec<EntryState>,
    pub default_swatch: SwatchState,
    pub issues: Vec<String>,
    pub diagnostics: Vec<DiagnosticState>,
    pub folder: String,
    pub agent_prompt: String,
    pub ideas_prompt: String,
    pub look: LookState,
}

fn scope_label(scope: &ThemeScope) -> String {
    match scope {
        ThemeScope::Global => "global".into(),
        ThemeScope::Screen(id) => format!("screen:{id}"),
        ThemeScope::WidgetType(id) => format!("widget-type:{id}"),
        ThemeScope::WidgetInstance(id) => format!("widget-instance:{id}"),
    }
}

fn diagnostic_state(d: &Diagnostic) -> DiagnosticState {
    DiagnosticState {
        severity: d.severity.key().into(),
        code: d.code.key().into(),
        path: d.path.clone(),
        scope: scope_label(&d.scope),
        message: d.message.clone(),
    }
}

fn backgrounds_state(
    map: &BTreeMap<Token, BlockBackground>,
    resolve_image_dir: &dyn Fn(&str) -> Option<PathBuf>,
) -> BTreeMap<String, BackgroundState> {
    map.iter()
        .map(|(slot, background)| {
            let image = background.image.as_ref().and_then(|image| {
                let dir = resolve_image_dir(&image.file)?;
                let (path, version) = picture(&dir, &image.file)?;
                Some(ImageState { path, opacity: image.opacity, version })
            });
            let state = BackgroundState {
                gradient: background
                    .gradient
                    .as_ref()
                    .map(|g| GradientState { colors: g.colors.iter().map(paint_css).collect(), angle: g.angle }),
                image,
                pattern: background.pattern.as_ref().map(|p| PatternState {
                    kind: p.kind.key().into(),
                    color: paint_css(&p.color),
                    highlight: p.highlight.as_ref().map(paint_css),
                    opacity: p.opacity,
                    spacing: p.spacing,
                    size: p.size,
                    fade: p.fade.map(|f| f.key().into()),
                }),
            };
            (slot.key().to_string(), state)
        })
        .collect()
}

fn override_state(layer: &ThemeOverride, resolve_image_dir: &dyn Fn(&str) -> Option<PathBuf>) -> ThemeOverrideState {
    let colors = |set: &BTreeMap<Token, Rgba>| set.iter().map(|(t, c)| (t.key().to_string(), c.hex())).collect();
    ThemeOverrideState {
        resets: layer.resets.iter().map(|r| r.key()).collect(),
        light: colors(&layer.light),
        dark: colors(&layer.dark),
        radius: layer.radius,
        gap: layer.gap,
        pill: layer.pill,
        text_font: layer.text_font.clone(),
        display_font: layer.display_font.clone(),
        backgrounds: backgrounds_state(&layer.backgrounds, resolve_image_dir),
        typography: (!layer.typography.is_empty()).then(|| TypographyOverrideState {
            scale: layer.typography.scale,
            display_scale: layer.typography.display_scale,
            weight: layer.typography.weight.map(|w| w.key().into()),
            display_weight: layer.typography.display_weight.map(|w| w.key().into()),
            tabular_numbers: layer.typography.tabular_numbers,
        }),
        spacing: (!layer.spacing.is_empty()).then(|| SpacingOverrideState {
            density: layer.spacing.density.map(|d| d.key().into()),
            padding: layer.spacing.padding,
            item_gap: layer.spacing.item_gap,
        }),
        borders: (!layer.borders.is_empty()).then(|| BorderOverrideState {
            width: layer.borders.width,
            style: layer.borders.style.map(|s| s.key().into()),
            color: layer.borders.color.as_ref().map(paint_css),
            opacity: layer.borders.opacity,
        }),
        effects: (!layer.effects.is_empty()).then(|| EffectsOverrideState {
            shadow: layer.effects.shadow.map(|s| s.key().into()),
            shadow_radius: layer.effects.shadow_radius,
            shadow_y: layer.effects.shadow_y,
            shadow_opacity: layer.effects.shadow_opacity,
            material: layer.effects.material.map(|m| m.key().into()),
            blur: layer.effects.blur,
            opacity: layer.effects.opacity,
        }),
        motion: (!layer.motion.is_empty()).then(|| MotionOverrideState {
            preset: layer.motion.preset.map(|p| p.key().into()),
            duration_scale: layer.motion.duration_scale,
            animated_patterns: layer.motion.animated_patterns,
            respect_reduce_motion: layer.motion.respect_reduce_motion,
        }),
        meters: (!layer.meters.is_empty()).then(|| MeterOverrideState {
            style: layer.meters.style.map(|s| s.key().into()),
            chart_style: layer.meters.chart_style.map(|s| s.key().into()),
            thickness: layer.meters.thickness,
            radius: layer.meters.radius,
            track_opacity: layer.meters.track_opacity,
            show_labels: layer.meters.show_labels,
            fill: layer.meters.fill.as_ref().map(paint_css),
            track: layer.meters.track.as_ref().map(paint_css),
        }),
    }
}

fn look_state_with_resolver(theme: &ResolvedTheme, resolve_image_dir: &dyn Fn(&str) -> Option<PathBuf>) -> LookState {
    let colors = |set: &BTreeMap<Token, Rgba>| set.iter().map(|(t, c)| (t.key().to_string(), c.hex())).collect();
    LookState {
        light: colors(&theme.light),
        dark: colors(&theme.dark),
        radius: theme.radius,
        gap: theme.gap,
        pill: theme.pill,
        text_font: theme.text_font.clone(),
        display_font: theme.display_font.clone(),
        backgrounds: backgrounds_state(&theme.backgrounds, resolve_image_dir),
        typography: TypographyState {
            scale: theme.typography.scale,
            display_scale: theme.typography.display_scale,
            weight: theme.typography.weight.key().into(),
            display_weight: theme.typography.display_weight.key().into(),
            tabular_numbers: theme.typography.tabular_numbers,
        },
        spacing: SpacingState {
            density: theme.spacing.density.key().into(),
            padding: theme.spacing.padding,
            item_gap: theme.spacing.item_gap,
        },
        borders: BorderState {
            width: theme.borders.width,
            style: theme.borders.style.key().into(),
            color: paint_css(&theme.borders.color),
            opacity: theme.borders.opacity,
        },
        effects: EffectsState {
            shadow: theme.effects.shadow.key().into(),
            shadow_radius: theme.effects.shadow_radius,
            shadow_y: theme.effects.shadow_y,
            shadow_opacity: theme.effects.shadow_opacity,
            material: theme.effects.material.key().into(),
            blur: theme.effects.blur,
            opacity: theme.effects.opacity,
        },
        motion: MotionState {
            preset: theme.motion.preset.key().into(),
            duration_scale: theme.motion.duration_scale,
            animated_patterns: theme.motion.animated_patterns,
            respect_reduce_motion: theme.motion.respect_reduce_motion,
        },
        meters: MeterState {
            style: theme.meters.style.key().into(),
            chart_style: theme.meters.chart_style.key().into(),
            thickness: theme.meters.thickness,
            radius: theme.meters.radius,
            track_opacity: theme.meters.track_opacity,
            show_labels: theme.meters.show_labels,
            fill: theme.meters.fill.as_ref().map(paint_css),
            track: theme.meters.track.as_ref().map(paint_css),
        },
        overrides: ThemeOverridesState {
            screens: theme
                .overrides
                .screens
                .iter()
                .map(|(k, v)| (k.as_str().to_string(), override_state(v, resolve_image_dir)))
                .collect(),
            widget_types: theme
                .overrides
                .widget_types
                .iter()
                .map(|(k, v)| (k.as_str().to_string(), override_state(v, resolve_image_dir)))
                .collect(),
            widget_instances: theme
                .overrides
                .widget_instances
                .iter()
                .map(|(k, v)| (k.as_str().to_string(), override_state(v, resolve_image_dir)))
                .collect(),
        },
    }
}

/// Converts a resolved theme (global or scoped) to panel CSS state.
pub fn look_state(theme: &ResolvedTheme, theme_dir: Option<&Path>) -> LookState {
    look_state_with_resolver(theme, &|_| theme_dir.map(Path::to_path_buf))
}

fn swatch_state(theme: &ResolvedTheme) -> SwatchState {
    let hexes = |dark| theme.swatch(dark).iter().map(Rgba::hex).collect();
    SwatchState { light: hexes(false), dark: hexes(true) }
}

fn paint_css(paint: &Paint) -> String {
    match paint {
        Paint::Color(color) => color.hex(),
        Paint::Token(token) => format!("var(--{})", token.key()),
    }
}

/// The picture's path and mtime, when it is a regular file of a sensible size.
fn picture(folder: &Path, file: &str) -> Option<(String, u64)> {
    let path = folder.join(file);
    let meta = fs::metadata(&path).ok()?;
    if !meta.is_file() || meta.len() > MAX_IMAGE_BYTES {
        return None;
    }
    let version = meta.modified().ok()?.duration_since(UNIX_EPOCH).ok()?.as_millis() as u64;
    Some((path.to_string_lossy().into_owned(), version))
}

impl Loaded {
    pub fn state(&self, dirs: &ThemeDirs) -> ThemeState {
        let title = match &self.selected {
            None => "Default".to_string(),
            Some(id) => self.available.iter().find(|e| &e.id == id).map_or_else(|| id.clone(), |e| e.title.clone()),
        };
        ThemeState {
            selected: self.selected.clone(),
            title,
            available: self
                .available
                .iter()
                .map(|e| EntryState {
                    id: e.id.clone(),
                    title: e.title.clone(),
                    built_in: e.built_in,
                    swatch: swatch_state(&e.look),
                })
                .collect(),
            default_swatch: swatch_state(&ResolvedTheme::standard()),
            issues: self.issues.clone(),
            diagnostics: self.diagnostics.iter().map(diagnostic_state).collect(),
            folder: dirs.user.to_string_lossy().into_owned(),
            agent_prompt: dirs.agent_prompt(),
            ideas_prompt: dirs.ideas_prompt(),
            look: look_state(&self.theme, self.theme_dir.as_deref()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::sync::atomic::{AtomicU32, Ordering};

    fn parse_with(
        json: &str,
        font: &dyn Fn(&str) -> bool,
        image: &dyn Fn(&str) -> bool,
    ) -> (ResolvedTheme, Vec<String>) {
        ResolvedTheme::parse(json.as_bytes(), "file", font, image)
    }

    fn parse(json: &str) -> (ResolvedTheme, Vec<String>) {
        parse_with(json, &|_| true, &|_| true)
    }

    fn hex(v: u32) -> Rgba {
        Rgba::from_hex(v)
    }

    #[test]
    fn parses_hex_colors() {
        assert_eq!(Rgba::parse("#fff"), Some(hex(0xFFFFFF)));
        assert_eq!(Rgba::parse(" #D97757 "), Some(hex(0xD97757)));
        assert_eq!(Rgba::parse("#00000080").map(|c| c.a), Some(128.0 / 255.0));
        assert_eq!(Rgba::parse("D97757"), None);
        assert_eq!(Rgba::parse("#GGGGGG"), None);
        assert_eq!(Rgba::parse("#12345"), None);
        assert_eq!(hex(0x000000).with_alpha(0.4).hex(), "#00000066");
        assert_eq!(hex(0xD97757).hex(), "#D97757");
    }

    #[test]
    fn formats_numbers_like_c() {
        assert_eq!(short(99.0), "99");
        assert_eq!(short(0.5), "0.5");
        assert_eq!(short(1e30), "1e+30");
        assert_eq!(short(-1e30), "-1e+30");
        assert_eq!(short(-360.0), "-360");
        assert_eq!(short(999.0), "999");
        assert_eq!(short(0.0), "0");
        assert_eq!(short(1234567.0), "1.23457e+06");
        assert_eq!(short(0.0001), "0.0001");
        assert_eq!(short(0.00001), "1e-05");
    }

    #[test]
    fn empty_theme_is_the_built_in_look() {
        let (theme, issues) = parse("{}");
        assert!(issues.is_empty());
        for token in Token::ALL {
            assert_eq!(theme.color(token, false), token.standard(false));
            assert_eq!(theme.color(token, true), token.standard(true));
        }
        assert_eq!((theme.radius, theme.gap, theme.pill), (14.0, 6.0, 999.0));
        assert_eq!(theme.text_font, None);
    }

    #[test]
    fn token_keys_round_trip() {
        for token in Token::ALL {
            assert_eq!(Token::from_key(token.key()), Some(token));
        }
        assert_eq!(Token::from_key("nope"), None);
    }

    #[test]
    fn appearance_overrides_shared_colors() {
        let (theme, issues) = parse(r##"{"name": "T", "colors": {"base": "#111111"}, "dark": {"base": "#222222"}}"##);
        assert!(issues.is_empty());
        assert_eq!(theme.name, "T");
        assert_eq!(theme.color(Token::Base, false), Some(hex(0x111111)));
        assert_eq!(theme.color(Token::Base, true), Some(hex(0x222222)));
        assert_eq!(theme.color(Token::Text, true), Token::Text.standard(true));
    }

    #[test]
    fn derives_ink_for_a_changed_fill() {
        let (theme, _) =
            parse(r##"{"colors": {"coral": "#101010", "accent": "#F0F0F0", "sky": "#000000", "sky-ink": "#00FF00"}}"##);
        assert_eq!(theme.color(Token::CoralInk, false), Some(hex(0xFFFFFF)));
        assert_eq!(theme.color(Token::AccentInk, true), Some(hex(0x141414)));
        assert_eq!(theme.color(Token::SkyInk, false), Some(hex(0x00FF00)));
        assert_eq!(theme.color(Token::LavenderInk, false), Token::LavenderInk.standard(false));
    }

    #[test]
    fn reports_what_it_skips() {
        let (theme, issues) = parse_with(
            r##"{"extra": 1, "colors": {"nope": "#000000", "base": "red"},
                "shape": {"radius": 99, "gap": "wide", "pill": true},
                "fonts": {"text": "Missing Sans", "display": "Real"}}"##,
            &|f| f == "Real",
            &|_| true,
        );
        assert_eq!(
            issues,
            [
                "Unknown key \"extra\".",
                "colors.base: not a color, use #RRGGBB or #RRGGBBAA.",
                "colors.nope: unknown token.",
                "shape.radius: 99 is outside 0–24, clamped.",
                "shape.gap: must be a number.",
                "shape.pill: must be a number.",
                "fonts.text: \"Missing Sans\" is not installed on this computer.",
            ]
        );
        assert_eq!(theme.color(Token::Base, false), Token::Base.standard(false));
        assert_eq!(theme.radius, 24.0);
        assert_eq!(theme.gap, 6.0);
        assert_eq!(theme.pill, 999.0);
        assert_eq!(theme.text_font, None);
        assert_eq!(theme.display_font.as_deref(), Some("Real"));
    }

    #[test]
    fn parses_block_backgrounds() {
        let (theme, issues) = parse(
            r##"{"shape": {"radius": 0, "pill": 0},
                "backgrounds": {
                  "accent": {"gradient": {"colors": ["#7C5CFF", "coral"], "angle": 135},
                             "pattern": {"type": "dots", "spacing": 4, "fade": "bottom"}},
                  "surface": {"image": {"file": "bg.png", "opacity": 0.5}}}}"##,
        );
        assert!(issues.is_empty(), "{issues:?}");
        assert_eq!(theme.pill, 0.0);
        let accent = &theme.backgrounds[&Token::Accent];
        assert_eq!(
            accent.gradient,
            Some(Gradient { colors: vec![Paint::Color(hex(0x7C5CFF)), Paint::Token(Token::Coral)], angle: 135.0 })
        );
        // A pattern without a color takes the block's ink.
        let mut pattern = Pattern::new(PatternKind::Dots, Paint::Token(Token::AccentInk));
        pattern.spacing = 4.0;
        pattern.fade = Some(Fade::Bottom);
        assert_eq!(accent.pattern, Some(pattern));
        assert_eq!(theme.backgrounds[&Token::Surface].image, Some(Image { file: "bg.png".into(), opacity: 0.5 }));
    }

    #[test]
    fn parses_animated_patterns() {
        let (theme, issues) = parse(
            r##"{"backgrounds": {
                 "coral": {"pattern": {"type": "wave", "color": "#FFFFFF", "highlight": "#FF6A3D", "spacing": 7}},
                 "mono": {"pattern": {"type": "level", "highlight": "text"}},
                 "sky": {"pattern": {"type": "rain", "highlight": "#nope"}}}}"##,
        );
        assert_eq!(issues, ["backgrounds.sky.pattern.highlight: use #RRGGBB, #RRGGBBAA or a token name."]);
        let wave = theme.backgrounds[&Token::Coral].pattern.clone().unwrap();
        let mut expected = Pattern::new(PatternKind::Wave, Paint::Color(hex(0xFFFFFF)));
        expected.highlight = Some(Paint::Color(hex(0xFF6A3D)));
        expected.spacing = 7.0;
        assert_eq!(wave, expected);
        assert!(wave.kind.is_animated());
        assert_eq!(
            theme.backgrounds[&Token::Mono].pattern.as_ref().unwrap().highlight,
            Some(Paint::Token(Token::Text))
        );
        // A bad highlight drops only the highlight, the rain still falls in the block's ink.
        assert_eq!(
            theme.backgrounds[&Token::Sky].pattern,
            Some(Pattern::new(PatternKind::Rain, Paint::Token(Token::SkyInk)))
        );
        assert!(!PatternKind::Dots.is_animated());
    }

    #[test]
    fn skips_backgrounds_it_cannot_draw() {
        let (theme, issues) = parse_with(
            r##"{"backgrounds": {
                   "text": {"pattern": {"type": "dots"}},
                   "accent": {"gradient": {"colors": ["#7C5CFF"]}, "pattern": {"type": "zigzag"},
                              "image": {"file": "../secret.png"}},
                   "coral": {"image": {"file": "missing.png"}}}}"##,
            &|_| true,
            &|_| false,
        );
        assert_eq!(
            issues,
            [
                "backgrounds.accent.gradient.colors: needs two or more colors (#RRGGBB or token names).",
                "backgrounds.accent.image.file: must be the name of a file in the themes folder.",
                "backgrounds.accent.pattern.type: use \"dots\", \"grid\", \"lines\", \"wave\", \"level\", \"halftone\" or \"rain\".",
                "backgrounds.coral.image.file: \"missing.png\" isn't in the themes folder.",
                "backgrounds.text: not a block. Use one of accent, coral, lavender, mono, neutral, sky, surface.",
            ]
        );
        assert!(theme.backgrounds.is_empty());
    }

    #[test]
    fn huge_numbers_are_clamped_not_fatal() {
        let (theme, issues) = parse(r##"{"shape": {"radius": 1e30, "gap": -1e30}}"##);
        assert_eq!(
            issues,
            ["shape.radius: 1e+30 is outside 0–24, clamped.", "shape.gap: -1e+30 is outside 2–12, clamped."]
        );
        assert_eq!(theme.radius, 24.0);
        assert_eq!(theme.gap, 2.0);
    }

    #[test]
    fn system_tokens_cannot_paint_a_background() {
        let (theme, issues) =
            parse(r##"{"backgrounds": {"accent": {"gradient": {"colors": ["menubar-warn", "#000000"]}}}}"##);
        assert_eq!(issues.len(), 1);
        assert!(theme.backgrounds.is_empty());
    }

    #[test]
    fn broken_json_falls_back_to_the_built_in_look() {
        let (theme, issues) = parse("{ not json");
        assert_eq!(issues.len(), 1);
        assert!(issues[0].starts_with("Not valid JSON: "));
        assert_eq!(theme.color(Token::Base, false), Token::Base.standard(false));
        assert_eq!(theme.name, "file");
        assert_eq!(parse("[]").1, ["The file must be a JSON object."]);
    }

    #[test]
    fn display_font_follows_text_font() {
        let (theme, _) = parse(r##"{"fonts": {"text": "Avenir Next"}}"##);
        assert_eq!(theme.display_font.as_deref(), Some("Avenir Next"));
    }

    #[test]
    fn font_lists_use_the_first_installed_family() {
        let font = |f: &str| f == "B" || f == "C";
        let (theme, issues) =
            parse_with(r##"{"fonts": {"text": ["A", "B", "C"], "display": ["C", "B"]}}"##, &font, &|_| true);
        assert!(issues.is_empty(), "{issues:?}");
        assert_eq!(theme.text_font.as_deref(), Some("B"));
        assert_eq!(theme.display_font.as_deref(), Some("C"));

        let (theme, issues) = parse_with(r##"{"fonts": {"text": ["B"], "display": ["Z"]}}"##, &font, &|_| true);
        assert_eq!(issues, ["fonts.display: none of \"Z\" is installed on this computer."]);
        assert_eq!(theme.display_font.as_deref(), Some("B"));
    }

    #[test]
    fn font_lists_report_when_none_is_installed() {
        let (theme, issues) = parse_with(r##"{"fonts": {"text": ["A", "B"]}}"##, &|_| false, &|_| true);
        assert_eq!(issues, ["fonts.text: none of \"A\", \"B\" is installed on this computer."]);
        assert_eq!(theme.text_font, None);
        assert_eq!(theme.display_font, None);
    }

    #[test]
    fn font_lists_reject_bad_shapes() {
        for bad in ["5", "\"\"", "[]", "[\"A\", 3]", "[\"A\", \"\"]", "null", "true", "{}"] {
            let (theme, issues) = parse(&format!(r#"{{"fonts": {{"text": {bad}}}}}"#));
            assert_eq!(issues, ["fonts.text: must be a font family name or a list of them."], "{bad}");
            assert_eq!(theme.text_font, None);
        }
    }

    #[test]
    fn swatch_has_up_to_three_distinct_colors() {
        let swatch = ResolvedTheme::standard().swatch(false);
        assert_eq!(swatch.iter().map(Rgba::hex).collect::<Vec<_>>(), ["#D97757", "#DFF26B", "#C9C5FF"]);
        let (theme, _) = parse(
            r##"{"colors": {"coral": "#000000", "accent": "#000000", "lavender": "#000000", "sky": "#000000", "mono": "#000000", "text": "#000000", "secondary": "#000000"}}"##,
        );
        assert_eq!(theme.swatch(true), [hex(0x000000)]);
    }

    fn assets_dir() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..").canonicalize().unwrap()
    }

    /// The `--name: value;` pairs of the `{ ... }` block that follows the selectors in `path`, in order.
    fn css_block(css: &str, path: &[&str]) -> BTreeMap<String, String> {
        let mut from = 0;
        for selector in path {
            from += css[from..].find(selector).unwrap_or_else(|| panic!("theme.css has no `{selector}`"));
        }
        let open = from + css[from..].find('{').unwrap();
        let close = open + css[open..].find('}').unwrap();
        css[open + 1..close]
            .split(';')
            .filter_map(|decl| {
                let (name, value) = decl.split_once(':')?;
                let name = name.trim().strip_prefix("--")?;
                Some((name.to_string(), value.trim().to_string()))
            })
            .collect()
    }

    /// `#rrggbb` or `rgba(r, g, b, a)` as bytes and alpha.
    fn css_color(value: &str) -> Option<(u8, u8, u8, f64)> {
        if let Some(color) = Rgba::parse(value) {
            let byte = |c: f64| (c * 255.0).round() as u8;
            return Some((byte(color.r), byte(color.g), byte(color.b), color.a));
        }
        let inner = value.strip_prefix("rgba(")?.strip_suffix(')')?;
        let parts: Vec<&str> = inner.split(',').map(str::trim).collect();
        let [r, g, b, a] = parts[..] else { return None };
        Some((r.parse().ok()?, g.parse().ok()?, b.parse().ok()?, a.parse().ok()?))
    }

    /// The panel's CSS repeats the built-in colors; a token changed in Rust but not there would
    /// paint the default look wrong.
    #[test]
    fn panel_css_matches_the_built_in_tokens() {
        let css = fs::read_to_string(assets_dir().join("windows/ui/src/lib/theme.css")).unwrap();
        let mut stripped = String::new();
        let mut rest = css.as_str();
        while let Some(i) = rest.find("/*") {
            stripped.push_str(&rest[..i]);
            rest = rest[i..].split_once("*/").map_or("", |(_, after)| after);
        }
        stripped.push_str(rest);

        let light = css_block(&stripped, &[":root"]);
        let mut dark = light.clone();
        dark.extend(css_block(&stripped, &["@media (prefers-color-scheme: dark)", ":root"]));
        let mut checked = 0;
        for token in Token::ALL {
            for (dark_mode, vars) in [(false, &light), (true, &dark)] {
                let Some(expected) = token.standard(dark_mode) else { continue };
                let appearance = if dark_mode { "dark" } else { "light" };
                let found = vars
                    .get(token.key())
                    .unwrap_or_else(|| panic!("theme.css has no --{} ({appearance})", token.key()));
                let (r, g, b, a) = css_color(found)
                    .unwrap_or_else(|| panic!("theme.css --{} ({appearance}) is not a color: {found}", token.key()));
                let (er, eg, eb, _) = css_color(&expected.hex()[..7]).unwrap();
                assert_eq!((r, g, b), (er, eg, eb), "--{} ({appearance}) is {found}", token.key());
                assert!((a - expected.a).abs() < 0.005, "--{} ({appearance}) alpha is {found}", token.key());
                checked += 1;
            }
        }
        assert!(checked > 40, "only {checked} colors checked");
    }

    #[test]
    fn built_in_themes_have_no_problems() {
        let dir = assets_dir().join("assets/Themes");
        let mut count = 0;
        for file in fs::read_dir(&dir).unwrap().flatten().map(|e| e.path()) {
            if file.extension().is_none_or(|e| e != "json") {
                continue;
            }
            count += 1;
            let (theme, issues) =
                ResolvedTheme::parse(&fs::read(&file).unwrap(), "", &font_installed, &|f| dir.join(f).is_file());
            assert!(issues.is_empty(), "{}: {issues:?}", file.display());
            assert!(!theme.name.is_empty(), "{} needs a name", file.display());
        }
        assert!(count > 0);
    }

    /// The guide is how agents learn the format: a token missing from it can't be themed in practice.
    #[test]
    fn guide_documents_every_token() {
        let guide = fs::read_to_string(assets_dir().join("docs/themes.md")).unwrap();
        for token in Token::ALL {
            let show = |dark| token.standard(dark).map_or_else(|| "system".to_string(), |c| c.hex());
            let row = format!("| `{}` | `{}` | `{}` |", token.key(), show(false), show(true));
            assert!(guide.contains(&row), "docs/themes.md needs the row: {row}");
        }
    }

    #[test]
    fn finds_installed_fonts() {
        if cfg!(target_os = "macos") {
            assert!(font_installed("Menlo"));
            assert!(font_installed("menlo"));
        }
        assert!(!font_installed("Definitely Not A Font 123"));
    }

    struct Tmp(PathBuf);

    impl Tmp {
        fn new() -> Tmp {
            static N: AtomicU32 = AtomicU32::new(0);
            let dir = std::env::temp_dir().join(format!(
                "burn-theme-{}-{}",
                std::process::id(),
                N.fetch_add(1, Ordering::Relaxed)
            ));
            let _ = fs::remove_dir_all(&dir);
            fs::create_dir_all(&dir).unwrap();
            Tmp(dir)
        }

        fn write(&self, rel: &str, text: &str) {
            let path = self.0.join(rel);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, text).unwrap();
        }
    }

    impl Drop for Tmp {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn dirs(tmp: &Tmp) -> ThemeDirs {
        ThemeDirs { user: tmp.0.join("user"), built_in: Some(tmp.0.join("built-in")) }
    }

    fn all_fonts(_: &str) -> bool {
        true
    }

    #[test]
    fn installed_family_is_spelled_like_the_font() {
        if cfg!(target_os = "macos") {
            assert_eq!(installed_family("menlo").as_deref(), Some("Menlo"));
        }
        assert_eq!(installed_family("Definitely Not A Font 123"), None);
    }

    #[test]
    fn reads_what_powershell_writes() {
        let utf16: Vec<u8> =
            [0xFF, 0xFE].into_iter().chain("{\"name\": \"Żar\"}".encode_utf16().flat_map(u16::to_le_bytes)).collect();
        let (theme, issues) = ResolvedTheme::parse(&utf16, "file", &|_| true, &|_| true);
        assert!(issues.is_empty(), "{issues:?}");
        assert_eq!(theme.name, "Żar");
        let (theme, issues) = ResolvedTheme::parse(b"\xEF\xBB\xBF{\"name\": \"Bom\"}", "file", &|_| true, &|_| true);
        assert!(issues.is_empty(), "{issues:?}");
        assert_eq!(theme.name, "Bom");

        let tmp = Tmp::new();
        let dirs = ThemeDirs { user: tmp.0.clone(), built_in: None };
        fs::write(tmp.0.join("midnight.json"), "{}").unwrap();
        // `echo midnight > active.txt` in Windows PowerShell: UTF-16 with a mark and a line end.
        let name: Vec<u8> =
            [0xFF, 0xFE].into_iter().chain("midnight\r\n".encode_utf16().flat_map(u16::to_le_bytes)).collect();
        fs::write(tmp.0.join("active.txt"), name).unwrap();
        let loaded = dirs.load(&|_| true);
        assert_eq!(loaded.selected.as_deref(), Some("midnight"));
        assert!(loaded.issues.is_empty(), "{:?}", loaded.issues);
    }

    #[test]
    fn a_drive_prefix_is_a_path_too() {
        let (theme, issues) = ResolvedTheme::parse(
            br#"{"backgrounds": {"accent": {"image": {"file": "D:secret.png"}}}}"#,
            "file",
            &|_| true,
            &|_| true,
        );
        assert_eq!(issues.len(), 1);
        assert!(theme.backgrounds.is_empty());

        let tmp = Tmp::new();
        let dirs = ThemeDirs { user: tmp.0.clone(), built_in: None };
        fs::write(tmp.0.join("active.txt"), "C:foo").unwrap();
        assert_eq!(dirs.load(&|_| true).issues, vec!["active.txt must hold a theme's file name, not a path."]);
    }

    #[test]
    fn check_takes_a_name_with_the_extension() {
        let tmp = Tmp::new();
        let dirs = ThemeDirs { user: tmp.0.clone(), built_in: None };
        fs::write(tmp.0.join("midnight.json"), r#"{"name": "Midnight"}"#).unwrap();
        assert_eq!(dirs.check(Some("midnight.json"), &|_| true), (0, "OK: \"Midnight\" has no problems.".to_string()));
        assert_eq!(dirs.check(Some("nope.json"), &|_| true).0, 2);
    }

    #[test]
    fn user_file_wins_over_a_built_in_of_the_same_id() {
        let tmp = Tmp::new();
        tmp.write("built-in/paper.json", r#"{"name": "Built-in paper"}"#);
        tmp.write("built-in/zeta.json", r#"{"name": "alpha"}"#);
        tmp.write("user/Paper.json", r#"{"name": "My paper"}"#);
        tmp.write("user/notes.txt", "x");
        tmp.write("user/beta.json", "{}");
        let d = dirs(&tmp);
        let loaded = d.load(&all_fonts);
        let seen: Vec<_> = loaded.available.iter().map(|e| (e.id.as_str(), e.title.as_str(), e.built_in)).collect();
        assert_eq!(seen, [("zeta", "alpha", true), ("beta", "beta", false), ("Paper", "My paper", false)]);
        assert_eq!(d.file_for("nothing"), d.user.join("nothing.json"));
        d.select(Some("zeta")).unwrap();
        assert_eq!(d.file_for("zeta"), d.built_in.clone().unwrap().join("zeta.json"));
    }

    #[test]
    fn selection_round_trip() {
        let tmp = Tmp::new();
        tmp.write("built-in/terminal.json", r##"{"name": "Terminal", "colors": {"accent": "#4DFF88"}}"##);
        let d = dirs(&tmp);
        assert_eq!(d.load(&all_fonts).selected, None);

        d.select(Some("terminal")).unwrap();
        let loaded = d.load(&all_fonts);
        assert_eq!(loaded.selected.as_deref(), Some("terminal"));
        assert_eq!(loaded.theme.name, "Terminal");
        assert_eq!(loaded.theme_dir, d.built_in);
        assert!(!d.user.join("active.txt.tmp").exists());

        // A trailing .json and another case still find the file, spelled the way it is on disk.
        d.select(Some("TerMinal.json\n")).unwrap();
        let loaded = d.load(&all_fonts);
        assert_eq!(loaded.selected.as_deref(), Some("terminal"));
        assert!(loaded.issues.is_empty());

        d.select(None).unwrap();
        assert_eq!(d.load(&all_fonts).selected, None);
    }

    #[test]
    fn path_like_and_missing_names_are_reported() {
        let tmp = Tmp::new();
        let d = dirs(&tmp);
        for name in ["../x", "a/b", "a\\b", ".hidden"] {
            d.select(Some(name)).unwrap();
            let loaded = d.load(&all_fonts);
            assert_eq!(loaded.issues, ["active.txt must hold a theme's file name, not a path."], "{name}");
            assert_eq!(loaded.theme, ResolvedTheme::standard());
        }
        d.select(Some("ghost")).unwrap();
        let loaded = d.load(&all_fonts);
        assert_eq!(loaded.issues, ["Theme \"ghost\" isn't in the themes folder."]);
        assert_eq!(loaded.selected.as_deref(), Some("ghost"));
    }

    #[test]
    fn guide_is_written_once() {
        let tmp = Tmp::new();
        let d = dirs(&tmp);
        d.write_guide("# Guide\n");
        let file = d.user.join("README.md");
        let text = fs::read_to_string(&file).unwrap();
        assert!(text.starts_with("<!-- Burn rewrites this file on every launch."));
        assert!(text.ends_with("\n\n# Guide\n"));
        let first = fs::metadata(&file).unwrap().modified().unwrap();
        d.write_guide("# Guide\n");
        assert_eq!(fs::metadata(&file).unwrap().modified().unwrap(), first);
        d.write_guide("# Guide 2\n");
        assert!(fs::read_to_string(&file).unwrap().ends_with("# Guide 2\n"));
        assert!(!d.user.join("README.md.tmp").exists());
    }

    #[test]
    fn check_reports_like_the_mac_app() {
        let tmp = Tmp::new();
        tmp.write("user/ok.json", r#"{"name": "Fine"}"#);
        tmp.write("user/bad.json", r##"{"name": "Bad", "x": 1, "shape": {"gap": 99}}"##);
        let d = dirs(&tmp);
        assert_eq!(d.check(None, &all_fonts), (2, "Usage: burn --check-theme <theme name or path to .json>".into()));
        assert_eq!(d.check(Some("ok"), &all_fonts), (0, "OK: \"Fine\" has no problems.".into()));
        assert_eq!(
            d.check(Some("bad"), &all_fonts),
            (1, "\"Bad\" has 2 problems:\n- Unknown key \"x\".\n- shape.gap: 99 is outside 2–12, clamped.".into())
        );
        let by_path = tmp.0.join("user/ok.json");
        assert_eq!(d.check(by_path.to_str(), &all_fonts).0, 0);
        let (code, text) = d.check(Some("nope"), &all_fonts);
        assert_eq!(code, 2);
        assert!(text.starts_with("Can't read "));
    }

    #[test]
    fn prompts_name_the_guide() {
        let tmp = Tmp::new();
        let d = dirs(&tmp);
        let guide = d.user.join("README.md").display().to_string();
        assert!(d.agent_prompt().contains(&format!("read \"{guide}\"")));
        assert!(d.agent_prompt().starts_with("Make me a theme for Burn, my taskbar app."));
        assert!(d.ideas_prompt().contains("Burn → Settings → Theme."));
    }

    #[test]
    fn state_has_the_shape_the_panel_reads() {
        let tmp = Tmp::new();
        tmp.write(
            "user/vivid.json",
            r##"{"name": "Vivid", "colors": {"accent": "#7C5CFF"},
                "shape": {"radius": 10},
                "backgrounds": {"accent": {
                  "gradient": {"colors": ["#7C5CFF", "coral"], "angle": 135},
                  "image": {"file": "paper.png", "opacity": 0.4},
                  "pattern": {"type": "dots", "opacity": 0.25, "fade": "top"}}}}"##,
        );
        tmp.write("user/paper.png", "png");
        tmp.write("user/other.json", "{}");
        let d = dirs(&tmp);
        d.select(Some("vivid")).unwrap();
        let loaded = d.load(&all_fonts);
        let state = loaded.state(&d);
        let version = fs::metadata(d.user.join("paper.png")).unwrap().modified().unwrap();
        let version = version.duration_since(UNIX_EPOCH).unwrap().as_millis() as u64;

        let value = serde_json::to_value(&state).unwrap();
        let expected = json!({
            "selected": "vivid",
            "title": "Vivid",
            "available": [
                {"id": "other", "title": "other", "builtIn": false,
                 "swatch": {"light": ["#D97757", "#DFF26B", "#C9C5FF"], "dark": ["#D97757", "#DFF26B", "#C9C5FF"]}},
                {"id": "vivid", "title": "Vivid", "builtIn": false,
                 "swatch": {
                    "light": ["#D97757", "#7C5CFF", "#FFFFFF"],
                    "dark": ["#D97757", "#7C5CFF", "#FFFFFF"]}},
            ],
            "defaultSwatch": {"light": ["#D97757", "#DFF26B", "#C9C5FF"], "dark": ["#D97757", "#DFF26B", "#C9C5FF"]},
            "issues": [],
            "diagnostics": [],
            "folder": d.user.to_string_lossy(),
            "agentPrompt": d.agent_prompt(),
            "ideasPrompt": d.ideas_prompt(),
            "look": {
                "light": {"accent": "#7C5CFF", "accent-ink": "#FFFFFF"},
                "dark": {"accent": "#7C5CFF", "accent-ink": "#FFFFFF"},
                "radius": 10.0, "gap": 6.0, "pill": 999.0,
                "textFont": null, "displayFont": null,
                "backgrounds": {"accent": {
                    "gradient": {"colors": ["#7C5CFF", "var(--coral)"], "angle": 135.0},
                    "image": {"path": d.user.join("paper.png").to_string_lossy(), "opacity": 0.4, "version": version},
                    "pattern": {"type": "dots", "color": "var(--accent-ink)", "opacity": 0.25,
                                "spacing": 8.0, "size": 1.5, "fade": "top"}
                }},
                "typography": {
                    "scale": 1.0, "displayScale": 1.0,
                    "weight": "medium", "displayWeight": "heavy",
                    "tabularNumbers": true
                },
                "spacing": { "density": "comfortable", "padding": 12.0, "itemGap": 8.0 },
                "borders": { "width": 0.5, "style": "solid", "color": "var(--hairline)", "opacity": 1.0 },
                "effects": {
                    "shadow": "medium", "shadowRadius": 20.0, "shadowY": 4.0, "shadowOpacity": 1.0,
                    "material": "solid", "blur": 0.0, "opacity": 1.0
                },
                "motion": {
                    "preset": "standard", "durationScale": 1.0,
                    "animatedPatterns": true, "respectReduceMotion": true
                },
                "meters": {
                    "style": "bar", "chartStyle": "bar", "thickness": 6.0,
                    "radius": 999.0, "trackOpacity": 0.16, "showLabels": true
                }
            }
        });
        assert_eq!(value, expected);

        // No selection: built-in look, nothing set, and a missing picture is left out.
        d.select(None).unwrap();
        let state = d.load(&all_fonts).state(&d);
        assert_eq!(state.title, "Default");
        assert_eq!(state.selected, None);
        assert!(state.look.light.is_empty() && state.look.backgrounds.is_empty());
        fs::remove_file(d.user.join("paper.png")).unwrap();
        d.select(Some("vivid")).unwrap();
        let state = d.load(&|_| true).state(&d);
        assert_eq!(state.issues, ["backgrounds.accent.image.file: \"paper.png\" isn't in the themes folder."]);
    }

    #[test]
    fn shared_fixtures_match_manifest() {
        let fixture_dir = assets_dir().join("Tests/Fixtures/Themes");
        let manifest: Value = serde_json::from_slice(&fs::read(fixture_dir.join("manifest.json")).unwrap()).unwrap();
        let installed_fonts: BTreeSet<String> =
            manifest["installedFonts"].as_array().unwrap().iter().map(|v| v.as_str().unwrap().to_string()).collect();
        let existing_images: BTreeSet<String> =
            manifest["existingImages"].as_array().unwrap().iter().map(|v| v.as_str().unwrap().to_string()).collect();
        let cases = manifest["cases"].as_array().unwrap();
        assert!(!cases.is_empty());

        let format_scope = |scope: &ThemeScope| -> String {
            match scope {
                ThemeScope::Global => "global".into(),
                ThemeScope::Screen(id) => format!("screen:{id}"),
                ThemeScope::WidgetType(id) => format!("widget-type:{id}"),
                ThemeScope::WidgetInstance(id) => format!("widget-instance:{id}"),
            }
        };
        let format_origin = |origin: &ValueOrigin| -> String {
            match origin {
                ValueOrigin::BuiltIn => "built-in".into(),
                ValueOrigin::Scope(scope) => format_scope(scope),
            }
        };
        let lookup_origin = |origins: &ValueOrigins, key: &str| -> Option<String> {
            match key {
                "shape.radius" => Some(format_origin(&origins.radius)),
                "shape.gap" => Some(format_origin(&origins.gap)),
                "shape.pill" => Some(format_origin(&origins.pill)),
                "fonts.text" => Some(format_origin(&origins.text_font)),
                "fonts.display" => Some(format_origin(&origins.display_font)),
                "typography.scale" => Some(format_origin(&origins.typography.scale)),
                "typography.display-scale" => Some(format_origin(&origins.typography.display_scale)),
                "typography.weight" => Some(format_origin(&origins.typography.weight)),
                "typography.display-weight" => Some(format_origin(&origins.typography.display_weight)),
                "typography.tabular-numbers" => Some(format_origin(&origins.typography.tabular_numbers)),
                "spacing.density" => Some(format_origin(&origins.spacing.density)),
                "spacing.padding" => Some(format_origin(&origins.spacing.padding)),
                "spacing.item-gap" => Some(format_origin(&origins.spacing.item_gap)),
                "borders.width" => Some(format_origin(&origins.borders.width)),
                "borders.style" => Some(format_origin(&origins.borders.style)),
                "borders.color" => Some(format_origin(&origins.borders.color)),
                "borders.opacity" => Some(format_origin(&origins.borders.opacity)),
                "effects.shadow" => Some(format_origin(&origins.effects.shadow)),
                "effects.material" => Some(format_origin(&origins.effects.material)),
                "motion.preset" => Some(format_origin(&origins.motion.preset)),
                "meters.style" => Some(format_origin(&origins.meters.style)),
                "meters.chart-style" => Some(format_origin(&origins.meters.chart_style)),
                "meters.thickness" => Some(format_origin(&origins.meters.thickness)),
                "meters.fill" => Some(format_origin(&origins.meters.fill)),
                _ => {
                    let parts: Vec<&str> = key.split('.').collect();
                    match parts.as_slice() {
                        ["light", name] => Some(format_origin(&origins.color(Token::from_key(name)?, false))),
                        ["dark", name] => Some(format_origin(&origins.color(Token::from_key(name)?, true))),
                        ["backgrounds", name, layer] => {
                            let slot = Token::from_key(name)?;
                            let bg = origins.backgrounds.get(&slot).cloned().unwrap_or_default();
                            match *layer {
                                "gradient" => Some(format_origin(&bg.gradient)),
                                "image" => Some(format_origin(&bg.image)),
                                "pattern" => Some(format_origin(&bg.pattern)),
                                _ => None,
                            }
                        }
                        _ => None,
                    }
                }
            }
        };

        for case in cases {
            let file = case["file"].as_str().unwrap();
            let data = fs::read(fixture_dir.join(file)).unwrap();
            let result = ResolvedTheme::parse_detailed(&data, "fallback", &|f| installed_fonts.contains(f), &|img| {
                existing_images.contains(img)
            });
            assert_eq!(result.theme.name, case["name"].as_str().unwrap(), "{file} name");

            let expected_diags = case["diagnostics"].as_array().unwrap();
            assert_eq!(result.diagnostics.len(), expected_diags.len(), "{file} diagnostics: {:?}", result.issues());
            for (index, (actual, expected)) in result.diagnostics.iter().zip(expected_diags).enumerate() {
                assert_eq!(
                    actual.severity.key(),
                    expected["severity"].as_str().unwrap(),
                    "{file} diag[{index}] severity"
                );
                assert_eq!(actual.code.key(), expected["code"].as_str().unwrap(), "{file} diag[{index}] code");
                assert_eq!(actual.path, expected["path"].as_str().unwrap(), "{file} diag[{index}] path");
                assert_eq!(
                    format_scope(&actual.scope),
                    expected["scope"].as_str().unwrap(),
                    "{file} diag[{index}] scope"
                );
                assert_eq!(actual.message, expected["message"].as_str().unwrap(), "{file} diag[{index}] message");
            }

            for (q_index, query) in case["queries"].as_array().unwrap().iter().enumerate() {
                let ctx_obj = query["context"].as_object().unwrap();
                let mut context = ScopeContext::global();
                if let Some(s) = ctx_obj.get("screen").and_then(Value::as_str) {
                    context = context.with_screen(s);
                }
                if let Some(t) = ctx_obj.get("widgetType").and_then(Value::as_str) {
                    context = context.with_widget_type(t);
                }
                if let Some(i) = ctx_obj.get("widgetInstance").and_then(Value::as_str) {
                    context = context.with_widget_instance(i);
                }
                let resolution = result.theme.resolve_with_origins(&context);
                let resolved = &resolution.theme;
                let label = format!("{file} query[{q_index}]");
                assert!(resolved.overrides.is_empty(), "{label} flattened overrides must be empty");

                let expect = query["expect"].as_object().unwrap();

                if let Some(colors) = expect.get("lightColors").and_then(Value::as_object) {
                    for (token_key, hex) in colors {
                        let token = Token::from_key(token_key).unwrap();
                        assert_eq!(
                            resolved.color(token, false).map(|c| c.hex()).as_deref(),
                            hex.as_str(),
                            "{label} light.{token_key}"
                        );
                    }
                }
                if let Some(colors) = expect.get("darkColors").and_then(Value::as_object) {
                    for (token_key, hex) in colors {
                        let token = Token::from_key(token_key).unwrap();
                        assert_eq!(
                            resolved.color(token, true).map(|c| c.hex()).as_deref(),
                            hex.as_str(),
                            "{label} dark.{token_key}"
                        );
                    }
                }
                if let Some(shape) = expect.get("shape").and_then(Value::as_object) {
                    assert_eq!(resolved.radius, shape["radius"].as_f64().unwrap(), "{label} radius");
                    assert_eq!(resolved.gap, shape["gap"].as_f64().unwrap(), "{label} gap");
                    assert_eq!(resolved.pill, shape["pill"].as_f64().unwrap(), "{label} pill");
                }
                if let Some(fonts) = expect.get("fonts").and_then(Value::as_object) {
                    assert_eq!(resolved.text_font.as_deref(), fonts["text"].as_str(), "{label} fonts.text");
                    assert_eq!(resolved.display_font.as_deref(), fonts["display"].as_str(), "{label} fonts.display");
                }
                if let Some(bgs) = expect.get("backgrounds").and_then(Value::as_object) {
                    for (slot_key, raw_bg) in bgs {
                        let slot = Token::from_key(slot_key).unwrap();
                        if raw_bg.is_null() {
                            assert!(!resolved.backgrounds.contains_key(&slot), "{label} backgrounds.{slot_key} none");
                        } else {
                            let bg = &resolved.backgrounds[&slot];
                            let bg_expect = raw_bg.as_object().unwrap();
                            assert_eq!(
                                bg.gradient.is_some(),
                                bg_expect["hasGradient"].as_bool().unwrap(),
                                "{label} {slot_key}.gradient"
                            );
                            assert_eq!(
                                bg.image.is_some(),
                                bg_expect["hasImage"].as_bool().unwrap(),
                                "{label} {slot_key}.image"
                            );
                            assert_eq!(
                                bg.pattern.as_ref().map(|p| p.kind.key()),
                                bg_expect["patternType"].as_str(),
                                "{label} {slot_key}.pattern"
                            );
                        }
                    }
                }
                if let Some(typo) = expect.get("typography").and_then(Value::as_object) {
                    assert_eq!(resolved.typography.scale, typo["scale"].as_f64().unwrap(), "{label} typography.scale");
                    assert_eq!(
                        resolved.typography.display_scale,
                        typo["displayScale"].as_f64().unwrap(),
                        "{label} typography.displayScale"
                    );
                    assert_eq!(
                        resolved.typography.weight.key(),
                        typo["weight"].as_str().unwrap(),
                        "{label} typography.weight"
                    );
                    assert_eq!(
                        resolved.typography.display_weight.key(),
                        typo["displayWeight"].as_str().unwrap(),
                        "{label} typography.displayWeight"
                    );
                    assert_eq!(
                        resolved.typography.tabular_numbers,
                        typo["tabularNumbers"].as_bool().unwrap(),
                        "{label} typography.tabularNumbers"
                    );
                }
                if let Some(spacing) = expect.get("spacing").and_then(Value::as_object) {
                    assert_eq!(
                        resolved.spacing.density.key(),
                        spacing["density"].as_str().unwrap(),
                        "{label} spacing.density"
                    );
                    assert_eq!(
                        resolved.spacing.padding,
                        spacing["padding"].as_f64().unwrap(),
                        "{label} spacing.padding"
                    );
                    assert_eq!(
                        resolved.spacing.item_gap,
                        spacing["itemGap"].as_f64().unwrap(),
                        "{label} spacing.itemGap"
                    );
                }
                if let Some(borders) = expect.get("borders").and_then(Value::as_object) {
                    assert_eq!(resolved.borders.width, borders["width"].as_f64().unwrap(), "{label} borders.width");
                    assert_eq!(
                        resolved.borders.style.key(),
                        borders["style"].as_str().unwrap(),
                        "{label} borders.style"
                    );
                    assert_eq!(
                        resolved.borders.opacity,
                        borders["opacity"].as_f64().unwrap(),
                        "{label} borders.opacity"
                    );
                }
                if let Some(effects) = expect.get("effects").and_then(Value::as_object) {
                    assert_eq!(
                        resolved.effects.shadow.key(),
                        effects["shadow"].as_str().unwrap(),
                        "{label} effects.shadow"
                    );
                    assert_eq!(
                        resolved.effects.shadow_radius,
                        effects["shadowRadius"].as_f64().unwrap(),
                        "{label} effects.shadowRadius"
                    );
                    assert_eq!(
                        resolved.effects.shadow_y,
                        effects["shadowY"].as_f64().unwrap(),
                        "{label} effects.shadowY"
                    );
                    assert_eq!(
                        resolved.effects.shadow_opacity,
                        effects["shadowOpacity"].as_f64().unwrap(),
                        "{label} effects.shadowOpacity"
                    );
                    assert_eq!(
                        resolved.effects.material.key(),
                        effects["material"].as_str().unwrap(),
                        "{label} effects.material"
                    );
                    assert_eq!(resolved.effects.blur, effects["blur"].as_f64().unwrap(), "{label} effects.blur");
                    assert_eq!(
                        resolved.effects.opacity,
                        effects["opacity"].as_f64().unwrap(),
                        "{label} effects.opacity"
                    );
                }
                if let Some(motion) = expect.get("motion").and_then(Value::as_object) {
                    assert_eq!(
                        resolved.motion.preset.key(),
                        motion["preset"].as_str().unwrap(),
                        "{label} motion.preset"
                    );
                    assert_eq!(
                        resolved.motion.duration_scale,
                        motion["durationScale"].as_f64().unwrap(),
                        "{label} motion.durationScale"
                    );
                    assert_eq!(
                        resolved.motion.animated_patterns,
                        motion["animatedPatterns"].as_bool().unwrap(),
                        "{label} motion.animatedPatterns"
                    );
                    assert_eq!(
                        resolved.motion.respect_reduce_motion,
                        motion["respectReduceMotion"].as_bool().unwrap(),
                        "{label} motion.respectReduceMotion"
                    );
                }
                if let Some(meters) = expect.get("meters").and_then(Value::as_object) {
                    assert_eq!(resolved.meters.style.key(), meters["style"].as_str().unwrap(), "{label} meters.style");
                    assert_eq!(
                        resolved.meters.chart_style.key(),
                        meters["chartStyle"].as_str().unwrap(),
                        "{label} meters.chartStyle"
                    );
                    assert_eq!(
                        resolved.meters.thickness,
                        meters["thickness"].as_f64().unwrap(),
                        "{label} meters.thickness"
                    );
                    assert_eq!(resolved.meters.radius, meters["radius"].as_f64().unwrap(), "{label} meters.radius");
                    assert_eq!(
                        resolved.meters.track_opacity,
                        meters["trackOpacity"].as_f64().unwrap(),
                        "{label} meters.trackOpacity"
                    );
                    assert_eq!(
                        resolved.meters.show_labels,
                        meters["showLabels"].as_bool().unwrap(),
                        "{label} meters.showLabels"
                    );
                }
                if let Some(origin_checks) = expect.get("origins").and_then(Value::as_object) {
                    for (origin_key, expected_origin) in origin_checks {
                        let actual = lookup_origin(&resolution.origins, origin_key)
                            .unwrap_or_else(|| panic!("{label} unknown origin key {origin_key}"));
                        assert_eq!(actual, expected_origin.as_str().unwrap(), "{label} origin {origin_key}");
                    }
                }
            }
        }
    }

    #[test]
    fn programmatic_overrides_resets_and_validation() {
        assert!(ScreenId::from("dashboard.main").is_valid());
        assert!(WidgetTypeId::from("provider-card").is_valid());
        assert!(WidgetInstanceId::from("550e8400-e29b-41d4-a716-446655440000").is_valid());
        assert!(!ScreenId::from("").is_valid());
        assert!(!ScreenId::from("  leading").is_valid());
        assert!(!WidgetInstanceId::from("line\nbreak").is_valid());

        let base = ResolvedTheme { radius: 18.0, ..ResolvedTheme::standard() };
        let screen_patch = ThemeOverride {
            radius: Some(10.0),
            spacing: SpacingOverride { padding: Some(8.0), ..SpacingOverride::default() },
            ..ThemeOverride::default()
        };
        let screen_scope = ThemeScope::Screen(ScreenId::from("dash"));
        let widget_scope = ThemeScope::WidgetInstance(WidgetInstanceId::from("w-1"));

        let with_screen = base.with_override(screen_scope.clone(), Some(screen_patch.clone()));
        assert_eq!(with_screen.override_for(&screen_scope), Some(&screen_patch));
        let screen_ctx = ScopeContext::global().with_screen("dash");
        assert_eq!(with_screen.resolve(&screen_ctx).radius, 10.0);
        assert_eq!(with_screen.resolve(&screen_ctx).spacing.padding, 8.0);

        // Resetting a single field restores built-in default while keeping parent scope's other overrides.
        let with_reset = with_screen.with_resets(widget_scope.clone(), [ResetTarget::ShapeRadius]);
        let widget_ctx = screen_ctx.with_widget_instance("w-1");
        let resolved_widget = with_reset.resolve(&widget_ctx);
        assert_eq!(resolved_widget.radius, 14.0);
        assert_eq!(resolved_widget.spacing.padding, 8.0);

        // Clearing the widget override restores inheritance from the screen scope.
        let cleared = with_reset.with_override(widget_scope.clone(), None);
        assert_eq!(cleared.override_for(&widget_scope), None);
        assert_eq!(cleared.resolve(&widget_ctx).radius, 10.0);

        // Validation catches programmatic out-of-range values and invalid scope identifiers.
        let mut invalid = ResolvedTheme::standard();
        invalid.radius = 50.0;
        invalid.effects.opacity = 0.05;
        let bad_override = ThemeOverride {
            borders: BorderOverride { width: Some(9.0), ..BorderOverride::default() },
            ..ThemeOverride::default()
        };
        let invalid = invalid.with_override(ThemeScope::Screen(ScreenId::from(" bad ")), Some(bad_override));
        let codes: Vec<DiagnosticCode> = invalid.validate().into_iter().map(|d| d.code).collect();
        assert_eq!(
            codes,
            [
                DiagnosticCode::OutOfRange,
                DiagnosticCode::OutOfRange,
                DiagnosticCode::InvalidScopeId,
                DiagnosticCode::OutOfRange,
            ]
        );
    }

    #[test]
    fn reset_targets_round_trip() {
        let samples = [
            "all",
            "colors",
            "light",
            "dark",
            "colors.accent",
            "light.base",
            "dark.neutral-hover",
            "shape",
            "shape.radius",
            "shape.gap",
            "shape.pill",
            "fonts",
            "fonts.text",
            "fonts.display",
            "backgrounds",
            "backgrounds.coral",
            "backgrounds.coral.gradient",
            "backgrounds.coral.image",
            "backgrounds.coral.pattern",
            "typography",
            "typography.scale",
            "typography.display-scale",
            "typography.weight",
            "typography.display-weight",
            "typography.tabular-numbers",
            "spacing",
            "spacing.density",
            "spacing.padding",
            "spacing.item-gap",
            "borders",
            "borders.width",
            "borders.style",
            "borders.color",
            "borders.opacity",
            "effects",
            "effects.shadow",
            "effects.shadow-radius",
            "effects.shadow-y",
            "effects.shadow-opacity",
            "effects.material",
            "effects.blur",
            "effects.opacity",
            "motion",
            "motion.preset",
            "motion.duration-scale",
            "motion.animated-patterns",
            "motion.respect-reduce-motion",
            "meters",
            "meters.style",
            "meters.chart-style",
            "meters.thickness",
            "meters.radius",
            "meters.track-opacity",
            "meters.show-labels",
            "meters.fill",
            "meters.track",
        ];
        for raw in samples {
            let parsed = ResetTarget::parse(raw);
            assert_eq!(parsed.map(ResetTarget::key).as_deref(), Some(raw), "{raw}");
        }
        assert_eq!(ResetTarget::parse("backgrounds.text"), None);
        assert_eq!(ResetTarget::parse("colors.nope"), None);
        assert_eq!(ResetTarget::parse("shape.nope"), None);
    }

    #[test]
    fn save_new_and_duplicate_never_overwrite_existing_files() {
        let tmp = Tmp::new();
        tmp.write("user/midnight.json", r##"{"name": "Original Midnight", "colors": {"accent": "#112233"}}"##);
        tmp.write("built-in/aurora.json", r##"{"name": "Aurora", "colors": {"coral": "#FF5500"}}"##);
        let d = dirs(&tmp);

        let first = d.save_new("Midnight", &json!({"name": "New Midnight", "colors": {"accent": "#445566"}})).unwrap();
        assert_eq!(first.id, "midnight-2");
        assert_eq!(first.title, "New Midnight");
        // Original user file is completely untouched.
        let orig = d.read_raw_json(Some("midnight")).unwrap();
        assert_eq!(orig["name"], "Original Midnight");
        assert_eq!(orig["colors"]["accent"], "#112233");

        let second = d.save_new("MIDNIGHT", &json!({"name": "Third"})).unwrap();
        assert_eq!(second.id, "midnight-3");

        let dup_built_in = d.duplicate(Some("aurora"), None).unwrap();
        assert_eq!(dup_built_in.id, "aurora-copy");
        assert_eq!(dup_built_in.title, "Aurora Copy");
        let dup_raw = d.read_raw_json(Some(&dup_built_in.id)).unwrap();
        assert_eq!(dup_raw["colors"]["coral"], "#FF5500");

        let dup_again = d.duplicate(Some("aurora"), None).unwrap();
        assert_eq!(dup_again.id, "aurora-copy-2");

        // Path traversal rejected cleanly.
        assert!(d.read_raw_json(Some("../secret")).is_err());
        assert_eq!(d.read_raw_json(None).unwrap(), json!({}));
    }

    #[test]
    fn save_image_validates_format_and_never_overwrites() {
        let tmp = Tmp::new();
        let d = dirs(&tmp);
        assert!(d.save_image("bad.png", b"not an image").is_err());
        assert!(d.save_image("empty.png", b"").is_err());

        let png = b"\x89PNG\r\n\x1a\nfake-png-body";
        let first = d.save_image("My Wallpaper.PNG", png).unwrap();
        assert_eq!(first.file, "my-wallpaper.png");
        let second = d.save_image("my-wallpaper.png", png).unwrap();
        assert_eq!(second.file, "my-wallpaper-2.png");
        assert_eq!(d.list_images(), vec!["my-wallpaper-2.png", "my-wallpaper.png"]);

        let decoded = decode_base64("SGVsbG8=").unwrap();
        assert_eq!(decoded, b"Hello");
        assert!(decode_base64("!!!").is_err());
    }

    #[test]
    fn preview_json_serializes_extended_styling_and_scoped_overrides() {
        let tmp = Tmp::new();
        let d = dirs(&tmp);
        let doc = json!({
            "name": "Studio Preview",
            "typography": { "scale": 1.15, "display-scale": 1.2, "weight": "semibold", "display-weight": "bold", "tabular-numbers": false },
            "spacing": { "density": "compact", "padding": 10, "item-gap": 6 },
            "borders": { "width": 2, "style": "dashed", "color": "accent", "opacity": 0.8 },
            "effects": { "shadow": "strong", "shadow-radius": 28, "shadow-y": 8, "shadow-opacity": 0.9, "material": "glass", "blur": 16, "opacity": 0.85 },
            "motion": { "preset": "snappy", "duration-scale": 0.5, "animated-patterns": false, "respect-reduce-motion": true },
            "meters": { "style": "segmented", "chart-style": "area", "thickness": 8, "radius": 4, "track-opacity": 0.25, "show-labels": false, "fill": "accent", "track": "secondary" },
            "overrides": {
                "screens": { "usage": { "shape": { "gap": 10 } } },
                "widget-types": { "provider-card": { "meters": { "style": "ring" } } },
                "widget-instances": { "claude": { "reset": ["borders"], "shape": { "radius": 4 } } }
            }
        });
        let preview = d.preview_json(&doc, None, &all_fonts);
        assert!(preview.issues.is_empty(), "{:?}", preview.issues);
        assert!(preview.diagnostics.is_empty());
        assert_eq!(preview.look.typography.scale, 1.15);
        assert_eq!(preview.look.typography.weight, "semibold");
        assert!(!preview.look.typography.tabular_numbers);
        assert_eq!(preview.look.spacing.density, "compact");
        assert_eq!(preview.look.borders.style, "dashed");
        assert_eq!(preview.look.borders.color, "var(--accent)");
        assert_eq!(preview.look.effects.material, "glass");
        assert_eq!(preview.look.motion.preset, "snappy");
        assert!(!preview.look.motion.animated_patterns);
        assert_eq!(preview.look.meters.style, "segmented");
        assert_eq!(preview.look.meters.chart_style, "area");
        assert_eq!(preview.look.meters.fill.as_deref(), Some("var(--accent)"));
        assert_eq!(preview.look.overrides.screens.get("usage").and_then(|o| o.gap), Some(10.0));
        assert_eq!(
            preview
                .look
                .overrides
                .widget_types
                .get("provider-card")
                .and_then(|o| o.meters.as_ref())
                .and_then(|m| m.style.as_deref()),
            Some("ring")
        );
        assert_eq!(
            preview.look.overrides.widget_instances.get("claude").map(|o| o.resets.clone()),
            Some(vec!["borders".to_string()])
        );
    }
}
