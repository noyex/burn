import AppKit
import SwiftUI

/// Settings subpage for a local CLIProxyAPI: discovery, Keychain management key, OAuth accounts,
/// per-account models and actions, routing with config-rewrite confirmation, local service control,
/// and setup snippets for T3 Code and CLIs.
struct CLIProxySettingsView: View {
    let controller: CLIProxyController
    let onBack: () -> Void

    @State private var addressInput = ""
    @State private var editingAddress = false
    @State private var keyInput = ""
    @State private var expandedAccount: String?
    @State private var expandedModels: Set<String> = []
    @State private var confirmingAction: String?
    @State private var priorityDrafts: [String: String] = [:]
    @State private var weightDrafts: [String: String] = [:]
    @State private var draftStrategy: CLIProxyRoutingStrategy?
    @State private var draftAffinity: Bool?
    @State private var draftTTL: String?
    @State private var showingGuides = false
    @State private var copiedSnippet: String?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var theme: Theme { Theme(scheme) }
    private static let ttlOptions = ["15m", "30m", "1h", "2h", "6h"]
    private static let loginProviders: [(CLIProxyProvider, ProviderID, String)] = [
        (.codex, .codex, "Codex"),
        (.claude, .claude, "Claude"),
        (.antigravity, .antigravity, "Antigravity"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Bento.gap) {
            header
            ViewThatFits(in: .vertical) {
                content
                ScrollView(.vertical, showsIndicators: false) {
                    content
                }
                .frame(height: 580)
            }
        }
        .onAppear {
            addressInput = controller.endpoint?.description ?? "127.0.0.1:\(CLIProxyEndpoint.defaultPort)"
            syncRoutingDraft()
            if controller.phase == .idle {
                Task { await controller.refresh() }
            }
        }
        .onChange(of: controller.endpoint) { _, next in
            if let next { addressInput = next.description }
        }
        .onChange(of: controller.routing) { _, _ in
            syncRoutingDraft()
        }
        .onDisappear {
            if controller.login?.phase == .starting || controller.login?.phase == .waiting {
                controller.cancelLogin()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            RoundIconButton(systemName: "chevron.left", label: "Back", action: onBack)
            Text("CLIProxyAPI").font(.brand(14, .bold))
            Spacer()
            let loading = controller.phase == .searching || controller.phase == .checking
            RoundIconButton(systemName: "arrow.clockwise", label: "Refresh CLIProxyAPI") {
                Task { await controller.refresh() }
            }
            .disabled(loading)
            .opacity(loading ? 0.5 : 1)
        }
        .padding(.bottom, 4)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Bento.gap) {
            if let notice = controller.notice {
                noticeBanner(notice)
            }
            connectionSection
            // Setup and Start only help while nothing answers; a running proxy is managed above.
            if controller.phase == .notFound || controller.phase == .failed(.notRunning) {
                localSetupSection
            }
            if controller.connected {
                accountsSection
                routingSection
            }
            connectToolsSection
        }
    }

    // MARK: - Notice

