//! Direct2D/DirectWrite drawing: the taskbar widget into a premultiplied 32-bit DIB (for
//! `UpdateLayeredWindow`), the placeholder panel into any render target.

use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::c_void;
use std::rc::Rc;

use windows::Win32::Foundation::RECT;
use windows::Win32::Graphics::Direct2D::Common::{
    D2D_RECT_F, D2D_SIZE_F, D2D_SIZE_U, D2D1_ALPHA_MODE_PREMULTIPLIED, D2D1_COLOR_F, D2D1_FIGURE_BEGIN_HOLLOW,
    D2D1_FIGURE_END_OPEN, D2D1_PIXEL_FORMAT,
};
use windows::Win32::Graphics::Direct2D::{
    D2D1_ARC_SEGMENT, D2D1_ARC_SIZE_LARGE, D2D1_ARC_SIZE_SMALL, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
    D2D1_BITMAP_PROPERTIES, D2D1_CAP_STYLE_ROUND, D2D1_DASH_STYLE_SOLID, D2D1_DRAW_TEXT_OPTIONS_NONE, D2D1_ELLIPSE,
    D2D1_FACTORY_OPTIONS, D2D1_FACTORY_TYPE_SINGLE_THREADED, D2D1_FEATURE_LEVEL_DEFAULT, D2D1_LINE_JOIN_ROUND,
    D2D1_RENDER_TARGET_PROPERTIES, D2D1_RENDER_TARGET_TYPE_DEFAULT, D2D1_RENDER_TARGET_USAGE_NONE, D2D1_ROUNDED_RECT,
    D2D1_STROKE_STYLE_PROPERTIES, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE,
    D2D1CreateFactory, ID2D1Factory, ID2D1RenderTarget, ID2D1StrokeStyle,
};
use windows::Win32::Graphics::DirectWrite::{
    DWRITE_FACTORY_TYPE_SHARED, DWRITE_FONT_FEATURE, DWRITE_FONT_FEATURE_TAG_TABULAR_FIGURES,
    DWRITE_FONT_STRETCH_NORMAL, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_WEIGHT, DWRITE_FONT_WEIGHT_MEDIUM,
    DWRITE_FONT_WEIGHT_NORMAL, DWRITE_TEXT_METRICS, DWRITE_TEXT_RANGE, DWriteCreateFactory, IDWriteFactory,
    IDWriteTextFormat, IDWriteTextLayout,
};
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
use windows::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, CreateCompatibleDC, CreateDIBSection, DIB_RGB_COLORS, DeleteDC, DeleteObject,
    HBITMAP, HDC, HGDIOBJ, SelectObject,
};
use windows::core::{BOOL, PCWSTR, Result, w};
use windows_numerics::Vector2;

use crate::model::{Entry, Gauge, Level, LevelColors, Provider, Tone};

// ---- Colours ---------------------------------------------------------------------------

#[derive(Clone, Copy)]
pub struct Rgba(pub f32, pub f32, pub f32, pub f32);

impl Rgba {
    fn with_alpha(self, a: f32) -> Rgba {
        Rgba(self.0, self.1, self.2, self.3 * a)
    }
    const fn hex(v: u32) -> Rgba {
        Rgba(((v >> 16) & 0xff) as f32 / 255.0, ((v >> 8) & 0xff) as f32 / 255.0, (v & 0xff) as f32 / 255.0, 1.0)
    }
    fn d2d(self) -> D2D1_COLOR_F {
        D2D1_COLOR_F { r: self.0, g: self.1, b: self.2, a: self.3 }
    }
    fn svg(self) -> String {
        let c = |v: f32| (v * 255.0).round() as u8;
        format!("#{:02x}{:02x}{:02x}", c(self.0), c(self.1), c(self.2))
    }
}

pub struct Palette {
    pub text: Rgba,
    pub warn: Rgba,
    pub full: Rgba,
    pub hover: Rgba,
    /// The theme's `accent` … `sky`, by `Tone::index`.
    pub tones: [Option<Rgba>; 5],
}

