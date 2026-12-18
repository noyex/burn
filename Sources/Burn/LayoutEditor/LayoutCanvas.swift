import AppKit
import SwiftUI

/// Geometry of a grid screen at a given width. Pure, so drag math is tested without a window.
struct LayoutCanvasMetrics: Equatable, Sendable {
    let width: CGFloat
    let columns: Int
    let gap: CGFloat
    let rowUnit: LayoutRowUnit

    init(width: CGFloat, columns: Int = LayoutSchema.gridColumns, gap: CGFloat, rowUnit: LayoutRowUnit = .standard) {
        self.width = max(width, 1)
        self.columns = max(1, columns)
        self.gap = max(gap, 0)
        self.rowUnit = rowUnit
    }

    var rowHeight: CGFloat { Self.rowHeight(rowUnit) }

    /// The same grid laid out at another width.
    func with(width: CGFloat) -> LayoutCanvasMetrics {
        LayoutCanvasMetrics(width: width, columns: columns, gap: gap, rowUnit: rowUnit)
    }

    static func rowHeight(_ unit: LayoutRowUnit) -> CGFloat {
        switch unit {
        case .standard: 52
        case .compact: 38
        }
    }

    /// Columns the viewer shows at `width`: the full grid down to a narrow panel, then fewer,
    /// wider columns so text stays readable. The editor always edits the canonical 12.
    static func columns(forWidth width: CGFloat, editing: Bool) -> Int {
        if editing || width >= 250 { return LayoutSchema.gridColumns }
        return width >= 160 ? 6 : 4
    }

    var columnWidth: CGFloat { max((width - gap * CGFloat(columns - 1)) / CGFloat(columns), 1) }
    var columnStride: CGFloat { columnWidth + gap }
    var rowStride: CGFloat { rowHeight + gap }

    func rect(for frame: LayoutFrame) -> CGRect {
        CGRect(x: CGFloat(frame.x) * columnStride,
               y: CGFloat(frame.y) * rowStride,
               width: CGFloat(frame.w) * columnWidth + CGFloat(max(frame.w - 1, 0)) * gap,
               height: CGFloat(frame.h) * rowHeight + CGFloat(max(frame.h - 1, 0)) * gap)
    }

    func height(rows: Int) -> CGFloat {
        rows <= 0 ? 0 : CGFloat(rows) * rowHeight + CGFloat(rows - 1) * gap
    }

    /// Where a widget lands when dragged by `translation`: the nearest cell to its moved origin.
    func moving(_ origin: LayoutFrame, by translation: CGSize) -> LayoutFrame {
        let x = Int((CGFloat(origin.x) + translation.width / columnStride).rounded())
        let y = Int((CGFloat(origin.y) + translation.height / rowStride).rounded())
        return LayoutFrame(x: min(max(x, 0), columns - origin.w), y: max(y, 0), w: origin.w, h: origin.h)
    }

    /// Edges a resize handle drags.
    struct Edges: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let leading = Edges(rawValue: 1)
        static let trailing = Edges(rawValue: 2)
        static let bottom = Edges(rawValue: 4)
    }

    /// The frame after dragging `edges` by `translation`, snapped to whole cells, at least 1 by 1.
    func resizing(_ origin: LayoutFrame, edges: Edges, by translation: CGSize) -> LayoutFrame {
        var frame = origin
        let dx = Int((translation.width / columnStride).rounded())
        let dy = Int((translation.height / rowStride).rounded())
        if edges.contains(.trailing) {
            frame.w = min(max(origin.w + dx, 1), columns - origin.x)
        }
        if edges.contains(.leading) {
            let x = min(max(origin.x + dx, 0), origin.right - 1)
            frame.x = x
            frame.w = origin.right - x
        }
        if edges.contains(.bottom) {
            frame.h = max(origin.h + dy, 1)
        }
        return frame
    }
}

/// What the host's renderer gets for one widget.
struct LayoutWidgetContext {
    let widget: LayoutWidget
    let catalog: LayoutWidgetCatalog
    /// Size of the widget on screen, in points.
    let size: CGSize
    /// Cells it spans in the columns shown, which may be fewer than 12 in a narrow panel.
    let columns: Int
    let rows: Int
    let isEditing: Bool

    var title: String { widget.displayTitle(catalog: catalog) }
    var symbol: String { widget.displaySymbol(catalog: catalog) }
    var style: LayoutStyleToken { widget.style }

    enum SizeClass: Sendable {
        /// One row, or too narrow for more than a value.
        case small
        case medium
        case large
    }

