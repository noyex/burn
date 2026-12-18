import SwiftUI

/// Preview and confirmation view shown before any `.burn` file modifies local themes or layouts.
/// Handles both picker-chosen files and Finder double-clicks, requiring explicit account/group
/// remapping whenever placeholders are present.
struct BurnImportPreviewView: View {
    let model: AppModel
    @Environment(\.colorScheme) private var scheme

    private var theme: Theme { Theme(scheme) }
    private var coordinator: BurnFileCoordinator { model.burnFiles }

    var body: some View {
        VStack(alignment: .leading, spacing: Bento.gap) {
            if let failure = coordinator.importFailure {
                failureView(failure)
            } else if let pending = coordinator.pendingImport {
                previewContent(pending)
            }
        }
    }

    // MARK: Error state

    private func failureView(_ failure: BurnFileCoordinator.ImportFailure) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.danger)
                Text("Could not open file")
                    .font(.brand(14, .bold))
                    .foregroundStyle(theme.text)
                Spacer(minLength: 4)
                RoundIconButton(systemName: "xmark", label: "Close", size: 24) {
                    coordinator.cancelImport()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(failure.sourceFileName)
                    .font(.brand(11.5, .bold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Text(failure.message)
                    .font(.brand(11.5))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedFill(.neutral, in: Bento.smallShape, theme: theme)

            HStack {
                Spacer()
                Button("Close") { coordinator.cancelImport() }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: Preview state

    private func previewContent(_ pending: BurnFileCoordinator.PendingImport) -> some View {
        let preview = pending.decoded.preview
        let omissions = BurnIssueSummary.summarize(preview.issues, context: .import)
        let choices = BurnFileCoordinator.localAccountChoices(from: model)
        let canApply = coordinator.canApplyPendingImport(in: model)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol(for: preview.kind))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Import \(kindTitle(preview.kind))")
                        .font(.brand(14, .bold))
                        .foregroundStyle(theme.text)
                    Text(pending.sourceFileName)
                        .font(.brand(10.5))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                RoundIconButton(systemName: "xmark", label: "Cancel import", size: 24) {
                    coordinator.cancelImport()
                }
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    summaryCard(preview)

                    if preview.kind == .tileStyle {
                        tileTargetSection(pending)
                    }

                    if preview.requiresAccountMapping {
                        accountMappingSection(preview.requiredAccountMappings, pending: pending, choices: choices)
                    }

                    if preview.kind == .theme || preview.kind == .profile || preview.kind == .layout {
                        activateToggleSection(pending, kind: preview.kind)
                    }

                    if !omissions.isEmpty {
                        omissionsSection(omissions)
                    }

                    if let applyError = pending.applyError {
                        Text(applyError)
                            .font(.brand(11))
                            .foregroundStyle(theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }
                }
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: 380)

            HStack(spacing: 8) {
                Button("Cancel") { coordinator.cancelImport() }
                    .buttonStyle(PillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 4)
                Button(applyButtonTitle(for: preview.kind)) {
                    coordinator.applyPendingImport(into: model)
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                .disabled(!canApply)
                .opacity(canApply ? 1 : 0.45)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 2)
        }
    }

    private func summaryCard(_ preview: BurnImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(preview.name)
                    .font(.brand(13, .bold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("v\(preview.version)")
                    .font(.brand(10.5))
                    .foregroundStyle(theme.secondary)
            }

            let details = summaryDetails(preview)
            if !details.isEmpty {
                Text(details.joined(separator: " · "))
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if preview.includesEmbeddedTheme {
                Text("Includes bundled theme (saved as a new user theme file)")
                    .font(.brand(11))
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            } else if preview.kind == .layout {
                Text("Adds profiles to your current layout.")
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
            } else if preview.kind == .theme {
                Text("Saved as a new user theme. Existing themes are never overwritten.")
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedFill(.neutral, in: Bento.smallShape, theme: theme)
    }

    private func tileTargetSection(_ pending: BurnFileCoordinator.PendingImport) -> some View {
        let doc = BurnFileCoordinator.currentDocument(from: model)
        let selectedProfileId = pending.targetTile?.profileId ?? doc.activeProfileId
        let profile = doc.profiles.first { $0.id == selectedProfileId } ?? doc.profiles.first
        let gridScreens = (profile?.screens ?? []).filter { $0.kind == .grid && !$0.widgets.isEmpty }
        let selectedScreenId = pending.targetTile?.screenId ?? gridScreens.first?.id
        let screen = gridScreens.first { $0.id == selectedScreenId } ?? gridScreens.first
        let widgets = screen?.widgets ?? []

        return VStack(alignment: .leading, spacing: 6) {
            SettingsSectionTitle("TARGET TILE")
            VStack(alignment: .leading, spacing: 8) {
                if let profile, !gridScreens.isEmpty {
                    HStack {
                        Text("Profile").font(.brand(11.5)).foregroundStyle(theme.text)
                        Spacer()
                        Picker("Target profile", selection: Binding(
                            get: { profile.id },
                            set: { newProfileId in
                                let nextProfile = doc.profiles.first { $0.id == newProfileId }
                                let nextScreen = nextProfile?.screens.first { $0.kind == .grid && !$0.widgets.isEmpty }
                                let nextWidget = nextScreen?.widgets.first
                                if let nextScreen, let nextWidget {
                                    coordinator.setTargetTile(BurnTileTarget(
                                        profileId: newProfileId,
                                        screenId: nextScreen.id,
                                        widgetId: nextWidget.id
                                    ))
                                } else {
                                    coordinator.setTargetTile(nil)
                                }
                            }
                        )) {
                            ForEach(doc.profiles) { p in
                                Text(p.name).tag(p.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                    }

                    if let screen {
                        Divider().opacity(0.6)
                        HStack {
                            Text("Screen").font(.brand(11.5)).foregroundStyle(theme.text)
                            Spacer()
                            Picker("Target screen", selection: Binding(
                                get: { screen.id },
                                set: { newScreenId in
                                    let nextScreen = gridScreens.first { $0.id == newScreenId }
                                    if let firstWidget = nextScreen?.widgets.first {
                                        coordinator.setTargetTile(BurnTileTarget(
                                            profileId: profile.id,
                                            screenId: newScreenId,
                                            widgetId: firstWidget.id
                                        ))
                                    }
                                }
                            )) {
                                ForEach(gridScreens) { s in
                                    Text(s.name).tag(s.id)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                        }

                        Divider().opacity(0.6)
                        HStack {
                            Text("Tile").font(.brand(11.5)).foregroundStyle(theme.text)
                            Spacer()
                            Picker("Target tile", selection: Binding(
                                get: { pending.targetTile?.widgetId ?? "" },
                                set: { widgetId in
                                    guard !widgetId.isEmpty else {
                                        coordinator.setTargetTile(nil)
                                        return
                                    }
                                    coordinator.setTargetTile(BurnTileTarget(
                                        profileId: profile.id,
                                        screenId: screen.id,
                                        widgetId: widgetId
                                    ))
                                }
                            )) {
                                Text("Select a tile…").tag("")
                                ForEach(widgets) { widget in
                                    Text(widget.title ?? widget.source.targetId).tag(widget.id)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .controlSize(.small)
                        }
                    }
                } else {
                    Text("No configurable tiles exist in the current layout.")
                        .font(.brand(11))
                        .foregroundStyle(theme.danger)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedFill(.neutral, in: Bento.smallShape, theme: theme)
        }
    }

    private func accountMappingSection(
        _ descriptors: [BurnAccountDescriptor],
        pending: BurnFileCoordinator.PendingImport,
        choices: [BurnLocalAccountChoice]
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSectionTitle("ACCOUNT & GROUP MAPPING")
            VStack(alignment: .leading, spacing: 8) {
                Text("Choose which local account or group each anonymous placeholder maps to. Nothing is bound automatically.")
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(Array(descriptors.enumerated()), id: \.element.slot) { index, descriptor in
                    if index > 0 { Divider().opacity(0.6) }
                    mappingRow(descriptor, pending: pending, choices: choices)
                }

                if let membershipError = BurnFileCoordinator.memberGroupMappingError(for: pending, in: model) {
                    Text(membershipError)
                        .font(.brand(11))
                        .foregroundStyle(theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedFill(.neutral, in: Bento.smallShape, theme: theme)
        }
    }

    private func mappingRow(
        _ descriptor: BurnAccountDescriptor,
        pending: BurnFileCoordinator.PendingImport,
        choices: [BurnLocalAccountChoice]
    ) -> some View {
        let matching = matchingChoices(for: descriptor, from: choices)
        let current = pending.accountMapping.localId(for: descriptor.slot) ?? ""
        let kindLabel = descriptor.kind == .account ? "Account" : "Group"
        let providerHint = descriptor.provider.map { " (\($0.capitalized))" } ?? ""
        let widgetSuffix = descriptor.widgetCount == 1 ? "1 widget" : "\(descriptor.widgetCount) widgets"

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(descriptor.id)\(providerHint)")
                        .font(.brand(11.5, .bold))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    Text("\(kindLabel) · \(widgetSuffix)")
                        .font(.brand(10.5))
                        .foregroundStyle(theme.secondary)
                }
                Spacer(minLength: 4)
                if matching.isEmpty {
                    Text(descriptor.kind == .account ? "No local accounts" : "No local groups")
                        .font(.brand(10.5))
                        .foregroundStyle(theme.danger)
                } else {
                    Picker("Map \(descriptor.id)", selection: Binding(
                        get: { current },
                        set: { value in
                            coordinator.setAccountMapping(
                                slot: descriptor.slot,
                                localId: value.isEmpty ? nil : value
                            )
                        }
                    )) {
                        Text(descriptor.kind == .account ? "Select account…" : "Select group…").tag("")
                        ForEach(matching) { choice in
                            Text(choiceLabel(choice)).tag(choice.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                }
            }
        }
    }

    private func activateToggleSection(_ pending: BurnFileCoordinator.PendingImport, kind: BurnFileKind) -> some View {
        let title: String = switch kind {
        case .theme: "Switch to imported theme now"
        case .profile: "Switch to imported profile now"
        case .layout: "Switch to imported profile now"
        case .tileStyle: "Apply immediately"
        }
        return HStack {
            Text(title)
                .font(.brand(12))
                .foregroundStyle(theme.text)
            Spacer()
            Toggle(title, isOn: Binding(
                get: { pending.activateImported },
                set: { coordinator.setActivateImported($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .themedFill(.neutral, in: Bento.smallShape, theme: theme)
    }

    private func omissionsSection(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSectionTitle("OMITTED OR KEPT LOCAL")
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.secondary)
                            .padding(.top, 2)
                        Text(line)
                            .font(.brand(11))
                            .foregroundStyle(theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        .themedFill(.neutral, in: Bento.smallShape, theme: theme)
        }
    }

    // MARK: Formatting Helpers

    private func matchingChoices(
        for descriptor: BurnAccountDescriptor,
        from choices: [BurnLocalAccountChoice]
    ) -> [BurnLocalAccountChoice] {
        let sameKind = choices.filter { $0.kind == descriptor.kind }
        guard let provider = descriptor.provider else { return sameKind }
        let exact = sameKind.filter { $0.provider == provider }
        let others = sameKind.filter { $0.provider != provider }
        return exact + others
    }

    private func choiceLabel(_ choice: BurnLocalAccountChoice) -> String {
        if let subtitle = choice.subtitle, !subtitle.isEmpty, subtitle.caseInsensitiveCompare(choice.title) != .orderedSame {
            return "\(choice.title) (\(subtitle))"
        }
        return choice.title
    }

    private func summaryDetails(_ preview: BurnImportPreview) -> [String] {
        switch preview.kind {
        case .theme:
            if preview.themeSections.isEmpty { return ["Theme settings"] }
            return ["Sections: \(preview.themeSections.joined(separator: ", "))"]
        case .layout:
            return [
                "\(preview.profileCount) \(preview.profileCount == 1 ? "profile" : "profiles")",
                "\(preview.screenCount) \(preview.screenCount == 1 ? "screen" : "screens")",
                "\(preview.widgetCount) \(preview.widgetCount == 1 ? "widget" : "widgets")",
            ]
        case .profile:
            var items = [
                "\(preview.screenCount) \(preview.screenCount == 1 ? "screen" : "screens")",
                "\(preview.widgetCount) \(preview.widgetCount == 1 ? "widget" : "widgets")",
            ]
            if preview.groupCount > 0 {
                items.append("\(preview.groupCount) \(preview.groupCount == 1 ? "group" : "groups")")
            }
            return items
        case .tileStyle:
            guard let style = preview.tileStyleSummary else { return [] }
            var items: [String] = []
            if let token = style.surfaceToken { items.append("Surface: \(token)") }
            if let appearance = style.appearance { items.append("Appearance: \(appearance.rawValue)") }
            if style.hasLayer {
                let sec = style.layerSections.isEmpty ? "custom layer" : style.layerSections.joined(separator: ", ")
                items.append("Overrides: \(sec)")
            }
            return items
        }
    }

    private func symbol(for kind: BurnFileKind) -> String {
        switch kind {
        case .theme: "paintpalette"
        case .layout: "square.grid.2x2"
        case .profile: "person.crop.square"
        case .tileStyle: "swatchpalette"
        }
    }

    private func kindTitle(_ kind: BurnFileKind) -> String {
        switch kind {
        case .theme: "theme"
        case .layout: "layout"
        case .profile: "profile"
        case .tileStyle: "tile style"
        }
    }

    private func applyButtonTitle(for kind: BurnFileKind) -> String {
        switch kind {
        case .theme: "Import theme"
        case .layout: "Import layout"
        case .profile: "Import profile"
        case .tileStyle: "Apply tile style"
        }
    }
}

// MARK: - Settings Subpage: Portable .burn Files

/// Dedicated Settings page for exporting and importing portable `.burn` files (theme, profile with
/// theme, full layout, or tile styles via the editor).
struct BurnFilesView: View {
    let model: AppModel
    var maxBodyHeight: CGFloat = 640
    let onBack: () -> Void

    @State private var includeThemeWithProfile = true
    @State private var selectedThemeForExport: String = ""
    @Environment(\.colorScheme) private var scheme

    private var theme: Theme { Theme(scheme) }
    private var coordinator: BurnFileCoordinator { model.burnFiles }
    private var themeStore: ThemeStore { .shared }

    var body: some View {
        let doc = BurnFileCoordinator.currentDocument(from: model)
        let activeProfile = doc.profiles.first { $0.id == doc.activeProfileId } ?? doc.profiles[0]
        let exportableThemes = themeStore.available

        VStack(alignment: .leading, spacing: Bento.gap) {
            HStack(spacing: 10) {
                RoundIconButton(systemName: "chevron.left", label: "Back", action: onBack)
                Text("Portable .burn files").font(.brand(14, .bold))
            }
            .padding(.bottom, 4)

            AccountPanelScroll(maxHeight: maxBodyHeight) {
                VStack(alignment: .leading, spacing: Bento.gap) {
                    Text("Share themes, profiles, layouts, or tile styles between macOS and Windows. Personal IDs, local images, and external links are stripped automatically.")
                .font(.brand(11))
                .foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            SettingsSectionTitle("IMPORT")
            SettingsGroup {
                Button {
                    coordinator.promptAndImport()
                } label: {
                    HStack {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.secondary)
                        Text("Import .burn file…")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.secondary)
                    }
                    .frame(height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            SettingsSectionTitle("EXPORT")
            SettingsGroup {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Theme")
                        Spacer()
                        Picker("Theme to export", selection: $selectedThemeForExport) {
                            ForEach(exportableThemes) { entry in
                                Text(entry.title).tag(entry.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        Button("Export") {
                            let targetId = selectedThemeForExport.isEmpty ? themeStore.selected : selectedThemeForExport
                            coordinator.exportThemeInteractive(themeId: targetId, themeStore: themeStore)
                        }
                        .buttonStyle(PillButtonStyle())
                        .disabled(exportableThemes.isEmpty)
                    }
                    .frame(height: 34)

                    Divider().opacity(0.6)

                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Profile: \(activeProfile.name)")
                                .lineLimit(1)
                            Text(includeThemeWithProfile ? "Includes active theme" : "Layout profile only")
                                .font(.brand(10.5))
                                .foregroundStyle(theme.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("Export") {
                            coordinator.exportProfileInteractive(
                                activeProfile,
                                includeTheme: includeThemeWithProfile,
                                themeId: activeProfile.themeRef?.themeId ?? themeStore.selected,
                                from: model,
                                themeStore: themeStore
                            )
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                    .frame(minHeight: 38)

                    Divider().opacity(0.6)

                    HStack {
                        Text("Bundle theme with profile")
                        Spacer()
                        Toggle("Bundle theme with profile", isOn: $includeThemeWithProfile)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .frame(height: 32)

                    Divider().opacity(0.6)

                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Full layout")
                            Text("\(doc.profiles.count) \(doc.profiles.count == 1 ? "profile" : "profiles")")
                                .font(.brand(10.5))
                                .foregroundStyle(theme.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("Export") {
                            coordinator.exportLayoutInteractive(from: model)
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                    .frame(minHeight: 38)
                }
            }

            Text("To export or apply an individual tile style, open Edit layout and select a tile.")
                .font(.brand(10.5))
                .foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            if let error = coordinator.lastError {
                Text(error)
                    .font(.brand(11))
                    .foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            if let notice = coordinator.lastNotice {
                VStack(alignment: .leading, spacing: 4) {
                    Text(notice.title)
                        .font(.brand(11.5, .bold))
                        .foregroundStyle(theme.text)
                    ForEach(Array(notice.omissions.enumerated()), id: \.offset) { _, line in
                        Text("• \(line)")
                            .font(.brand(10.5))
                            .foregroundStyle(theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .themedFill(.neutral, in: Bento.smallShape, theme: theme)
            }
                }
            }
        }
        .onAppear {
            if selectedThemeForExport.isEmpty {
                selectedThemeForExport = themeStore.selected ?? exportableThemes.first?.id ?? ""
            }
        }
    }
}
