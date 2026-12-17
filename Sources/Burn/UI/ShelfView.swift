import AppKit
import SwiftUI

/// Grid of copied screenshots. Click copies that screenshot, the corner circle or ⌘-click selects, dragging drops files anywhere.
struct ShelfView: View {
    let shelf: ShelfStore
    let width: CGFloat
    let columns: Int
    let maxHeight: CGFloat
    @Binding var selection: Set<URL>
    @PanelTheme private var theme

    private let spacing: CGFloat = 8
    /// Scroll content reaches past the grid so tile shadows aren't clipped.
    private let inset = Bento.shadowInset
    private var tileWidth: CGFloat { (width - spacing * CGFloat(columns - 1)) / CGFloat(columns) }
    private var tileHeight: CGFloat { (tileWidth * 0.625).rounded() }

    var body: some View {
        if shelf.items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "photo.stack")
                    .font(.system(size: 24, weight: .medium))
                    .padding(.bottom, 4)
                Text("Screenshots you copy show up here")
                    .font(theme.font(13, .bold))
                Text("⌃⇧⌘4")
                    .font(theme.font(12))
                    .opacity(0.6)
            }
            .foregroundStyle(theme.accentInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
            .floating(.accent, in: theme.blockShape)
        } else {
            let rows = (shelf.items.count + columns - 1) / columns
            let contentHeight = CGFloat(rows) * (tileHeight + spacing) - spacing
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(tileWidth), spacing: spacing), count: columns),
                          spacing: spacing) {
                    ForEach(shelf.items) { item in
                        ShelfTile(item: item, size: CGSize(width: tileWidth, height: tileHeight),
                                  selected: selection.contains(item.id),
                                  selecting: !selection.isEmpty,
                                  actions: actions(for: item))
                    }
                }
                .padding(inset)
            }
            .scrollIndicators(.never)
            .frame(width: width + inset.leading + inset.trailing,
                   height: min(contentHeight, maxHeight) + inset.top + inset.bottom)
            .padding(EdgeInsets(top: -inset.top, leading: -inset.leading,
                                bottom: -inset.bottom, trailing: -inset.trailing))
        }
    }

    private func actions(for item: ShelfItem) -> ShelfTile.Actions {
        // Acting on a selected tile acts on the whole selection.
        let group = { selection.contains(item.id) ? shelf.items.filter { selection.contains($0.id) } : [item] }
        return ShelfTile.Actions(
            toggle: { selection.formSymmetricDifference([item.id]) },
            copy: { shelf.copy(group()) },
            copyOne: { shelf.copy([item]) },
            open: { guard !shelf.isIsolated else { return }; NSWorkspace.shared.open(item.url) },
            reveal: { guard !shelf.isIsolated else { return }; NSWorkspace.shared.activateFileViewerSelecting(group().map(\.url)) },
            delete: {
                let doomed = group()
                selection.subtract(doomed.map(\.id))
                withAnimation(.snappy) { shelf.delete(doomed) }
            },
            dragURLs: {
                guard !shelf.isIsolated else { return [] }
                let urls = group().map(\.url)
                return [item.url] + urls.filter { $0 != item.url }
            },
            groupCount: { group().count })
    }
}

private struct ShelfTile: View {
    struct Actions {
        let toggle: () -> Void
        let copy: () -> Void
        let copyOne: () -> Void
        let open: () -> Void
        let reveal: () -> Void
        let delete: () -> Void
        let dragURLs: () -> [URL]
        let groupCount: () -> Int
    }

    let item: ShelfItem
    let size: CGSize
    let selected: Bool
    let selecting: Bool
    let actions: Actions

    /// Starts from the cache, so reopening the shelf doesn't flash empty tiles.
    @State private var image: NSImage?
    @State private var hovering = false
    @State private var copied = false
    @State private var copiedReset: Task<Void, Never>?
    @PanelTheme private var theme

    private static let checkbox: CGFloat = 26
    // Computed, so a live theme change reaches the corners.
    private var shape: RoundedRectangle { theme.blockShape }

    init(item: ShelfItem, size: CGSize, selected: Bool, selecting: Bool, actions: Actions) {
        self.item = item
        self.size = size
        self.selected = selected
        self.selecting = selecting
        self.actions = actions
        _image = State(initialValue: Thumbnails.cached(item.url))
    }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
            } else {
                Rectangle().fill(theme.text.opacity(0.1))
            }
            if copied {
                Label("Copied", systemImage: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .glass(in: theme.pill)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        // A filled thumbnail overflows its tile; the clip is only visual, so without this a
        // wide neighbor swallows clicks meant for this tile's checkbox.
        .allowsHitTesting(false)
        .floating(theme.neutral, in: shape)
        .overlay {
            shape.strokeBorder(selected ? theme.selection : Theme.photoEdge,
                               lineWidth: selected ? 2.5 : 0.5)
        }
        .overlay(alignment: .topTrailing) {
            if selected || hovering || selecting {
                checkmark.padding(6)
            }
        }
        .scaleEffect(hovering && !selected ? 1.02 : 1)
        .animation(theme.animation(0.18, spring: true), value: hovering)
        .animation(theme.animation(0.18, spring: true), value: selected)
        .overlay {
            TileInteraction(handlers: handlers, checkboxSize: Self.checkbox)
        }
        .task(id: item.url) { image = await Thumbnails.load(item.url) }
        .accessibilityElement()
        .accessibilityLabel(item.url.deletingPathExtension().lastPathComponent)
        .accessibilityAddTraits(selected ? [.isImage, .isSelected] : .isImage)
        .accessibilityAction(named: "Copy", actions.copy)
        .accessibilityAction(named: selected ? "Deselect" : "Select", actions.toggle)
        .accessibilityAction(named: "Delete", actions.delete)
    }

    private var checkmark: some View {
        ZStack {
            Circle().fill(selected ? theme.selection : Theme.photoScrim)
            Circle().strokeBorder(Theme.onPhoto.opacity(selected ? 0 : 0.9), lineWidth: 1.5)
            if selected {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onPhoto)
            }
        }
        .frame(width: 16, height: 16)
        .shadow(color: Theme.photoShadow, radius: 2)
        .allowsHitTesting(false)
    }

    private var handlers: TileInteraction.Handlers {
        TileInteraction.Handlers(
            click: { inCheckbox, modifiers in
                if inCheckbox || modifiers.contains(.command) {
                    actions.toggle()
                } else {
                    actions.copyOne()
                    flashCopied()
                }
            },
            doubleClick: actions.open,
            hover: { hovering = $0 },
            dragURLs: actions.dragURLs,
            menu: menu)
    }

    private func menu() -> NSMenu {
        let n = actions.groupCount()
        let suffix = n > 1 ? " \(n) Screenshots" : ""
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Copy" + suffix) { actions.copy() })
        if n == 1 { menu.addItem(ClosureMenuItem("Open") { actions.open() }) }
        menu.addItem(ClosureMenuItem("Show in Finder") { actions.reveal() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Delete" + suffix) { actions.delete() })
        return menu
    }

    private func flashCopied() {
        withAnimation(.snappy(duration: 0.2)) { copied = true }
        copiedReset?.cancel()
        copiedReset = Task {
            try? await Task.sleep(for: .seconds(1.1))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { copied = false }
        }
    }
}