    private func noticeBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.danger)
                .padding(.top, 2)
            Text(text)
                .font(.brand(11))
                .foregroundStyle(theme.danger)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                controller.clearNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss message")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(theme.neutral, in: Bento.smallShape)
    }

    // MARK: - Connection and key

    @ViewBuilder
    private var connectionSection: some View {
        SettingsSectionTitle("CONNECTION")
        SettingsGroup {
            switch controller.phase {
            case .idle, .searching, .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(controller.phase == .checking ? "Checking management key…" : "Looking for CLIProxyAPI…")
                        .foregroundStyle(theme.secondary)
                    Spacer()
                }
                .frame(height: 36)

            case .connected:
                connectedRows

            case .notFound, .failed(.notRunning):
                notRunningRows

            case .needsKey, .failed:
                keyEntryRows
            }
        }
    }

    @ViewBuilder
    private var connectedRows: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(controller.endpoint?.description ?? "127.0.0.1:\(CLIProxyEndpoint.defaultPort)")
                    .font(.system(size: 11, design: .monospaced))
                if let version = controller.server?.version {
                    Text("Connected, v\(version)").font(.brand(10)).foregroundStyle(theme.secondary)
                } else {
                    Text("Connected").font(.brand(10)).foregroundStyle(theme.secondary)
                }
            }
            Spacer()
            Button(editingAddress ? "Done" : "Change") {
                withAnimation(.snappy(duration: 0.2)) { editingAddress.toggle() }
            }
            .buttonStyle(PillButtonStyle())
        }
        .padding(.vertical, 8)

        if editingAddress {
            Divider().opacity(0.6)
            addressEditor
        }

        if controller.canManageService || controller.install?.configExists == true {
            Divider().opacity(0.6)
            HStack(spacing: 6) {
                if controller.canManageService {
                    let busy = controller.busy.contains("service")
                    Button(busy ? "Working…" : "Restart") {
                        Task { await controller.runService(.restart) }
                    }
                    .buttonStyle(PillButtonStyle())
                    .disabled(busy)

                    if confirmingAction == "service.stop" {
                        Button("Stop now") {
                            confirmingAction = nil
                            Task { await controller.runService(.stop) }
                        }
                        .buttonStyle(PillButtonStyle(destructive: true))
                        .disabled(busy)
                        Button("Cancel") { confirmingAction = nil }
                            .buttonStyle(PillButtonStyle())
                    } else {
                        Button("Stop") { confirmingAction = "service.stop" }
                            .buttonStyle(PillButtonStyle(destructive: true))
                            .disabled(busy)
                    }
                }
                Spacer(minLength: 0)
                if controller.install?.configExists == true {
                    Button("Config") { controller.openConfig() }
                        .buttonStyle(PillButtonStyle())
                        .hoverTip("Open config file")
                }
            }
            .padding(.vertical, 8)
        }

        Divider().opacity(0.6)
        HStack(spacing: 8) {
            Text("Management key")
            Spacer()
            if confirmingAction == "key.forget" {
                Button("Forget key") {
                    confirmingAction = nil
                    Task { await controller.forgetKey() }
                }
                .buttonStyle(PillButtonStyle(destructive: true))
                Button("Cancel") { confirmingAction = nil }
                    .buttonStyle(PillButtonStyle())
            } else {
                Text("Keychain").font(.brand(11)).foregroundStyle(theme.secondary)
                Button("Forget") { confirmingAction = "key.forget" }
                    .buttonStyle(PillButtonStyle())
            }
        }
        .frame(minHeight: 34)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var notRunningRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CLIProxyAPI was not found on loopback.")
                .font(.brand(11))
                .foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            addressEditor
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var keyEntryRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let endpoint = controller.endpoint {
                HStack {
                    Text(endpoint.description).font(.system(size: 11, design: .monospaced))
                    Spacer()
                    Button(editingAddress ? "Done" : "Change") {
                        withAnimation(.snappy(duration: 0.2)) { editingAddress.toggle() }
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
            if editingAddress {
                addressEditor
            }
            Text(phaseGuidance)
                .font(.brand(11))
                .foregroundStyle(isErrorPhase ? theme.danger : theme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isManagementOffPhase {
                let sampleKey = controller.proposedKey ?? "your-secret-key"
                snippetBox(CLIProxySetup.managementSnippet(key: sampleKey), id: "mgmt-snippet")
                HStack(spacing: 6) {
                    if controller.proposedKey == nil {
                        Button("New key") { controller.proposeKey() }
                            .buttonStyle(PillButtonStyle())
                    }
                    if controller.install?.configExists == true {
                        Button("Config") { controller.openConfig() }
                            .buttonStyle(PillButtonStyle())
                    }
                    if controller.canManageService {
                        Button("Restart") { Task { await controller.runService(.restart) } }
                            .buttonStyle(PillButtonStyle())
                            .disabled(controller.busy.contains("service"))
                    }
                    Spacer(minLength: 0)
                }
            }

            HStack(spacing: 6) {
                SecureField("Management key", text: $keyInput)
                    .textFieldStyle(.plain)
                    .font(.brand(12))
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(theme.base, in: Bento.smallShape)
                    .overlay { Bento.smallShape.strokeBorder(theme.hairline, lineWidth: 0.5) }
                    .onSubmit { submitKey() }
                Button("Save") { submitKey() }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("Stored in macOS Keychain for this loopback address only.")
                .font(.brand(10))
                .foregroundStyle(theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 10)
    }

    private var addressEditor: some View {
        HStack(spacing: 6) {
            TextField("127.0.0.1:8317", text: $addressInput)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(theme.base, in: Bento.smallShape)
                .overlay { Bento.smallShape.strokeBorder(theme.hairline, lineWidth: 0.5) }
                .onSubmit { connectTypedAddress() }
            Button("Connect") { connectTypedAddress() }
                .buttonStyle(PillButtonStyle(prominent: true))
                .disabled(addressInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.vertical, 6)
    }

    private var isManagementOffPhase: Bool {
        switch controller.phase {
        case .failed(.managementKeyNotSet), .failed(.managementUnavailable): true
        default: false
        }
    }

    private var isErrorPhase: Bool {
        switch controller.phase {
        case .failed: true
        default: false
        }
    }

    private var phaseGuidance: String {
        switch controller.phase {
        case .needsKey, .failed(.missingKey):
            return "Enter the management key from your CLIProxyAPI config to connect."
        case .failed(.unauthorized), .failed(.invalidKey):
            return "CLIProxyAPI rejected that key. Burn paused requests to avoid the 30-minute lockout. Enter a valid key to retry."
        case .failed(.locked(let message)):
            return "\(message). Wait for the lockout to clear, then enter a valid key."
        case .failed(.managementKeyNotSet), .failed(.managementUnavailable):
            return "Management API is off. Set secret-key under management in your config, restart the proxy, then enter the same key below. The proxy keeps only a hash of it, so save the key first."
        case .failed(let error):
            return error.localizedDescription
        default:
            return ""
        }
    }

    // MARK: - Local setup and first install

    @ViewBuilder
    private var localSetupSection: some View {
        SettingsSectionTitle("LOCAL SETUP")
        SettingsGroup {
            let install = controller.install ?? .manual
            switch install.kind {
            case .homebrew:
                VStack(alignment: .leading, spacing: 8) {
                    if !install.configExists {
                        Text("CLIProxyAPI is installed via Homebrew, with no config file yet. Burn can write a loopback-only config without overwriting existing files.")
                            .font(.brand(11))
                            .foregroundStyle(theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let key = controller.proposedKey {
                            snippetBox(key, id: "proposed-key")
                            HStack(spacing: 6) {
                                Button("Create config & save key") {
                                    Task { await controller.createConfig() }
                                }
                                .buttonStyle(PillButtonStyle(prominent: true))
                                Spacer(minLength: 0)
                            }
                        } else {
                            Button("Prepare config") { controller.proposeKey() }
                                .buttonStyle(PillButtonStyle())
                        }
                        Divider().opacity(0.6)
                    }
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Homebrew service")
                            if let path = install.configPath {
                                Text(path).font(.system(size: 10, design: .monospaced)).foregroundStyle(theme.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 0)
                        if install.configExists {
                            Button("Config") { controller.openConfig() }
                                .buttonStyle(PillButtonStyle())
                        }
                        let busy = controller.busy.contains("service")
                        Button(busy ? "Starting…" : "Start") {
                            Task { await controller.runService(.start) }
                        }
                        .buttonStyle(PillButtonStyle(prominent: true))
                        .disabled(busy)
                    }
                }
                .padding(.vertical, 10)

            case .homebrewAvailable:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Homebrew is available. Install CLIProxyAPI locally, or run the command yourself.")
                        .font(.brand(11))
                        .foregroundStyle(theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        let busy = controller.busy.contains("service")
                        if confirmingAction == "service.install" {
                            Button(busy ? "Installing…" : "Install now") {
                                confirmingAction = nil
                                Task { await controller.runService(.install) }
                            }
                            .buttonStyle(PillButtonStyle(prominent: true))
                            .disabled(busy)
                            Button("Cancel") { confirmingAction = nil }
                                .buttonStyle(PillButtonStyle())
                        } else {
                            Button(busy ? "Installing…" : "Install via Homebrew") {
                                confirmingAction = "service.install"
                            }
                            .buttonStyle(PillButtonStyle(prominent: true))
                            .disabled(busy)
                        }
                        Spacer(minLength: 0)
                    }
                    CommandChip(command: CLIProxySetup.installCommand)
                }
                .padding(.vertical, 10)

            case .manual:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Install CLIProxyAPI, set server.host to \"127.0.0.1\" and management.secret-key in its config, start it, then connect above.")
                        .font(.brand(11))
                        .foregroundStyle(theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    CommandChip(command: CLIProxySetup.installCommand)
                    Button("Open releases page") { controller.open(CLIProxySetup.releasesURL) }
                        .buttonStyle(PillButtonStyle())
                }
                .padding(.vertical, 10)
            }
        }
    }

    // MARK: - Accounts and OAuth

    @ViewBuilder
    private var accountsSection: some View {
        SettingsSectionTitle("ACCOUNTS")
        SettingsGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text("Add account via browser sign-in")
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
                HStack(spacing: 6) {
                    let loginActive = controller.login?.phase == .starting || controller.login?.phase == .waiting
                    ForEach(Self.loginProviders, id: \.0.apiName) { proxyProvider, id, label in
                        Button {
                            controller.startLogin(proxyProvider)
                        } label: {
                            HStack(spacing: 5) {
                                ProviderGlyph(provider: id, size: 11, color: theme.text)
                                Text(label).font(.brand(11, .medium))
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(theme.base, in: Bento.pill)
                            .overlay { Bento.pill.strokeBorder(theme.hairline, lineWidth: 0.5) }
                            .contentShape(Bento.pill)
                        }
                        .buttonStyle(PressStyle())
                        .disabled(loginActive)
                        .opacity(loginActive ? 0.5 : 1)
                    }
                    Spacer(minLength: 0)
                }
                if let login = controller.login {
                    Divider().opacity(0.6)
                    loginStatusRow(login)
                }
            }
            .padding(.vertical, 10)
        }

        SettingsGroup {
            let list = controller.shownAccounts
            if list.isEmpty {
                Text("No Claude, Codex or Antigravity accounts yet. Sign in above to add one.")
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
            } else {
                ForEach(Array(list.enumerated()), id: \.element.id) { idx, account in
                    if idx > 0 { Divider().opacity(0.6) }
                    accountRow(account)
                }
            }
        }

        if controller.otherAccountCount > 0 {
            let count = controller.otherAccountCount
            Text("\(count) other provider \(count == 1 ? "account" : "accounts") in CLIProxyAPI (kept out of Burn cards).")
                .font(.brand(10))
                .foregroundStyle(theme.secondary)
                .padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private func loginStatusRow(_ login: CLIProxyController.Login) -> some View {
        let name = providerTitle(login.provider)
        switch login.phase {
        case .starting, .waiting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(login.phase == .starting ? "Starting \(name) sign-in…" : "Finish \(name) sign-in in your browser…")
                    .font(.brand(11))
                    .foregroundStyle(theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Cancel") { controller.cancelLogin() }
                    .buttonStyle(PillButtonStyle())
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message).font(.brand(11)).foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button("Retry") { controller.startLogin(login.provider) }
                        .buttonStyle(PillButtonStyle(prominent: true))
                    Button("Dismiss") { controller.dismissLogin() }
                        .buttonStyle(PillButtonStyle())
                }
            }
        case .done:
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.text)
                Text("\(name) account connected.").font(.brand(11))
                Spacer(minLength: 0)
                Button("Done") { controller.dismissLogin() }
                    .buttonStyle(PillButtonStyle())
            }
        }
    }

    @ViewBuilder
    private func accountRow(_ account: CLIProxyAccount) -> some View {
        let expanded = expandedAccount == account.id
        let providerID = CLIProxyAccounts.provider(account.provider)
        let status = accountStatus(account)

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                    expandedAccount = expanded ? nil : account.id
                }
                if !expanded {
                    priorityDrafts[account.id] = account.priority.map(String.init) ?? ""
                    weightDrafts[account.id] = account.weight.map(String.init) ?? ""
                    Task { await controller.loadModels(for: account) }
                }
            } label: {
                HStack(spacing: 8) {
                    if let providerID {
                        ProviderGlyph(provider: providerID, size: 12, color: account.disabled ? theme.secondary : theme.text)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(accountTitle(account))
                                .font(.brand(12, .medium))
                                .foregroundStyle(account.disabled ? theme.secondary : theme.text)
                                .lineLimit(1)
                            if let plan = accountPlan(account) {
                                Text(plan)
                                    .font(.brand(10))
                                    .foregroundStyle(theme.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Text(status.text)
                            .font(.brand(10))
                            .foregroundStyle(status.isAlert ? theme.danger : theme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.secondary)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                accountDetail(account)
                    .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder
    private func accountDetail(_ account: CLIProxyAccount) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = account.statusMessage, !message.isEmpty {
                Text(message)
                    .font(.brand(10))
                    .foregroundStyle(account.requiresSignIn || account.quotaBlocked ? theme.danger : theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            modelsBlock(account)
            priorityWeightRow(account)
            accountActionsRow(account)
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func modelsBlock(_ account: CLIProxyAccount) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Models").font(.brand(10, .bold)).foregroundStyle(theme.secondary)
            switch controller.models[account.id] {
            case nil:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Loading models…").font(.brand(10)).foregroundStyle(theme.secondary)
                }
            case .failure(let error):
                Text(error.localizedDescription).font(.brand(10)).foregroundStyle(theme.danger)
            case .success(let list) where list.isEmpty:
                Text("No models reported for this account.").font(.brand(10)).foregroundStyle(theme.secondary)
            case .success(let list):
                let showAll = expandedModels.contains(account.id)
                let visible = showAll ? list : Array(list.prefix(5))
                let names = visible.map { $0.displayName ?? $0.id }.joined(separator: ", ")
                Text(names)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if list.count > 5 {
                    Button(showAll ? "Show fewer" : "Show all \(list.count) models") {
                        if showAll { expandedModels.remove(account.id) } else { expandedModels.insert(account.id) }
                    }
                    .buttonStyle(.plain)
                    .font(.brand(10, .bold))
                    .foregroundStyle(theme.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func priorityWeightRow(_ account: CLIProxyAccount) -> some View {
        let pText = Binding(
            get: { priorityDrafts[account.id] ?? account.priority.map(String.init) ?? "" },
            set: { priorityDrafts[account.id] = $0 })
        let wText = Binding(
            get: { weightDrafts[account.id] ?? account.weight.map(String.init) ?? "" },
            set: { weightDrafts[account.id] = $0 })
        let parsedPriority = Int(pText.wrappedValue.trimmingCharacters(in: .whitespaces))
        let parsedWeight = Int(wText.wrappedValue.trimmingCharacters(in: .whitespaces))
        let changed = (parsedPriority != nil && parsedPriority != account.priority)
            || (parsedWeight != nil && parsedWeight != account.weight)
        let busy = controller.busy.contains(CLIProxyController.actionID("fields", account))

        HStack(spacing: 6) {
            Text("Priority").font(.brand(10)).foregroundStyle(theme.secondary)
            TextField("0", text: pText)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .frame(width: 38, height: 24)
                .padding(.horizontal, 6)
                .background(theme.base, in: Bento.smallShape)
                .overlay { Bento.smallShape.strokeBorder(theme.hairline, lineWidth: 0.5) }
            Text("Weight").font(.brand(10)).foregroundStyle(theme.secondary)
            TextField("1", text: wText)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .frame(width: 44, height: 24)
                .padding(.horizontal, 6)
                .background(theme.base, in: Bento.smallShape)
                .overlay { Bento.smallShape.strokeBorder(theme.hairline, lineWidth: 0.5) }
            Spacer(minLength: 0)
            if changed {
                Button(busy ? "Saving…" : "Save") {
                    Task { await controller.setPriority(parsedPriority, weight: parsedWeight, account) }
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                .disabled(busy)
            }
        }
    }

    @ViewBuilder
    private func accountActionsRow(_ account: CLIProxyAccount) -> some View {
        let disableID = CLIProxyController.actionID("disable", account)
        let deleteID = CLIProxyController.actionID("delete", account)
        let cooldownID = CLIProxyController.actionID("cooldown", account)
        let affinityID = CLIProxyController.actionID("affinity", account)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if account.requiresSignIn {
                    Button("Sign in again") {
                        controller.startLogin(account.provider, recovering: account)
                    }
                    .buttonStyle(PillButtonStyle(prominent: true))
                }

                if account.disabled {
                    Button(controller.busy.contains(disableID) ? "Enabling…" : "Enable") {
                        Task { await controller.setDisabled(false, account) }
                    }
                    .buttonStyle(PillButtonStyle())
                    .disabled(controller.busy.contains(disableID))
                } else if confirmingAction == disableID {
                    Button("Disable now") {
                        confirmingAction = nil
                        Task { await controller.setDisabled(true, account) }
                    }
                    .buttonStyle(PillButtonStyle(destructive: true))
                    Button("Cancel") { confirmingAction = nil }
                        .buttonStyle(PillButtonStyle())
                } else {
                    Button("Disable") { confirmingAction = disableID }
                        .buttonStyle(PillButtonStyle())
                        .disabled(controller.busy.contains(disableID))
                }

                if account.quotaBlocked || account.unavailable || account.nextRetryAfter != nil {
                    Button(controller.busy.contains(cooldownID) ? "Resetting…" : "Reset cooldown") {
                        Task { await controller.resetCooldown(account) }
                    }
                    .buttonStyle(PillButtonStyle())
                    .disabled(controller.busy.contains(cooldownID))
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                if confirmingAction == affinityID {
                    Button("Release sessions") {
                        confirmingAction = nil
                        Task { await controller.releaseSessions(account) }
                    }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    Button("Cancel") { confirmingAction = nil }
                        .buttonStyle(PillButtonStyle())
                } else {
                    Button("Release sessions") { confirmingAction = affinityID }
                        .buttonStyle(PillButtonStyle())
                        .disabled(controller.busy.contains(affinityID))
                }

                Spacer(minLength: 0)

                if confirmingAction == deleteID {
                    Button("Disconnect") {
                        confirmingAction = nil
                        Task { await controller.disconnect(account) }
                    }
                    .buttonStyle(PillButtonStyle(destructive: true))
                    Button("Cancel") { confirmingAction = nil }
                        .buttonStyle(PillButtonStyle())
                } else {
                    Button("Disconnect") { confirmingAction = deleteID }
                        .buttonStyle(PillButtonStyle(destructive: true))
                        .disabled(controller.busy.contains(deleteID))
                }
            }
        }
    }

    // MARK: - Routing

    @ViewBuilder
    private var routingSection: some View {
        if let routing = controller.routing {
            let selectedStrategy = draftStrategy ?? routing.strategy ?? .roundRobin
            let selectedAffinity = draftAffinity ?? routing.sessionAffinity
            let selectedTTL = draftTTL ?? routing.sessionAffinityTTL ?? "1h"
            let strategyDirty = selectedStrategy != (routing.strategy ?? .roundRobin)
            let affinityDirty = selectedAffinity != routing.sessionAffinity
            let ttlDirty = selectedAffinity && selectedTTL != (routing.sessionAffinityTTL ?? "1h")
            let dirty = strategyDirty || affinityDirty || ttlDirty

            SettingsSectionTitle("ROUTING")
            SettingsGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Strategy").font(.brand(11)).foregroundStyle(theme.secondary)
                    PillSegmented(
                        options: CLIProxyRoutingStrategy.allCases,
                        selection: Binding(get: { selectedStrategy }, set: { draftStrategy = $0 }),
                        style: .segmented(theme),
                        compact: true,
                        accessibilityLabel: "Routing strategy"
                    ) { strategyTitle($0) }
                }
                .padding(.vertical, 8)

                Divider().opacity(0.6)
                HStack {
                    Text("Session affinity")
                    Spacer()
                    Toggle("Session affinity", isOn: Binding(get: { selectedAffinity }, set: { draftAffinity = $0 }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .frame(height: 32)

                if selectedAffinity {
                    Divider().opacity(0.6)
                    HStack {
                        Text("Affinity TTL")
                        Spacer()
                        Picker("Affinity TTL", selection: Binding(get: { selectedTTL }, set: { draftTTL = $0 })) {
                            ForEach(ttlChoices(including: selectedTTL), id: \.self) { ttl in
                                Text(ttl).tag(ttl)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .controlSize(.small)
                    }
                    .frame(height: 32)
                }

                if dirty {
                    Divider().opacity(0.6)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Saving updates CLIProxyAPI's config file. The first v8 write migrates legacy configs to the v8 layout (comments stay intact).")
                            .font(.brand(10))
                            .foregroundStyle(theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            let saving = controller.busy.contains("routing.strategy")
                                || controller.busy.contains("routing.affinity")
                                || controller.busy.contains("routing.ttl")
                            Button(saving ? "Saving…" : "Apply routing") {
                                Task {
                                    await applyRouting(strategyDirty: strategyDirty ? selectedStrategy : nil,
                                                       affinityDirty: affinityDirty ? selectedAffinity : nil,
                                                       ttlDirty: ttlDirty ? selectedTTL : nil)
                                }
                            }
                            .buttonStyle(PillButtonStyle(prominent: true))
                            .disabled(saving)
                            Button("Cancel") { syncRoutingDraft() }
                                .buttonStyle(PillButtonStyle())
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }

    // MARK: - Connect T3 Code and CLIs

    @ViewBuilder
    private var connectToolsSection: some View {
        SettingsSectionTitle("CONNECT TOOLS")
        SettingsGroup {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { showingGuides.toggle() }
            } label: {
                HStack {
                    Text("Connect T3 Code & CLIs")
                    Spacer()
                    Image(systemName: showingGuides ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.secondary)
                }
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showingGuides {
                ForEach(CLIProxySetup.clientGuides(endpoint: controller.endpoint)) { guide in
                    Divider().opacity(0.6)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(guide.title).font(.brand(11, .bold))
                        Text(guide.note)
                            .font(.brand(10))
                            .foregroundStyle(theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        snippetBox(guide.snippet, id: "guide-\(guide.id)")
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }

    // MARK: - Helpers

    private func snippetBox(_ text: String, id: String) -> some View {
        let copied = copiedSnippet == id
        return HStack(alignment: .top, spacing: 6) {
            Text(text)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copiedSnippet = id
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    if copiedSnippet == id { copiedSnippet = nil }
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverTip(copied ? "Copied" : "Copy")
            .accessibilityLabel("Copy snippet")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(theme.base, in: Bento.smallShape)
        .overlay { Bento.smallShape.strokeBorder(theme.hairline, lineWidth: 0.5) }
    }

    private func submitKey() {
        let key = keyInput
        keyInput = ""
        Task { await controller.storeKey(key) }
    }

    private func connectTypedAddress() {
        let addr = addressInput
        editingAddress = false
        Task { await controller.connect(address: addr) }
    }

    private func syncRoutingDraft() {
        draftStrategy = controller.routing?.strategy ?? .roundRobin
        draftAffinity = controller.routing?.sessionAffinity ?? false
        draftTTL = controller.routing?.sessionAffinityTTL ?? "1h"
    }

    private func applyRouting(strategyDirty: CLIProxyRoutingStrategy?, affinityDirty: Bool?, ttlDirty: String?) async {
        if let strategyDirty { await controller.setStrategy(strategyDirty) }
        if controller.notice != nil { return }
        if let affinityDirty { await controller.setSessionAffinity(affinityDirty) }
        if controller.notice != nil { return }
        if let ttlDirty { await controller.setSessionAffinityTTL(ttlDirty) }
    }

    private func ttlChoices(including current: String) -> [String] {
        Self.ttlOptions.contains(current) ? Self.ttlOptions : Self.ttlOptions + [current]
    }

    private func strategyTitle(_ strategy: CLIProxyRoutingStrategy) -> String {
        switch strategy {
        case .roundRobin: "Round-robin"
        case .weightedRoundRobin: "Weighted"
        case .fillFirst: "Fill-first"
        }
    }

    private func providerTitle(_ provider: CLIProxyProvider) -> String {
        switch provider {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .other(let raw): raw.capitalized
        }
    }

    private func accountTitle(_ account: CLIProxyAccount) -> String {
        CLIProxyAccounts.label(account) ?? account.name
    }

    private func accountPlan(_ account: CLIProxyAccount) -> String? {
        switch account.provider {
        case .codex:
            return CLIProxyQuotaReader.codexPlan(account.codexPlan)
        case .claude:
            return CLIProxyQuotaReader.claudePlan(organizationType: account.claudeOrganizationType,
                                                  tier: account.claudeRateLimitTier)
        default:
            return nil
        }
    }

    private func accountStatus(_ account: CLIProxyAccount) -> (text: String, isAlert: Bool) {
        if account.requiresSignIn { return ("Sign in required", true) }
        if account.disabled { return ("Disabled", false) }
        if account.quotaBlocked {
            if let retry = account.nextRetryAfter, retry > .now {
                return ("Cooling down (\(Format.shortReset(retry)))", true)
            }
            return ("Cooling down", true)
        }
        if account.unavailable { return ("Unavailable", true) }
        if account.status.lowercased() == "active" { return ("Active", false) }
        return (account.status.capitalized, account.status.lowercased() == "error")
    }
}