    var sizeClass: SizeClass {
        if rows <= 1 || size.width < 120 { return .small }
        if size.width >= 260 && rows >= 2 || rows >= 3 { return .large }
        return .medium
    }
}

/// A grid screen: widgets placed on 12 columns, rendered by the host.
///
/// Pass a model to make it interactive: in edit mode, widgets drag (with the rest reflowing live
/// and a slot showing where it lands), resize from three edges, select, and take a context menu.
/// Without a model it is a plain read-only rendering, e.g. for thumbnails or previews.
struct LayoutCanvas<Content: View>: View {
    let screen: LayoutScreen
    var model: LayoutEditorModel?
    var catalog: LayoutWidgetCatalog
    @ViewBuilder let content: (LayoutWidgetContext) -> Content

    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = LayoutPanelWidth.narrow

    init(
        screen: LayoutScreen,
        model: LayoutEditorModel? = nil,
        catalog: LayoutWidgetCatalog? = nil,
        @ViewBuilder content: @escaping (LayoutWidgetContext) -> Content
    ) {
        self.screen = screen
        self.model = model
        self.catalog = catalog ?? model?.catalog ?? .standard()
        self.content = content
    }

    private var editing: Bool { model?.isEditing ?? false }
    private var interaction: LayoutEditorModel.Interaction? { editing ? model?.interaction : nil }

    private func metrics(_ width: CGFloat) -> LayoutCanvasMetrics {
        LayoutCanvasMetrics(width: width, columns: LayoutCanvasMetrics.columns(forWidth: width, editing: editing),
                            gap: panelTheme.gap, rowUnit: screen.grid.rowUnit)
    }

    /// Frames in the columns shown: canonical while editing, projected for narrow views.
    private func placements(columns: Int) -> (frames: [String: LayoutFrame], rows: Int) {
        let shown = interaction?.preview ?? screen
        let result = LayoutEngine.resolveResponsiveLayout(screen: shown, columns: columns)
        var frames = Dictionary(result.placements.map { ($0.widgetId, $0.frame) }, uniquingKeysWith: { a, _ in a })
        if let interaction, interaction.kind == .move {
            // The lifted widget stays anchored at its start; the slot shows where it lands.
            frames[interaction.widgetId] = interaction.origin
        }
        return (frames, result.totalRows)
    }

    var body: some View {
        let metrics = metrics(width)
        let placed = placements(columns: metrics.columns)
        let widgets = screen.widgets.filter { !$0.hidden && placed.frames[$0.id] != nil }
        let minRows = editing ? placed.rows + 2 : placed.rows
        let theme = panelTheme

        // Only the placement sizes the canvas: guides, the drop slot and group outlines are drawn
        // around it and must never feed back into the measured width.
        GridPlacement(frames: placed.frames, metrics: metrics, rows: minRows) {
            ForEach(widgets) { widget in
                tile(widget, metrics: metrics, frame: placed.frames[widget.id] ?? widget.frame)
                    .layoutValue(key: WidgetSlot.self, value: widget.id)
                    .zIndex(interaction?.widgetId == widget.id ? 2 : model?.isSelected(widget.id) == true ? 1 : 0)
            }
        }
        .background(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if editing {
                    GridGuides(metrics: metrics, rows: minRows, theme: theme)
                        .transition(.opacity)
                }
                if let interaction, let slot = slotFrame(interaction) {
                    let rect = metrics.rect(for: slot)
                    theme.blockShape
                        .fill(theme.text.opacity(0.08))
                        .overlay { theme.blockShape.strokeBorder(theme.text.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .accessibilityHidden(true)
                }
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            if editing, let model {
                GroupOutlines(screen: screen, frames: placed.frames, metrics: metrics, model: model, theme: theme)
            }
        }
        .frame(height: metrics.height(rows: minRows), alignment: .top)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(LayoutCanvasSpace.name))
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { width = geo.size.width }
                    .onChange(of: geo.size.width) { _, new in width = new }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if editing { model?.select(nil) } }
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: placed.frames)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: editing)
    }

    private func slotFrame(_ interaction: LayoutEditorModel.Interaction) -> LayoutFrame? {
        guard interaction.kind == .move else { return nil }
        return interaction.preview.widgets.first { $0.id == interaction.widgetId }?.frame
    }

    @ViewBuilder
    private func tile(_ widget: LayoutWidget, metrics: LayoutCanvasMetrics, frame: LayoutFrame) -> some View {
        let rect = metrics.rect(for: frame)
        let context = LayoutWidgetContext(widget: widget, catalog: catalog, size: rect.size, columns: frame.w,
                                          rows: frame.h, isEditing: editing)
        let scope = widget.themeScope(on: screen)
        if let model {
            LayoutTile(widget: widget, context: context, model: model, metrics: metrics, content: content)
                .themeScope(scope)
        } else {
            content(context)
                .frame(width: context.size.width, height: context.size.height)
                .clipped()
                .themeScope(scope)
                .accessibilityElement(children: .contain)
        }
    }
}

