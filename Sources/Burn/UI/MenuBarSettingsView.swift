import SwiftUI

/// The custom menu bar: which accounts, in what order and groups, and how each entry looks.
/// Edits only the saved config; the bar redraws from the cached limits, so nothing is fetched.
struct MenuBarSettingsView: View {
    let model: AppModel
    var maxBodyHeight: CGFloat = 640
    let onBack: () -> Void
    @State private var expanded: String?
    @State private var dragged: String?
    @State private var dragStart = 0
    @State private var dragTranslation: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    private var theme: Theme { Theme(scheme) }
    private var bar: BarConfig { model.settings.barConfig }
    /// A collapsed row plus the divider under it.
    private static let rowPitch: CGFloat = 41

    var body: some View {
        VStack(alignment: .leading, spacing: Bento.gap) {
            HStack(spacing: 10) {
                RoundIconButton(systemName: "chevron.left", label: "Back", action: onBack)
                Text("Menu bar").font(.brand(14, .bold))
            }
            .padding(.bottom, 4)

            preview

            AccountPanelScroll(maxHeight: max(240, maxBodyHeight - 56)) {
                VStack(alignment: .leading, spacing: Bento.gap) {
                    SettingsGroup {
                        SettingsSwitchRow(title: "Custom layout", isOn: Binding(
                            get: { bar.customized },
                            set: { on in withAnimation(.snappy(duration: 0.25)) { model.customizeBar(on) } }))
                    }
            if bar.customized {
                entries
                SettingsSectionTitle("STYLE")
                SettingsGroup {
                    BarLookEditor(look: Binding(get: { bar.look }, set: { look in update { $0.look = look } }))
                }
                SettingsSectionTitle("ORDER AND ALERTS")
                SettingsGroup {
                    SettingsSwitchRow(title: "Most used first", isOn: Binding(
                        get: { bar.sortsByUsage }, set: { on in update { $0.sortsByUsage = on } }))
                        .hoverTip("Within each group, the entry closest to its limit comes first")
                    Divider().opacity(0.6)
                    SettingsSwitchRow(title: "Only when low", isOn: Binding(
                        get: { bar.lowOnly }, set: { on in update { $0.lowOnly = on } }))
                    if bar.lowOnly {
                        Divider().opacity(0.6)
                        ThresholdRow(value: Binding(get: { bar.lowThreshold },
                                                    set: { value in update { $0.lowThreshold = value } }))
                    }
                }
                Button("Reset to one entry per provider") {
                    withAnimation(.snappy(duration: 0.25)) {
                        expanded = nil
                        model.resetBar()
                    }
                }
                .buttonStyle(.plain)
                .font(.brand(11))
                .foregroundStyle(theme.secondary)
                .frame(maxWidth: .infinity, minHeight: 28)
                .contentShape(Rectangle())
            } else {
                Text("Shows each signed-in provider. Turn on to choose accounts, their order and style.")
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
                }
            }
        }
    }

    private func update(_ change: (inout BarConfig) -> Void) {
        var config = bar
        change(&config)
        model.setBarConfig(config)
    }

    private func updateItem(_ id: String, _ change: (inout BarItem) -> Void) {
        update { config in
            guard let i = config.items.firstIndex(where: { $0.id == id }) else { return }
            change(&config.items[i])
        }
    }

    // MARK: Preview

    /// The bar as it is drawn right now, on the menu bar of the current appearance.
    private var preview: some View {
        let entries = model.menuBarEntries
        return HStack {
            Spacer(minLength: 0)
            if entries.isEmpty {
                Text(bar.customized ? "Nothing to show right now" : "No limits yet")
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
            } else if let image = MenuBarImage.bitmap(entries: entries, dark: scheme == .dark) {
                // A bar longer than the page scrolls instead of widening it.
                ViewThatFits(in: .horizontal) {
                    Image(nsImage: image)
                    ScrollView(.horizontal, showsIndicators: false) { Image(nsImage: image) }
                }
                .accessibilityElement()
                .accessibilityLabel("Menu bar preview")
            }
            Spacer(minLength: 0)
        }
        .frame(height: 36)
        .padding(.horizontal, 8)
        .background(theme.text.opacity(0.06), in: Bento.smallShape)
        .animation(.easeOut(duration: 0.15), value: entries.count)
    }

    // MARK: Entries

    @ViewBuilder
    private var entries: some View {
        SettingsSectionTitle("ENTRIES")
        SettingsGroup {
            ForEach(Array(bar.items.enumerated()), id: \.element.id) { i, item in
                if i > 0 { Divider().opacity(0.6) }
                VStack(spacing: 0) {
                    entryRow(item)
                    if expanded == item.id {
                        BarItemEditor(model: model, item: item,
                                      onChange: { change in updateItem(item.id, change) },
                                      onRemove: { remove(item.id) })
                            .transition(.opacity)
                    }
                }
                .offset(y: dragged == item.id ? dragTranslation - CGFloat(i - dragStart) * Self.rowPitch : 0)
                .zIndex(dragged == item.id ? 1 : 0)
                .background(theme.neutral)
            }
            if !bar.items.isEmpty { Divider().opacity(0.6) }
            addMenu
        }
    }

    private func entryRow(_ item: BarItem) -> some View {
        let status = itemStatus(item)
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.secondary)
                .frame(width: 16, height: 40)
                .contentShape(Rectangle())
                .gesture(rowDrag(item.id))
                .hoverTip("Drag to reorder")
                .accessibilityLabel("Reorder \(title(of: item))")
            Button {
                withAnimation(.snappy(duration: 0.22)) { expanded = expanded == item.id ? nil : item.id }
            } label: {
                HStack(spacing: 8) {
                    glyph(of: item)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title(of: item)).lineLimit(1)
                        Text(status).font(.brand(10)).foregroundStyle(theme.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if item.startsGroup {
                        Text("New group").font(.brand(10)).foregroundStyle(theme.secondary)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.secondary)
                        .rotationEffect(.degrees(expanded == item.id ? 180 : 0))
                }
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title(of: item)), \(status)")
            .accessibilityHint(expanded == item.id ? "Collapses the options" : "Shows the options")
        }
    }

    @ViewBuilder
    private func glyph(of item: BarItem) -> some View {
        if let p = item.provider ?? model.accounts.snapshots[item.account ?? ""]?.account.provider {
            ProviderGlyph(provider: p, color: theme.text)
        } else {
            Image(systemName: "chart.bar.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.text)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
        }
    }

    private func title(of item: BarItem) -> String {
        BarTarget(item).title(model: model)
    }

    /// What the entry shows now, or why it doesn't.
    private func itemStatus(_ item: BarItem) -> String {
        let accounts = model.settings.accountSettings
        guard let reading = BarResolver.preview(item, config: bar, snapshots: model.accounts.snapshots, accounts: accounts)
        else {
            if item.group.map({ g in !accounts.groups.contains { $0.id == g } }) == true { return "Group was removed" }
            if let id = item.account, model.accounts.snapshots[id] == nil { return "Not signed in" }
            return "No data yet"
        }
        var parts = ["\(reading.windowLabel) · \(Format.remaining(reading.percent)) left"]
        if item.follows {
            parts.append([reading.provider.name, reading.name].compactMap { $0 }.joined(separator: " "))
        }
        if reading.stale { parts.append("not updated") }
        if bar.isLowOnly(item), BarResolver.left(reading.percent) > bar.threshold(of: item) {
            parts.append("hidden until \(bar.threshold(of: item))%")
        }
        return parts.joined(separator: " · ")
    }

    private var addMenu: some View {
        Menu {
            let snapshots = model.accounts.snapshots.values.sorted {
                ($0.account.provider.rawValue, $0.account.id) < ($1.account.provider.rawValue, $1.account.id)
            }
            Section("Account") {
                ForEach(snapshots, id: \.account.id) { s in
                    Button(BarTarget.account(s.account.id).title(model: model)) {
                        add(BarItem(account: s.account.id, provider: s.account.provider,
                                    window: model.defaultBarWindow(for: s.account)))
                    }
                }
            }
            Section("Most used") {
                Button("Any account") { add(BarItem()) }
                ForEach(ProviderID.allCases.filter { p in snapshots.contains { $0.account.provider == p } }) { p in
                    Button("Any \(p.name) account") { add(BarItem(provider: p)) }
                }
                ForEach(model.settings.accountSettings.groups) { g in
                    Button("In \(g.name)") { add(BarItem(group: g.id)) }
                }
            }
        } label: {
            HStack {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                Text("Add entry")
                Spacer()
            }
            .foregroundStyle(theme.text)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    private func add(_ item: BarItem) {
        withAnimation(.snappy(duration: 0.22)) {
            update { $0.items.append(item) }
            expanded = item.id
        }
    }

    private func remove(_ id: String) {
        withAnimation(.snappy(duration: 0.22)) {
            update { config in
                guard let i = config.items.firstIndex(where: { $0.id == id }) else { return }
                let removed = config.items.remove(at: i)
                // The group it started carries on from the next entry.
                if removed.startsGroup, i < config.items.count { config.items[i].startsGroup = true }
            }
            expanded = nil
        }
    }

    /// Moves the row to wherever it's dragged; the order is saved as it changes.
    private func rowDrag(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { g in
                let items = bar.items
                guard let current = items.firstIndex(where: { $0.id == id }) else { return }
                if dragged != id {
                    expanded = nil
                    dragged = id
                    dragStart = current
                }
                dragTranslation = g.translation.height
                let target = min(max(dragStart + Int((g.translation.height / Self.rowPitch).rounded()), 0), items.count - 1)
                guard target != current else { return }
                withAnimation(.snappy(duration: 0.2)) {
                    update { $0.items.move(fromOffsets: [current], toOffset: target > current ? target + 1 : target) }
                }
            }
            .onEnded { _ in
                withAnimation(.snappy(duration: 0.2)) {
                    dragged = nil
                    dragTranslation = 0
                }
            }
    }
}

/// Who an entry follows, as one value a picker can choose.
enum BarTarget: Hashable {
    case account(AccountID)
    case anyAccount
    case provider(ProviderID)
    case group(String)

    init(_ item: BarItem) {
        if let id = item.account { self = .account(id) }
        else if let g = item.group { self = .group(g) }
        else if let p = item.provider { self = .provider(p) }
        else { self = .anyAccount }
    }

    @MainActor
    func apply(to item: inout BarItem, model: AppModel) {
        item.account = nil
        item.group = nil
        item.provider = nil
        switch self {
        case .account(let id):
            item.account = id
            item.provider = model.accounts.snapshots[id]?.account.provider
        case .anyAccount: break
        case .provider(let p): item.provider = p
        case .group(let g): item.group = g
        }
    }

    @MainActor
    func title(model: AppModel) -> String {
        switch self {
        case .account(let id):
            guard let account = model.accounts.snapshots[id]?.account else { return "Signed-out account" }
            let label = model.settings.accountSettings.preferences[id]?.label ?? account.label
            let same = model.accounts.snapshots.values.filter { $0.account.provider == account.provider }.count
            guard let label, !label.isEmpty else { return same > 1 ? "\(account.provider.name) account" : account.provider.name }
            return "\(account.provider.name) · \(label)"
        case .anyAccount: return "Most used"
        case .provider(let p): return "Most used \(p.name)"
        case .group(let g):
            return model.settings.accountSettings.groups.first { $0.id == g }.map { "Most used in \($0.name)" } ?? "Removed group"
        }
    }
}

/// Options of one entry, under its row.
private struct BarItemEditor: View {
    let model: AppModel
    let item: BarItem
    let onChange: ((inout BarItem) -> Void) -> Void
    let onRemove: () -> Void
    @State private var nickname = ""
    @Environment(\.colorScheme) private var scheme

    private var theme: Theme { Theme(scheme) }
    private var bar: BarConfig { model.settings.barConfig }

    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.6)
            row("Shows") {
                Picker("Shows", selection: Binding(
                    get: { BarTarget(item) },
                    set: { target in onChange { target.apply(to: &$0, model: model) } })) {
                    ForEach(targets, id: \.self) { Text($0.title(model: model)).tag($0) }
                }
            }
            if windows.count > 1 {
                Divider().opacity(0.6)
                row("Limit") {
                    Picker("Limit", selection: Binding(
                        get: { windows.contains { $0.id == item.window } ? item.window : BarItem.highest },
                        set: { id in onChange { $0.window = id } })) {
                        Text("Highest").tag(BarItem.highest)
                        ForEach(windows, id: \.id) { Text($0.label).tag($0.id) }
                    }
                }
            }
            Divider().opacity(0.6)
            HStack {
                Text("Short name")
                Spacer()
                TextField("Account name", text: $nickname)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: 140, minHeight: 24)
                    .background(theme.text.opacity(0.06), in: Bento.pill)
                    .onSubmit(saveNickname)
                    .onChange(of: nickname) { _, value in
                        // Saved as typed, capped to what fits in the bar.
                        if value.count > 12 { nickname = String(value.prefix(12)) } else { saveNickname() }
                    }
            }
            .frame(height: 32)
            Divider().opacity(0.6)
            SettingsSwitchRow(title: "Own style", isOn: Binding(
                get: { item.look != nil },
                set: { on in withAnimation(.snappy(duration: 0.2)) { onChange { $0.look = on ? bar.look : nil } } }))
            if let look = item.look {
                Divider().opacity(0.6)
                BarLookEditor(look: Binding(get: { look }, set: { value in onChange { $0.look = value } }))
            }
            Divider().opacity(0.6)
            row("Show") {
                Picker("Show", selection: Binding(
                    get: { item.lowOnly.map { $0 ? 1 : 0 } ?? -1 },
                    set: { value in onChange { $0.lowOnly = value < 0 ? nil : value == 1 } })) {
                    Text(bar.lowOnly ? "Like the rest (when low)" : "Like the rest (always)").tag(-1)
                    Text("Always").tag(0)
                    Text("Only when low").tag(1)
                }
            }
            if bar.isLowOnly(item) {
                Divider().opacity(0.6)
                ThresholdRow(value: Binding(get: { bar.threshold(of: item) },
                                            set: { value in onChange { $0.lowThreshold = value } }))
            }
            Divider().opacity(0.6)
            SettingsSwitchRow(title: "Divider before", isOn: Binding(
                get: { item.startsGroup }, set: { on in onChange { $0.startsGroup = on } }))
            Divider().opacity(0.6)
            HStack {
                Spacer()
                Button("Remove", role: .destructive, action: onRemove)
                    .buttonStyle(PillButtonStyle(destructive: true))
            }
            .frame(height: 40)
        }
        .padding(.leading, 24)
        .onAppear { nickname = item.nickname ?? "" }
    }

    private func saveNickname() {
        let value = nickname.trimmingCharacters(in: .whitespaces)
        onChange { $0.nickname = value.isEmpty ? nil : value }
    }

    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer()
            control()
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .controlSize(.small)
        }
        .frame(height: 32)
    }

    private var targets: [BarTarget] {
        let snapshots = model.accounts.snapshots.values.sorted {
            ($0.account.provider.rawValue, $0.account.id) < ($1.account.provider.rawValue, $1.account.id)
        }
        var list = snapshots.map { BarTarget.account($0.account.id) } + [.anyAccount]
        list += ProviderID.allCases.filter { p in snapshots.contains { $0.account.provider == p } }.map(BarTarget.provider)
        list += model.settings.accountSettings.groups.map { BarTarget.group($0.id) }
        // Keep the current choice listed even when its account signed out or its group is gone.
        let current = BarTarget(item)
        if !list.contains(current) { list.insert(current, at: 0) }
        return list
    }

    /// Every window the entry's accounts report, so a limit can be picked before it shows up on all of them.
    private var windows: [LimitWindow] {
        var seen: Set<String> = []
        return BarResolver.candidates(for: item, snapshots: model.accounts.snapshots, accounts: model.settings.accountSettings)
            .flatMap { $0.state.limits?.windows ?? [] }
            .filter { seen.insert($0.id).inserted }
    }
}

