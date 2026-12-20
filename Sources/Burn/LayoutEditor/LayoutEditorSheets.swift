import AppKit
import SwiftUI

// MARK: - Shared pieces

/// Title row of a sheet with a close button.
private struct SheetHeader: View {
    let title: String
    var symbol: String?
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.secondary)
            }
            Text(title).font(.brand(14, .bold)).foregroundStyle(theme.text).lineLimit(1)
            Spacer(minLength: 8)
            RoundIconButton(systemName: "xmark", label: "Close", size: 24, action: close)
                .keyboardShortcut(.cancelAction)
        }
    }
}

/// Small label above a control.
private struct FieldLabel: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.brand(11, .bold)).foregroundStyle(Theme(scheme).secondary)
    }
}

/// A row of choices as wrapping pills; the selected one is filled.
private struct ChoicePills<Value: Hashable>: View {
    let options: [Value]
    let selection: Value
    let title: (Value) -> String
    var symbol: ((Value) -> String?)?
    let pick: (Value) -> Void
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        LayoutFlow(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button { pick(option) } label: {
                    HStack(spacing: 4) {
                        if let name = symbol?(option) {
                            Image(systemName: name).font(.system(size: 10, weight: .semibold))
                        }
                        Text(title(option)).font(.brand(11.5, selected ? .bold : .medium)).lineLimit(1)
                    }
                    .foregroundStyle(selected ? theme.base : theme.text)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(selected ? theme.text : theme.neutral, in: Bento.pill)
                    .contentShape(Bento.pill)
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Text field on a neutral fill that commits on Return and when focus leaves.
private struct CommitField: View {
    let placeholder: String
    let value: String
    let commit: (String) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.brand(12))
            .foregroundStyle(theme.text)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(theme.neutral, in: Bento.smallShape)
            .overlay { Bento.smallShape.strokeBorder(theme.text.opacity(focused ? 0.35 : 0), lineWidth: 1) }
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { _, new in if !focused { text = new } }
            .onSubmit { commit(text) }
            .onChange(of: focused) { _, isFocused in if !isFocused, text != value { commit(text) } }
            .accessibilityLabel(placeholder)
    }
}

/// SF Symbol grid; the first cell clears the choice.
private struct SymbolGrid: View {
    let selection: String?
    let fallback: String
    let pick: (String?) -> Void
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 28, maximum: 34), spacing: 4)], spacing: 4) {
            cell(nil, symbol: fallback, theme: theme)
            ForEach(LayoutIconLibrary.symbols, id: \.self) { cell($0, symbol: $0, theme: theme) }
        }
    }

    private func cell(_ value: String?, symbol: String, theme: Theme) -> some View {
        let selected = value == selection
        return Button { pick(value) } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? theme.base : theme.text)
                .frame(width: 28, height: 28)
                .background(selected ? theme.text : theme.neutral, in: Bento.smallShape)
                .overlay(alignment: .bottomTrailing) {
                    if value == nil {
                        Text("A").font(.brand(7, .bold)).foregroundStyle(selected ? theme.base : theme.secondary).padding(2)
                    }
                }
                .contentShape(Bento.smallShape)
        }
        .buttonStyle(PressStyle())
        .hoverTip(value == nil ? "Automatic" : symbol)
        .accessibilityLabel(value == nil ? "Automatic icon" : symbol)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Fill swatches, one per style token, painted with the active theme.
