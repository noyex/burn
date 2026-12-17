import AppKit
import SwiftUI

@MainActor
final class StatusItemController: NSObject {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let host: NSHostingController<PopoverView>
    private let panel = FloatingPanel()
    private let canvas = PanelCanvas()
    private var outsideClicks: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isOpen = false
    /// Bumped on every open so a fade-out that finishes late doesn't hide a reopened panel.
    private var generation = 0

    init(model: AppModel) {
        self.model = model
        host = NSHostingController(rootView: PopoverView(model: model, canvas: canvas))
        super.init()
        // The window is a see-through canvas big enough for anything the content can become,
        // placed once per open and never resized while shown. SwiftUI alone moves and resizes
        // the blocks on it, so no AppKit frame change can cut across one of its animations.
        host.sizingOptions = []
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = .clear
        panel.contentView = host.view
        panel.onCancel = { [weak self] in
            guard let self else { return }
            // Escape leaves import preview or editing first, a second one closes the panel.
            if model.burnFiles.hasActivePresentation {
                withAnimation(.snappy(duration: 0.25)) { self.model.burnFiles.cancelImport() }
            } else if model.editingPanel {
                withAnimation(.snappy(duration: 0.25)) { self.model.editingPanel = false }
            } else if model.layoutDetail != nil {
                withAnimation(.snappy(duration: 0.25)) { self.model.layoutDetail = nil }
            } else if let layout = model.layout, layout.isEditing {
                withAnimation(.snappy(duration: 0.25)) { layout.endEditing() }
            } else {
                close()
            }
        }

        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageOnly
        model.onMenuBarChange = { [weak self] in self?.render() }
        model.popoverVisible = false
        render()
    }

    @objc private func toggle() {
        isOpen ? close() : open()
    }

    /// Opens the panel and brings Burn forward when a `.burn` file is double-clicked in Finder.
    func openForImport() {
        NSApp.activate(ignoringOtherApps: true)
        if !isOpen {
            open()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func open() {
        isOpen = true
        generation += 1
        model.popoverOpened()
        place()
        // Through the animator, so it replaces a fade-out that is still running.
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.makeKeyAndOrderFront(nil)
        // Next turn of the run loop, so the content is laid out hidden and animates in.
        DispatchQueue.main.async { [weak self] in self?.model.popoverVisible = true }

        removeMonitors()
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in MainActor.assumeIsolated { self?.close() }
        }
        // Like a transient popover: switching apps or Spaces from the keyboard closes it too.
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification]
            .map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    // Burn itself comes forward for an open or save panel, which mustn't close it.
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                    MainActor.assumeIsolated { self?.close() }
                }
            }
    }

    private func close() {
        guard isOpen else { return }
        isOpen = false
        removeMonitors()
        let current = generation
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.panel.orderOut(nil)
                self.model.popoverVisible = false
                self.model.editingPanel = false
            }
        }
    }

    private func removeMonitors() {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        outsideClicks = nil
        workspaceObservers = []
    }

    /// Hangs the canvas under the menu bar icon, top edge fixed, kept on screen, and tells the
    /// content where along it the icon is so it can center itself underneath.
    private func place() {
        guard let button = item.button, let window = button.window,
              let screen = window.screen ?? NSScreen.main else { return }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = screen.visibleFrame
        let top = icon.minY - 2
        // May reach over the Dock, like a menu does, so a short screen cuts off as little as possible.
        let size = NSSize(width: min(PanelCanvas.maxSize.width, visible.width),
                          height: min(PanelCanvas.maxSize.height, top - screen.frame.minY))
        let x = max(min(icon.midX - size.width / 2, visible.maxX - size.width), visible.minX).rounded()
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: false)
        canvas.width = size.width
        canvas.anchorX = (icon.midX - x).rounded()
    }

    /// Re-centers the open content under the icon after the status item changed width.
    private func realign() {
        guard isOpen, let button = item.button, let window = button.window else { return }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        let anchorX = (icon.midX - panel.frame.minX).rounded()
        guard anchorX != canvas.anchorX else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { canvas.anchorX = anchorX }
    }

    private func render() {
        let entries = model.menuBarEntries
        let alert = model.system.alert
        let image = MenuBarImage.make(entries: entries, alert: alert)
        item.button?.image = image
        // The button takes its new width on the next layout pass.
        DispatchQueue.main.async { [weak self] in self?.realign() }
        let labels = entries.map { "\($0.provider.name) \(Format.remaining($0.percent)) left" } + [alert?.description].compactMap { $0 }
        item.button?.setAccessibilityLabel(labels.isEmpty ? "Burn" : labels.joined(separator: ", "))
    }
}

