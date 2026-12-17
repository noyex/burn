import AppKit
import SwiftUI

/// The whole layout experience for one panel: the screen switcher, the current screen, and, while
/// editing, the editor bar, the widget library, the inspector and screen and profile settings.
///
/// The host supplies how widgets look (`content`) and what the Shelf screen shows (`shelf`).
/// Everything else (history, saving, keyboard, motion) lives here and in `LayoutEditorModel`.
struct LayoutWorkspaceView<Content: View, Shelf: View>: View {
    @Bindable var model: LayoutEditorModel
    /// Shows the pencil button next to the switcher. Hosts with their own entry point turn it off.
    var showsEditButton = true
    /// Caps the canvas height; taller screens scroll. `nil` lets the panel grow with the content.
    var maxCanvasHeight: CGFloat?
    /// Shows a specific screen (e.g. while Theme Studio previews its scope) without changing `model.currentScreenId`.
    var previewScreen: LayoutScreen? = nil
    /// Optional portable `.burn` export/import hooks supplied by the host panel.
    var burnActions: BurnLayoutEditorActions? = nil
    @ViewBuilder let content: (LayoutWidgetContext) -> Content
    @ViewBuilder let shelf: (ShelfSemantics) -> Shelf

    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var width: CGFloat = LayoutPanelWidth.narrow

