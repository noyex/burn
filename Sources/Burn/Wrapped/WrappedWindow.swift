import AppKit
import SwiftUI

/// The window the story plays in. One at a time; opening it again brings it forward.
@MainActor
final class WrappedWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var player: WrappedPlayer?
    /// Tells a story that was still loading when its window closed from the one on screen.
    private var opening = 0

    func show(_ model: AppModel, appearance: NSAppearance? = nil) {
        if window == nil, let year = model.wrappedYear {
            opening += 1
            let opening = opening
            let view = WrappedView(year: year, isolated: model.isIsolated, load: { try await model.loadWrapped(year) },
                                   onPlayer: { [weak self] in self?.play($0, in: opening) },
                                   onClose: { [weak self] in self?.window?.close() })
            let host = NSHostingController(rootView: view)
            host.sizingOptions = []
            let made = NSWindow(contentViewController: host)
            made.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            made.title = "Burn Wrapped \(year)"
            made.titleVisibility = .hidden
            made.titlebarAppearsTransparent = true
            made.isMovableByWindowBackground = true
            made.isReleasedWhenClosed = false
            made.collectionBehavior = [.fullScreenPrimary]
            made.backgroundColor = Theme.baseNSColor
            made.appearance = appearance
            made.contentMinSize = NSSize(width: 760, height: 540)
            made.setContentSize(NSSize(width: 1040, height: 700))
            made.center()
            made.delegate = self
            window = made
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func play(_ player: WrappedPlayer, in opening: Int) {
        guard let window, opening == self.opening else { return }
        self.player = player
        // The window can be covered before the story is ready.
        player.hidden = !window.occlusionState.contains(.visible)
        player.start()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        player?.hidden = !window.occlusionState.contains(.visible)
    }

    func windowWillClose(_ notification: Notification) {
        player?.stop()
        player = nil
        window = nil
    }
}

/// Writes every slide and the card as PNGs (`Burn --preview --render-wrapped <prefix>`).
enum WrappedSnapshot {
    @MainActor
    static func render(_ report: WrappedReport, prefix: String, scheme: ColorScheme, size: CGSize = CGSize(width: 1040, height: 700)) throws {
        let metrics = WrappedMetrics(size: size)
        let theme = Theme(scheme)
        let slides = WrappedSlide.all(for: report)
        for (i, slide) in slides.enumerated() {
            let look = slide.look(report)
            let view = ZStack {
                Color.clear.themedFill(look.fill, in: Rectangle(), theme: theme)
                if slide == .finale {
                    WrappedFinale(report: report, metrics: metrics, isolated: true) {}
                } else {
                    WrappedSlideView(slide: slide, report: report, metrics: metrics)
                    WrappedPlayerBar(player: WrappedPlayer(slides: slides, at: i), onClose: {})
                        .environment(\.wrappedLook, look)
                        .padding(.bottom, WrappedPlayerBar.inset)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(width: size.width, height: size.height)
            .environment(\.wrappedStill, true)
            .environment(\.colorScheme, scheme)
            try write(view, to: "\(prefix)-\(String(format: "%02d", i + 1))-\(slide.rawValue).png")
        }
        try write(WrappedCard(report: report), to: "\(prefix)-card.png")
    }

    @MainActor
    private static func write(_ view: some View, to path: String) throws {
        guard let png = ShareImage.png(view), (try? png.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil else {
            throw PreviewSandboxError.imageExportFailed(path)
        }
    }
}