impl Palette {
    /// The built-in palette, with the theme's warn and full colors laid over it.
    pub fn new(light: bool, colors: LevelColors) -> Palette {
        let mut palette = Palette::built_in(light);
        if let Some(warn) = colors.warn {
            palette.warn = Rgba::hex(warn);
        }
        if let Some(full) = colors.full {
            palette.full = Rgba::hex(full);
        }
        palette.tones = colors.tones.map(|c| c.map(Rgba::hex));
        palette
    }

    fn built_in(light: bool) -> Palette {
        if light {
            Palette {
                text: Rgba::hex(0x1a1a1a),
                warn: Rgba::hex(0xb65400),
                full: Rgba::hex(0xc42b1c),
                hover: Rgba(0.0, 0.0, 0.0, 0.05),
                tones: [None; 5],
            }
        } else {
            Palette {
                text: Rgba::hex(0xffffff),
                warn: Rgba::hex(0xff9f0a),
                full: Rgba::hex(0xff5a4f),
                hover: Rgba(1.0, 1.0, 1.0, 0.07),
                tones: [None; 5],
            }
        }
    }

    /// An entry's color: the alert colors win, then the tone the user picked, then the text color.
    fn entry(&self, level: Level, tone: Tone) -> Rgba {
        match level {
            Level::Normal => tone.index().and_then(|i| self.tones[i]).unwrap_or(self.text),
            Level::Warn => self.warn,
            Level::Full => self.full,
        }
    }
}

// ---- Logos -----------------------------------------------------------------------------

fn logo_svg(provider: Provider) -> &'static str {
    match provider {
        Provider::Claude => include_str!("../../assets/claude.svg"),
        Provider::Codex => include_str!("../../assets/openai.svg"),
        Provider::Cursor => include_str!("../../assets/cursor.svg"),
        Provider::Antigravity => include_str!("../../assets/antigravity.svg"),
    }
}

type LogoKey = (Provider, [u8; 4], u32);

thread_local! {
    /// Rasterized logos, so a redraw (every hover change) doesn't re-parse the SVGs.
    static LOGOS: RefCell<HashMap<LogoKey, Option<Rc<Vec<u8>>>>> = RefCell::new(HashMap::new());
}

fn cached_logo(provider: Provider, color: Rgba, px: u32) -> Option<Rc<Vec<u8>>> {
    let c = |v: f32| (v * 255.0).round() as u8;
    let key = (provider, [c(color.0), c(color.1), c(color.2), c(color.3)], px);
    LOGOS.with(|cache| {
        cache.borrow_mut().entry(key).or_insert_with(|| logo_pixels(provider, color, px).map(Rc::new)).clone()
    })
}

/// The logo at `px`×`px`, filled with `color`, as premultiplied BGRA rows.
fn logo_pixels(provider: Provider, color: Rgba, px: u32) -> Option<Vec<u8>> {
    let svg = logo_svg(provider).replacen("<svg ", &format!("<svg fill=\"{}\" ", color.svg()), 1);
    let tree = resvg::usvg::Tree::from_str(&svg, &resvg::usvg::Options::default()).ok()?;
    let mut pixmap = tiny_skia::Pixmap::new(px, px)?;
    let scale = px as f32 / tree.size().width();
    resvg::render(&tree, tiny_skia::Transform::from_scale(scale, scale), &mut pixmap.as_mut());
    let mut data = pixmap.take();
    let alpha = color.3;
    for p in data.as_chunks_mut::<4>().0 {
        p.swap(0, 2);
        if alpha < 1.0 {
            p.iter_mut().for_each(|v| *v = (*v as f32 * alpha).round() as u8);
        }
    }
    Some(data)
}

