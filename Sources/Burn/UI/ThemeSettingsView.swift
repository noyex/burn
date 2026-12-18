import AppKit
import SwiftUI

/// Picks a theme by its colors and opens Theme Studio. The panel shows next to this page, so
/// pointing at a theme previews it and a pick is seen at once.
struct ThemeSettingsView: View {
    var burnFiles: BurnFileCoordinator?
    let onBack: () -> Void
    /// The prompt just copied, to confirm it on its button.
    @State private var copiedPrompt: String?
    @State private var message: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelBodyMaxHeight) private var maxBodyHeight

    private var theme: Theme { Theme(scheme) }
    private var store: ThemeStore { ThemeStore.shared }

    var body: some View {
        Group {
            if let draft = store.studio {
                ThemeStudioView(draft: draft, burnFiles: burnFiles)
            } else {
                gallery
            }
        }
        // The pointer can leave with the page, and then never says so.
        .onDisappear { store.clearHover() }
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: Bento.gap) {
            HStack(spacing: 10) {
                RoundIconButton(systemName: "chevron.left", label: "Back", action: onBack)
                Text("Theme").font(.brand(14, .bold))
                Spacer(minLength: 0)
                PillSegmented(options: ThemeAppearance.allCases,
                              selection: Binding(get: { store.appearance }, set: { store.setAppearance($0) }),
                              style: .segmented(theme), compact: true, accessibilityLabel: "Appearance") { $0.title }
                    .hoverTip("Day or night for Burn, or follow the system")
            }
            .padding(.bottom, 4)

            AccountPanelScroll(maxHeight: maxBodyHeight) {
            VStack(alignment: .leading, spacing: Bento.gap) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Bento.gap), count: 4), spacing: Bento.gap) {
                tile(id: nil, title: "Default", look: .standard)
                ForEach(ordered) { tile(id: $0.id, title: $0.title, look: $0.look) }
            }
            .onHover { inside in if !inside { store.clearHover() } }
            if let issue = message ?? store.issues.first {
                Text(issue)
                    .font(.brand(11))
                    .foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            customize.padding(.top, 6)
            HStack(spacing: Bento.gap) {
                Button("Import…", action: importTheme)
                    .buttonStyle(PillButtonStyle())
                    .hoverTip("Adds a theme file to your themes. Pictures next to it come along")
                Button("Open folder") { store.openFolder() }
                    .buttonStyle(PillButtonStyle())
                Spacer(minLength: 0)
            }

            askAgent.padding(.top, 6)
            Button(copiedPrompt == ThemeStore.ideasPrompt ? "Copied. Paste it to your agent" : "No idea? Ask for a few designs") {
                copy(ThemeStore.ideasPrompt)
            }
            .buttonStyle(.plain)
            .font(.brand(11))
            .foregroundStyle(theme.secondary)
            .frame(maxWidth: .infinity, minHeight: 24)
            .contentShape(Rectangle())
            .hoverTip("Copies a prompt: your agent designs four themes to pick from")
            }
            }
        }
    }

    /// Favorites first, then the rest in the store's order.
    private var ordered: [ThemeStore.Entry] {
        store.available.filter { store.favorites.contains($0.id) } + store.available.filter { !store.favorites.contains($0.id) }
    }

    private func tile(id: String?, title: String, look: ResolvedTheme) -> some View {
        let selected = store.selected == id
        let favorite = id.map(store.favorites.contains) ?? false
        return Button {
            store.select(id)
        } label: {
            VStack(spacing: 7) {
                ThemeOrb(colors: look.swatch(dark: scheme == .dark))
                    .frame(width: 32, height: 32)
                    .padding(3)
                    .overlay { if selected { Circle().strokeBorder(theme.text, lineWidth: 1.5) } }
                Text(title)
                    .font(.brand(10, selected ? .bold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, minHeight: 68)
            .background(theme.neutral, in: Bento.smallShape)
            .overlay(alignment: .topTrailing) {
                if favorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(theme.secondary)
                        .padding(5)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Bento.smallShape)
        }
        .buttonStyle(PressStyle())
        // Pointing at a theme shows it on the panel; moving away puts the draft or the pick back.
        .onHover { store.previewHover(id: id, look: look, active: $0) }
        .contextMenu {
            Button("Customize") { store.edit(id) }
            Button("Duplicate") { run { try store.duplicate(id) } }
            Button("Export JSON…") { export(id) }
            if id != nil {
                Button("Export .burn…") { exportBurn(id) }
            }
            if let id {
                Button(favorite ? "Remove from favorites" : "Add to favorites") { store.toggleFavorite(id) }
            }
        }
        .accessibilityLabel(title + (favorite ? ", favorite" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The main action: open Studio on the theme in use.
    private var customize: some View {
        Button { store.edit(store.selected) } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .semibold))
                Text("Customize \(store.selectedTitle)")
                    .font(.brand(13, .bold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(theme.base)
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(theme.text, in: Bento.pill)
            .contentShape(Bento.pill)
        }
        .buttonStyle(PressStyle())
        .hoverTip("Colors, pictures, shapes and type, on a copy. The theme itself stays as it is")
    }

    private func importTheme() {
        guard let url = StudioFiles.chooseTheme() else { return }
        if BurnNativeFileIO.isBurnFileURL(url), let burnFiles {
            burnFiles.openFile(at: url)
            return
        }
        run { try store.importTheme(from: url) }
    }

    private func export(_ id: String?) {
        let draft = store.draft(of: id)
        guard let url = StudioFiles.exportLocation(name: id ?? "default") else { return }
        run { try store.export(draft, to: url) }
    }

    private func exportBurn(_ id: String?) {
        guard let burnFiles else { return }
        if burnFiles.exportThemeInteractive(themeId: id, themeStore: store) {
            if let notice = burnFiles.lastNotice, !notice.omissions.isEmpty {
                message = "\(notice.title). \(notice.omissions.joined(separator: " "))"
            } else {
                message = nil
            }
        } else if let error = burnFiles.lastError {
            message = error
        }
    }

    private func run(_ work: () throws -> Any) {
        do {
            _ = try work()
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    /// The main action: one big pill with the agents it works with.
    private var askAgent: some View {
        let copied = copiedPrompt == ThemeStore.agentPrompt
        return Button { copy(ThemeStore.agentPrompt) } label: {
            HStack(spacing: 10) {
                HStack(spacing: -7) {
                    ForEach(ProviderID.allCases) { p in
                        ProviderGlyph(provider: p, size: 13, color: theme.ink(p))
                            .frame(width: 24, height: 24)
                            .background(theme.fill(p), in: Circle())
                            // Cuts each badge out of the one under it.
                            .overlay { Circle().strokeBorder(theme.neutral, lineWidth: 1.5) }
                    }
                }
                Text(copied ? "Copied. Paste it to your agent" : "Ask your agent")
                    .font(.brand(13, .bold))
                    .contentTransition(.opacity)
                Spacer(minLength: 0)
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(theme.text)
            .padding(.leading, 9)
            .padding(.trailing, 14)
            .frame(height: 42)
            .background(theme.neutral, in: Bento.pill)
            .contentShape(Bento.pill)
        }
        .buttonStyle(PressStyle())
        .hoverTip("Copies a prompt. Paste it to Claude Code, Codex or Cursor and say what you want")
        .accessibilityLabel("Copy a prompt that asks your agent for a theme")
    }

    private func copy(_ prompt: String) {
        guard !store.isIsolated else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        withAnimation(.easeOut(duration: 0.15)) { copiedPrompt = prompt }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            if copiedPrompt == prompt { withAnimation(.easeOut(duration: 0.15)) { copiedPrompt = nil } }
        }
    }
}

/// A theme at a glance: its main fill with two of its other colors glowing through.
private struct ThemeOrb: View {
    let colors: [RGBA]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let size = geo.size.width
            ZStack {
                Circle().fill(color(0))
                glow(color(1), at: UnitPoint(x: 0.3, y: 0.28), radius: size * 0.6)
                glow(color(2), at: UnitPoint(x: 0.74, y: 0.8), radius: size * 0.55)
            }
            .clipShape(Circle())
            .overlay { Circle().strokeBorder(Theme(scheme).hairline, lineWidth: 0.5) }
        }
    }

    private func color(_ index: Int) -> Color { Color(colors[min(index, colors.count - 1)]) }

    private func glow(_ color: Color, at center: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(colors: [color, color.opacity(0)], center: center, startRadius: 0, endRadius: radius)
    }
}
