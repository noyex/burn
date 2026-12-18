import AppKit
import SwiftUI

/// A shell command in monospace with a copy button.
struct CommandChip: View {
    let command: String
    @State private var copied = false
    @PanelTheme private var theme

    var body: some View {
        Button {
            guard !PreviewRuntime.isIsolated else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            HStack(spacing: 6) {
                Text(command).font(.system(size: 11, design: .monospaced))
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10))
                    .opacity(0.6)
                    .frame(width: 12)
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .glass(in: theme.pill, interactive: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverTip("Copy")
        .accessibilityLabel("Copy command \(command)")
    }
}