/// Draws a logo with its top-left corner at (`x`, `y`) DIPs, snapped to device pixels.
fn draw_logo(rt: &ID2D1RenderTarget, provider: Provider, color: Rgba, x: f32, y: f32, size: f32, scale: f32) {
    let px = (size * scale).round().max(1.0) as u32;
    let Some(pixels) = cached_logo(provider, color, px) else { return };
    let dpi = 96.0 * scale;
    let props = D2D1_BITMAP_PROPERTIES {
        pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED },
        dpiX: dpi,
        dpiY: dpi,
    };
    let snap = |v: f32| (v * scale).round() / scale;
    unsafe {
        let Ok(bitmap) = rt.CreateBitmap(
            D2D_SIZE_U { width: px, height: px },
            Some(pixels.as_ptr() as *const c_void),
            px * 4,
            &props,
        ) else {
            return;
        };
        let (x, y) = (snap(x), snap(y));
        let side = px as f32 / scale;
        let dest = D2D_RECT_F { left: x, top: y, right: x + side, bottom: y + side };
        rt.DrawBitmap(&bitmap, Some(&dest), 1.0, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None);
    }
}

// ---- Painter ---------------------------------------------------------------------------

/// A 32-bit premultiplied DIB selected into a memory DC, ready for `UpdateLayeredWindow`.
pub struct Frame {
    pub width: i32,
    pub height: i32,
    pub dc: HDC,
    bitmap: HBITMAP,
    old: HGDIOBJ,
}

impl Drop for Frame {
    fn drop(&mut self) {
        unsafe {
            SelectObject(self.dc, self.old);
            let _ = DeleteObject(self.bitmap.into());
            let _ = DeleteDC(self.dc);
        }
    }
}

// Widget metrics, in DIPs.
const TEXT_SIZE: f32 = 12.5;
const NAME_SIZE: f32 = 11.0;
const ICON: f32 = 14.0;
const ICON_GAP: f32 = 5.0;
const ENTRY_GAP: f32 = 12.0;
const BAR: (f32, f32) = (22.0, 4.0);
const RING: f32 = 14.0;
const RING_LINE: f32 = 2.0;
const DIVIDER_HEIGHT: f32 = 14.0;
/// A faded entry: its number is from an earlier read.
const STALE_ALPHA: f32 = 0.45;
/// Between a provider's windows, e.g. "97% / 53%". A slash, since "·" already sets off the reset time.
const SUB_GAP: f32 = 4.0;
const PAD_X: f32 = 8.0;
const HOVER_HEIGHT: f32 = 40.0;

pub struct Painter {
    // Drop cached DirectWrite formats before the factories that created them.
    formats: RefCell<HashMap<(u32, i32), IDWriteTextFormat>>,
    dwrite: IDWriteFactory,
    d2d: ID2D1Factory,
    family: PCWSTR,
}

