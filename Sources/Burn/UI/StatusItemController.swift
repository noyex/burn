import AppKit
import SwiftUI

@MainActor
final class StatusItemController: NSObject {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    /// Created lazily on first open and torn down after the panel stays closed, so idle memory
    /// stays minimal when Burn is only sitting in the menu bar.
    private var host: NSHostingController<PopoverView>?
    private let panel = FloatingPanel()
    private let canvas = PanelCanvas()
    private var outsideClicks: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isOpen = false
    /// Bumped on every open so a fade-out or idle teardown that finishes late doesn't affect a reopened panel.
    private var generation = 0
    private var teardownTask: Task<Void, Never>?
    private var renderScheduled = false
    private var lastRenderKey: MenuBarRenderKey?

    private struct MenuBarRenderKey: Equatable {
        struct EntryKey: Equatable {
            let provider: ProviderID
            let leftPercent: Int
            let level: MenuBarImage.Level
            let remainingText: String
            let resetText: String
            let name: String?
            let icon: Bool
            let showName: Bool
            let showPercent: Bool
            let gauge: BarGauge
            let tone: BarTone
            let stale: Bool
            let startsGroup: Bool
        }
        let entries: [EntryKey]
        let alert: SystemAlert?
        let themeRevision: UInt64
    }

    init(model: AppModel) {
        self.model = model
        super.init()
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
        model.onMenuBarChange = { [weak self] in self?.scheduleRender() }
        model.popoverVisible = false
        render()
    }