    private var theme: Theme { panelTheme }
    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.24) }
    /// Wide panels show sheets beside the canvas instead of above it.
    private var sideBySide: Bool { model.sheet != nil && width >= 560 }

    private var activeScreen: LayoutScreen { previewScreen ?? model.screen }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.gap) {
            if model.isEditing, previewScreen == nil {
                LayoutEditorBar(model: model, burnActions: burnActions)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            LayoutScreenSwitcher(model: model, showsEditButton: showsEditButton && previewScreen == nil,
                                 displayedScreenId: activeScreen.id)
            if model.isEditing, let issue = model.saveIssue {
                Label(issue, systemImage: "info.circle")
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if sideBySide, previewScreen == nil {
                HStack(alignment: .top, spacing: theme.gap) {
                    screenBody.frame(maxWidth: .infinity)
                    sheetView.frame(width: min(280, width * 0.42))
                }
            } else {
                if model.sheet != nil, previewScreen == nil { sheetView }
                screenBody
            }
            if model.isEditing, previewScreen == nil, activeScreen.kind == .grid, !model.hiddenWidgets.isEmpty {
                LayoutHiddenTray(model: model)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottom) { toast }
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { width = geo.size.width }
                    .onChange(of: geo.size.width) { _, new in width = new }
            }
        }
        .focusable(model.isEditing)
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: .down, action: handleKey)
        .onChange(of: model.isEditing) { _, editing in if editing { focused = true } }
        .animation(motion, value: model.isEditing)
        .animation(motion, value: model.sheet)
        .animation(motion, value: activeScreen.id)
        .animation(motion, value: model.notice)
    }

    // MARK: Screen

    @ViewBuilder
    private var screenBody: some View {
        let screen = activeScreen
        Group {
            if screen.kind == .shelf {
                shelf(screen.shelf ?? .standard)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        if model.isEditing, previewScreen == nil {
                            theme.blockShape.strokeBorder(theme.text.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                                .allowsHitTesting(false)
                        }
                    }
            } else if screen.widgets.allSatisfy(\.hidden) {
                LayoutEmptyScreen(model: model)
            } else if let maxCanvasHeight {
                ScrollView(.vertical) { canvas(screen).padding(.vertical, 4) }
                    .scrollIndicators(.automatic)
                    .frame(maxHeight: maxCanvasHeight)
            } else {
                canvas(screen)
            }
        }
        .themeScope(screen.themeScope)
        .id(screen.id)
        .transition(.opacity)
        .simultaneousGesture(TapGesture().onEnded { if model.isEditing { focused = true } })
    }

    private func canvas(_ screen: LayoutScreen) -> some View {
        LayoutCanvas(screen: screen, model: previewScreen == nil ? model : nil, catalog: model.catalog, content: content)
    }

    // MARK: Sheets

    @ViewBuilder
    private var sheetView: some View {
        Group {
            switch model.sheet {
            case .library: LayoutLibrarySheet(model: model)
            case .inspector:
                if model.selection.count > 1 {
                    LayoutSelectionSheet(model: model)
                } else if let widget = model.selectedWidget {
                    LayoutInspectorSheet(model: model, widget: widget, burnActions: burnActions)
                        .id(widget.id)
                } else {
                    LayoutScreenSheet(model: model)
                }
            case .screen: LayoutScreenSheet(model: model)
            case .profiles: LayoutProfilesSheet(model: model, burnActions: burnActions)
            case nil: EmptyView()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .floating(.surface, in: theme.blockShape)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: Toast

    @ViewBuilder
    private var toast: some View {
        if let notice = model.notice {
            HStack(spacing: 10) {
                Text(notice.text)
                    .font(.brand(12))
                    .foregroundStyle(theme.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if notice.canUndo, model.canUndo {
                    Button("Undo") { model.undo() }
                        .buttonStyle(PillButtonStyle())
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, notice.canUndo ? 6 : 14)
            .padding(.vertical, 6)
            .floating(.surface, in: theme.pill)
            .padding(.bottom, 4)
            .id(notice.id)
            .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 8)))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
        }
    }

    // MARK: Keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard model.isEditing, model.renaming == nil else { return .ignored }
        if NSApp?.keyWindow?.firstResponder is NSTextView { return .ignored }
        let command = press.modifiers.contains(.command)
        let shift = press.modifiers.contains(.shift)
        switch press.key {
        case .escape:
            if model.interaction != nil { model.cancelInteraction() }
            else if model.sheet != nil { model.sheet = nil }
            else if !model.selection.isEmpty { model.select(nil) }
            else { model.endEditing() }
            return .handled
        case .upArrow, .downArrow, .leftArrow, .rightArrow:
            guard model.screen.kind == .grid else { return .ignored }
            if command {
                if press.key == .leftArrow || press.key == .rightArrow {
                    model.showAdjacentScreen(press.key == .leftArrow ? -1 : 1)
                    return .handled
                }
                return .ignored
            }
            if model.selection.isEmpty {
                model.selectNext()
                return .handled
            }
            let (dx, dy): (Int, Int) = switch press.key {
            case .upArrow: (0, -1)
            case .downArrow: (0, 1)
            case .leftArrow: (-1, 0)
            default: (1, 0)
            }
            if shift { model.resizeSelection(dw: dx, dh: dy) } else { model.nudge(dx: dx, dy: dy) }
            return .handled
        case .tab:
            model.selectNext(!shift)
            return .handled
        case .delete, .deleteForward:
            guard !model.selection.isEmpty else { return .ignored }
            model.remove()
            return .handled
        case .return:
            guard !model.selection.isEmpty else { return .ignored }
            model.sheet = .inspector
            return .handled
        default:
            break
        }
        // Undo and redo are the editor bar's keyboard shortcuts, so they aren't handled twice here.
        switch (press.characters.lowercased(), command, shift) {
        case ("d", true, _): model.duplicate()
        case ("g", true, false): model.groupSelection()
        case ("g", true, true): model.ungroup()
        case ("h", false, _): model.setHidden(true)
        case ("=", _, _), ("+", _, _): model.sheet = .library
        default: return .ignored
        }
        return .handled
    }
}

extension LayoutWorkspaceView where Shelf == LayoutShelfPlaceholder {
    /// A workspace whose Shelf screen shows a placeholder, for hosts without screenshots.
    init(
        model: LayoutEditorModel,
        showsEditButton: Bool = true,
        maxCanvasHeight: CGFloat? = nil,
        @ViewBuilder content: @escaping (LayoutWidgetContext) -> Content
    ) {
        self.init(model: model, showsEditButton: showsEditButton, maxCanvasHeight: maxCanvasHeight,
                  content: content, shelf: { LayoutShelfPlaceholder(semantics: $0) })
    }
}