private struct StyleSwatches: View {
    let selection: LayoutStyleToken
    let pick: (LayoutStyleToken) -> Void
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        LayoutFlow(spacing: 6) {
            ForEach(LayoutStyleToken.allCases) { token in
                let selected = token == selection
                Button { pick(token) } label: {
                    Text("Aa")
                        .font(.brand(11, .bold))
                        .foregroundStyle(theme.color(token.ink))
                        .frame(width: 34, height: 26)
                        .themedFill(token.fill, in: Bento.smallShape, theme: theme)
                        .overlay { Bento.smallShape.strokeBorder(theme.hairline, lineWidth: 1) }
                        .padding(2)
                        .overlay {
                            Bento.smallShape.strokeBorder(theme.text, lineWidth: selected ? 2 : 0)
                        }
                        .contentShape(Bento.smallShape)
                }
                .buttonStyle(PressStyle())
                .hoverTip(token.title)
                .accessibilityLabel(token.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// A themed menu button showing the current choice.
private struct MenuField<Items: View>: View {
    let title: String
    var symbol: String?
    @ViewBuilder let items: Items
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        Menu { items } label: {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.brand(12)).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
            }
            .foregroundStyle(theme.text)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(theme.neutral, in: Bento.smallShape)
            .contentShape(Bento.smallShape)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

/// A labelled switch row.
private struct SwitchRow: View {
    let title: String
    let isOn: Bool
    let set: @MainActor (Bool) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack {
            Text(title).font(.brand(12)).foregroundStyle(Theme(scheme).text)
            Spacer()
            Toggle(title, isOn: Binding(get: { isOn }, set: { set($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(minHeight: 28)
    }
}

/// Minus and plus around a number.
private struct StepperField: View {
    let title: String
    let value: Int
    let range: ClosedRange<Int>
    let set: (Int) -> Void
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        HStack(spacing: 6) {
            Text(title).font(.brand(12)).foregroundStyle(theme.text)
            Spacer(minLength: 4)
            RoundIconButton(systemName: "minus", label: "Less \(title.lowercased())", size: 24) { set(value - 1) }
                .disabled(value <= range.lowerBound)
                .opacity(value <= range.lowerBound ? 0.4 : 1)
            Text("\(value)").font(.brand(12, .bold)).monospacedDigit().foregroundStyle(theme.text)
                .frame(minWidth: 18)
                .contentTransition(.numericText(value: Double(value)))
            RoundIconButton(systemName: "plus", label: "More \(title.lowercased())", size: 24) { set(value + 1) }
                .disabled(value >= range.upperBound)
                .opacity(value >= range.upperBound ? 0.4 : 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue("\(value)")
    }
}

// MARK: - Library

/// Searchable, categorized list of widgets. Clicking one adds it in the first free spot.
struct LayoutLibrarySheet: View {
    let model: LayoutEditorModel

    @State private var query = ""
    @State private var category: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        let sections = model.catalog.search(query, category: category)
        VStack(alignment: .leading, spacing: 10) {
            SheetHeader(title: "Add a widget", symbol: "plus.square.on.square") { model.sheet = nil }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.secondary)
                TextField("Search widgets", text: $query)
                    .textFieldStyle(.plain)
                    .font(.brand(12))
                    .foregroundStyle(theme.text)
                    .focused($searchFocused)
                    .onSubmit { if let first = sections.first?.items.first { add(first) } }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(theme.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(theme.neutral, in: Bento.smallShape)

            ChoicePills(options: [nil] + model.catalog.categories.map(\.id), selection: category,
                        title: { id in id.flatMap { id in model.catalog.categories.first { $0.id == id }?.title } ?? "All" }) { picked in
                category = picked == category ? nil : picked
            }

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(sections, id: \.category.id) { section in
                        VStack(alignment: .leading, spacing: 4) {
                            if category == nil { FieldLabel(section.category.title).padding(.leading, 2) }
                            ForEach(section.items) { item in row(item, theme: theme) }
                        }
                    }
                    if sections.isEmpty {
                        Text("No widget matches \u{201C}\(query)\u{201D}")
                            .font(.brand(12))
                            .foregroundStyle(theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                }
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: 300)
        }
        .onAppear { searchFocused = true }
    }

    private func row(_ item: LayoutCatalogItem, theme: Theme) -> some View {
        let style = item.style ?? .neutral
        return Button { add(item) } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.color(style.ink))
                    .frame(width: 30, height: 30)
                    .themedFill(style.fill, in: Bento.smallShape, theme: theme)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.brand(12, .bold)).foregroundStyle(theme.text).lineLimit(1)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).font(.brand(11)).foregroundStyle(theme.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Text("\(item.width)×\(item.height)").font(.brand(10.5)).monospacedDigit().foregroundStyle(theme.secondary)
                Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(theme.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(LibraryRowStyle())
        .accessibilityLabel("Add \(item.title)")
        .accessibilityHint(item.subtitle)
    }

    private func add(_ item: LayoutCatalogItem) {
        model.add(item)
        model.sheet = nil
    }
}

/// Library rows highlight on hover, like a menu.
private struct LibraryRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LibraryRow(configuration: configuration)
    }

    private struct LibraryRow: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let theme = Theme(scheme)
            configuration.label
                .background((hovering ? theme.neutralHover : theme.neutral.opacity(0)), in: Bento.smallShape)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Inspector

/// Everything about one widget: title, icon, data, display, color, click action, size and commands.
struct LayoutInspectorSheet: View {
    let model: LayoutEditorModel
    let widget: LayoutWidget
    var burnActions: BurnLayoutEditorActions? = nil

    /// Shows the link field before a link is set, when the catalog suggests none.
    @State private var enteringLink = false
    @Environment(\.colorScheme) private var scheme

    private var catalog: LayoutWidgetCatalog { model.catalog }

    var body: some View {
        let theme = Theme(scheme)
        VStack(alignment: .leading, spacing: 12) {
            SheetHeader(title: widget.displayTitle(catalog: catalog), symbol: widget.displaySymbol(catalog: catalog)) {
                model.sheet = nil
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    titleSection
                    dataSection
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel("Display")
                        let displayOptions = catalog.displayStyles(for: widget.kind)
                        ChoicePills(options: displayOptions,
                                    selection: displayOptions.contains(widget.display) ? widget.display : .automatic,
                                    title: \.title, symbol: { $0.symbol }) { style in
                            model.update(widget.id) { $0.setOption(LayoutOptionKey.display, style == .automatic ? nil : .string(style.rawValue)) }
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel("Color")
                        StyleSwatches(selection: widget.style) { token in
                            model.update(widget.id) { $0.setStyle(token) }
                        }
                    }
                    clickSection
                    sizeSection
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel("Icon")
                        SymbolGrid(selection: widget.iconSymbol,
                                   fallback: catalog.sourceSymbol(widget.source) ?? catalog.kindSymbol(widget.kind)) { symbol in
                            model.update(widget.id) { $0.setOption(LayoutOptionKey.icon, symbol.map(LayoutOptionValue.string)) }
                        }
                    }
                }
                .padding(.trailing, 4)
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: 360)
            actions(theme: theme)
        }
    }

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel("Title")
            CommitField(placeholder: catalog.sourceTitle(widget.source) ?? catalog.kindTitle(widget.kind),
                        value: widget.title ?? "") { text in
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                model.update(widget.id) { $0.title = trimmed.isEmpty ? nil : trimmed }
            }
            SwitchRow(title: "Show title", isOn: widget.showsTitle) { show in
                model.update(widget.id) { $0.setOption(LayoutOptionKey.hideTitle, show ? nil : .bool(true)) }
            }
        }
    }

    @ViewBuilder
    private var dataSection: some View {
        let sources = catalog.sources(for: widget.kind)
        let current = catalog.sourceOption(widget.source)
        let spend = widget.kind == .spendSummary
        let metrics = spend ? LayoutWidgetCatalog.spendMetrics : catalog.metrics(for: widget.source)
        if !sources.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel("Shows")
                MenuField(title: current?.title ?? widget.source.targetId, symbol: current?.symbol) {
                    ForEach(sources) { option in
                        Button {
                            model.setSource(widget.id, option)
                        } label: {
                            if option.id == current?.id { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                        }
                    }
                }
                if !metrics.isEmpty {
                    // Spend widgets fall back to the source scope, the same as the panel does.
                    let stored = spend ? (widget.metric ?? widget.source.scope).flatMap(Period.init(rawValue:))?.rawValue : widget.metric
                    ChoicePills(options: metrics.map(\.id), selection: stored ?? metrics[0].id,
                                title: { id in metrics.first { $0.id == id }?.title ?? id }) { id in
                        model.update(widget.id) { $0.setOption(LayoutOptionKey.metric, !spend && id == metrics[0].id ? nil : .string(id)) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var clickSection: some View {
        let action = widget.clickAction
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel("When clicked")
            MenuField(title: action.kind.title) {
                ForEach(LayoutClickAction.Kind.allCases) { kind in
                    Button(kind.title) { setClick(kind) }
                }
            }
            switch action {
            case let .openScreen(id):
                ChoicePills(options: model.profile.screens.filter { $0.id != model.currentScreenId }.map(\.id), selection: id,
                            title: { sid in model.profile.screens.first { $0.id == sid }?.name ?? sid }) { sid in
                    model.update(widget.id) { $0.setClickAction(.openScreen(sid)) }
                }
            case let .openLink(url):
                linkEditor(current: url)
            default:
                if enteringLink { linkEditor(current: nil) }
            }
        }
    }

    @ViewBuilder
    private func linkEditor(current: URL?) -> some View {
        let theme = Theme(scheme)
        CommitField(placeholder: "https://", value: current?.absoluteString ?? "") { text in
            if let url = LayoutClickAction.safeLink(text) {
                enteringLink = false
                model.update(widget.id) { $0.setClickAction(.openLink(url)) }
            } else if !text.isEmpty {
                model.show("Links must start with https://", canUndo: false)
            }
        }
        if !catalog.links.isEmpty {
            LayoutFlow(spacing: 4) {
                ForEach(catalog.links) { option in
                    Button(option.title) { model.update(widget.id) { $0.setClickAction(.openLink(option.url)) } }
                        .buttonStyle(.plain)
                        .font(.brand(11))
                        .foregroundStyle(option.url == current ? theme.text : theme.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(theme.neutral, in: Bento.pill)
                }
            }
        }
    }

    private func setClick(_ kind: LayoutClickAction.Kind) {
        enteringLink = false
        let action: LayoutClickAction
        switch kind {
        case .none: action = .none
        case .showDetails: action = .showDetails
        case .refresh: action = .refresh
        case .copyValue: action = .copyValue
        case .openScreen:
            guard let target = model.profile.screens.first(where: { $0.id != model.currentScreenId }) else {
                model.show("Add another screen first.", canUndo: false)
                return
            }
            action = .openScreen(target.id)
        case .openLink:
            guard let url = catalog.links.first?.url else {
                enteringLink = true
                return
            }
            action = .openLink(url)
        }
        model.update(widget.id) { $0.setClickAction(action) }
    }

    private var sizeSection: some View {
        let constraints = LayoutEngine.effectiveConstraints(for: widget)
        return VStack(alignment: .leading, spacing: 4) {
            FieldLabel("Size")
            StepperField(title: "Width", value: widget.frame.w,
                         range: constraints.minW...(constraints.maxW ?? LayoutSchema.gridColumns)) { w in
                model.setSize(widget.id, w: w, h: widget.frame.h)
            }
            StepperField(title: "Height", value: widget.frame.h, range: constraints.minH...(constraints.maxH ?? 12)) { h in
                model.setSize(widget.id, w: widget.frame.w, h: h)
            }
            SwitchRow(title: "Lock in place", isOn: widget.locked) { locked in
                model.update(widget.id) { $0.locked = locked }
            }
        }
    }

    private func actions(theme: Theme) -> some View {
        HStack(spacing: 6) {
            RoundIconButton(systemName: "plus.square.on.square", label: "Duplicate") { model.duplicate([widget.id]) }
            RoundIconButton(systemName: "eye.slash", label: "Hide") { model.setHidden(true, [widget.id]) }
            Menu {
                LayoutWidgetMenu(widget: widget, model: model)
                if let burnActions {
                    Divider()
                    Button("Export tile style (.burn)…") { burnActions.exportTileStyle(widget) }
                    Button("Import tile style (.burn)…") {
                        burnActions.importBurnFile(BurnTileTarget(
                            profileId: model.profile.id,
                            screenId: model.screen.id,
                            widgetId: widget.id
                        ))
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(theme.text)
                    .frame(width: 28, height: 28)
                    .background(theme.neutral, in: Bento.pill)
                    .contentShape(Bento.pill)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .hoverTip("More")
            .accessibilityLabel("More")
            Spacer(minLength: 4)
            Button("Remove") { model.remove([widget.id]) }.buttonStyle(PillButtonStyle(destructive: true))
        }
    }
}

/// Commands for several selected widgets at once.
struct LayoutSelectionSheet: View {
    let model: LayoutEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeader(title: "\(model.selection.count) widgets", symbol: "square.on.square") { model.sheet = nil }
            LayoutFlow(spacing: 6) {
                Button("Group") { model.groupSelection() }.buttonStyle(PillButtonStyle())
                Button("Duplicate") { model.duplicate() }.buttonStyle(PillButtonStyle())
                Button("Hide") { model.setHidden(true) }.buttonStyle(PillButtonStyle())
                if !model.transferTargets.isEmpty {
                    Menu("Move to") {
                        ForEach(model.transferTargets, id: \.profile.id) { entry in
                            Section(model.document.profiles.count > 1 ? entry.profile.name : "") {
                                ForEach(entry.screens) { screen in
                                    Button(screen.name) { model.transfer(toScreen: screen.id, inProfile: entry.profile.id) }
                                }
                            }
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(PillButtonStyle())
                    .fixedSize()
                }
                Button("Remove") { model.remove() }.buttonStyle(PillButtonStyle(destructive: true))
            }
            StyleSwatches(selection: commonStyle) { token in
                model.updateMany(model.selection) { $0.setStyle(token) }
            }
        }
    }

    private var commonStyle: LayoutStyleToken {
        let styles = Set(model.selection.compactMap { id in model.screen.widgets.first { $0.id == id }?.style })
        return styles.count == 1 ? styles.first! : .neutral
    }
}

// MARK: - Screen settings

/// Name, icon, visibility, density, packing and panel width; Shelf options on the Shelf.
struct LayoutScreenSheet: View {
    let model: LayoutEditorModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let screen = model.screen
        let theme = Theme(scheme)
        VStack(alignment: .leading, spacing: 12) {
            SheetHeader(title: "Screen", symbol: screen.icon) { model.sheet = nil }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel("Name")
                        CommitField(placeholder: "Screen name", value: screen.name) { model.renameScreen(screen.id, to: $0) }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        SwitchRow(title: "Show in switcher", isOn: !model.isHidden(screen)) {
                            model.setScreenHidden(screen.id, !$0)
                        }
                        SwitchRow(title: "Open on this screen", isOn: model.isDefault(screen)) { on in
                            if on { model.setDefaultScreen(screen.id) }
                        }
                        .disabled(model.isDefault(screen))
                    }
                    if screen.kind == .grid {
                        VStack(alignment: .leading, spacing: 6) {
                            FieldLabel("Density")
                            ChoicePills(options: LayoutRowUnit.allCases, selection: screen.grid.rowUnit,
                                        title: { $0 == .standard ? "Roomy" : "Compact" }) { model.setRowUnit($0) }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            FieldLabel("Arrangement")
                            ChoicePills(options: LayoutPackingMode.allCases, selection: screen.grid.packing,
                                        title: { $0 == .vertical ? "Fill gaps" : "Free" }) { model.setPacking($0) }
                            Text(screen.grid.packing == .vertical
                                 ? "Widgets slide up to fill empty space."
                                 : "Widgets stay where you drop them, gaps included.")
                                .font(.brand(11)).foregroundStyle(theme.secondary)
                        }
                    } else {
                        shelfSection(screen.shelf ?? .standard)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel("Panel width")
                        ChoicePills(options: LayoutPanelWidth.presets, selection: model.panelWidth,
                                    title: LayoutPanelWidth.title) { model.setPanelWidth($0) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        FieldLabel("Icon")
                        SymbolGrid(selection: screen.icon, fallback: "square.grid.2x2") { model.setScreenIcon(screen.id, $0) }
                    }
                }
                .padding(.trailing, 4)
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: 320)
            HStack(spacing: 6) {
                Button("Duplicate") { model.duplicateScreen(screen.id) }.buttonStyle(PillButtonStyle())
                    .disabled(screen.kind == .shelf)
                Spacer()
                if model.canRemoveScreen(screen) {
                    Button("Delete screen") { model.removeScreen(screen.id) }.buttonStyle(PillButtonStyle(destructive: true))
                }
            }
        }
    }

    private func shelfSection(_ shelf: ShelfSemantics) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel("Shelf")
            SwitchRow(title: "Save copied screenshots", isOn: shelf.captureEnabled) { on in model.updateShelf { $0.captureEnabled = on } }
            SwitchRow(title: "Open expanded", isOn: shelf.expanded) { on in model.updateShelf { $0.expanded = on } }
            SwitchRow(title: "Show actions below", isOn: shelf.showFooterActions) { on in model.updateShelf { $0.showFooterActions = on } }
            FieldLabel("Keep screenshots").padding(.top, 4)
            ChoicePills(options: [1, 7, 30, 0], selection: shelf.retentionDays,
                        title: { $0 == 0 ? "Until cleared" : $0 == 1 ? "1 day" : "\($0) days" }) { days in
                model.updateShelf { $0.retentionDays = days }
            }
        }
    }
}

// MARK: - Profiles

/// Switch, add, rename, order, default and delete profiles.
struct LayoutProfilesSheet: View {
    let model: LayoutEditorModel
    var burnActions: BurnLayoutEditorActions? = nil
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        VStack(alignment: .leading, spacing: 10) {
            SheetHeader(title: "Profiles", symbol: "person.crop.square") { model.sheet = nil }
            Text("Each profile has its own screens. Switch when your work changes.")
                .font(.brand(11)).foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 2) {
                ForEach(Array(model.document.profiles.enumerated()), id: \.element.id) { index, profile in
                    row(profile, index: index, theme: theme)
                }
            }
            Menu {
                ForEach(LayoutEditorOps.ProfileTemplate.allCases) { template in
                    Button(template.title) { model.addProfile(template: template) }
                }
            } label: {
                Label("New profile", systemImage: "plus")
            }
            .menuStyle(.button)
            .buttonStyle(PillButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    @ViewBuilder
    private func row(_ profile: LayoutProfile, index: Int, theme: Theme) -> some View {
        let current = profile.id == model.currentProfileId
        let isDefault = profile.id == model.defaultProfileId
        HStack(spacing: 8) {
            if case .profile(profile.id) = model.renaming {
                LayoutRenameField(initial: profile.name, placeholder: "Profile name") { name in
                    if let name { model.renameProfile(profile.id, to: name) } else { model.renaming = nil }
                }
            } else {
                Button { model.showProfile(profile.id) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: current ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(current ? theme.text : theme.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(profile.name).font(.brand(12, current ? .bold : .medium)).foregroundStyle(theme.text).lineLimit(1)
                            Text(isDefault ? "Opens with Burn · \(profile.screens.count) screens" : "\(profile.screens.count) screens")
                                .font(.brand(10.5)).foregroundStyle(theme.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .simultaneousGesture(TapGesture(count: 2).onEnded { model.renaming = .profile(profile.id) })
                .accessibilityAddTraits(current ? .isSelected : [])
                Menu {
                    Button("Rename") { model.renaming = .profile(profile.id) }
                    Button("Duplicate") {
                        model.showProfile(profile.id)
                        model.addProfile(named: "\(profile.name) Copy", template: .duplicate)
                    }
                    Button("Open Burn with this profile") { model.setDefaultProfile(profile.id) }
                        .disabled(isDefault)
                    Menu("Theme") {
                        let active = profile.themeRef?.themeId
                        Button { model.setProfileTheme(nil, for: profile.id) } label: {
                            Text(active == nil ? "✓ Follow app theme" : "Follow app theme")
                        }
                        Button { model.setProfileTheme("default", for: profile.id) } label: {
                            Text(active == "default" ? "✓ Default" : "Default")
                        }
                        if !ThemeStore.shared.available.isEmpty {
                            Divider()
                            ForEach(ThemeStore.shared.available) { entry in
                                Button { model.setProfileTheme(entry.id, for: profile.id) } label: {
                                    Text(active == entry.id ? "✓ \(entry.title)" : entry.title)
                                }
                            }
                        }
                    }
                    if let burnActions {
                        Divider()
                        Button("Export profile with theme (.burn)…") { burnActions.exportProfile(profile, true) }
                        Button("Export profile only (.burn)…") { burnActions.exportProfile(profile, false) }
                    }
                    Divider()
                    Button("Move up") { model.moveProfile(profile.id, by: -1) }.disabled(index == 0)
                    Button("Move down") { model.moveProfile(profile.id, by: 1) }
                        .disabled(index == model.document.profiles.count - 1)
                    if model.document.profiles.count > 1 {
                        Divider()
                        Button("Delete profile", role: .destructive) { model.removeProfile(profile.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(theme.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("\(profile.name) options")
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 40)
        .background(current ? theme.neutral : theme.neutral.opacity(0), in: Bento.smallShape)
    }
}
