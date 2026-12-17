import AppKit
import SwiftUI

// Rows and pickers of Theme Studio. They draw in the theme in use, never in the draft, so the
// editor holds still while the preview next to it changes.

/// A control's name. Full text color when this scope sets the value, secondary when inherited.
struct StudioLabel: View {
    let title: String
    let isSet: Bool
    @PanelTheme private var theme

    init(_ title: String, isSet: Bool) {
        self.title = title
        self.isSet = isSet
    }

    var body: some View {
        Text(title)
            .font(theme.font(11, isSet ? .bold : .medium))
            .foregroundStyle(isSet ? theme.text : theme.secondary)
            .lineLimit(1)
            .frame(width: 78, alignment: .leading)
    }
}

/// Drops the scope's own value. Keeps its room when there's nothing to drop, so rows line up.
struct ResetSlot: View {
    let isSet: Bool
    var label = "Use the inherited value"
    let action: () -> Void
    @PanelTheme private var theme

    var body: some View {
        Group {
            if isSet {
                Button(action: action) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(theme.secondary)
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .hoverTip(label)
                .accessibilityLabel(label)
            } else {
                Color.clear.frame(width: 18, height: 22).accessibilityHidden(true)
            }
        }
    }
}

struct StudioSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    var step = 1.0
    var format: (Double) -> String = { String(Int($0.rounded())) }
    let isSet: Bool
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    let onReset: () -> Void
    @PanelTheme private var theme

    var body: some View {
        HStack(spacing: 6) {
            StudioLabel(title, isSet: isSet)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) },
                                  set: { onChange(min(max(($0 / step).rounded() * step, range.lowerBound), range.upperBound)) }),
                   in: range) { editing in if !editing { onEnd() } }
                .controlSize(.mini)
                .accessibilityLabel(title)
                .accessibilityValue(format(value))
            Text(format(value))
                .font(theme.font(10))
                .themeDigits(theme)
                .foregroundStyle(theme.secondary)
                .lineLimit(1)
                .frame(width: 34, alignment: .trailing)
            ResetSlot(isSet: isSet, action: onReset)
        }
        .frame(minHeight: 28)
    }
}

struct StudioChoice<Value: Hashable>: View {
    let title: String
    let options: [Value]
    let selection: Value
    let label: (Value) -> String
    let isSet: Bool
    let onChange: (Value) -> Void
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            StudioLabel(title, isSet: isSet)
            Spacer(minLength: 0)
            Picker(title, selection: Binding(get: { selection }, set: onChange)) {
                ForEach(options, id: \.self) { Text(label($0)).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .controlSize(.small)
            ResetSlot(isSet: isSet, action: onReset)
        }
        .frame(minHeight: 28)
    }
}

struct StudioToggle: View {
    let title: String
    let isOn: Bool
    let isSet: Bool
    let onChange: (Bool) -> Void
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            StudioLabel(title, isSet: isSet).frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: Binding(get: { isOn }, set: onChange))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            ResetSlot(isSet: isSet, action: onReset)
        }
        .frame(minHeight: 28)
    }
}

/// A track painted with what the value does, e.g. every hue, with a round handle.
struct GradientSlider: View {
    let label: String
    /// 0...1
    let value: Double
    let stops: [Color]
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @PanelTheme private var theme

    private static let thumb: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let travel = max(geo.size.width - Self.thumb, 1)
            ZStack(alignment: .leading) {
                theme.pill
                    .fill(LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing))
                    .overlay { theme.pill.strokeBorder(theme.hairline, lineWidth: 1) }
                    .frame(height: 8)
                Circle()
                    .fill(theme.raised)
                    .overlay { Circle().strokeBorder(theme.text, lineWidth: 1.5) }
                    .frame(width: Self.thumb, height: Self.thumb)
                    .offset(x: CGFloat(value) * travel)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in onChange(min(max(Double((g.location.x - Self.thumb / 2) / travel), 0), 1)) }
                .onEnded { _ in onEnd() })
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            let delta = direction == .increment ? 0.05 : -0.05
            onChange(min(max(value + delta, 0), 1))
            onEnd()
        }
    }
}

/// Hue, saturation, lightness and a hex field for one color.
struct ColorEditor: View {
    let color: RGBA
    let onChange: (RGBA, _ continuous: Bool) -> Void
    let onEnd: () -> Void

