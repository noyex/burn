import CoreGraphics
import Foundation

/// Color math for Theme Studio: contrast, palettes from pictures, shuffles and day/night variants.
/// Pure functions, so they are tested without a window.
enum ThemePalette {
    /// The minimum WCAG contrast for small text on a fill.
    static let readableContrast = 4.5

    /// WCAG contrast ratio, 1...21.
    static func contrast(_ a: RGBA, _ b: RGBA) -> Double {
        let (hi, lo) = a.luminance > b.luminance ? (a.luminance, b.luminance) : (b.luminance, a.luminance)
        return (hi + 0.05) / (lo + 0.05)
    }

    /// Fill and ink pairs a theme paints text with, including the page text on the panel's own fills.
    static let textPairs: [(fill: ThemeToken, ink: ThemeToken)] = ThemeToken.inkPairs + [
        (.neutral, .text), (.surface, .text), (.base, .text), (.neutral, ThemeToken.secondary),
    ]

    struct Warning: Equatable, Identifiable {
        var fill: ThemeToken
        var ink: ThemeToken
        var dark: Bool
        var ratio: Double
        var id: String { "\(fill.rawValue)/\(ink.rawValue)/\(dark)" }
    }

    /// Text that is hard to read in either appearance. Page text needs 4.5:1. Ink on a colored
    /// block and secondary text get the 3:1 bar for large or bold text: a card's ink is mostly its
    /// big number, and secondary text only carries hints.
    static func warnings(_ theme: ResolvedTheme) -> [Warning] {
        var result: [Warning] = []
        for dark in [false, true] {
            for pair in textPairs {
                guard let fill = theme.color(pair.fill, dark: dark), let ink = theme.color(pair.ink, dark: dark) else { continue }
                let ratio = contrast(fill, ink.over(fill))
                if ratio < floor(for: pair.ink) { result.append(Warning(fill: pair.fill, ink: pair.ink, dark: dark, ratio: ratio)) }
            }
        }
        return result
    }

    static func floor(for ink: ThemeToken) -> Double {
        ink == ThemeToken.secondary || ThemeToken.inkPairs.contains(where: { $0.ink == ink }) ? 3 : readableContrast
    }

    /// The fills `ink` is drawn on, so a fix reads on all of them, not just the one warned about.
    static func fills(under ink: ThemeToken) -> [ThemeToken] {
        textPairs.filter { $0.ink == ink }.map(\.fill)
    }

    static func readable(_ ink: RGBA, on fill: RGBA, floor: Double) -> RGBA {
        readable(ink, on: [fill], floor: floor)
    }

    /// `ink` moved darker or lighter, just far enough to pass `floor` on every fill. Its hue
    /// stays, so a tinted text color stays tinted. When no lightness passes on all of them (a
    /// mid grey block on a pale page), the one that reads best on the worst fill.
    static func readable(_ ink: RGBA, on fills: [RGBA], floor: Double) -> RGBA {
        let target = floor + 0.2
        func worst(_ color: RGBA) -> Double { fills.map { contrast($0, color.over($0)) }.min() ?? 21 }
        guard worst(ink) < target else { return ink }
        let hsl = ink.hsl
        var best = ink
        var bestScore = worst(ink)
        for step in 1...40 {
            let t = Double(step) / 40
            let candidates = [hsl.l * (1 - t), hsl.l + (1 - hsl.l) * t].map { RGBA(h: hsl.h, s: hsl.s, l: $0) }
            for candidate in candidates {
                let score = worst(candidate)
                if score > bestScore { (best, bestScore) = (candidate, score) }
            }
            if bestScore >= target { return best }
        }
        return best
    }

    // MARK: Pictures

    /// The few colors a picture is made of, most present first. Runs on the pixels of a small
    /// thumbnail, on this Mac only.
    static func extract(from image: CGImage, count: Int = 6) -> [RGBA] {
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var samples: [RGBA] = []
        samples.reserveCapacity(side * side)
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 128 {
            samples.append(RGBA(r: Double(pixels[i]) / 255, g: Double(pixels[i + 1]) / 255, b: Double(pixels[i + 2]) / 255, a: 1))
        }
        return dominant(samples, count: count)
    }

    /// Buckets colors into a coarse grid and keeps the busiest buckets that look different,
    /// preferring colorful ones so a grey sky doesn't drown out the sunset.
    static func dominant(_ samples: [RGBA], count: Int) -> [RGBA] {
        struct Bucket { var r = 0.0, g = 0.0, b = 0.0, n = 0.0 }
        var buckets: [Int: Bucket] = [:]
        for c in samples {
            let key = Int(c.r * 7.99) << 6 | Int(c.g * 7.99) << 3 | Int(c.b * 7.99)
            var bucket = buckets[key, default: Bucket()]
            bucket.r += c.r; bucket.g += c.g; bucket.b += c.b; bucket.n += 1
            buckets[key] = bucket
        }
        let ranked = buckets.values.map { b -> (RGBA, Double) in
            let color = RGBA(r: b.r / b.n, g: b.g / b.n, b: b.b / b.n, a: 1)
            return (color, b.n * (0.35 + color.hsl.s))
        }
        .sorted { $0.1 > $1.1 }
        var picked: [RGBA] = []
        for (color, _) in ranked where picked.count < count {
            if picked.allSatisfy({ $0.distance(to: color) > 0.18 }) { picked.append(color) }
        }
        return picked
    }

