import SwiftUI

/// Another machine's CPU, memory and free disk space in one block, under the Mac's own readings.
struct RemoteMachineCard: View {
    let monitor: RemoteMonitor

    @PanelTheme private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text(monitor.name).font(theme.font(12, .bold)).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(status).font(theme.font(11, warning == nil ? .medium : .bold))
                    .foregroundStyle(warning == .full ? theme.color(.danger) : warning == .warn ? theme.text : theme.secondary)
            }
            .lineLimit(1)
            switch monitor.status {
            case .online, .connecting:
                HStack(alignment: .top, spacing: 14) {
                    stat("CPU", value: cpu, fraction: monitor.reading?.cpu.map { $0 / 100 })
                    stat("Memory", value: memory, fraction: monitor.reading?.memory.map { Double($0.used) / Double(max($0.total, 1)) })
                    stat("Disk free", value: disk, fraction: volume.map { Double($0.disk.used) / Double(max($0.disk.total, 1)) })
                        .hoverTip(volume.map { "\($0.path), \(Format.bytes($0.disk.total)) in total" } ?? "")
                }
                .padding(.top, 12)
            case .offline:
                message("Can't reach it over SSH. Trying again every few seconds.")
            case .unsupported:
                message("Only Linux machines can be read for now.")
            }
        }
        .foregroundStyle(theme.text)
        .block(.neutral)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(monitor.name)
        .accessibilityValue(spoken)
    }

    private var volume: RemoteReading.Volume? { monitor.reading?.volume }
    private var cpu: (String, String)? { monitor.reading?.cpu.map { ("\(Int($0.rounded()))", "%") } }
    private var memory: (String, String)? { monitor.reading?.memory.map { Format.memoryParts($0.used) } }
    private var disk: (String, String)? { volume.map { Format.bytesParts($0.disk.free) } }

    private var problem: SystemAlert? {
        monitor.reading.flatMap { SystemAlert(remote: $0, machine: monitor.name) }
    }
    private var warning: MenuBarImage.Level? { problem?.level }

    private var status: String {
        switch monitor.status {
        case .connecting: return "Connecting…"
        case .offline: return "Offline"
        case .unsupported: return "Not supported"
        case .online:
            guard let problem else { return "Online" }
            return switch problem.kind {
            case .disk: problem.level == .full ? "Disk full" : "Low disk"
            case .memory: problem.level == .full ? "Out of memory" : "Low memory"
            }
        }
    }

    private var spoken: String {
        guard let r = monitor.reading else { return status }
        return [status, r.cpu.map { "CPU \(Int($0.rounded()))%" },
                r.memory.map { "\(Format.memory($0.used)) of \(Format.memory($0.total)) memory used" },
                volume.map { "\(Format.bytes($0.disk.free)) free on \($0.path)" }].compactMap { $0 }.joined(separator: ", ")
    }

    private func stat(_ title: String, value: (String, String)?, fraction: Double?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(theme.font(11)).foregroundStyle(theme.secondary).lineLimit(1)
            if let value {
                BigValue(number: value.0, unit: value.1, size: 23, color: theme.text).padding(.top, 2)
            } else {
                Pulse { theme.pill.fill(theme.text.opacity(0.18)).frame(width: 44, height: 20) }.padding(.vertical, 4)
            }
            ThemedMeter(fraction: fraction ?? 0, ink: theme.text, legacyThickness: 6).padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func message(_ text: String) -> some View {
        Text(text).font(theme.font(11)).foregroundStyle(theme.secondary)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
    }
}

/// Settings row for the machine shown on the System screen; an empty field turns it off.
struct RemoteMachineSettings: View {
    let model: AppModel

    @State private var input = ""
    @State private var invalid = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    private var theme: Theme { Theme(scheme) }

    var body: some View {
        SettingsGroup {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("Other machine").fixedSize()
                    Spacer(minLength: 8)
                    TextField("SSH name or user@host", text: $input)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 8)
                        .frame(maxWidth: 164)
                        .frame(height: 24)
                        .background(theme.base, in: Bento.smallShape)
                        .overlay { Bento.smallShape.strokeBorder(theme.hairline, lineWidth: 0.5) }
                        .focused($focused)
                        .onSubmit(save)
                        .accessibilityLabel("Other machine, SSH name")
                }
                .frame(height: 36)
                Text(invalid ? "That isn't a machine name SSH can use."
                     : "Shows a Linux machine's CPU, memory and disk on the System screen. Needs SSH that works without a password.")
                    .font(.brand(10.5))
                    .foregroundStyle(invalid ? theme.color(.danger) : theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 9)
            }
        }
        .onAppear { input = model.settings.remoteHost ?? "" }
        .onChange(of: focused) { _, focused in if !focused { save() } }
        .onDisappear(perform: save)
    }

    private func save() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = RemoteStats.host(from: text)
        invalid = !text.isEmpty && host == nil
        if !invalid { model.setRemoteHost(host) }
    }
}