/// Borderless, see-through panel: the blocks float over the desktop with nothing behind them.
private final class FloatingPanel: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// Draws provider logos + percentages as one image. The drawing handler runs at draw time,
/// so `labelColor` resolves against the menu bar's current appearance.
enum MenuBarImage {
    nonisolated(unsafe) private static let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    private static let iconSize: CGFloat = 13
    private static let iconGap: CGFloat = 4
    private static let entryGap: CGFloat = 10
    private static let height: CGFloat = 18

    @MainActor
    static func make(entries: [AppModel.MenuBarEntry], alert: SystemAlert? = nil) -> NSImage {
        guard !entries.isEmpty || alert != nil else {
            let img = NSImage(systemSymbolName: "flame", accessibilityDescription: "Burn") ?? NSImage()
            img.isTemplate = true
            return img
        }
        struct Part {
            let icon: CGImage?
            let text: String
            let level: Level
            /// Symbols aren't square; logos are.
            var iconWidth: CGFloat {
                guard let icon, icon.height > 0 else { return MenuBarImage.iconSize }
                return MenuBarImage.iconSize * CGFloat(icon.width) / CGFloat(icon.height)
            }
        }
        var parts: [Part] = []
        if entries.isEmpty {
            // A warning on its own would leave nothing saying it's Burn.
            let flame = NSImage(systemSymbolName: "flame", accessibilityDescription: nil)
            var rect = CGRect(origin: .zero, size: CGSize(width: (flame?.size.width ?? iconSize) * 2,
                                                          height: (flame?.size.height ?? iconSize) * 2))
            parts.append(Part(icon: flame?.cgImage(forProposedRect: &rect, context: nil, hints: nil), text: "", level: .normal))
        }
        parts += entries.map { e -> Part in
            var text = Format.remaining(e.percent)
            if Level(e.percent) == .full, e.resetsAt != nil { text += " · " + Format.shortReset(e.resetsAt) }
            let icon = ProviderIcon.image(e.provider)
            var rect = CGRect(x: 0, y: 0, width: iconSize * 2, height: iconSize * 2)
            return Part(icon: icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                        text: text, level: Level(e.percent))
        }
        if let alert {
            let config = NSImage.SymbolConfiguration(pointSize: iconSize - 1, weight: .semibold)
            let symbol = NSImage(systemSymbolName: alert.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            // At twice its own size, so it stays sharp and keeps its proportions.
            var rect = CGRect(origin: .zero, size: CGSize(width: (symbol?.size.width ?? iconSize) * 2,
                                                          height: (symbol?.size.height ?? iconSize) * 2))
            parts.append(Part(icon: symbol?.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                              text: alert.text, level: alert.level))
        }
        let widths = parts.map {
            $0.text.isEmpty ? $0.iconWidth : $0.iconWidth + iconGap + ceil(($0.text as NSString).size(withAttributes: [.font: font]).width)
        }
        let total = widths.reduce(0, +) + entryGap * CGFloat(parts.count - 1)

        let image = NSImage(size: NSSize(width: total, height: height), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            var x: CGFloat = 0
            // The menu bar follows the wallpaper, not the app's appearance.
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            for (part, width) in zip(parts, widths) {
                let color = Theme.menuBar(part.level, dark: dark)
                if let icon = part.icon {
                    let r = CGRect(x: x, y: (height - iconSize) / 2, width: part.iconWidth, height: iconSize)
                    ctx.saveGState()
                    ctx.clip(to: r, mask: icon)
                    ctx.setFillColor(color.cgColor)
                    ctx.fill(r)
                    ctx.restoreGState()
                }
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let size = (part.text as NSString).size(withAttributes: attrs)
                (part.text as NSString).draw(at: NSPoint(x: x + part.iconWidth + iconGap, y: (height - size.height) / 2), withAttributes: attrs)
                x += width + entryGap
            }
            return true
        }
        image.cacheMode = .never
        return image
    }

    enum Level {
        case normal, warn, full
        init(_ percent: Double) {
            // From the rounded share left, so a block reading "0%" is always .full.
            let left = min(max(100 - percent, 0), 100).rounded()
            self = left <= 0 ? .full : left <= 100 - AppModel.warnPercent ? .warn : .normal
        }
    }
}