impl Painter {
    pub fn new() -> Result<Painter> {
        let options = D2D1_FACTORY_OPTIONS::default();
        let d2d: ID2D1Factory = unsafe { D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, Some(&options))? };
        let dwrite: IDWriteFactory = unsafe { DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)? };
        let family = if has_family(&dwrite, w!("Segoe UI Variable Text")) {
            w!("Segoe UI Variable Text")
        } else {
            w!("Segoe UI")
        };
        Ok(Painter { d2d, dwrite, family, formats: RefCell::default() })
    }

    fn format(&self, size: f32, weight: DWRITE_FONT_WEIGHT) -> Result<IDWriteTextFormat> {
        let key = (size.to_bits(), weight.0);
        if let Some(format) = self.formats.borrow().get(&key) {
            return Ok(format.clone());
        }
        let format = unsafe {
            self.dwrite.CreateTextFormat(
                self.family,
                None,
                weight,
                DWRITE_FONT_STYLE_NORMAL,
                DWRITE_FONT_STRETCH_NORMAL,
                size,
                w!("en-us"),
            )?
        };
        self.formats.borrow_mut().insert(key, format.clone());
        Ok(format)
    }

    fn layout(&self, text: &str, size: f32, weight: DWRITE_FONT_WEIGHT, tabular: bool) -> Result<IDWriteTextLayout> {
        let utf16: Vec<u16> = text.encode_utf16().collect();
        unsafe {
            let format = self.format(size, weight)?;
            let layout = self.dwrite.CreateTextLayout(&utf16, &format, 4096.0, 512.0)?;
            if tabular {
                let typography = self.dwrite.CreateTypography()?;
                typography.AddFontFeature(DWRITE_FONT_FEATURE {
                    nameTag: DWRITE_FONT_FEATURE_TAG_TABULAR_FIGURES,
                    parameter: 1,
                })?;
                layout
                    .SetTypography(&typography, DWRITE_TEXT_RANGE { startPosition: 0, length: utf16.len() as u32 })?;
            }
            Ok(layout)
        }
    }

    /// Renders the widget. `thickness` is the taskbar's size across the bar in pixels; the
    /// result is that tall and as wide as the content.
    pub fn widget(
        &self,
        entries: &[Entry],
        dpi: u32,
        thickness: i32,
        light: bool,
        colors: LevelColors,
        hovered: bool,
    ) -> Result<Frame> {
        let scale = dpi as f32 / 96.0;
        let palette = Palette::new(light, colors);
        let parts = entries
            .iter()
            .map(|e| {
                let text = e.text();
                let text = if text.is_empty() {
                    None
                } else {
                    let layout = self.layout(&text, TEXT_SIZE, DWRITE_FONT_WEIGHT_MEDIUM, true)?;
                    let m = metrics(&layout)?;
                    Some((layout, m))
                };
                let name = match e.name.as_deref().filter(|n| !n.is_empty()) {
                    Some(name) => {
                        let layout = self.layout(name, NAME_SIZE, DWRITE_FONT_WEIGHT_NORMAL, false)?;
                        let m = metrics(&layout)?;
                        Some((layout, m))
                    }
                    None => None,
                };
                Ok(Part { entry: e, name, text })
            })
            .collect::<Result<Vec<_>>>()?;
        let content: f32 = parts
            .iter()
            .enumerate()
            .map(|(i, p)| {
                let gap = if i == 0 {
                    0.0
                } else if p.entry.sub {
                    SUB_GAP
                } else if p.entry.divider {
                    2.0 * ENTRY_GAP + 1.0
                } else {
                    ENTRY_GAP
                };
                gap + p.width()
            })
            .sum();
        let width = ((content + 2.0 * PAD_X) * scale).ceil() as i32;
        let height = thickness.max(1);
        let height_dip = height as f32 / scale;

        let frame = dib(width, height)?;
        let rt = self.dc_target(&frame, dpi)?;
        let rt: ID2D1RenderTarget = windows::core::Interface::cast(&rt)?;
        let round = unsafe {
            self.d2d.CreateStrokeStyle(
                &D2D1_STROKE_STYLE_PROPERTIES {
                    startCap: D2D1_CAP_STYLE_ROUND,
                    endCap: D2D1_CAP_STYLE_ROUND,
                    dashCap: D2D1_CAP_STYLE_ROUND,
                    lineJoin: D2D1_LINE_JOIN_ROUND,
                    miterLimit: 1.0,
                    dashStyle: D2D1_DASH_STYLE_SOLID,
                    dashOffset: 0.0,
                },
                None,
            )?
        };
        unsafe {
            rt.BeginDraw();
            rt.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
            // Alpha 0 pixels let clicks through a layered window, so the whole rect gets a
            // barely-there fill to stay one hit target.
            rt.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 1.0 / 255.0 }));
            if hovered {
                let h = HOVER_HEIGHT.min(height_dip - 4.0);
                let top = (height_dip - h) / 2.0;
                let rect = D2D_RECT_F { left: 2.0, top, right: width as f32 / scale - 2.0, bottom: top + h };
                let brush = rt.CreateSolidColorBrush(&palette.hover.d2d(), None)?;
                rt.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect, radiusX: 4.0, radiusY: 4.0 }, &brush);
            }
            let mid = height_dip / 2.0;
            let mut x = PAD_X;
            for (i, part) in parts.iter().enumerate() {
                let entry = part.entry;
                if i > 0 {
                    if entry.sub {
                        x += SUB_GAP;
                    } else {
                        x += ENTRY_GAP;
                        if entry.divider {
                            let line = palette.text.with_alpha(0.3);
                            let brush = rt.CreateSolidColorBrush(&line.d2d(), None)?;
                            let top = mid - DIVIDER_HEIGHT / 2.0;
                            rt.FillRectangle(
                                &D2D_RECT_F { left: x, top, right: x + 1.0, bottom: top + DIVIDER_HEIGHT },
                                &brush,
                            );
                            x += 1.0 + ENTRY_GAP;
                        }
                    }
                }
                let mut color = palette.entry(Level::from_used(entry.used), entry.tone);
                if entry.stale {
                    color = color.with_alpha(STALE_ALPHA);
                }
                let brush = rt.CreateSolidColorBrush(&color.d2d(), None)?;
                let mut cells = 0;
                let mut gap = |x: &mut f32| {
                    if cells > 0 {
                        *x += ICON_GAP;
                    }
                    cells += 1;
                };
                if entry.logo {
                    gap(&mut x);
                    draw_logo(&rt, entry.provider, color, x, mid - ICON / 2.0, ICON, scale);
                    x += ICON;
                }
                if let Some((layout, m)) = &part.name {
                    gap(&mut x);
                    let name = rt.CreateSolidColorBrush(&color.with_alpha(0.7).d2d(), None)?;
                    let y = ((mid - m.height / 2.0) * scale).round() / scale;
                    rt.DrawTextLayout(Vector2 { X: x, Y: y }, layout, &name, D2D1_DRAW_TEXT_OPTIONS_NONE);
                    x += m.widthIncludingTrailingWhitespace.ceil();
                }
                if entry.gauge != Gauge::None {
                    gap(&mut x);
                    x += self.gauge(&rt, entry, Vector2 { X: x, Y: mid }, color, &round)?;
                }
                if let Some((layout, m)) = &part.text {
                    gap(&mut x);
                    let y = ((mid - m.height / 2.0) * scale).round() / scale;
                    rt.DrawTextLayout(Vector2 { X: x, Y: y }, layout, &brush, D2D1_DRAW_TEXT_OPTIONS_NONE);
                    x += m.widthIncludingTrailingWhitespace.ceil();
                }
            }
            rt.EndDraw(None, None)?;
        }
        Ok(frame)
    }

    /// The share left as a bar or a ring on a track of the same color. Returns its width.
    /// `at` is the gauge's left edge, on the widget's middle line.
    unsafe fn gauge(
        &self,
        rt: &ID2D1RenderTarget,
        entry: &Entry,
        at: Vector2,
        color: Rgba,
        round: &ID2D1StrokeStyle,
    ) -> Result<f32> {
        let left = entry.fraction_left();
        let (x, mid) = (at.X, at.Y);
        unsafe {
            let fill = &rt.CreateSolidColorBrush(&color.d2d(), None)?;
            let track = &rt.CreateSolidColorBrush(&color.with_alpha(0.3).d2d(), None)?;
            match entry.gauge {
                Gauge::None => Ok(0.0),
                Gauge::Bar => {
                    let (w, h) = BAR;
                    let rect = D2D_RECT_F { left: x, top: mid - h / 2.0, right: x + w, bottom: mid + h / 2.0 };
                    let r = h / 2.0;
                    rt.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect, radiusX: r, radiusY: r }, track);
                    if left > 0.0 {
                        let filled = D2D_RECT_F { right: x + (w * left).max(h), ..rect };
                        rt.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: filled, radiusX: r, radiusY: r }, fill);
                    }
                    Ok(w)
                }
                Gauge::Ring => {
                    let radius = (RING - RING_LINE) / 2.0;
                    let center = Vector2 { X: x + RING / 2.0, Y: mid };
                    let ellipse = D2D1_ELLIPSE { point: center, radiusX: radius, radiusY: radius };
                    rt.DrawEllipse(&ellipse, track, RING_LINE, None);
                    if left > 0.0 {
                        // From twelve o'clock, clockwise (y grows downward here).
                        let angle = std::f32::consts::TAU * left.min(0.999);
                        let point = |a: f32| Vector2 { X: center.X + radius * a.sin(), Y: center.Y - radius * a.cos() };
                        let path = self.d2d.CreatePathGeometry()?;
                        let sink = path.Open()?;
                        sink.BeginFigure(point(0.0), D2D1_FIGURE_BEGIN_HOLLOW);
                        sink.AddArc(&D2D1_ARC_SEGMENT {
                            point: point(angle),
                            size: D2D_SIZE_F { width: radius, height: radius },
                            rotationAngle: 0.0,
                            sweepDirection: D2D1_SWEEP_DIRECTION_CLOCKWISE,
                            arcSize: if angle > std::f32::consts::PI {
                                D2D1_ARC_SIZE_LARGE
                            } else {
                                D2D1_ARC_SIZE_SMALL
                            },
                        });
                        sink.EndFigure(D2D1_FIGURE_END_OPEN);
                        sink.Close()?;
                        rt.DrawGeometry(&path, fill, RING_LINE, round);
                    }
                    Ok(RING)
                }
            }
        }
    }

    fn dc_target(&self, frame: &Frame, dpi: u32) -> Result<windows::Win32::Graphics::Direct2D::ID2D1DCRenderTarget> {
        let props = D2D1_RENDER_TARGET_PROPERTIES {
            r#type: D2D1_RENDER_TARGET_TYPE_DEFAULT,
            pixelFormat: D2D1_PIXEL_FORMAT {
                format: DXGI_FORMAT_B8G8R8A8_UNORM,
                alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
            },
            dpiX: dpi as f32,
            dpiY: dpi as f32,
            usage: D2D1_RENDER_TARGET_USAGE_NONE,
            minLevel: D2D1_FEATURE_LEVEL_DEFAULT,
        };
        unsafe {
            let rt = self.d2d.CreateDCRenderTarget(&props)?;
            rt.BindDC(frame.dc, &RECT { left: 0, top: 0, right: frame.width, bottom: frame.height })?;
            Ok(rt)
        }
    }
}