/// Icon, name, number, gauge and color of an entry.
struct BarLookEditor: View {
    @Binding var look: BarLook
    @Environment(\.colorScheme) private var scheme

    private var theme: Theme { Theme(scheme) }

    var body: some View {
        VStack(spacing: 0) {
            SettingsSwitchRow(title: "Icon", isOn: $look.icon)
            Divider().opacity(0.6)
            SettingsSwitchRow(title: "Account name", isOn: $look.name)
            Divider().opacity(0.6)
            SettingsSwitchRow(title: "Percent left", isOn: $look.percent)
            Divider().opacity(0.6)
            HStack {
                Text("Gauge")
                Spacer()
                PillSegmented(options: BarGauge.allCases, selection: $look.gauge, style: .segmented(theme),
                              compact: true, accessibilityLabel: "Gauge") { $0.title }
            }
            .frame(height: 32)
            Divider().opacity(0.6)
            HStack {
                Text("Color")
                Spacer()
                tones
            }
            .frame(height: 32)
        }
    }

    private var tones: some View {
        HStack(spacing: 4) {
            ForEach(BarTone.allCases, id: \.self) { tone in
                let selected = tone == look.tone
                Button {
                    withAnimation(.snappy(duration: 0.2)) { look.tone = tone }
                } label: {
                    Circle().fill(tone.token.map(theme.color) ?? theme.text)
                        .overlay { Circle().strokeBorder(theme.hairline, lineWidth: 0.5) }
                        .frame(width: 14, height: 14)
                        .padding(3)
                        .overlay { if selected { Circle().strokeBorder(theme.text.opacity(0.6), lineWidth: 1.5) } }
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(PressStyle())
                .hoverTip(tone == .system ? "Menu bar text" : tone.title)
                .accessibilityLabel(tone == .system ? "Menu bar text color" : tone.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// "Show at 20% left", in steps of five.
private struct ThresholdRow: View {
    @Binding var value: Int
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack {
            Text("Show at")
            Spacer()
            Text("\(value)% left").monospacedDigit().foregroundStyle(Theme(scheme).secondary)
            // Snaps to steps of five, so a threshold typed into the file as 23 still steps cleanly.
            Stepper("Show at \(value)% left",
                    onIncrement: { value = BarConfig.clamped((value / 5 + 1) * 5) },
                    onDecrement: { value = BarConfig.clamped((value - 1) / 5 * 5) })
                .labelsHidden()
                .controlSize(.small)
        }
        .frame(height: 32)
    }
}

/// A title and a small switch, the way every settings row looks.
struct SettingsSwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(height: 32)
    }
}
