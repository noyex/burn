import SwiftUI

/// Edits display preferences for the existing inventory. Account sources own sign-in.
struct AccountManagementView: View {
    let model: AppModel
    var provider: ProviderID? = nil
    let onBack: () -> Void

    private enum Page {
        case group(AccountGroup)
        case account(AccountTileMember)
    }

    @State private var page: Page?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelBodyMaxHeight) private var maxBodyHeight

    private var theme: Theme { Theme(scheme) }
    private var inventory: [AccountTileMember] {
        model.panelAccounts.filter { provider == nil || $0.provider == provider }
    }

    var body: some View {
        switch page {
        case .group(let group):
            AccountGroupEditor(model: model, group: group, onBack: closeEditor)
                .id(group.id)
        case .account(let member):
            AccountEditor(model: model, member: inventory.first { $0.id == member.id } ?? model.tileMember(member.id),
                          onBack: closeEditor)
                .id(member.id)
        case nil:
            let inventory = inventory
            VStack(alignment: .leading, spacing: Bento.gap) {
                AccountSettingsHeader(title: provider.map { "\($0.name) accounts" } ?? "Accounts & groups", onBack: onBack)
                AccountPanelScroll(maxHeight: min(470, maxBodyHeight)) {
                    VStack(alignment: .leading, spacing: Bento.gap) {
                        if provider == nil { groups }
                        SettingsSectionTitle("ACCOUNTS")
                        AccountSettingsRows {
                            if inventory.isEmpty {
                                Text("No connected accounts").foregroundStyle(theme.secondary).frame(minHeight: 36)
                            }
                            ForEach(inventory) { member in
                                if member.id != inventory.first?.id { Divider() }
                                navigationRow(member.name, detail: member.status, icon: AccountTileGlyph(member: member, ink: theme.text)) {
                                    page = .account(member)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var groups: some View {
        let groups = model.settings.accountSettings.groups
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                SettingsSectionTitle("GROUPS")
                Spacer()
                Button("New group") {
                    page = .group(AccountGroup(id: UUID().uuidString, name: "", accountIDs: []))
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                .disabled(inventory.isEmpty)
            }
            if !groups.isEmpty {
                AccountSettingsRows {
                    ForEach(groups) { group in
                        if group.id != groups.first?.id { Divider() }
                        navigationRow(group.name, detail: group.mode.shortTitle, icon: AccountGroupGlyph(group: group)) {
                            page = .group(group)
                        }
                    }
                }
            }
        }
    }

    private func closeEditor() { page = nil }

    private func navigationRow<Icon: View>(_ title: String, detail: String, icon: Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon.frame(width: 14)
                Text(title).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 4)
                Text(detail).font(.brand(11)).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(theme.text)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct AccountGroupEditor: View {
    let model: AppModel
    let onBack: () -> Void
    @State private var draft: AccountGroup
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelBodyMaxHeight) private var maxBodyHeight

    init(model: AppModel, group: AccountGroup, onBack: @escaping () -> Void) {
        self.model = model
        self.onBack = onBack
        _draft = State(initialValue: group)
    }

    private var exists: Bool { model.settings.accountSettings.groups.contains { $0.id == draft.id } }
    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var members: [AccountTileMember] {
        let inventory = model.panelAccounts
        let known = Set(inventory.map(\.id))
        return inventory + draft.accountIDs.filter { !known.contains($0) }.map { model.tileMember($0) }
    }

    var body: some View {
        let members = members
        VStack(alignment: .leading, spacing: Bento.gap) {
            AccountSettingsHeader(title: exists ? "Edit group" : "New group", onBack: onBack,
                                  saveDisabled: name.isEmpty || draft.accountIDs.isEmpty) {
                save()
            }
            AccountPanelScroll(maxHeight: min(470, maxBodyHeight)) {
                VStack(alignment: .leading, spacing: Bento.gap) {
                    AccountSettingsRows {
                        AccountAppearanceRows(name: $draft.name, color: $draft.color, icon: $draft.icon, namePrompt: "Group name")
                        Divider()
                        settingsRow("Layout") {
                            Picker("Layout", selection: Binding(
                                get: { draft.mode }, set: { draft.presentation = $0.rawValue })) {
                                ForEach(AccountGroupMode.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden().controlSize(.small).fixedSize()
                        }
                        Divider()
                        settingsRow("Show on dashboard") {
                            Toggle("Show on dashboard", isOn: Binding(
                                get: { draft.showsOnDashboard ?? true }, set: { draft.showsOnDashboard = $0 }))
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                    }
                    SettingsSectionTitle("GROUP MEMBERS")
                    AccountSettingsRows {
                        ForEach(members) { member in
                            if member.id != members.first?.id { Divider() }
                            memberRow(member)
                        }
                        if members.isEmpty {
                            Text("No connected accounts").foregroundStyle(Theme(scheme).secondary).frame(minHeight: 34)
                        }
                    }
                    if exists {
                        Button("Remove group", action: delete)
                            .buttonStyle(PillButtonStyle(destructive: true))
                    }
                }
            }
        }
    }

    private func memberRow(_ member: AccountTileMember) -> some View {
        let theme = Theme(scheme)
        return Toggle(isOn: Binding(
            get: { draft.accountIDs.contains(member.id) },
            set: { selected in
                if selected { draft.accountIDs.append(member.id) }
                else { draft.accountIDs.removeAll { $0 == member.id } }
            })) {
            HStack(spacing: 7) {
                AccountTileGlyph(member: member, ink: theme.text)
                Text(member.name).lineLimit(1)
                if member.state == nil { Text("Offline").font(.brand(11)).foregroundStyle(theme.secondary) }
            }
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
    }

    private func save() {
        guard !name.isEmpty, !draft.accountIDs.isEmpty else { return }
        var settings = model.settings.accountSettings
        var group = draft
        group.name = name
        if let index = settings.groups.firstIndex(where: { $0.id == group.id }) {
            settings.groups[index] = group
        } else {
            settings.groups.append(group)
        }
        model.setAccountSettings(settings)
        onBack()
    }

    private func delete() {
        var settings = model.settings.accountSettings
        settings.groups.removeAll { $0.id == draft.id }
        model.setAccountSettings(settings)
        onBack()
    }
}

private struct AccountEditor: View {
    let model: AppModel
    let member: AccountTileMember
    let onBack: () -> Void
    @State private var draft: AccountPreferences
    @State private var name: String
    @Environment(\.panelBodyMaxHeight) private var maxBodyHeight

    init(model: AppModel, member: AccountTileMember, onBack: @escaping () -> Void) {
        self.model = model
        self.member = member
        self.onBack = onBack
        let saved = model.settings.accountSettings.preferences[member.id] ?? AccountPreferences()
        _draft = State(initialValue: saved)
        _name = State(initialValue: saved.label ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Bento.gap) {
            AccountSettingsHeader(title: member.name, onBack: onBack, onSave: save)
            AccountPanelScroll(maxHeight: maxBodyHeight) {
            AccountSettingsRows {
                AccountAppearanceRows(name: $name, color: $draft.color, icon: $draft.icon, namePrompt: "Account name")
                Divider()
                settingsRow("Show in panels") {
                    Toggle("Show in panels", isOn: Binding(
                        get: { draft.showsInPanel ?? true }, set: { draft.showsInPanel = $0 ? nil : false }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                if let windows = member.state?.limits?.windows, windows.count > 1 {
                    Divider()
                    settingsRow("Main limit") {
                        Picker("Main limit", selection: $draft.cardWindow) {
                            Text("Provider default").tag(nil as String?)
                            Text("Highest usage").tag(Settings.highest as String?)
                            ForEach(windows) { Text($0.label).tag($0.id as String?) }
                            if let choice = draft.cardWindow, choice != Settings.highest, !windows.contains(where: { $0.id == choice }) {
                                Text("Unavailable").tag(choice as String?)
                            }
                        }
                        .labelsHidden().controlSize(.small).fixedSize()
                    }
                }
            }
            }
        }
    }

    private func save() {
        var settings = model.settings.accountSettings
        // Keep the bar and hidden-window settings independent of edits to appearance.
        var updated = settings.preferences[member.id] ?? AccountPreferences()
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.label = label.isEmpty ? nil : label
        updated.color = draft.color
        updated.icon = draft.icon
        updated.showsInPanel = draft.showsInPanel
        updated.cardWindow = draft.cardWindow
        settings.preferences[member.id] = updated == AccountPreferences() ? nil : updated
        model.setAccountSettings(settings)
        onBack()
    }
}

private struct AccountAppearanceRows: View {
    @Binding var name: String
    @Binding var color: String?
    @Binding var icon: String?
    let namePrompt: String

    var body: some View {
        settingsRow("Name") {
            TextField(namePrompt, text: $name)
                .font(.brand(12))
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.plain)
                .accessibilityLabel(namePrompt)
        }
        Divider()
        settingsRow("Color") {
            Picker("Color", selection: $color) {
                Text("Default").tag(nil as String?)
                ForEach(CardColor.allCases) { Text($0.title).tag($0.rawValue as String?) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
        Divider()
        settingsRow("Icon") {
            Picker("Icon", selection: $icon) {
                Text("Default").tag(nil as String?)
                ForEach(AccountIcon.allCases) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue as String?) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
    }
}

private struct AccountSettingsRows<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) { content }
            .font(.brand(12))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedFill(.neutral, in: Bento.blockShape, theme: Theme(scheme))
    }
}

@MainActor private func settingsRow<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
    HStack(spacing: 8) {
        Text(title).fixedSize()
        Spacer(minLength: 0)
        trailing()
    }
    .frame(minHeight: 34)
}

private struct AccountSettingsHeader: View {
    let title: String
    let onBack: () -> Void
    var saveDisabled = false
    var onSave: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            RoundIconButton(systemName: "chevron.left", label: "Back", action: onBack)
            Text(title).font(.brand(14, .bold)).lineLimit(1)
            Spacer()
            if let onSave {
                Button("Save", action: onSave)
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .disabled(saveDisabled)
            }
        }
    }
}