    // MARK: Building a theme

    /// Fills the shuffle hands colors to, in the order a palette's strongest color goes.
    static let shuffleFills: [ThemeToken] = [.accent, .coral, .lavender, .sky, .mono, .switcher]

    /// Deals `palette` onto the fills at random, leaving `locked` ones alone. Inks are not set:
    /// the theme derives readable ink for a fill whose ink it leaves out.
    static func shuffle(_ palette: [RGBA], locked: Set<ThemeToken>, using rng: inout some RandomNumberGenerator) -> [ThemeToken: RGBA] {
        guard !palette.isEmpty else { return [:] }
        var colors = palette.shuffled(using: &rng)
        var result: [ThemeToken: RGBA] = [:]
        for token in shuffleFills where !locked.contains(token) {
            if colors.isEmpty { colors = palette.shuffled(using: &rng) }
            result[token] = colors.removeFirst()
        }
        return result
    }

    /// A palette nudged away from what it was, for a shuffle with no picture: same hues family,
    /// different lightness and saturation.
    static func harmonies(from seed: RGBA, using rng: inout some RandomNumberGenerator) -> [RGBA] {
        let hsl = seed.hsl
        let offsets: [Double] = [0, 0.08, -0.08, 0.5, 0.33, -0.33]
        return offsets.map { offset in
            RGBA(h: (hsl.h + offset + 1).truncatingRemainder(dividingBy: 1),
                 s: min(1, max(0.25, hsl.s + Double.random(in: -0.15...0.15, using: &rng))),
                 l: min(0.85, max(0.35, hsl.l + Double.random(in: -0.2...0.2, using: &rng))))
        }
    }

    /// Tokens that flip between light and dark. Fills keep their hue and only settle down a bit.
    private static let surfaces: Set<ThemeToken> = [.base, .neutral, .neutralHover, .text, ThemeToken.secondary, .surface, .mono]

    /// The other appearance of `colors`: surfaces and text flip lightness, fills keep theirs
    /// mostly so cards stay recognizable, and every ink is dropped to be derived again.
    static func variant(of colors: [ThemeToken: RGBA], toDark: Bool) -> [ThemeToken: RGBA] {
        var result: [ThemeToken: RGBA] = [:]
        let inks = Set(ThemeToken.inkPairs.map(\.ink))
        for (token, color) in colors where !inks.contains(token) {
            var hsl = color.hsl
            if token == .raised {
                // A selected pill sits lighter than its track in both appearances.
                hsl.l = toDark ? 0.22 : 0.99
            } else if surfaces.contains(token) {
                hsl.l = flipped(hsl.l, toDark: toDark)
            } else if token != .hairline && token != .shadow {
                hsl.l = toDark ? hsl.l * 0.9 : min(0.92, hsl.l * 1.08)
            } else {
                continue
            }
            result[token] = RGBA(h: hsl.h, s: hsl.s, l: hsl.l, alpha: color.a)
        }
        return result
    }

    /// Mirrors lightness, keeping the steps between page, blocks and panels apart: a plain
    /// mirror squeezes near-white surfaces into one near-black. Text lands short of pure black
    /// or white, which glares.
    private static func flipped(_ l: Double, toDark: Bool) -> Double {
        let mirrored = 1 - l
        let page = toDark ? l > 0.5 : l < 0.5
        guard page else { return min(0.95, max(0.07, mirrored)) }
        return toDark ? min(0.4, mirrored + 0.05) : max(0.6, 1 - l * 0.6)
    }
}

extension RGBA {
    init(r: Double, g: Double, b: Double, a: Double) {
        self.init(hex: 0)
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(h: Double, s: Double, l: Double, alpha: Double = 1) {
        func channel(_ t: Double) -> Double {
            let q = l < 0.5 ? l * (1 + s) : l + s - l * s
            let p = 2 * l - q
            var t = t
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1 / 6 { return p + (q - p) * 6 * t }
            if t < 1 / 2 { return q }
            if t < 2 / 3 { return p + (q - p) * (2 / 3 - t) * 6 }
            return p
        }
        if s == 0 {
            self.init(r: l, g: l, b: l, a: alpha)
        } else {
            self.init(r: channel(h + 1 / 3), g: channel(h), b: channel(h - 1 / 3), a: alpha)
        }
    }

    /// Hue, saturation and lightness, each 0...1.
    var hsl: (h: Double, s: Double, l: Double) {
        let hi = max(r, g, b), lo = min(r, g, b)
        let l = (hi + lo) / 2
        guard hi != lo else { return (0, 0, l) }
        let d = hi - lo
        let s = l > 0.5 ? d / (2 - hi - lo) : d / (hi + lo)
        var h: Double
        switch hi {
        case r: h = (g - b) / d + (g < b ? 6 : 0)
        case g: h = (b - r) / d + 2
        default: h = (r - g) / d + 4
        }
        h /= 6
        return (h, s, l)
    }

    func distance(to other: RGBA) -> Double {
        let d = (r - other.r, g - other.g, b - other.b)
        return (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot()
    }

    /// This color laid over `background`, for contrast of see-through ink.
    func over(_ background: RGBA) -> RGBA {
        guard a < 1 else { return self }
        return RGBA(r: r * a + background.r * (1 - a), g: g * a + background.g * (1 - a),
                    b: b * a + background.b * (1 - a), a: 1)
    }
}
