import AppKit
import SwiftUI

/// Theme Studio: edits a copy of a theme while the real panel next to it shows the result.
/// Nothing reaches the themes folder until Save, and Save always writes a new file.
struct ThemeStudioView: View {
    let draft: ThemeDraft
    var burnFiles: BurnFileCoordinator?

    @State private var scope: ThemeScope = .global
    @State private var section: Part = .colors
    @State private var colorTarget: ColorTarget = .token(.accent)
    @State private var locked: Set<ThemeToken> = []
    /// Colors taken from a picture, dealt by Shuffle.
    @State private var palette: [RGBA] = []
    @State private var slot: ThemeToken = .accent
    @State private var nameText = ""
    @State private var confirmingDiscard = false
    @State private var message: String?
    @State private var moreEffects = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelBodyMaxHeight) private var maxBodyHeight
    @PanelTheme private var theme

    private var store: ThemeStore { .shared }

    enum Part: String, CaseIterable, Identifiable {
        case colors, backgrounds, shape, type, spacing, borders, effects, motion, meters

        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        /// Where the section lives in a theme file, for its "set here" dot and its reset.
        var paths: [[String]] {
            switch self {
            case .colors: [["colors"], ["light"], ["dark"]]
            case .type: [["fonts"], ["typography"]]
            default: [[rawValue]]
            }
        }
    }

    enum ColorTarget: Hashable {
        case token(ThemeToken)
        /// A stop of the gradient on the block being edited.
        case gradient(Int)
    }

    /// Colors the editor offers, named after where they show.
    private static let colorTokens: [(ThemeToken, String)] = [
        (.base, "Page"), (.neutral, "Blocks"), (.surface, "Settings"), (.text, "Text"),
        (ThemeToken.secondary, "Hints"), (.switcher, "Tabs"), (.accent, "Spend"), (.coral, "Coral"),
        (.mono, "Mono"), (.lavender, "Lavender"), (.sky, "Sky"),
    ]

    private static let slots: [(ThemeToken, String)] = [
        (.accent, "Spend"), (.coral, "Coral card"), (.mono, "Mono card"), (.lavender, "Lavender card"),
        (.sky, "Sky card"), (.neutral, "Blocks"), (.surface, "Settings"),
    ]

    private static let fontFamilies = NSFontManager.shared.availableFontFamilies.sorted()

    /// Whether Studio edits, and the preview shows, night colors.
    private var dark: Bool { (store.previewAppearance?.scheme ?? scheme) == .dark }
    /// The draft as a block in exactly this scope sees it.
    private var resolved: ResolvedTheme { draft.look.resolved(for: scope.context) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            scopeRow
            notices
            sectionPicker
            Divider().opacity(0.6)
            // Header, scope, sections and footer stay put; only the section scrolls.
            AccountPanelScroll(maxHeight: max(200, maxBodyHeight - 140)) {
            VStack(alignment: .leading, spacing: 0) {
                sectionBody
                if section.paths.contains(where: { draft.isSet($0, in: scope) }) {
                    Button(scope == .global ? "Reset \(section.title.lowercased())" : "Reset \(section.title.lowercased()) for \(scope.title)") {
                        draft.reset(section.paths, in: scope)
                    }
                    .buttonStyle(.plain)
                    .font(theme.font(11))
                    .foregroundStyle(theme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 4)
            }
            Divider().opacity(0.6)
            footer
        }
        .onAppear {
            nameText = draft.name
            updatePreviewScreen()
        }
        .onChange(of: draft.name) { _, name in
            // Undo can rename; typing a trailing space mustn't be trimmed away mid-word.
            if nameText.trimmingCharacters(in: .whitespacesAndNewlines) != name { nameText = name }
        }
        .onChange(of: scope) { _, _ in updatePreviewScreen() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            RoundIconButton(systemName: "chevron.left", label: "Back without saving", action: cancel)
            TextField("Theme name", text: $nameText)
                .textFieldStyle(.plain)
                .font(theme.font(14, .bold))
                .onChange(of: nameText) { _, value in draft.rename(value, continuous: true) }
                .onSubmit { draft.commit() }
                .accessibilityLabel("Theme name")
            RoundIconButton(systemName: "arrow.uturn.backward", label: "Undo", size: 26) { draft.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!draft.canUndo)
                .opacity(draft.canUndo ? 1 : 0.4)
            RoundIconButton(systemName: "arrow.uturn.forward", label: "Redo", size: 26) { draft.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!draft.canRedo)
                .opacity(draft.canRedo ? 1 : 0.4)
        }
    }

    private var scopeRow: some View {
        HStack(spacing: 6) {
            Picker("Applies to", selection: $scope) {
                Text("Everything").tag(ThemeScope.global)
                Section("Screens") {
                    ForEach(screenScopes) { Text($0.title).tag($0.scope) }
                }
                Section("Every block of a kind") {
                    ForEach(typeScopes) { Text($0.title).tag($0.scope) }
                }
                Section("One block") {
                    ForEach(singleBlocks) { Text($0.title).tag($0.scope) }
                }
                if !otherScopes.isEmpty {
                    Section("Also in this theme") {
                        ForEach(otherScopes, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .controlSize(.small)
            .hoverTip("What these settings apply to. Bold ones are set here, the rest are inherited")
            Spacer(minLength: 0)
            PillSegmented(options: [ThemeAppearance.day, .night],
                          selection: Binding(get: { dark ? .night : .day }, set: { store.previewAppearance = $0 }),
                          style: .segmented(theme), compact: true, accessibilityLabel: "Edit day or night colors") { $0.title }
        }
    }

    /// Scopes a layout grid registered, by kind. Empty while the classic panel is shown.
    private var registered: [ThemeStudioScope] {
        store.registeredScopes.keys.sorted().flatMap { store.registeredScopes[$0] ?? [] }
    }

    /// The layout's screens when one is shown, else the classic panel's.
    private var screenScopes: [ThemeStudioScope] {
        let layout = registered.filter { if case .screen = $0.scope { true } else { false } }
        return layout.isEmpty ? ThemeScreenID.panel.map { ThemeStudioScope(scope: .screen($0), title: ThemeScope.screen($0).title) } : layout
    }

    private var typeScopes: [ThemeStudioScope] {
        let layout = registered.filter { if case .widgetType = $0.scope { true } else { false } }
        return layout.isEmpty
            ? ThemeWidgetTypeID.panel.map { ThemeStudioScope(scope: .widgetType($0), title: ThemeScope.widgetType($0).title) }
            : layout
    }

    /// The layout's own widgets when one is shown, else the classic provider cards.
    private var singleBlocks: [ThemeStudioScope] {
        let layout = registered.filter { if case .widgetInstance = $0.scope { true } else { false } }
        guard layout.isEmpty else { return layout }
        return ProviderID.allCases.map { ThemeStudioScope(scope: .widgetInstance(.provider($0)), title: $0.name + " card") }
    }

    /// Scopes the file has that no picker section lists, e.g. a grid cell's from another Mac.
    private var otherScopes: [ThemeScope] {
        let listed = Set((screenScopes + typeScopes + singleBlocks).map(\.scope))
        return draft.scopesInFile.filter { !listed.contains($0) }
    }

    @ViewBuilder
    private var notices: some View {
        let warnings = ThemePalette.warnings(resolved)
        if let issue = draft.issues.first ?? message {
            Text(issue)
                .font(theme.font(11))
                .foregroundStyle(theme.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !warnings.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(warnings.prefix(2)) { warning in
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.danger)
                        Text(describe(warning))
                            .font(theme.font(11))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Fix") { draft.fix(warning, in: scope) }
                            .buttonStyle(PillButtonStyle())
                            .hoverTip("Makes the text readable and keeps its hue")
                    }
                }
                if warnings.count > 2 {
                    Button("Fix all \(warnings.count)") { draft.fixAll(in: scope) }
                        .buttonStyle(.plain)
                        .font(theme.font(11, .bold))
                        .frame(minHeight: 22)
                        .contentShape(Rectangle())
                }
            }
        }
    }

    private func describe(_ warning: ThemePalette.Warning) -> String {
        let fill = Self.colorTokens.first { $0.0 == warning.fill }?.1 ?? warning.fill.rawValue
        let ink = warning.ink == ThemeToken.secondary ? "Hints" : "Text"
        return "\(ink) on \(fill), \(warning.dark ? "night" : "day"), is hard to read (\(String(format: "%.1f", warning.ratio)):1)"
    }

    private var sectionPicker: some View {
        FlowRow(spacing: 4) {
            ForEach(Part.allCases) { item in
                let selected = item == section
                let edited = item.paths.contains { draft.isSet($0, in: scope) }
                Button {
                    withAnimation(theme.animation(0.18)) { section = item }
                } label: {
                    HStack(spacing: 4) {
                        Text(item.title)
                        if edited {
                            Circle().fill(selected ? theme.base : theme.text).frame(width: 4, height: 4)
                        }
                    }
                    .font(theme.font(11, selected ? .bold : .medium))
                    .foregroundStyle(selected ? theme.base : theme.text)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(selected ? theme.text : theme.neutral, in: theme.pill)
                    .contentShape(theme.pill)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(item.title + (edited ? ", changed" : ""))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: Sections

    @ViewBuilder
    private var sectionBody: some View {
        switch section {
        case .colors: colors
        case .backgrounds: backgrounds
        case .shape: shape
        case .type: type
        case .spacing: spacing
        case .borders: borders
        case .effects: effects
        case .motion: motion
        case .meters: meters
        }
    }

    @ViewBuilder
    private var colors: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 6), spacing: 4) {
            ForEach(Self.colorTokens, id: \.0) { token, title in
                StudioSwatch(title: title, color: draft.color(token, dark: dark, in: scope),
                             selected: colorTarget == .token(token),
                             isSet: draft.isColorSet(token, dark: dark, in: scope),
                             locked: locked.contains(token)) {
                    withAnimation(theme.animation(0.15)) { colorTarget = .token(token) }
                }
            }
        }
        .padding(.top, 6)
        if case let .token(token) = colorTarget, let current = draft.color(token, dark: dark, in: scope) {
            HStack(spacing: 6) {
                Text(Self.colorTokens.first { $0.0 == token }?.1 ?? token.rawValue)
                    .font(theme.font(11, .bold))
                Text(dark ? "night" : "day").font(theme.font(11)).foregroundStyle(theme.secondary)
                Spacer(minLength: 0)
                if ThemePalette.shuffleFills.contains(token) {
                    let isLocked = locked.contains(token)
                    Button {
                        if isLocked { locked.remove(token) } else { locked.insert(token) }
                    } label: {
                        Image(systemName: isLocked ? "lock.fill" : "lock.open")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isLocked ? theme.text : theme.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .hoverTip(isLocked ? "Shuffle leaves it alone. Click to unlock" : "Keep this color when shuffling")
                    .accessibilityLabel(isLocked ? "Unlock \(token.rawValue)" : "Lock \(token.rawValue)")
                }
                ResetSlot(isSet: draft.isColorSet(token, dark: dark, in: scope)) {
                    draft.resetColor(token, dark: dark, in: scope)
                }
            }
            .padding(.top, 6)
            ColorEditor(color: current, onChange: { color, continuous in
                draft.setColor(token, color, dark: dark, in: scope, continuous: continuous)
            }, onEnd: draft.commit)
        }
        if !palette.isEmpty {
            HStack(spacing: 6) {
                Text("Picture").font(theme.font(11)).foregroundStyle(theme.secondary)
                ForEach(Array(palette.enumerated()), id: \.offset) { _, color in
                    Button {
                        if case let .token(token) = colorTarget { draft.setColor(token, color, dark: dark, in: scope) }
                    } label: {
                        Circle().fill(Color(color))
                            .overlay { Circle().strokeBorder(theme.hairline, lineWidth: 1) }
                            .frame(width: 18, height: 18)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .hoverTip("Use for the selected color")
                    .accessibilityLabel("Picture color \(color.hex)")
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
        }
        HStack(spacing: 6) {
            Button { shuffle() } label: { Label("Shuffle", systemImage: "dice") }
                .buttonStyle(PillButtonStyle())
                .hoverTip(palette.isEmpty ? "New card colors around the spend color. Locked ones stay" : "Deal the picture's colors onto the cards. Locked ones stay")
            Button { colorsFromPicture() } label: { Label("From picture", systemImage: "photo") }
                .buttonStyle(PillButtonStyle())
                .hoverTip("Takes the colors of a picture on this Mac")
            Spacer(minLength: 0)
        }
        .labelStyle(.titleAndIcon)
        .padding(.top, 8)
        Button(dark ? "Make the day version" : "Make the night version") {
            draft.applyVariant(toDark: !dark, in: scope)
            store.previewAppearance = dark ? .day : .night
        }
        .buttonStyle(.plain)
        .font(theme.font(11, .bold))
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .contentShape(Rectangle())
        .hoverTip(dark ? "Day colors from these: page, blocks and text flip, cards keep their hue"
                  : "Night colors from these: page, blocks and text flip, cards keep their hue")
    }

    @ViewBuilder
    private var backgrounds: some View {
        let base = ["backgrounds", slot.rawValue]
        let background = resolved.backgrounds[slot]
        StudioChoice(title: "Block", options: Self.slots.map(\.0), selection: slot,
                     label: { token in Self.slots.first { $0.0 == token }?.1 ?? token.rawValue },
                     isSet: draft.isSet(base, in: scope),
                     onChange: { slot = $0; colorTarget = .token(.accent) },
                     onReset: { draft.reset([base], in: scope) })

        StudioToggle(title: "Gradient", isOn: background?.gradient != nil, isSet: draft.isSet(base + ["gradient"], in: scope),
                     onChange: { on in
                         if on {
                             let fill = resolved.color(slot, dark: dark) ?? RGBA(hex: 0x808080)
                             var lighter = fill.hsl
                             lighter.l = min(0.92, lighter.l + 0.18)
                             lighter.h = (lighter.h + 0.06).truncatingRemainder(dividingBy: 1)
                             draft.set(base + ["gradient"], to: ["colors": [fill.hex, RGBA(h: lighter.h, s: lighter.s, l: lighter.l).hex],
                                                                 "angle": 135], in: scope)
                         } else {
                             draft.turnOff(base + ["gradient"], resetTarget: "backgrounds.\(slot.rawValue).gradient", in: scope) {
                                 $0.backgrounds[slot]?.gradient != nil
                             }
                         }
                     },
                     onReset: { draft.reset([base + ["gradient"]], in: scope) })
        if let gradient = background?.gradient {
            let stops = gradient.colors.map { paint(for: $0) }
            HStack(spacing: 6) {
                Text("Colors").font(theme.font(11)).foregroundStyle(theme.secondary).frame(width: 78, alignment: .leading)
                ForEach(Array(stops.enumerated()), id: \.offset) { index, color in
                    Button {
                        withAnimation(theme.animation(0.15)) { colorTarget = colorTarget == .gradient(index) ? .token(.accent) : .gradient(index) }
                    } label: {
                        Circle().fill(Color(color))
                            .overlay { Circle().strokeBorder(theme.hairline, lineWidth: 1) }
                            .frame(width: 20, height: 20)
                            .padding(2)
                            .overlay { if colorTarget == .gradient(index) { Circle().strokeBorder(theme.text, lineWidth: 1.5) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Gradient color \(index + 1)")
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 28)
            if case let .gradient(index) = colorTarget, index < stops.count {
                ColorEditor(color: stops[index], onChange: { color, continuous in
                    var hexes = stops.map(\.hex)
                    hexes[index] = color.hex
                    draft.set(base + ["gradient", "colors"], to: hexes, in: scope, continuous: continuous)
                }, onEnd: draft.commit)
                .padding(.bottom, 4)
            }
            slider("Angle", base + ["gradient", "angle"], 0...360, step: 15, format: { "\(Int($0))°" }) { _ in gradient.angle }
        }

        HStack(spacing: 6) {
            StudioLabel("Picture", isSet: draft.isSet(base + ["image"], in: scope))
            if let image = background?.image {
                Text(image.file)
                    .font(theme.font(10))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button { pickImage(base) } label: { Image(systemName: "photo").frame(width: 14) }
                    .buttonStyle(PillButtonStyle())
                    .hoverTip("Choose another picture")
                    .accessibilityLabel("Choose another picture")
                Button { removeImage(base) } label: { Image(systemName: "xmark").frame(width: 14) }
                    .buttonStyle(PillButtonStyle())
                    .hoverTip("Remove the picture")
                    .accessibilityLabel("Remove the picture")
            } else {
                Spacer(minLength: 4)
                Button("Choose…") { pickImage(base) }.buttonStyle(PillButtonStyle())
            }
            ResetSlot(isSet: draft.isSet(base + ["image"], in: scope)) { draft.reset([base + ["image"]], in: scope) }
        }
        .frame(minHeight: 30)
        if let image = background?.image {
            slider("Opacity", base + ["image", "opacity"], 0...1, step: 0.05, format: percent) { _ in image.opacity }
            Button("Use its colors") { colorsFromImage(file: image.file) }
                .buttonStyle(.plain)
                .font(theme.font(11, .bold))
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
                .hoverTip("Deals the picture's colors onto the cards")
        }

        let pattern = background?.pattern
        StudioChoice(title: "Pattern", options: [""] + BlockBackground.Pattern.Kind.allCases.map(\.rawValue),
                     selection: pattern?.kind.rawValue ?? "",
                     label: { $0.isEmpty ? "None" : $0.capitalized + (BlockBackground.Pattern.Kind(rawValue: $0)?.isAnimated == true ? ", moving" : "") },
                     isSet: draft.isSet(base + ["pattern"], in: scope),
                     onChange: { kind in
                         if kind.isEmpty {
                             draft.turnOff(base + ["pattern"], resetTarget: "backgrounds.\(slot.rawValue).pattern", in: scope) {
                                 $0.backgrounds[slot]?.pattern != nil
                             }
                         } else {
                             draft.set(base + ["pattern", "type"], to: kind, in: scope)
                         }
                     },
                     onReset: { draft.reset([base + ["pattern"]], in: scope) })
        if let pattern {
            slider("Opacity", base + ["pattern", "opacity"], 0...1, step: 0.05, format: percent) { _ in pattern.opacity }
            slider("Spacing", base + ["pattern", "spacing"], 3...64) { _ in pattern.spacing }
            slider("Size", base + ["pattern", "size"], 0.5...16, step: 0.5, format: points) { _ in pattern.size }
            StudioChoice(title: "Fade", options: ["", "top", "bottom"], selection: pattern.fade?.rawValue ?? "",
                         label: { $0.isEmpty ? "None" : "Toward " + $0 },
                         isSet: draft.isSet(base + ["pattern", "fade"], in: scope),
                         onChange: { value in
                             if value.isEmpty { draft.set([(base + ["pattern", "fade"], nil)], in: scope) } else { draft.set(base + ["pattern", "fade"], to: value, in: scope) }
                         },
                         onReset: { draft.reset([base + ["pattern", "fade"]], in: scope) })
        }
    }

    @ViewBuilder
    private var shape: some View {
        slider("Corners", ["shape", "radius"], ResolvedTheme.radiusRange) { $0.radius }
        slider("Gap", ["shape", "gap"], ResolvedTheme.gapRange) { $0.gap }
        slider("Buttons", ["shape", "pill"], 0...25, format: { $0 >= 25 ? "Round" : points($0) },
               write: { $0 >= 25 ? 999 : $0 }) { min($0.pill, 25) }
    }

    @ViewBuilder
    private var type: some View {
        StudioChoice(title: "Text font", options: [""] + Self.fontFamilies, selection: resolved.textFont ?? "",
                     label: { $0.isEmpty ? "Built-in" : $0 },
                     isSet: draft.isSet(["fonts", "text"], in: scope),
                     onChange: { value in
                         if value.isEmpty { draft.set([(["fonts", "text"], nil)], in: scope) } else { draft.set(["fonts", "text"], to: value, in: scope) }
                     },
                     onReset: { draft.reset([["fonts", "text"]], in: scope) })
        StudioChoice(title: "Number font", options: [""] + Self.fontFamilies,
                     selection: draft.isSet(["fonts", "display"], in: scope) ? resolved.displayFont ?? "" : "",
                     label: { $0.isEmpty ? "Same as text" : $0 },
                     isSet: draft.isSet(["fonts", "display"], in: scope),
                     onChange: { value in
                         if value.isEmpty { draft.set([(["fonts", "display"], nil)], in: scope) } else { draft.set(["fonts", "display"], to: value, in: scope) }
                     },
                     onReset: { draft.reset([["fonts", "display"]], in: scope) })
        slider("Text size", ["typography", "scale"], ThemeTypography.scaleRange, step: 0.05, format: percent) { $0.typography.scale }
        slider("Number size", ["typography", "display-scale"], ThemeTypography.displayScaleRange, step: 0.05, format: percent) { $0.typography.displayScale }
        choice("Weight", ["typography", "weight"], ThemeTypography.Weight.allCases, current: resolved.typography.weight)
        choice("Number weight", ["typography", "display-weight"], ThemeTypography.DisplayWeight.allCases, current: resolved.typography.displayWeight)
        toggle("Even digits", ["typography", "tabular-numbers"], current: resolved.typography.tabularNumbers)
    }

    @ViewBuilder
    private var spacing: some View {
        choice("Density", ["spacing", "density"], ThemeSpacing.Density.allCases, current: resolved.spacing.density)
        slider("Padding", ["spacing", "padding"], ThemeSpacing.paddingRange) { $0.spacing.padding }
        slider("Inner gap", ["spacing", "item-gap"], ThemeSpacing.itemGapRange) { $0.spacing.itemGap }
    }

    @ViewBuilder
    private var borders: some View {
        choice("Style", ["borders", "style"], ThemeBorders.Style.allCases, current: resolved.borders.style)
        slider("Width", ["borders", "width"], ThemeBorders.widthRange, step: 0.5, format: points) { $0.borders.width }
        slider("Opacity", ["borders", "opacity"], ThemeBorders.opacityRange, step: 0.05, format: percent) { $0.borders.opacity }
        let options: [ThemeToken] = [.hairline, .text, ThemeToken.secondary, .accent, .coral, .mono, .lavender, .sky]
        let current: String = switch resolved.borders.color {
        case let .token(token): token.rawValue
        case let .color(color): color.hex
        }
        StudioChoice(title: "Color", options: options.map(\.rawValue) + (options.map(\.rawValue).contains(current) ? [] : [current]),
                     selection: current, label: { $0.hasPrefix("#") ? "Custom" : $0.capitalized },
                     isSet: draft.isSet(["borders", "color"], in: scope),
                     onChange: { draft.set(["borders", "color"], to: $0, in: scope) },
                     onReset: { draft.reset([["borders", "color"]], in: scope) })
    }

    @ViewBuilder
    private var effects: some View {
        choice("Shadow", ["effects", "shadow"], ThemeEffects.ShadowLevel.allCases, current: resolved.effects.shadow)
        choice("Material", ["effects", "material"], ThemeEffects.Material.allCases, current: resolved.effects.material)
        slider("Opacity", ["effects", "opacity"], ThemeEffects.opacityRange, step: 0.05, format: percent) { $0.effects.opacity }
        Button {
            withAnimation(theme.animation(0.18)) { moreEffects.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text(moreEffects ? "Fewer" : "More")
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(moreEffects ? 180 : 0))
            }
            .font(theme.font(11, .bold))
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if moreEffects {
            slider("Shadow size", ["effects", "shadow-radius"], ThemeEffects.shadowRadiusRange) { $0.effects.shadowRadius }
            slider("Shadow drop", ["effects", "shadow-y"], ThemeEffects.shadowYRange) { $0.effects.shadowY }
            slider("Shadow depth", ["effects", "shadow-opacity"], ThemeEffects.shadowOpacityRange, step: 0.05, format: percent) { $0.effects.shadowOpacity }
            slider("Blur", ["effects", "blur"], ThemeEffects.blurRange) { $0.effects.blur }
        }
    }

    @ViewBuilder
    private var motion: some View {
        choice("Style", ["motion", "preset"], ThemeMotion.Preset.allCases, current: resolved.motion.preset)
        slider("Duration", ["motion", "duration-scale"], ThemeMotion.durationScaleRange, step: 0.1,
               format: { String(format: "%.1f×", $0) }) { $0.motion.durationScale }
        toggle("Moving patterns", ["motion", "animated-patterns"], current: resolved.motion.animatedPatterns)
        toggle("Follow Reduce Motion", ["motion", "respect-reduce-motion"], current: resolved.motion.respectReduceMotion)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && resolved.motion.respectReduceMotion {
            Text("Reduce Motion is on in System Settings, so the panel holds still.")
                .font(theme.font(11))
                .foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var meters: some View {
        choice("Meter", ["meters", "style"], ThemeMeters.Style.allCases, current: resolved.meters.style)
        choice("Chart", ["meters", "chart-style"], ThemeMeters.ChartStyle.allCases, current: resolved.meters.chartStyle)
        slider("Thickness", ["meters", "thickness"], ThemeMeters.thicknessRange) { $0.meters.thickness }
        slider("Roundness", ["meters", "radius"], 0...10, format: { $0 >= 10 ? "Round" : points($0) },
               write: { $0 >= 10 ? 999 : $0 }) { min($0.meters.radius, 10) }
        slider("Track", ["meters", "track-opacity"], ThemeMeters.trackOpacityRange, step: 0.05, format: percent) { $0.meters.trackOpacity }
        toggle("Labels", ["meters", "show-labels"], current: resolved.meters.showLabels)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 6) {
            Menu {
                Button("Export JSON…", action: export)
                if burnFiles != nil {
                    Button("Export .burn…", action: exportBurn)
                }
                Divider()
                Button("Reset \(scope.title)") { draft.resetScope(scope) }
                    .disabled(!draft.hasLayer(scope))
                Button("Start from the built-in look") { draft.resetAll() }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 28, height: 26)
            .accessibilityLabel("More")
            Spacer(minLength: 0)
            Button(confirmingDiscard ? "Discard changes" : "Cancel", action: cancel)
                .buttonStyle(PillButtonStyle(destructive: confirmingDiscard))
            Button("Save as new", action: save)
                .buttonStyle(PillButtonStyle(prominent: true))
                .hoverTip("Saves a new theme file and turns it on. Nothing is overwritten")
        }
    }

    // MARK: Actions

    private func cancel() {
        guard !draft.edited || confirmingDiscard else {
            withAnimation(theme.animation(0.15)) { confirmingDiscard = true }
            Task {
                try? await Task.sleep(for: .seconds(3))
                withAnimation(theme.animation(0.15)) { confirmingDiscard = false }
            }
            return
        }
        withAnimation(theme.animation(0.2)) { store.closeStudio() }
    }

    private func save() {
        do {
            try withAnimation(theme.animation(0.2)) { try store.saveStudio() }
        } catch {
            message = error.localizedDescription
        }
    }

    static func exportName(for draft: ThemeDraft, in store: ThemeStore) -> String {
        ThemeStore.freeName(for: draft.name, in: store.directory)
    }

    private func export() {
        guard let url = StudioFiles.exportLocation(name: Self.exportName(for: draft, in: store)) else { return }
        do { try store.export(draft, to: url) } catch { message = error.localizedDescription }
    }

    private func exportBurn() {
        guard let burnFiles else { return }
        if burnFiles.exportThemeInteractive(themeId: nil, rawData: draft.data, name: draft.name, themeStore: store) {
            if let notice = burnFiles.lastNotice, !notice.omissions.isEmpty {
                message = "\(notice.title). \(notice.omissions.joined(separator: " "))"
            } else {
                message = nil
            }
        } else if let error = burnFiles.lastError {
            message = error
        }
    }

    private func shuffle() {
        var rng = SystemRandomNumberGenerator()
        let seed = resolved.color(.accent, dark: dark) ?? RGBA(hex: 0x808080)
        let source = palette.isEmpty ? ThemePalette.harmonies(from: seed, using: &rng) : palette
        draft.applyFills(ThemePalette.shuffle(source, locked: locked, using: &rng), in: scope)
    }

    private func colorsFromPicture() {
        guard let url = StudioFiles.chooseImage() else { return }
        takeColors(from: url)
    }

    private func colorsFromImage(file: String) {
        guard let url = draft.images[file] ?? draft.directory?.appendingPathComponent(file) else { return }
        takeColors(from: url)
    }

    /// Reads the picture here on the Mac; nothing leaves it.
    private func takeColors(from url: URL) {
        guard let image = ThemeStore.picture(at: url, maxPixels: 256),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            message = "Burn can't read that picture."
            return
        }
        let colors = ThemePalette.extract(from: cg)
        guard !colors.isEmpty else {
            message = "That picture has no colors to take."
            return
        }
        message = nil
        palette = colors
        shuffle()
    }

    private func pickImage(_ base: [String]) {
        guard let url = StudioFiles.chooseImage() else { return }
        let file = draft.addImage(url)
        draft.set(base + ["image", "file"], to: file, in: scope)
    }

    private func removeImage(_ base: [String]) {
        draft.turnOff(base + ["image"], resetTarget: "backgrounds.\(slot.rawValue).image", in: scope) {
            $0.backgrounds[slot]?.image != nil
        }
    }

    private func updatePreviewScreen() {
        store.previewScope = scope
        if case let .screen(id) = scope, ThemeScreenID.panel.contains(id) {
            store.previewScreen = id
        } else {
            store.previewScreen = nil
        }
    }

    private func paint(for paint: BlockBackground.Paint) -> RGBA {
        switch paint {
        case let .color(color): color
        case let .token(token): resolved.color(token, dark: dark) ?? RGBA(hex: 0x808080)
        }
    }

    // MARK: Rows

    private func slider(_ title: String, _ path: [String], _ range: ClosedRange<Double>, step: Double = 1,
                        format: @escaping (Double) -> String = points, write: ((Double) -> Double)? = nil,
                        read: (ResolvedTheme) -> Double) -> some View {
        StudioSlider(title: title, value: read(resolved), range: range, step: step, format: format,
                     isSet: draft.isSet(path, in: scope),
                     onChange: { draft.set(path, to: ThemeDraft.number(write?($0) ?? $0), in: scope, continuous: true) },
                     onEnd: draft.commit,
                     onReset: { draft.reset([path], in: scope) })
    }

    private func choice<Value: RawRepresentable & Hashable>(_ title: String, _ path: [String], _ options: [Value],
                                                            current: Value) -> some View where Value.RawValue == String {
        StudioChoice(title: title, options: options, selection: current, label: { $0.rawValue.capitalized },
                     isSet: draft.isSet(path, in: scope),
                     onChange: { draft.set(path, to: $0.rawValue, in: scope) },
                     onReset: { draft.reset([path], in: scope) })
    }

    private func toggle(_ title: String, _ path: [String], current: Bool) -> some View {
        StudioToggle(title: title, isOn: current, isSet: draft.isSet(path, in: scope),
                     onChange: { draft.set(path, to: $0, in: scope) },
                     onReset: { draft.reset([path], in: scope) })
    }
}

private func points(_ value: Double) -> String {
    value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
}

private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