/// Stand-in for the Shelf when the host doesn't pass its gallery.
struct LayoutShelfPlaceholder: View {
    let semantics: ShelfSemantics
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        VStack(spacing: 6) {
            Image(systemName: "photo.stack").font(.system(size: 20, weight: .semibold))
            Text("Screenshots you copy land here").font(.brand(12))
        }
        .foregroundStyle(theme.secondary)
        .frame(maxWidth: .infinity, minHeight: 120)
        .block(.neutral)
    }
}

// MARK: - Editor bar

/// Profile, undo, redo, reset and Done, shown above the switcher while editing.
struct LayoutEditorBar: View {
    let model: LayoutEditorModel
    var burnActions: BurnLayoutEditorActions? = nil
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        HStack(spacing: 6) {
            Button {
                model.sheet = model.sheet == .profiles ? nil : .profiles
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "person.crop.square").font(.system(size: 11, weight: .semibold))
                    Text(model.profile.name).font(.brand(12, .bold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
                }
                .foregroundStyle(theme.text)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(model.sheet == .profiles ? theme.neutralHover : theme.neutral, in: Bento.pill)
                .contentShape(Bento.pill)
            }
            .buttonStyle(PressStyle())
            .hoverTip("Profiles")
            .accessibilityLabel("Profile \(model.profile.name)")
            .accessibilityHint("Switch, add or rename profiles")
            .layoutPriority(-1)

            Spacer(minLength: 4)

            RoundIconButton(systemName: "arrow.uturn.backward", label: "Undo") { model.undo() }
                .disabled(!model.canUndo)
                .opacity(model.canUndo ? 1 : 0.4)
                .keyboardShortcut("z", modifiers: .command)
            RoundIconButton(systemName: "arrow.uturn.forward", label: "Redo") { model.redo() }
                .disabled(!model.canRedo)
                .opacity(model.canRedo ? 1 : 0.4)
                .keyboardShortcut("z", modifiers: [.command, .shift])
            Menu {
                if let burnActions {
                    Button("Import .burn…") { burnActions.importBurnFile(nil) }
                    Button("Export layout (.burn)…") { burnActions.exportLayout() }
                    Divider()
                }
                Button("Revert changes since editing started") { model.revertSession() }
                    .disabled(!model.hasSessionChanges)
                Button(model.canResetScreenToDefault ? "Reset this screen to default" : "Clear this screen") {
                    model.resetScreen()
                }
                .disabled(model.screen.kind == .shelf)
                Divider()
                Button("Reset every profile to default", role: .destructive) { model.resetEverything() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(theme.secondary)
                    .frame(width: 28, height: 28)
                    .background(theme.neutral, in: Bento.pill)
                    .contentShape(Bento.pill)
            }
            .menuStyle(.button)
            .buttonStyle(PressStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .hoverTip("Reset")
            .accessibilityLabel("Reset options")

            Button("Done") { model.endEditing() }
                .buttonStyle(PillButtonStyle(prominent: true))
                .keyboardShortcut(.return, modifiers: .command)
        }
    }
}

// MARK: - Screen switcher

/// Screens of the current profile as pills. While editing: add, rename by double click, reorder
/// by dragging, and a context menu for the rest.
struct LayoutScreenSwitcher: View {
    let model: LayoutEditorModel
    var showsEditButton = true
    var displayedScreenId: String? = nil

    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames: [String: CGRect] = [:]
    @State private var dragged: String?
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        let theme = panelTheme
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(model.switcherScreens) { screen in
                        pill(screen, theme: theme).id(screen.id)
                    }
                    if model.isEditing {
                        Button { model.addScreen() } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(theme.secondary)
                                .frame(width: 28, height: 28)
                                .background(theme.neutral, in: theme.pill)
                                .contentShape(theme.pill)
                        }
                        .buttonStyle(PressStyle())
                        .hoverTip("New screen")
                        .accessibilityLabel("New screen")
                    }
                }
                .padding(.vertical, 2)
                .coordinateSpace(.named("switcher"))
                .onPreferenceChange(PillFrameKey.self) { frames = $0 }
            }
            .scrollIndicators(.never)
            .mask {
                // Pills running past either edge fade out instead of being cut.
                LinearGradient(stops: [.init(color: Theme.mask.opacity(0), location: 0),
                                       .init(color: Theme.mask, location: 0.05),
                                       .init(color: Theme.mask, location: 0.95),
                                       .init(color: Theme.mask.opacity(0), location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .onAppear { proxy.scrollTo(displayedScreenId ?? model.currentScreenId, anchor: .center) }
            .onChange(of: displayedScreenId ?? model.currentScreenId) { _, id in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
            }

            if model.isEditing {
                RoundIconButton(systemName: "slider.horizontal.3", label: "Screen settings") {
                    model.sheet = model.sheet == .screen ? nil : .screen
                }
                if model.screen.kind == .grid {
                    Button {
                        model.sheet = model.sheet == .library ? nil : .library
                    } label: {
                        Label("Add", systemImage: "plus").labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityLabel("Add widget")
                    .hoverTip("Add a widget")
                }
            } else if showsEditButton {
                RoundIconButton(systemName: "square.and.pencil", label: "Edit layout") { model.beginEditing() }
            }
        }
    }

    @ViewBuilder
    private func pill(_ screen: LayoutScreen, theme: Theme) -> some View {
        let selected = screen.id == (displayedScreenId ?? model.currentScreenId)
        let hidden = model.isHidden(screen)
        if case .screen(screen.id) = model.renaming {
            LayoutRenameField(initial: screen.name, placeholder: "Screen name") { name in
                if let name { model.renameScreen(screen.id, to: name) } else { model.renaming = nil }
            }
            .frame(width: 130)
        } else {
            Button { model.showScreen(screen.id) } label: {
                HStack(spacing: 5) {
                    if let icon = screen.icon, NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil {
                        Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                    }
                    Text(screen.name).font(theme.font(12, selected ? .bold : .medium)).lineLimit(1)
                    if hidden {
                        Image(systemName: "eye.slash").font(.system(size: 9, weight: .semibold)).opacity(0.7)
                    }
                }
                .foregroundStyle(selected ? theme.base : theme.text)
                .opacity(hidden && !selected ? 0.55 : 1)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(selected ? theme.text : theme.neutral, in: theme.pill)
                .contentShape(theme.pill)
            }
            .buttonStyle(PressStyle())
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: PillFrameKey.self, value: [screen.id: geo.frame(in: .named("switcher"))])
                }
            }
            .offset(x: dragged == screen.id ? dragOffset : 0)
            .zIndex(dragged == screen.id ? 1 : 0)
            .simultaneousGesture(TapGesture(count: 2).onEnded { if model.isEditing { model.renaming = .screen(screen.id) } })
            .gesture(reorder(screen), including: model.isEditing ? .all : .subviews)
            .contextMenu { if model.isEditing { menu(screen) } else { Button("Edit layout") { model.beginEditing() } } }
            .accessibilityLabel(screen.name)
            .accessibilityValue(hidden ? "Hidden from the switcher" : "")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: "Rename") { model.beginEditing(); model.renaming = .screen(screen.id) }
        }
    }

    private func reorder(_ screen: LayoutScreen) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("switcher"))
            .onChanged { value in
                dragged = screen.id
                dragOffset = value.translation.width
            }
            .onEnded { value in
                defer {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        dragged = nil
                        dragOffset = 0
                    }
                }
                let screens = model.switcherScreens
                guard let from = screens.firstIndex(where: { $0.id == screen.id }),
                      let frame = frames[screen.id] else { return }
                let center = frame.midX + value.translation.width
                let to = screens.lastIndex { other in (frames[other.id]?.minX ?? .infinity) < center } ?? 0
                guard to != from else { return }
                // Offsets count every screen, hidden ones included.
                let all = model.profile.screens.map(\.id)
                guard let fromAll = all.firstIndex(of: screen.id), let toAll = all.firstIndex(of: screens[to].id) else { return }
                model.moveScreen(screen.id, by: toAll - fromAll)
            }
    }

    @ViewBuilder
    private func menu(_ screen: LayoutScreen) -> some View {
        Button("Rename") { model.renaming = .screen(screen.id) }
        Button("Settings…") {
            model.showScreen(screen.id)
            model.sheet = .screen
        }
        Button("Duplicate") { model.duplicateScreen(screen.id) }
        Divider()
        Button(model.isHidden(screen) ? "Show in switcher" : "Hide from switcher") {
            model.setScreenHidden(screen.id, !model.isHidden(screen))
        }
        Button("Open on this screen") { model.setDefaultScreen(screen.id) }
            .disabled(model.isDefault(screen))
        Divider()
        Button("Move left") { model.moveScreen(screen.id, by: -1) }
            .disabled(model.profile.screens.first?.id == screen.id)
        Button("Move right") { model.moveScreen(screen.id, by: 1) }
            .disabled(model.profile.screens.last?.id == screen.id)
        if model.canRemoveScreen(screen) {
            Divider()
            Button("Delete screen", role: .destructive) { model.removeScreen(screen.id) }
        }
    }
}