/// One entry with its text laid out.
struct Part<'a> {
    entry: &'a Entry,
    name: Option<(IDWriteTextLayout, DWRITE_TEXT_METRICS)>,
    text: Option<(IDWriteTextLayout, DWRITE_TEXT_METRICS)>,
}

impl Part<'_> {
    /// Logo, name, gauge and number, with a gap between whichever are drawn.
    fn width(&self) -> f32 {
        let gauge = match self.entry.gauge {
            Gauge::None => 0.0,
            Gauge::Bar => BAR.0,
            Gauge::Ring => RING,
        };
        let text = |t: &Option<(IDWriteTextLayout, DWRITE_TEXT_METRICS)>| {
            t.as_ref().map_or(0.0, |(_, m)| m.widthIncludingTrailingWhitespace.ceil())
        };
        let cells = [if self.entry.logo { ICON } else { 0.0 }, text(&self.name), gauge, text(&self.text)];
        let drawn = cells.iter().filter(|w| **w > 0.0).count();
        cells.iter().sum::<f32>() + ICON_GAP * drawn.saturating_sub(1) as f32
    }
}

fn metrics(layout: &IDWriteTextLayout) -> Result<DWRITE_TEXT_METRICS> {
    let mut m = DWRITE_TEXT_METRICS::default();
    unsafe { layout.GetMetrics(&mut m)? };
    Ok(m)
}

fn has_family(dwrite: &IDWriteFactory, name: PCWSTR) -> bool {
    unsafe {
        let mut collection = None;
        if dwrite.GetSystemFontCollection(&mut collection, false).is_err() {
            return false;
        }
        let Some(collection) = collection else { return false };
        let mut index = 0u32;
        let mut exists = BOOL(0);
        collection.FindFamilyName(name, &mut index, &mut exists).is_ok() && exists.as_bool()
    }
}

fn dib(width: i32, height: i32) -> Result<Frame> {
    let info = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: width,
            biHeight: -height,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB.0,
            ..Default::default()
        },
        ..Default::default()
    };
    unsafe {
        let dc = CreateCompatibleDC(None);
        let mut bits: *mut c_void = std::ptr::null_mut();
        let bitmap = match CreateDIBSection(Some(dc), &info, DIB_RGB_COLORS, &mut bits, None, 0) {
            Ok(b) => b,
            Err(e) => {
                let _ = DeleteDC(dc);
                return Err(e);
            }
        };
        let old = SelectObject(dc, bitmap.into());
        Ok(Frame { width, height, dc, bitmap, old })
    }
}
