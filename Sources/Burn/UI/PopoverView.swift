import SwiftUI

/// The see-through canvas the window gives the content, and where the menu bar icon sits along
/// it. The content hangs centered under the icon and moves itself when its width changes.
@MainActor @Observable
final class PanelCanvas {
    /// Room for the widest and tallest the content can get; the window never resizes while open.
    static let maxSize = CGSize(width: PopoverView.maxContentWidth + Bento.shadowInset.leading + Bento.shadowInset.trailing,
                                height: 880)
    var width = maxSize.width
    var height = maxSize.height
    var anchorX = maxSize.width / 2
}

struct PopoverView: View {
    let model: AppModel
    let canvas: PanelCanvas
    @State private var showingSettings: Bool
    @State private var pickingTheme: Bool
    @State private var managingAccounts = false
    @State private var showingProxy: Bool
    @State private var customizingBar: Bool
    @State private var showingBurnFiles: Bool
    @State private var selection: Set<URL> = []
    @State private var confirmingClear = false
    @State private var copiedSelection = false
    @State private var copiedShare = false
    @State private var hoveringShare = false
    @State private var resetTasks: [String: Task<Void, Never>] = [:]
    @State private var cardFrames: [ProviderID: CGRect] = [:]
    @State private var dragging: ProviderID?
    @State private var dragLocation: CGPoint = .zero
    @State private var grabOffset: CGSize = .zero
    @State private var lastSwap: ProviderID?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @PanelTheme private var theme

    init(model: AppModel, canvas: PanelCanvas, previewConfig: PreviewConfiguration? = nil) {
        self.model = model
        self.canvas = canvas
        let page = previewConfig?.initialSettingsPage
        _showingSettings = State(initialValue: page != nil)
        _pickingTheme = State(initialValue: page == .themes)
        _showingProxy = State(initialValue: page == .proxy)
        _customizingBar = State(initialValue: page == .menuBar)
        _showingBurnFiles = State(initialValue: page == .burnFiles)
    }
    private static let usageWidth: CGFloat = 304
    static let expandedWidth: CGFloat = 644
    /// Settings beside the widest layout panel.
    static let maxContentWidth = usageWidth + previewGap + LayoutPanelWidth.maximum
    /// Doesn't depend on the tab, so the shelf keeps its grid while it fades out.
    private var shelfWidth: CGFloat { model.settings.shelfExpanded ? Self.expandedWidth : Self.usageWidth }
    /// Width of the blocks; the panel adds room for their shadows around it.
    private var width: CGFloat {
        if model.burnFiles.hasActivePresentation { return 340 }
        if showingSettings { return previewShown ? Self.usageWidth + Self.previewGap + previewWidth : Self.usageWidth }
        if let layout = model.layout { return layoutWidth(layout) }
        return model.settings.tab == .shelf ? shelfWidth : Self.usageWidth
    }
    private var previewWidth: CGFloat {
        if let layout = model.layout {
            return layoutWidth(layout, screen: studioPreviewScreen)
        }
        return classicPreviewTab == .shelf ? shelfWidth : Self.usageWidth
    }

    /// The screen Theme Studio edits in layout mode, or nil to stay on the current screen.
    private var studioPreviewScreen: LayoutScreen? {
        model.layout?.screen(for: ThemeStore.shared.previewScope)
    }

    /// The tab Theme Studio edits in classic mode, else the tab the user came from.
    private var classicPreviewTab: PopoverTab {
        switch ThemeStore.shared.previewScreen {
        case .dashboard?: .dashboard
        case .usage?: .usage
        case .system?: .system
        case .shelf?: .shelf
        default: model.settings.tab
        }
    }

    /// The active layout profile's own theme override, if any.
    private var activeProfilePresentation: ThemePresentation? {
        model.layout.flatMap { ThemeStore.shared.presentation(for: $0.profile.themeRef) }
    }

    /// The profile's panel width; an expanded Shelf screen grows to the wide preset.
    private func layoutWidth(_ layout: LayoutEditorModel, screen: LayoutScreen? = nil) -> CGFloat {
        let base = CGFloat(LayoutPanelWidth.clamp(layout.panelWidth))
        let shown = screen ?? layout.screen
        if shown.kind == .shelf, shown.shelf?.expanded == true { return max(base, Self.expandedWidth) }
        return base
    }
    /// While a theme is being picked, the panel stands next to Settings as a live preview.
    private var previewShown: Bool { showingSettings && pickingTheme }
    private static let previewGap: CGFloat = 14
    /// Left edge of the content on the canvas: centered under the icon, kept on screen. Comes
    /// from the same state as `width`, so the two animate in step.
    private var contentX: CGFloat {
        let total = width + Bento.shadowInset.leading + Bento.shadowInset.trailing
        return min(max(canvas.anchorX - total / 2, 0), max(canvas.width - total, 0))
    }