    @State private var hsl = HSL(h: 0, s: 0, l: 0)
    @State private var hex = ""
    @PanelTheme private var theme

    struct HSL: Equatable {
        var h: Double, s: Double, l: Double
        var rgba: RGBA { RGBA(h: h, s: s, l: l) }
    }

    var body: some View {
        VStack(spacing: 4) {
            slider("Hue", hsl.h, stops: (0...6).map { Color(RGBA(h: Double($0) / 6, s: max(hsl.s, 0.6), l: 0.5)) }) { hsl.h = $0 }
            slider("Saturation", hsl.s, stops: [Color(RGBA(h: hsl.h, s: 0, l: hsl.l)), Color(RGBA(h: hsl.h, s: 1, l: hsl.l))]) { hsl.s = $0 }
            slider("Lightness", hsl.l, stops: [0, 0.5, 1].map { Color(RGBA(h: hsl.h, s: hsl.s, l: $0)) }) { hsl.l = $0 }
            HStack(spacing: 6) {
                Text("Hex").font(theme.font(11)).foregroundStyle(theme.secondary)
                TextField("Hex", text: $hex)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(theme.text.opacity(0.06), in: theme.pill)
                    .onSubmit(applyHex)
                    .accessibilityLabel("Hex color")
                Spacer(minLength: 0)
            }
        }
        .onAppear(perform: sync)
        .onChange(of: color) { _, _ in sync() }
    }

    private func slider(_ label: String, _ value: Double, stops: [Color], set: @escaping (Double) -> Void) -> some View {
        GradientSlider(label: label, value: value, stops: stops, onChange: { v in
            set(v)
            onChange(RGBA(h: hsl.h, s: hsl.s, l: hsl.l, alpha: color.a), true)
        }, onEnd: onEnd)
    }

    /// Takes the color from outside unless it is the one these sliders just made, so a grey's
    /// hue doesn't jump back to red while dragging saturation up from zero.
    private func sync() {
        hex = color.hex
        if hsl.rgba.distance(to: color) > 0.004 {
            let value = color.hsl
            hsl = HSL(h: value.h, s: value.s, l: value.l)
        }
    }

    private func applyHex() {
        let text = hex.hasPrefix("#") ? hex : "#" + hex
        guard let parsed = RGBA(text) else {
            hex = color.hex
            return
        }
        onChange(parsed, false)
        onEnd()
    }
}

/// One color of the theme as a dot to pick for editing.
struct StudioSwatch: View {
    let title: String
    let color: RGBA?
    let selected: Bool
    let isSet: Bool
    var locked = false
    let action: () -> Void
    @PanelTheme private var theme

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Circle()
                    .fill(color.map(Color.init) ?? theme.neutral)
                    .overlay { Circle().strokeBorder(theme.hairline, lineWidth: 1) }
                    .frame(width: 24, height: 24)
                    .padding(2)
                    .overlay { if selected { Circle().strokeBorder(theme.text, lineWidth: 1.5) } }
                    .overlay(alignment: .bottomTrailing) {
                        if locked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 6, weight: .bold))
                                .foregroundStyle(theme.base)
                                .frame(width: 12, height: 12)
                                .background(theme.text, in: Circle())
                        }
                    }
                Text(title)
                    .font(theme.font(9, isSet || selected ? .bold : .medium))
                    .foregroundStyle(isSet || selected ? theme.text : theme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title + (locked ? ", locked" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Small pills that wrap onto as many lines as they need.
struct FlowRow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

/// Open and save panels, raised over the Burn panel, which floats at menu level.
@MainActor
enum StudioFiles {
    static func chooseImage() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.message = "Choose a picture"
        return run(panel) ? panel.url : nil
    }

    static func chooseTheme() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, BurnNativeFileIO.burnContentType]
        panel.message = "Choose a Burn theme (.burn or .json) file"
        return run(panel) ? panel.url : nil
    }

    static func exportLocation(name: String) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = name + ".json"
        panel.message = "Pictures the theme uses are saved next to it"
        return run(panel) ? panel.url : nil
    }

    private static func run(_ panel: NSSavePanel) -> Bool {
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        NSApp.activate()
        return panel.runModal() == .OK
    }
}