    private func ensureHost() {
        guard host == nil else { return }
        // The window is a see-through canvas big enough for anything the content can become,
        // placed once per open and never resized while shown. SwiftUI alone moves and resizes
        // the blocks on it, so no AppKit frame change can cut across one of its animations.
        let controller = NSHostingController(rootView: PopoverView(model: model, canvas: canvas))
        controller.sizingOptions = []
        controller.view.wantsLayer = true
        controller.view.layer?.backgroundColor = .clear
        panel.contentView = controller.view
        host = controller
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
        teardownTask?.cancel()
        teardownTask = nil
        ensureHost()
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
        // Stop fast system polling immediately, without waiting for SwiftUI to process visibility.
        model.system.setLive(false)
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
                self.scheduleIdleTeardown(generation: current)
            }
        }
    }

    /// Releases the SwiftUI hosting hierarchy and decoded image caches after the panel stays closed
    /// for 20 seconds, keeping rapid re-opens instant while reclaiming memory while idle.
    private func scheduleIdleTeardown(generation current: Int) {
        teardownTask?.cancel()
        teardownTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, !self.isOpen, self.generation == current else { return }
            guard ThemeStore.shared.studio == nil, !self.model.burnFiles.hasActivePresentation else { return }
            self.panel.contentView = nil
            self.host = nil
            Thumbnails.clearCache()
            ThemeStore.shared.trimImageCache()
            self.teardownTask = nil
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
        canvas.height = size.height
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

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.renderScheduled = false
            self.render()
        }
    }

    private func render() {
        let entries = model.menuBarEntries
        let alert = model.system.alert
        let key = MenuBarRenderKey(
            entries: entries.map { e in
                let look = e.look.normalized
                let level = MenuBarImage.Level(e.percent)
                let remaining = look.percent ? Format.remaining(e.percent) : ""
                let reset = (look.percent && level == .full && e.resetsAt != nil)
                    ? Format.shortReset(e.resetsAt) : ""
                return .init(provider: e.provider, leftPercent: BarResolver.left(e.percent), level: level,
                             remainingText: remaining, resetText: reset,
                             name: look.name ? e.name : nil, icon: look.icon, showName: look.name,
                             showPercent: look.percent, gauge: look.gauge, tone: look.tone,
                             stale: e.stale, startsGroup: e.startsGroup)
            },
            alert: alert,
            themeRevision: ThemeStore.shared.themeRevision
        )
        guard key != lastRenderKey else { return }
        lastRenderKey = key

        let image = MenuBarImage.make(entries: entries, alert: alert)
        item.button?.image = image
        // The button takes its new width on the next layout pass.
        if isOpen {
            DispatchQueue.main.async { [weak self] in self?.realign() }
        }
        let labels = entries.map { entry in
            [entry.provider.name, entry.name, "\(Format.remaining(entry.percent)) left", entry.stale ? "(not updated)" : nil]
                .compactMap { $0 }.joined(separator: " ")
        } + [alert?.description].compactMap { $0 }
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
    /// The menu bar's own face, like the numbers: the bar belongs to the system, not to the theme.
    nonisolated(unsafe) private static let nameFont = NSFont.menuBarFont(ofSize: 11)
    private static let iconSize: CGFloat = 13
    private static let iconGap: CGFloat = 4
    private static let entryGap: CGFloat = 10
    private static let height: CGFloat = 18
    private static let barSize = CGSize(width: 22, height: 4)
    private static let ringSize: CGFloat = 13
    private static let ringLine: CGFloat = 2
    private static let nameLimit = 12

    private struct Part {
        let icon: CGImage?
        let name: String?
        let text: String
        let gauge: BarGauge
        /// Share left, 0...1, for the gauge.
        let fraction: Double
        let level: Level
        let tone: BarTone
        /// Drawn faded: the number is from an earlier read.
        var stale = false
        let divider: Bool

        /// Symbols aren't square; logos are.
        var iconWidth: CGFloat {
            guard let icon, icon.height > 0 else { return MenuBarImage.iconSize }
            return MenuBarImage.iconSize * CGFloat(icon.width) / CGFloat(icon.height)
        }

        var nameWidth: CGFloat {
            name.map { ceil(($0 as NSString).size(withAttributes: [.font: MenuBarImage.nameFont]).width) } ?? 0
        }

        var textWidth: CGFloat {
            text.isEmpty ? 0 : ceil((text as NSString).size(withAttributes: [.font: MenuBarImage.font]).width)
        }

        var gaugeWidth: CGFloat {
            switch gauge {
            case .none: 0
            case .bar: MenuBarImage.barSize.width
            case .ring: MenuBarImage.ringSize
            }
        }

        /// What the entry draws, left to right, each with the gap that follows it.
        var width: CGFloat {
            let cells = [icon == nil ? 0 : iconWidth, nameWidth, gaugeWidth, textWidth].filter { $0 > 0 }
            return cells.reduce(0, +) + MenuBarImage.iconGap * CGFloat(max(cells.count - 1, 0))
        }
    }

    @MainActor
    static func make(entries: [AppModel.MenuBarEntry], alert: SystemAlert? = nil) -> NSImage {
        guard !entries.isEmpty || alert != nil else {
            let img = NSImage(systemSymbolName: "flame", accessibilityDescription: "Burn") ?? NSImage()
            img.isTemplate = true
            return img
        }
        var parts: [Part] = []
        if entries.isEmpty {
            // A warning on its own would leave nothing saying it's Burn.
            let flame = NSImage(systemSymbolName: "flame", accessibilityDescription: nil)
            var rect = CGRect(origin: .zero, size: CGSize(width: (flame?.size.width ?? iconSize) * 2,
                                                          height: (flame?.size.height ?? iconSize) * 2))
            parts.append(Part(icon: flame?.cgImage(forProposedRect: &rect, context: nil, hints: nil), name: nil, text: "",
                              gauge: .none, fraction: 0, level: .normal, tone: .system, divider: false))
        }
        parts += entries.map { e -> Part in
            let look = e.look.normalized
            var text = look.percent ? Format.remaining(e.percent) : ""
            if look.percent, Level(e.percent) == .full, e.resetsAt != nil { text += " · " + Format.shortReset(e.resetsAt) }
            var icon: CGImage?
            if look.icon {
                var rect = CGRect(x: 0, y: 0, width: iconSize * 2, height: iconSize * 2)
                icon = ProviderIcon.image(e.provider).cgImage(forProposedRect: &rect, context: nil, hints: nil)
            }
            let name = look.name ? e.name.map { String($0.prefix(nameLimit)) }.flatMap { $0.isEmpty ? nil : $0 } : nil
            return Part(icon: icon, name: name, text: text, gauge: look.gauge, fraction: Double(BarResolver.left(e.percent)) / 100,
                        level: Level(e.percent), tone: look.tone, stale: e.stale, divider: e.startsGroup)
        }
        if let alert {
            let config = NSImage.SymbolConfiguration(pointSize: iconSize - 1, weight: .semibold)
            let symbol = NSImage(systemSymbolName: alert.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            // At twice its own size, so it stays sharp and keeps its proportions.
            var rect = CGRect(origin: .zero, size: CGSize(width: (symbol?.size.width ?? iconSize) * 2,
                                                          height: (symbol?.size.height ?? iconSize) * 2))
            parts.append(Part(icon: symbol?.cgImage(forProposedRect: &rect, context: nil, hints: nil), name: nil,
                              text: alert.text, gauge: .none, fraction: 0, level: alert.level, tone: .system, divider: false))
        }
        // A divider adds its own width on top of the gap on either side.
        let gaps = parts.indices.dropFirst().map { entryGap + (parts[$0].divider ? entryGap + 1 : 0) }
        let total = parts.map(\.width).reduce(0, +) + gaps.reduce(0, +)

        let image = NSImage(size: NSSize(width: total, height: height), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            var x: CGFloat = 0
            // The menu bar follows the wallpaper, not the app's appearance.
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            for (i, part) in parts.enumerated() {
                if i > 0 {
                    x += entryGap
                    if part.divider {
                        let line = CGRect(x: x, y: (height - 12) / 2, width: 1, height: 12)
                        ctx.setFillColor(Theme.menuBar(.normal, dark: dark).withAlphaComponent(0.3).cgColor)
                        ctx.fill(line)
                        x += 1 + entryGap
                    }
                }
                let base = Theme.menuBar(part.level, tone: part.tone, dark: dark)
                let color = part.stale ? base.withAlphaComponent(0.45) : base
                var cells = 0
                func gap() { if cells > 0 { x += iconGap }; cells += 1 }
                if let icon = part.icon {
                    gap()
                    let r = CGRect(x: x, y: (height - iconSize) / 2, width: part.iconWidth, height: iconSize)
                    ctx.saveGState()
                    ctx.clip(to: r, mask: icon)
                    ctx.setFillColor(color.cgColor)
                    ctx.fill(r)
                    ctx.restoreGState()
                    x += part.iconWidth
                }
                if let name = part.name {
                    gap()
                    let attrs: [NSAttributedString.Key: Any] = [.font: nameFont, .foregroundColor: color.withAlphaComponent(0.7)]
                    let size = (name as NSString).size(withAttributes: attrs)
                    (name as NSString).draw(at: NSPoint(x: x, y: (height - size.height) / 2), withAttributes: attrs)
                    x += part.nameWidth
                }
                if part.gauge != .none {
                    gap()
                    drawGauge(part, at: x, in: ctx, color: color)
                    x += part.gaugeWidth
                }
                if !part.text.isEmpty {
                    gap()
                    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                    let size = (part.text as NSString).size(withAttributes: attrs)
                    (part.text as NSString).draw(at: NSPoint(x: x, y: (height - size.height) / 2), withAttributes: attrs)
                    x += part.textWidth
                }
            }
            return true
        }
        image.cacheMode = .never
        return image
    }

    /// The share left as a bar or a ring, on a track of the same color. Empty reads as just the track.
    private static func drawGauge(_ part: Part, at x: CGFloat, in ctx: CGContext, color: NSColor) {
        let track = color.withAlphaComponent(0.3).cgColor
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch part.gauge {
        case .none: return
        case .bar:
            let rect = CGRect(x: x, y: (height - barSize.height) / 2, width: barSize.width, height: barSize.height)
            let radius = barSize.height / 2
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(track)
            ctx.fillPath()
            guard part.fraction > 0 else { return }
            var fill = rect
            fill.size.width = max(rect.width * part.fraction, barSize.height)
            ctx.addPath(CGPath(roundedRect: fill, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
        case .ring:
            let center = CGPoint(x: x + ringSize / 2, y: height / 2)
            let radius = (ringSize - ringLine) / 2
            ctx.setLineWidth(ringLine)
            ctx.setLineCap(.round)
            ctx.setStrokeColor(track)
            ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
            guard part.fraction > 0 else { return }
            ctx.setStrokeColor(color.cgColor)
            // From twelve o'clock, clockwise; the context isn't flipped, so clockwise runs down in angle.
            ctx.addArc(center: center, radius: radius, startAngle: .pi / 2,
                       endAngle: .pi / 2 - .pi * 2 * min(part.fraction, 0.999), clockwise: true)
            ctx.strokePath()
        }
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