private struct PillFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A text field that commits on Return or when it loses focus, and cancels on Escape.
struct LayoutRenameField: View {
    let initial: String
    var placeholder = ""
    /// The new name, or nil when cancelled.
    let commit: (String?) -> Void

    @State private var text = ""
    @State private var done = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.brand(12, .bold))
            .foregroundStyle(theme.text)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(theme.raised, in: Bento.pill)
            .overlay { Bento.pill.strokeBorder(theme.text.opacity(0.5), lineWidth: 1) }
            .focused($focused)
            .onAppear {
                text = initial
                focused = true
            }
            .onSubmit { finish(text) }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { _, isFocused in if !isFocused { finish(text) } }
            .accessibilityLabel(placeholder)
    }

    private func finish(_ value: String?) {
        guard !done else { return }
        done = true
        commit(value)
    }
}

// MARK: - Hidden tray and empty screen

/// Hidden widgets of the current screen; click one to bring it back.
struct LayoutHiddenTray: View {
    let model: LayoutEditorModel
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Hidden").font(.brand(11, .bold)).foregroundStyle(theme.secondary)
                Spacer()
                if model.hiddenWidgets.count > 1 {
                    Button("Restore all") { model.restoreAllHidden() }
                        .buttonStyle(.plain)
                        .font(.brand(11, .bold))
                        .foregroundStyle(theme.text)
                }
            }
            LayoutFlow(spacing: 6) {
                ForEach(model.hiddenWidgets) { widget in
                    Button { model.setHidden(false, [widget.id]) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: widget.displaySymbol(catalog: model.catalog)).font(.system(size: 10, weight: .semibold))
                            Text(widget.displayTitle(catalog: model.catalog)).font(.brand(11)).lineLimit(1)
                            Image(systemName: "eye").font(.system(size: 9, weight: .semibold)).opacity(0.6)
                        }
                        .foregroundStyle(theme.text)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(theme.neutral, in: Bento.pill)
                        .contentShape(Bento.pill)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Restore \(widget.displayTitle(catalog: model.catalog))")
                }
            }
        }
    }
}

/// What an empty screen shows: one clear next step.
struct LayoutEmptyScreen: View {
    let model: LayoutEditorModel
    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme

    var body: some View {
        let theme = panelTheme
        VStack(spacing: 10) {
            Text(model.isEditing ? "This screen is empty" : "Nothing here yet")
                .font(.brand(13, .bold))
                .foregroundStyle(theme.text)
            Button(model.isEditing ? "Add a widget" : "Edit layout") {
                if !model.isEditing { model.beginEditing() }
                model.sheet = .library
            }
            .buttonStyle(PillButtonStyle(prominent: true))
            if model.isEditing, !model.hiddenWidgets.isEmpty {
                Text("Or bring back a hidden one below.").font(.brand(11)).foregroundStyle(theme.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 140)
        .background {
            Bento.blockShape.strokeBorder(theme.text.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
    }
}

/// Lays children out left to right, wrapping to new lines.
struct LayoutFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(width: width, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                let fitted = CGSize(width: min(size.width, bounds.width), height: size.height)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(fitted))
                x += fitted.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let w = min(size.width, width)
            if !current.indices.isEmpty, current.width + spacing + w > width {
                rows.append(current)
                current = Row()
            }
            current.width += (current.indices.isEmpty ? 0 : spacing) + w
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