    var body: some View {
        let visible = model.popoverVisible
        let importPresented = model.burnFiles.hasActivePresentation
        ZStack(alignment: .topLeading) {
            if showingSettings {
                HStack(alignment: .top, spacing: Self.previewGap) {
                    SettingsView(model: model, onBack: {
                        withAnimation(.snappy(duration: 0.25)) { showingSettings = false }
                    }, onArrange: {
                        withAnimation(.snappy(duration: 0.25)) {
                            showingSettings = false
                            pickingTheme = false
                            showingProxy = false
                            customizingBar = false
                            showingBurnFiles = false
                            model.openLayoutEditor()
                        }
                    }, pickingTheme: $pickingTheme, managingAccounts: $managingAccounts,
                       showingProxy: $showingProxy, customizingBar: $customizingBar,
                       showingBurnFiles: $showingBurnFiles,
                       maxBodyHeight: settingsScrollMaxHeight)
                    .environment(\.panelBodyMaxHeight, settingsScrollMaxHeight)
                    .block(.surface)
                    .frame(width: Self.usageWidth)
                    if previewShown {
                        VStack(alignment: .leading, spacing: Bento.gap) {
                            if let layout = model.layout {
                                layoutWorkspace(layout, previewScreen: studioPreviewScreen)
                                if remoteShown { remoteCard }
                            } else {
                                let previewTab = classicPreviewTab
                                IconSwitcher(selection: .constant(previewTab)).padding(.bottom, 2)
                                switch previewTab {
                                case .dashboard:
                                    accountScrollable { DashboardView(model: model, visible: model.popoverVisible) {} }
                                        .themeScope(.init(screen: .dashboard))
                                case .usage:
                                    VStack(alignment: .leading, spacing: usageGap) { usage }
                                        .themeScope(.init(screen: .usage))
                                case .system:
                                    systemTab
                                        .themeScope(.init(screen: .system))
                                case .shelf:
                                    ShelfView(shelf: model.shelf, width: shelfWidth,
                                              columns: model.settings.shelfExpanded ? 4 : 2,
                                              maxHeight: model.settings.shelfExpanded ? 560 : 380,
                                              selection: .constant([]))
                                        .themeScope(.init(screen: .shelf))
                                }
                            }
                        }
                        .frame(width: previewWidth)
                        // What Theme Studio is editing or the pointer rests on, else the profile's theme.
                        .environment(\.themePresentation, ThemeStore.shared.preview ?? activeProfilePresentation)
                        .environment(\.colorScheme, previewScheme)
                        // Only there to be looked at.
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: -12)))
                    }
                }
                .frame(width: importPresented ? 0 : nil, height: importPresented ? 0 : nil)
                .opacity(importPresented ? 0 : 1)
                .allowsHitTesting(!importPresented)
                .accessibilityHidden(importPresented)
                .transition(tabTransition)
            } else if !importPresented, let layout = model.layout, let detail = model.layoutDetail {
                groupDetail(detail, layout: layout)
                    .environment(\.themePresentation, activeProfilePresentation)
                    .environment(\.colorScheme, activePanelScheme)
                    .transition(tabTransition)
            } else if !importPresented, let layout = model.layout {
                layoutMain(layout)
                    .environment(\.themePresentation, activeProfilePresentation)
                    .environment(\.colorScheme, activePanelScheme)
                    .transition(tabTransition)
            } else if !importPresented {
                main.transition(tabTransition)
            }
            if importPresented {
                BurnImportPreviewView(model: model)
                    .block(.surface)
                    .frame(width: 340)
                    .transition(tabTransition)
            }
        }
        .frame(width: width)
        .environment(\.colorScheme, panelScheme)
        // Nearly invisible, but catches clicks in the gaps between blocks so they don't
        // fall through to the window below and close the panel.
        .background(Theme.hitArea)
        .padding(Bento.shadowInset)
        .fixedSize(horizontal: false, vertical: true)
        .hoverTipHost()
        .foregroundStyle(theme.text)
        // Grows out of the menu bar icon; only animates in, the panel fades itself out.
        .scaleEffect(visible || reduceMotion ? 1 : 0.96, anchor: .top)
        .opacity(visible ? 1 : 0)
        .animation(visible ? .easeOut(duration: 0.2) : nil, value: visible)
        .offset(x: contentX)
        // Under Reduce Motion the content changes place and size without sliding there.
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: contentX)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Animated theme patterns stand still while the panel is closed.
        .environment(\.patternsMoving, visible)
        // Reads every couple of seconds only while a screen with readings is visible (including
        // the Theme Studio preview; demo sandboxes pin the monitor so live polling stays off).
        .onChange(of: visible && readingsShown, initial: true) { _, live in
            model.system.setLive(live)
        }
        .onChange(of: visible && remoteShown, initial: true) { _, live in
            model.remote.setLive(live)
        }
        .onChange(of: visible) { _, visible in
            // The panel opens on the usage page again, never in settings or the theme picker,
            // and with no half-made shelf selection, like the Windows panel.
            guard !visible else { return }
            var instant = Transaction()
            instant.disablesAnimations = true
            ThemeStore.shared.clearHover()
            withTransaction(instant) {
                showingSettings = false
                pickingTheme = false
                managingAccounts = false
                showingProxy = false
                customizingBar = false
                showingBurnFiles = false
                selection = []
                confirmingClear = false
                if model.layout?.isEditing == true { model.layout?.endEditing() }
                model.layoutDetail = nil
            }
        }
        .onChange(of: layoutCatalog, initial: true) { _, catalog in
            if let catalog { model.layout?.catalog = catalog }
        }
        .onChange(of: layoutThemeScopes, initial: true) { _, scopes in
            ThemeStore.shared.registerScopes(scopes, from: "layout")
        }
        .onDisappear {
            ThemeStore.shared.registerScopes([], from: "layout")
        }
    }

    /// Rebuilt from live accounts, so names, groups and limit windows in the editor stay current.
    private var layoutCatalog: LayoutWidgetCatalog? { model.layout == nil ? nil : model.panelWidgetCatalog }
    /// Real screens and widgets of the active layout profile offered to Theme Studio's scope picker.
    private var layoutThemeScopes: [ThemeStudioScope] { model.layout?.themeStudioScopes ?? [] }

    /// Space between the Usage cards: the draft's while the preview next to Settings shows one.
    private var usageGap: CGFloat {
        let look = (previewShown ? ThemeStore.shared.preview?.look : nil) ?? ThemeStore.shared.theme
        return look.resolved(screen: .usage).gap
    }

    /// Scrollable height cap for Settings and its subpages so the pinned header and footer never clip
    /// past the canvas or screen bounds.
    private var settingsScrollMaxHeight: CGFloat {
        let chrome = Bento.shadowInset.top + Bento.shadowInset.bottom + 104
        return max(320, min(640, canvas.height - chrome))
    }

    /// Day or night when the user picked one for Burn, else the system's.
    private var panelScheme: ColorScheme { ThemeStore.shared.appearance.scheme ?? scheme }
    /// Profile appearance override when a layout profile specifies one.
    private var activePanelScheme: ColorScheme { model.layout?.profile.themeRef?.appearance?.colorScheme ?? panelScheme }
    /// Theme Studio can look at the other appearance without changing the panel's.
    private var previewScheme: ColorScheme { ThemeStore.shared.previewAppearance?.scheme ?? activePanelScheme }

    private var readingsShown: Bool {
        if showingSettings && !previewShown { return false }
        if let layout = model.layout {
            let screen = previewShown ? (studioPreviewScreen ?? layout.displayedScreen) : layout.displayedScreen
            return screen.kind == .grid && screen.widgets.contains { !$0.hidden && $0.source.domain == .system }
        }
        let tab = previewShown ? classicPreviewTab : model.settings.tab
        return switch tab {
        case .system: true
        case .dashboard: !model.settings.dashboardStats.isEmpty
        case .usage, .shelf: false
        }
    }

    /// The other machine's card belongs to the System screen, below its widgets. It isn't a widget
    /// itself, so a layout shared as a file never says which machine the user connects to.
    private var remoteShown: Bool {
        guard model.remote.host != nil, !showingSettings || previewShown else { return false }
        if let layout = model.layout {
            let screen = previewShown ? (studioPreviewScreen ?? layout.displayedScreen) : layout.displayedScreen
            return screen.builtInRole == .system && !layout.isEditing
        }
        return (previewShown ? classicPreviewTab : model.settings.tab) == .system
    }

    /// The other machine's card takes its room from the widgets only when the screen is too short for both.
    private var layoutCanvasMaxHeight: CGFloat {
        guard remoteShown else { return 600 }
        let chrome = Bento.shadowInset.top + Bento.shadowInset.bottom + 210
        return min(600, max(240, canvas.height - chrome))
    }

    /// The classic System tab; scrolls on a screen too short for it once the other machine's card is there.
    @ViewBuilder
    private var systemTab: some View {
        let tab = SystemView(monitor: model.system, remote: model.remote, visible: model.popoverVisible)
        if remoteShown {
            let chrome = Bento.shadowInset.top + Bento.shadowInset.bottom + 100
            AccountPanelScroll(maxHeight: max(320, canvas.height - chrome), shadowPadding: 14) { tab }
        } else {
            tab
        }
    }

    private var remoteCard: some View {
        RemoteMachineCard(monitor: model.remote).themeScope(.init(screen: .system))
    }

    private var main: some View {
        @Bindable var settings = model.settings
        return VStack(alignment: .leading, spacing: Bento.gap) {
            HStack(spacing: Bento.gap) {
                IconSwitcher(selection: $settings.tab)
                Spacer()
                if settings.tab == .shelf {
                    expandButton.transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .padding(.bottom, 2)
            // Stacked, so the outgoing tab fades out in place while the new one fades in. Only the
            // incoming tab counts toward the layout, so the footer glides straight to where it ends.
            ZStack(alignment: .topLeading) {
                switch settings.tab {
                case .dashboard:
                    accountScrollable {
                        DashboardView(model: model, visible: model.popoverVisible) {
                            withAnimation(.snappy(duration: 0.25)) { showingSettings = true }
                        }
                    }
                    .themeScope(.init(screen: .dashboard))
                    .frame(width: Self.usageWidth)
                    .transition(tabTransition)
                case .usage:
                    VStack(alignment: .leading, spacing: Bento.gap) { usage }
                        .themeScope(.init(screen: .usage))
                        .frame(width: Self.usageWidth)
                        .transition(tabTransition)
                case .system:
                    systemTab
                        .themeScope(.init(screen: .system))
                        .frame(width: Self.usageWidth)
                        .transition(tabTransition)
                case .shelf:
                    ShelfView(shelf: model.shelf, width: shelfWidth,
                              columns: settings.shelfExpanded ? 4 : 2, maxHeight: settings.shelfExpanded ? 560 : 380,
                              selection: $selection)
                        .themeScope(.init(screen: .shelf))
                        .transition(tabTransition)
                }
            }
            footer.padding(.top, 2)
        }
        .onChange(of: model.shelf.items) { _, items in
            // Pruned or cleared screenshots must not stay selected.
            selection.formIntersection(items.map(\.id))
        }
        .onChange(of: settings.tab) { _, tab in
            if tab != .usage { model.editingPanel = false }
        }
        .onChange(of: model.editingPanel) { _, editing in
            if !editing { dragging = nil }
        }
    }

    /// The new view settles in while the old one gets out of the way quickly, so they don't
    /// pile up on each other.
    private var tabTransition: AnyTransition {
        .asymmetric(insertion: reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)),
                    removal: .opacity.animation(.easeOut(duration: 0.12)))
    }

    private var expandButton: some View {
        let expanded = model.settings.shelfExpanded
        return RoundIconButton(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                               label: expanded ? "Make shelf smaller" : "Make shelf bigger", size: 36, floating: true) {
            withAnimation(.snappy(duration: 0.25)) { model.settings.shelfExpanded.toggle() }
        }
    }

    // MARK: Usage

    private var usage: some View {
        accountScrollable { VStack(alignment: .leading, spacing: Bento.gap) { usageContent } }
    }

    @ViewBuilder
    private var usageContent: some View {
        let visible = model.popoverVisible
        let editing = model.editingPanel
        let placements = model.accountTiles(for: .usage)
        let shown = placements.compactMap(\.legacyProvider)
        let accounts = placements.filter { $0.legacyProvider == nil }
        let cards = shown.filter(model.hasCard)
        let issues = shown.filter { !cards.contains($0) }
        let sizes = model.settings.cardSizes(for: cards)
        let rows = PanelArrangement.rows(cards, sizes: sizes)
        if model.accounts.snapshots.isEmpty {
            SignInBlock().themeWidget(.notice).reveal(visible, index: 0)
        } else {
            if !cards.isEmpty {
                CardGrid(rows: rows, spacing: usageGap) {
                    ForEach(cards) { p in
                        card(p, size: sizes[p] ?? .m)
                            .reveal(visible, index: rows.firstIndex { $0.contains(p) } ?? 0)
                            .layoutValue(key: CardID.self, value: p)
                    }
                }
                .coordinateSpace(name: Self.cardSpace)
                .onPreferenceChange(CardFrameKey.self) { frames in
                    MainActor.assumeIsolated { cardFrames = frames }
                }
                .overlay(alignment: .topLeading) { draggedCard(sizes: sizes) }
                .zIndex(dragging == nil ? 0 : 1)
            }
            ForEach(issues) { p in
                ProviderIssueRow(provider: p, state: model.limits[p] ?? .loading)
                    .themeWidget(.notice, instance: .provider(p))
                    .allowsHitTesting(!editing)
                    .wiggle(editing, seed: seed(p), amplitude: 0.35)
                    .reveal(visible, index: rows.count)
            }
        }
        ForEach(accounts) { tile in
            AccountTileView(tile: tile)
                .allowsHitTesting(!editing)
                .reveal(visible, index: rows.count)
        }
        spend
            .allowsHitTesting(!editing)
            .startsEditing { startEditing() }
            .wiggle(editing, seed: 5.3, amplitude: 0.35)
            .reveal(visible, index: rows.count + 1)
    }

    @ViewBuilder
    private func accountScrollable<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if model.supportsAccountManagement {
            AccountPanelScroll(maxHeight: 560, shadowPadding: 14, content: content)
        } else {
            content()
        }
    }

    @ViewBuilder
    private var spend: some View {
        if model.hasUsage {
            SpendBlock(model: model).themeWidget(.spend)
        } else if let pct = model.importPercent {
            ProgressView(value: Double(pct), total: 100) {
                Text("Importing usage from local session logs…").font(.brand(11))
            }
            .tint(theme.accentInk)
            .controlSize(.small)
            .foregroundStyle(theme.accentInk)
            .block(.accent)
        }
    }

    private func card(_ p: ProviderID, size: CardSize) -> some View {
        let editing = model.editingPanel
        let lifted = dragging == p
        return providerBlock(p, size: size)
            .opacity(lifted ? 0 : 1)
            // Keeps the gap visible and the drag's view hit-testable while the copy follows the pointer.
            .background { if lifted { Bento.blockShape.fill(theme.text.opacity(0.06)) } }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: CardFrameKey.self, value: [p: geo.frame(in: .named(Self.cardSpace))])
                }
            }
            .gesture(reorderGesture(p), including: editing ? .all : .subviews)
            .startsEditing { startEditing() }
            .editChrome(editing && !lifted, title: p.name, size: Binding(
                get: { size },
                set: { new in
                    withAnimation(.snappy(duration: 0.25)) {
                        model.settings.setCardSize(p, new, cards: model.cardProviders)
                    }
                }))
            .wiggle(editing && !lifted, seed: seed(p), amplitude: size == .m ? 0.6 : 0.35)
    }

    private func providerBlock(_ p: ProviderID, size: CardSize) -> some View {
        ProviderBlock(provider: p, state: model.limits[p] ?? .loading,
                      primary: model.limits[p]?.limits.flatMap { model.cardWindow(for: $0) },
                      size: size, color: model.settings.cardColor(p),
                      hidden: model.settings.hiddenCardWindows(p))
            .themeWidget(.providerCard, instance: .provider(p))
            .frame(maxHeight: .infinity)
    }

    /// Different phases, so the cards don't rock in lockstep.
    private func seed(_ p: ProviderID) -> Double { Double(ProviderID.allCases.firstIndex(of: p) ?? 0) * 1.9 }

    // MARK: Editing

    private static let cardSpace = "cards"

    /// A long press or right click on the classic panel opens the layout editor.
    private func startEditing() {
        guard !model.editingPanel, model.layout?.isEditing != true else { return }
        withAnimation(.snappy(duration: 0.25)) { model.openLayoutEditor() }
    }

    // MARK: Layout

    /// The panel once the user has a layout: their screens, widgets and profiles.
    private func layoutMain(_ layout: LayoutEditorModel) -> some View {
        VStack(alignment: .leading, spacing: theme.gap) {
            layoutWorkspace(layout)
            if !layout.isEditing {
                if remoteShown { remoteCard.transition(.opacity) }
                footer.padding(.top, 2).transition(.opacity)
            }
        }
        .onChange(of: model.shelf.items) { _, items in
            selection.formIntersection(items.map(\.id))
        }
        .onChange(of: layout.currentScreenId) { _, _ in selection = [] }
    }

    private func layoutWorkspace(_ layout: LayoutEditorModel, previewScreen: LayoutScreen? = nil) -> some View {
        let shown = previewScreen ?? layout.screen
        let burnActions = previewScreen == nil ? burnEditorActions(for: layout) : nil
        return LayoutWorkspaceView(model: layout, maxCanvasHeight: layoutCanvasMaxHeight, previewScreen: previewScreen, burnActions: burnActions) { context in
            PanelLayoutWidget(app: model, context: context) { tool in runTool(tool) }
        } shelf: { semantics in
            ShelfView(shelf: model.shelf, width: layoutWidth(layout, screen: shown),
                      columns: semantics.expanded ? semantics.expandedColumns : semantics.compactColumns,
                      maxHeight: semantics.expanded ? 560 : 380,
                      selection: previewScreen == nil ? $selection : .constant([]))
        }
        .environment(\.showAccountGroup) { id in
            withAnimation(.snappy(duration: 0.25)) { model.layoutDetail = .group(id) }
        }
    }

    private func burnEditorActions(for layout: LayoutEditorModel) -> BurnLayoutEditorActions {
        BurnLayoutEditorActions(
            exportLayout: {
                if model.burnFiles.exportLayoutInteractive(from: model),
                   let notice = model.burnFiles.lastNotice {
                    let suffix = notice.omissions.isEmpty ? "" : " (\(notice.omissions.count) omitted)"
                    layout.show("\(notice.title)\(suffix)", canUndo: false)
                } else if let err = model.burnFiles.lastError {
                    layout.show(err, canUndo: false)
                }
            },
            exportProfile: { profile, includeTheme in
                let themeId = profile.themeRef?.themeId ?? ThemeStore.shared.selected
                if model.burnFiles.exportProfileInteractive(profile, includeTheme: includeTheme, themeId: themeId, from: model),
                   let notice = model.burnFiles.lastNotice {
                    let suffix = notice.omissions.isEmpty ? "" : " (\(notice.omissions.count) omitted)"
                    layout.show("\(notice.title)\(suffix)", canUndo: false)
                } else if let err = model.burnFiles.lastError {
                    layout.show(err, canUndo: false)
                }
            },
            exportTileStyle: { widget in
                if model.burnFiles.exportTileStyleInteractive(widget: widget, themeId: layout.profile.themeRef?.themeId),
                   let notice = model.burnFiles.lastNotice {
                    let suffix = notice.omissions.isEmpty ? "" : " (\(notice.omissions.count) omitted)"
                    layout.show("\(notice.title)\(suffix)", canUndo: false)
                } else if let err = model.burnFiles.lastError {
                    layout.show(err, canUndo: false)
                }
            },
            importBurnFile: { targetTile in
                model.burnFiles.promptAndImport(targetTile: targetTile)
            }
        )
    }

    /// Every account of a group at its natural height, for a layout cell too small to hold them.
    /// Its own page like Settings, so nothing on the grid moves and nothing scrolls inside a widget.
    private func groupDetail(_ id: AccountTileID, layout: LayoutEditorModel) -> some View {
        let tile = model.layoutAccountTile(for: id.layoutSource).map { tile -> AccountTile in
            // The summary already sent the user here; show the accounts themselves.
            guard case .group(var group, let members) = tile.content, group.mode == .combined else { return tile }
            group.presentation = AccountGroupMode.stacked.rawValue
            return AccountTile(id: tile.id, content: .group(group, members))
        }
        let back = {
            withAnimation(.snappy(duration: 0.25)) { model.layoutDetail = nil }
        }
        return VStack(alignment: .leading, spacing: Bento.gap) {
            HStack(spacing: Bento.gap) {
                RoundIconButton(systemName: "chevron.left", label: "Back", action: back)
                    .keyboardShortcut(.cancelAction)
                Spacer()
            }
            if let tile {
                AccountPanelScroll(maxHeight: min(600, settingsScrollMaxHeight), shadowPadding: 14) { AccountTileView(tile: tile) }
            } else {
                Text("This group no longer exists.").font(.brand(12)).foregroundStyle(theme.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .onChange(of: layout.isEditing) { _, editing in if editing { back() } }
    }

    private func runTool(_ tool: String) {
        switch tool {
        case "refresh": model.refreshPanelData()
        case "settings":
            withAnimation(.snappy(duration: 0.25)) {
                managingAccounts = false
                showingSettings = true
            }
        default: break
        }
    }

    /// Which footer row is shown: from the classic tab, or from the layout screen on display.
    private enum FooterRow { case limits, shelf, system }

    private var footerRow: FooterRow {
        if let screen = model.layout?.screen {
            if screen.kind == .shelf { return .shelf }
            return screen.builtInRole == .system ? .system : .limits
        }
        switch model.settings.tab {
        case .dashboard, .usage: return .limits
        case .shelf: return .shelf
        case .system: return .system
        }
    }

    /// Follows the pointer with a copy of the card while the card itself leaves a gap that moves
    /// to whichever card the pointer is over.
    private func reorderGesture(_ p: ProviderID) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.cardSpace))
            .onChanged { g in
                if dragging != p {
                    let frame = cardFrames[p] ?? .zero
                    grabOffset = CGSize(width: g.startLocation.x - frame.minX, height: g.startLocation.y - frame.minY)
                    lastSwap = nil
                    withAnimation(.easeOut(duration: 0.12)) { dragging = p }
                }
                dragLocation = g.location
                let cards = model.cardProviders
                guard let target = cards.first(where: { $0 != p && cardFrames[$0]?.contains(g.location) == true }) else {
                    lastSwap = nil
                    return
                }
                // Once per card entered, so a card that changes size on the move can't flip back and forth.
                guard target != lastSwap, let from = cards.firstIndex(of: p), let to = cards.firstIndex(of: target) else { return }
                lastSwap = target
                var next = cards
                next.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
                withAnimation(.snappy(duration: 0.25)) { model.settings.reorder(next) }
            }
            .onEnded { _ in
                withAnimation(.snappy(duration: 0.25)) { dragging = nil }
            }
    }

    @ViewBuilder
    private func draggedCard(sizes: [ProviderID: CardSize]) -> some View {
        if let p = dragging, let frame = cardFrames[p] {
            providerBlock(p, size: sizes[p] ?? .m)
                .frame(width: frame.width, height: frame.height)
                .scaleEffect(1.03)
                .offset(x: dragLocation.x - grabOffset.width, y: dragLocation.y - grabOffset.height)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    // MARK: Footer

    private var footer: some View {
        let row = footerRow
        let onUsage = model.layout == nil && model.settings.tab == .usage
        let onLimits = row == .limits
        let onShelf = row == .shelf
        let editing = model.editingPanel
        return HStack(spacing: Bento.gap) {
            // The rows stay in the tree and crossfade: a row that was inserted or removed would
            // not ride along while the footer slides to the other tab's height.
            ZStack(alignment: .leading) {
                HStack(spacing: Bento.gap) {
                    syncStatus
                    if let usage = model.usage, usage.cost > 0 { shareButton(usage) }
                }
                .footerRow(shown: onLimits && !editing)
                HStack(spacing: Bento.gap) { shelfActions }
                    .footerRow(shown: onShelf)
                HStack(spacing: Bento.gap) {
                    Spacer()
                    Button("Activity Monitor") { openActivityMonitor() }
                        .buttonStyle(PillButtonStyle())
                }
                .footerRow(shown: row == .system)
                HStack(spacing: Bento.gap) {
                    Text("Drag to reorder").foregroundStyle(theme.secondary).padding(.leading, 8)
                    Spacer()
                    Button("Done") { withAnimation(.snappy(duration: 0.25)) { model.editingPanel = false } }
                        .buttonStyle(PillButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
                .footerRow(shown: onUsage && editing)
            }
            if let release = updateShown {
                updateButton(release)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
            }
            if !editing {
                if onLimits && model.supportsAccountManagement {
                    RoundIconButton(systemName: "person.2", label: "Accounts & groups") {
                        withAnimation(.snappy(duration: 0.25)) {
                            managingAccounts = true
                            showingSettings = true
                        }
                    }
                }
                RoundIconButton(systemName: "gearshape", label: "Settings") {
                    withAnimation(.snappy(duration: 0.25)) {
                        managingAccounts = false
                        showingSettings = true
                    }
                }
                .transition(.opacity)
            }
        }
        .font(theme.font(11))
        .padding(4)
        .floating(.surface, in: theme.pill)
        .animation(.easeOut(duration: 0.2), value: updateShown)
    }

    private func openActivityMonitor() {
        guard !model.isIsolated else { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    /// Kept out of the way while screenshots are selected or cards are arranged, the footer is full then.
    private var updateShown: Updater.Release? {
        guard !model.editingPanel else { return nil }
        return footerRow != .shelf || selection.isEmpty ? model.updater.available : nil
    }

    private func updateButton(_ release: Updater.Release) -> some View {
        let installing = model.updater.state == .installing
        return Button(installing ? "Updating…" : "Update") { model.updater.install() }
            .buttonStyle(PillButtonStyle(prominent: true))
            .disabled(installing)
            .hoverTip("Update to Burn \(release.version)")
    }

    private var syncStatus: some View {
        HStack {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                Text(model.syncing ? "Syncing…" : Format.synced(model.lastSync, now: ctx.date))
                    .opacity(model.hasUsage ? 1 : 0)
            }
            .foregroundStyle(theme.secondary)
            .padding(.leading, 8)
            Spacer()
        }
    }

    /// Copies an image of the period's spend; morphs into "Copied" for a moment.
    private func shareButton(_ usage: UsageSummary) -> some View {
        Button {
            guard !model.isIsolated, ShareCard.copy(usage) else { return }
            withAnimation(.snappy(duration: 0.25)) { copiedShare = true }
            resetLater("share", after: 1.4) {
                withAnimation(.easeOut(duration: 0.25)) { copiedShare = false }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copiedShare ? "checkmark" : "square.and.arrow.up")
                    .font(.system(size: 11, weight: .semibold))
                    .offset(y: copiedShare ? 0 : -1)
                    .contentTransition(.symbolEffect(.replace))
                if copiedShare {
                    Text("Copied").font(.brand(11, .bold))
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
                }
            }
            .foregroundStyle(copiedShare ? theme.text : theme.secondary)
            .padding(.horizontal, copiedShare ? 10 : 0)
            .frame(minWidth: 28, minHeight: 28)
            .background(hoveringShare ? theme.neutralHover : theme.neutral, in: Bento.pill)
            .contentShape(Bento.pill)
        }
        .buttonStyle(PressStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hoveringShare = h } }
        .hoverTip("Copy an image of your spend")
        .accessibilityLabel(copiedShare ? "Copied" : "Copy an image of your spend")
    }

    @ViewBuilder
    private var shelfActions: some View {
        let items = model.shelf.items
        let selected = items.filter { selection.contains($0.id) }
        if selected.isEmpty {
            Spacer()
            if !items.isEmpty {
                Button(confirmingClear ? "Clear all?" : "Clear") {
                    if confirmingClear {
                        confirmingClear = false
                        withAnimation(.snappy) { model.shelf.clear() }
                    } else {
                        confirmingClear = true
                        resetLater("clear", after: 3) { confirmingClear = false }
                    }
                }
                .buttonStyle(PillButtonStyle(destructive: confirmingClear))
            }
        } else {
            Text("\(selected.count) selected").foregroundStyle(theme.secondary).padding(.leading, 8)
            Spacer()
            Button("Deselect") { selection = [] }
                .buttonStyle(PillButtonStyle())
            Button {
                model.shelf.copy(selected)
                copiedSelection = true
                resetLater("copied", after: 1.2) { copiedSelection = false }
            } label: {
                Text(copiedSelection ? "Copied" : "Copy \(selected.count)")
                    .frame(minWidth: 56)
            }
            .buttonStyle(PillButtonStyle(prominent: true))
        }
    }

    /// Runs `reset` after a delay, replacing a pending reset with the same key.
    private func resetLater(_ key: String, after seconds: Double, _ reset: @escaping @MainActor () -> Void) {
        resetTasks[key]?.cancel()
        resetTasks[key] = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { reset() }
        }
    }
}

private extension View {
    /// Fades a footer row in with the tab switch and out ahead of it, so the two don't pile up.
    func footerRow(shown: Bool) -> some View {
        opacity(shown ? 1 : 0)
            .animation(shown ? .snappy(duration: 0.25) : .easeOut(duration: 0.12), value: shown)
            .allowsHitTesting(shown)
            .disabled(!shown)
            .accessibilityHidden(!shown)
    }
}