enum LayoutCanvasSpace {
    static let name = "layout-canvas"
}

private struct WidgetSlot: LayoutValueKey {
    static let defaultValue: String? = nil
}

/// Places each widget at its grid rectangle and proposes exactly that size.
private struct GridPlacement: Layout {
    let frames: [String: LayoutFrame]
    let metrics: LayoutCanvasMetrics
    let rows: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? metrics.width, height: metrics.height(rows: rows))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let live = metrics.with(width: bounds.width)
        for subview in subviews {
            guard let id = subview[WidgetSlot.self], let frame = frames[id] else { continue }
            let rect = live.rect(for: frame)
            subview.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: rect.width, height: rect.height))
        }
    }
}

/// Faint cells behind the widgets while editing, so the grid a widget snaps to is visible.
private struct GridGuides: View {
    let metrics: LayoutCanvasMetrics
    let rows: Int
    let theme: Theme

    var body: some View {
        Canvas { context, size in
            let live = metrics.with(width: size.width)
            let radius = min(theme.style.radius, 6)
            for row in 0..<max(rows, 1) {
                for column in 0..<live.columns {
                    let rect = live.rect(for: LayoutFrame(x: column, y: row, w: 1, h: 1))
                    context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(theme.text.opacity(0.03)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Dashed outline around each group's widgets with its name; drag the name to move the group.
private struct GroupOutlines: View {
    let screen: LayoutScreen
    let frames: [String: LayoutFrame]
    let metrics: LayoutCanvasMetrics
    let model: LayoutEditorModel
    let theme: Theme

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(screen.groups) { group in
                outline(group)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func outline(_ group: LayoutWidgetGroup) -> some View {
        let rects = group.widgetIds.compactMap { frames[$0] }.map(metrics.rect(for:))
        if let first = rects.first {
            let union = rects.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -3, dy: -3)
            theme.blockShape
                .strokeBorder(theme.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .frame(width: union.width, height: union.height)
                .offset(x: union.minX, y: union.minY)
                .allowsHitTesting(false)
            GroupHandle(group: group, model: model, metrics: metrics, theme: theme)
                .fixedSize()
                .offset(x: union.minX + 8, y: max(union.minY - 9, 0))
        }
    }
}

private struct GroupHandle: View {
    let group: LayoutWidgetGroup
    let model: LayoutEditorModel
    let metrics: LayoutCanvasMetrics
    let theme: Theme

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "square.on.square").font(.system(size: 9, weight: .semibold))
            Text(group.name).font(theme.font(10, .bold)).lineLimit(1)
        }
        .foregroundStyle(theme.base)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(theme.text, in: theme.pill)
        .contentShape(theme.pill.inset(by: -6))
        .onTapGesture { model.selectGroup(group.id) }
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named(LayoutCanvasSpace.name))
                .onChanged { value in
                    guard let anchor = group.widgetIds.first(where: { id in
                        model.screen.widgets.contains { $0.id == id && !$0.hidden }
                    }) else { return }
                    if model.interaction == nil { model.beginInteraction(.moveGroup(group.id), widgetId: anchor) }
                    guard let interaction = model.interaction else { return }
                    let target = metrics.moving(interaction.origin, by: value.translation)
                    model.updateInteraction(target: target, translation: value.translation)
                }
                .onEnded { _ in model.commitInteraction() }
        )
        .contextMenu {
            Button("Select group") { model.selectGroup(group.id) }
            Button("Ungroup") { model.ungroup(group.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Group \(group.name)")
        .accessibilityHint("Drag to move every widget in the group")
        .accessibilityAddTraits(.isButton)
    }
}

/// One widget on an interactive canvas: click action when viewing; select, drag, resize and a
/// context menu when editing.
private struct LayoutTile<Content: View>: View {
    let widget: LayoutWidget
    let context: LayoutWidgetContext
    let model: LayoutEditorModel
    let metrics: LayoutCanvasMetrics
    let content: (LayoutWidgetContext) -> Content

    @Environment(\.colorScheme) private var scheme
    @PanelTheme private var panelTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var pushedCursor = false

    private var editing: Bool { model.isEditing }
    private var selected: Bool { editing && model.isSelected(widget.id) }
    private var dragging: Bool { model.interaction?.widgetId == widget.id && model.interaction?.kind == .move }
    private var resizing: Bool { model.interaction?.widgetId == widget.id && model.interaction?.kind == .resize }
    private var clickable: Bool { !editing && widget.clickAction != .none }

    var body: some View {
        let theme = panelTheme
        let lifted = dragging
        content(context)
            .frame(width: context.size.width, height: context.size.height)
            .clipped()
            .allowsHitTesting(!editing)
            .overlay {
                if editing {
                    theme.blockShape
                        .strokeBorder(selected ? theme.text : theme.text.opacity(hovering ? 0.25 : 0),
                                      lineWidth: selected ? 2 : 1)
                        .padding(-2)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if model.spotlight == widget.id {
                    theme.blockShape.strokeBorder(theme.text.opacity(0.6), lineWidth: 2).padding(-2)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if editing, widget.locked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(theme.base)
                        .frame(width: 18, height: 18)
                        .background(theme.text, in: theme.pill)
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                if editing, selected, !widget.locked, model.selection.count == 1, !dragging {
                    ResizeHandles(widget: widget, model: model, metrics: metrics, theme: theme)
                }
            }
            .overlay(alignment: .bottom) {
                if resizing, let target = model.interaction?.target {
                    Text("\(target.w) × \(target.h)")
                        .font(theme.font(11, .bold))
                        .themeDigits(theme)
                        .foregroundStyle(theme.base)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(theme.text, in: theme.pill)
                        .padding(.bottom, 8)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(lifted && !reduceMotion ? 1.03 : 1)
            .shadow(color: lifted ? theme.shadow : .clear, radius: lifted ? 16 : 0, y: lifted ? 8 : 0)
            .offset(lifted ? model.interaction?.translation ?? .zero : .zero)
            .transaction { if lifted { $0.animation = nil } }
            .contentShape(theme.blockShape)
            .onHover { hovering = $0; updateCursor($0) }
            .onDisappear { updateCursor(false) }
            .onTapGesture {
                if editing {
                    let flags = NSEvent.modifierFlags
                    model.select(widget.id, extending: flags.contains(.shift) || flags.contains(.command))
                } else {
                    model.activate(widget)
                }
            }
            .gesture(moveGesture, including: editing ? .all : .subviews)
            .contextMenu { menu }
            .accessibilityElement(children: editing ? .ignore : .contain)
            .accessibilityLabel(editing ? context.title : "")
            .accessibilityValue(editing ? "\(widget.frame.w) columns, \(widget.frame.h) rows\(selected ? ", selected" : "")" : "")
            .accessibilityHint(editing ? "Arrow keys move it, Shift with arrows resizes it" : clickHint)
            .accessibilityAddTraits(editing || clickable ? .isButton : [])
            .accessibilityAction(named: "Duplicate") { model.duplicate([widget.id]) }
            .accessibilityAction(named: "Hide") { model.setHidden(true, [widget.id]) }
            .accessibilityAction(named: "Remove") { model.remove([widget.id]) }
    }

    private var clickHint: String {
        switch widget.clickAction {
        case .none: ""
        case .openScreen: "Opens another screen"
        case .openLink: "Opens a web page"
        case .refresh: "Refreshes it"
        case .copyValue: "Copies the value"
        case .showDetails: "Shows details"
        }
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(LayoutCanvasSpace.name))
            .onChanged { value in
                if model.interaction == nil { model.beginInteraction(.move, widgetId: widget.id) }
                guard let interaction = model.interaction, interaction.widgetId == widget.id else { return }
                model.updateInteraction(target: metrics.moving(interaction.origin, by: value.translation),
                                        translation: value.translation)
            }
            .onEnded { _ in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { model.commitInteraction() }
            }
    }

    /// Open hand over a draggable widget, pointing hand over a clickable one. Pushes and pops in pairs.
    private func updateCursor(_ inside: Bool) {
        if pushedCursor {
            NSCursor.pop()
            pushedCursor = false
        }
        let cursor: NSCursor? = editing ? (widget.locked ? nil : .openHand) : clickable ? .pointingHand : nil
        if inside, let cursor {
            cursor.push()
            pushedCursor = true
        }
    }

    @ViewBuilder
    private var menu: some View {
        if editing {
            LayoutWidgetMenu(widget: widget, model: model)
        } else {
            Button("Edit layout") {
                model.beginEditing()
                model.select(widget.id)
            }
        }
    }
}

/// Commands for a widget, shared by the context menu and the inspector's More menu.
struct LayoutWidgetMenu: View {
    let widget: LayoutWidget
    let model: LayoutEditorModel

    var body: some View {
        Button("Edit…") {
            if !model.isSelected(widget.id) { model.select(widget.id) }
            model.sheet = .inspector
        }
        Button("Duplicate") { model.duplicate(targets) }
        Button("Hide") { model.setHidden(true, targets) }
        Divider()
        if let group = model.group(of: widget.id) {
            Button("Ungroup \(group.name)") { model.ungroup(group.id) }
        } else {
            Button(targets.count > 1 ? "Group \(targets.count) widgets" : "Make a group") {
                if targets.count == 1 { model.select(widget.id) }
                model.groupSelection()
            }
        }
        if !model.transferTargets.isEmpty {
            Menu("Move to") {
                ForEach(model.transferTargets, id: \.profile.id) { entry in
                    Section(model.document.profiles.count > 1 ? entry.profile.name : "") {
                        ForEach(entry.screens) { screen in
                            Button(screen.name) { model.transfer(targets, toScreen: screen.id, inProfile: entry.profile.id) }
                        }
                    }
                }
            }
        }
        Button(widget.locked ? "Unlock" : "Lock in place") {
            model.update(widget.id) { $0.locked.toggle() }
        }
        Divider()
        Button("Remove", role: .destructive) { model.remove(targets) }
    }

    /// The whole selection when this widget is part of it, else just this widget.
    private var targets: [String] {
        model.isSelected(widget.id) && model.selection.count > 1 ? model.selection : [widget.id]
    }
}

/// Grab areas on the trailing edge, bottom edge and corner of the selected widget, plus the
/// leading edge. Bigger than they look, so they are easy to hit.
private struct ResizeHandles: View {
    let widget: LayoutWidget
    let model: LayoutEditorModel
    let metrics: LayoutCanvasMetrics
    let theme: Theme

    var body: some View {
        ZStack {
            ResizeHandleView(widget: widget, model: model, metrics: metrics, theme: theme,
                             edges: .trailing, alignment: .trailing, size: CGSize(width: 14, height: 34), cursor: .resizeLeftRight)
            ResizeHandleView(widget: widget, model: model, metrics: metrics, theme: theme,
                             edges: .leading, alignment: .leading, size: CGSize(width: 14, height: 34), cursor: .resizeLeftRight)
            ResizeHandleView(widget: widget, model: model, metrics: metrics, theme: theme,
                             edges: .bottom, alignment: .bottom, size: CGSize(width: 34, height: 14), cursor: .resizeUpDown)
            ResizeHandleView(widget: widget, model: model, metrics: metrics, theme: theme,
                             edges: [.trailing, .bottom], alignment: .bottomTrailing, size: CGSize(width: 20, height: 20), cursor: .crosshair)
        }
    }
}

private struct ResizeHandleView: View {
    let widget: LayoutWidget
    let model: LayoutEditorModel
    let metrics: LayoutCanvasMetrics
    let theme: Theme
    let edges: LayoutCanvasMetrics.Edges
    let alignment: Alignment
    let size: CGSize
    let cursor: NSCursor

    @State private var pushedCursor = false

    var body: some View {
        let corner = edges == [.trailing, .bottom]
        Group {
            if corner {
                Circle().fill(theme.text)
                    .overlay { Circle().strokeBorder(theme.base, lineWidth: 1.5) }
                    .frame(width: 10, height: 10)
            } else {
                Bento.pill.fill(theme.text)
                    .overlay { Bento.pill.strokeBorder(theme.base, lineWidth: 1) }
                    .frame(width: edges == .bottom ? 22 : 5, height: edges == .bottom ? 5 : 22)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .offset(x: alignment == .trailing || corner ? 7 : alignment == .leading ? -7 : 0,
                y: alignment == .bottom || corner ? 7 : 0)
        .onHover { updateCursor($0) }
        .onDisappear { updateCursor(false) }
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(LayoutCanvasSpace.name))
                .onChanged { value in
                    if model.interaction == nil { model.beginInteraction(.resize, widgetId: widget.id) }
                    guard let interaction = model.interaction else { return }
                    model.updateInteraction(target: metrics.resizing(interaction.origin, edges: edges, by: value.translation),
                                            translation: value.translation)
                }
                .onEnded { _ in model.commitInteraction() }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .accessibilityHidden(true)
    }

    private func updateCursor(_ inside: Bool) {
        if pushedCursor {
            NSCursor.pop()
            pushedCursor = false
        }
        if inside {
            cursor.push()
            pushedCursor = true
        }
    }
}
