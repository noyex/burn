import SwiftUI

/// Plays the slides one after another. Knows nothing about what they show.
@MainActor
@Observable
final class WrappedPlayer {
    let slides: [WrappedSlide]
    private(set) var index = 0
    /// Changes with every step, so a slide seen again plays again.
    private(set) var run = 0
    private(set) var forward = true
    private(set) var paused: Bool
    /// With Reduce Motion nothing moves until asked, the second time around too.
    private let startsPaused: Bool
    /// The window can't be seen; the story waits without looking paused.
    var hidden = false { didSet { if hidden != oldValue { hidden ? hold() : go() } } }
    /// Seconds of the slide played before `since`, the moment it last started running.
    private(set) var played = 0.0
    private(set) var since: Date?
    @ObservationIgnored private var next: Task<Void, Never>?

    init(slides: [WrappedSlide], at index: Int = 0, paused: Bool = false) {
        self.slides = slides
        self.index = index
        self.paused = paused
        startsPaused = paused
    }

    var slide: WrappedSlide { slides[index] }
    var isLast: Bool { index == slides.count - 1 }

    func progress(at now: Date) -> Double {
        min((played + (since.map { max(now.timeIntervalSince($0), 0) } ?? 0)) / slide.duration, 1)
    }

    func start() { go() }
    func stop() { hold() }

    func step(_ delta: Int) {
        let to = min(max(index + delta, 0), slides.count - 1)
        guard to != index else { return }
        show(to, forward: delta > 0)
    }

    func toggle() {
        if isLast { replay(); return }
        paused.toggle()
        paused ? hold() : go()
    }

    func replay() {
        paused = startsPaused
        show(0, forward: false)
    }

    private func show(_ to: Int, forward: Bool) {
        hold()
        self.forward = forward
        index = to
        run += 1
        played = 0
        go()
    }

    private func hold() {
        next?.cancel()
        next = nil
        if let since { played += Date.now.timeIntervalSince(since) }
        since = nil
    }

    private func go() {
        guard !paused, !hidden, !isLast, since == nil else { return }
        since = .now
        let left = max(slide.duration - played, 0)
        next = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left), tolerance: .milliseconds(20))
            if !Task.isCancelled { self?.step(1) }
        }
    }
}

/// The window's content: the year while it is read, then the story.
struct WrappedView: View {
    let year: Int
    let isolated: Bool
    let load: () async throws -> WrappedReport
    /// Gets the story once it is ready, and starts it.
    let onPlayer: (WrappedPlayer) -> Void
    let onClose: () -> Void

    @State private var report: WrappedReport?
    @State private var player: WrappedPlayer?
    @State private var failure: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let report, let player, !report.isTooFew {
                WrappedStory(report: report, player: player, isolated: isolated, onClose: onClose)
            } else {
                WrappedMessage(text: failure ?? (report == nil ? "Reading your \(String(year))…"
                    : "Not enough to tell yet. Come back after a few days with your agents."), waiting: report == nil && failure == nil)
                    .background { Button("", action: onClose).keyboardShortcut(.cancelAction).hidden() }
            }
        }
        // Day or night when the user picked one for Burn, else the system's.
        .environment(\.colorScheme, ThemeStore.shared.appearance.scheme ?? scheme)
        .ignoresSafeArea()
        .task {
            do {
                let report = try await load()
                guard !Task.isCancelled else { return }
                let player = WrappedPlayer(slides: WrappedSlide.all(for: report), paused: reduceMotion)
                self.player = player
                self.report = report
                if !report.isTooFew { onPlayer(player) }
            } catch {
                failure = "Couldn't read your usage: \(error.localizedDescription)"
            }
        }
    }
}

private struct WrappedMessage: View {
    let text: String
    let waiting: Bool
    @PanelTheme private var theme

    var body: some View {
        HStack(spacing: 10) {
            if waiting { ProgressView().controlSize(.small) }
            Text(text).font(theme.font(15)).foregroundStyle(theme.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.base)
    }
}

struct WrappedStory: View {
    let report: WrappedReport
    let player: WrappedPlayer
    let isolated: Bool
    let onClose: () -> Void

    /// The slide being wiped away, and how much of it is left.
    @State private var curtain: Curtain?
    @State private var cover = 0.0
    @State private var previous: WrappedSlide?
    @PanelTheme private var theme

    private struct Curtain: Equatable {
        let look: WrappedLook
        let run: Int
        /// The edge it withdraws to: the way the story is moving.
        let edge: UnitPoint
    }

    var body: some View {
        let slide = player.slide
        let look = slide.look(report)
        GeometryReader { geo in
            let metrics = WrappedMetrics(size: geo.size)
            ZStack {
                Color.clear.themedFill(look.fill, in: Rectangle(), theme: theme)
                Group {
                    if slide == .finale {
                        WrappedFinale(report: report, metrics: metrics, isolated: isolated) { player.replay() }
                    } else {
                        WrappedSlideView(slide: slide, report: report, metrics: metrics)
                    }
                }
                .id(player.run)
                if let curtain {
                    Rectangle().fill(theme.color(curtain.look.fill))
                        .scaleEffect(x: cover, anchor: curtain.edge)
                        .allowsHitTesting(false)
                }
                if slide != .finale {
                    WrappedPlayerBar(player: player, onClose: onClose)
                        .environment(\.wrappedLook, look)
                        .padding(.bottom, WrappedPlayerBar.inset)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
        .clipped()
        .background { shortcuts }
        .onChange(of: player.run) { old, run in
            guard theme.motionEnabled else { return }
            // The slide left behind: the one before, or the one after when going back.
            let left = previous
            previous = player.slide
            curtain = Curtain(look: (left ?? .start).look(report), run: run, edge: player.forward ? .trailing : .leading)
            cover = 1
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.48 * theme.style.motion.durationScale)) { cover = 0 } completion: {
                if curtain?.run == run { curtain = nil }
            }
        }
        .onAppear { previous = player.slide }
        .onDisappear { player.stop() }
    }

    /// The arrows work on every slide, the last one included.
    private var shortcuts: some View {
        Group {
            Button("") { player.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { player.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            // With Full Keyboard Access, Space presses the focused button, and Pause is one of them.
            if !NSApp.isFullKeyboardAccessEnabled {
                Button("") { player.toggle() }.keyboardShortcut(.space, modifiers: [])
            }
            Button("", action: onClose).keyboardShortcut(.cancelAction)
        }
        .hidden()
        .accessibilityHidden(true)
    }
}

/// Back, pause with the slide's time running in it, and next.
struct WrappedPlayerBar: View {
    nonisolated static let inset: CGFloat = 20

    let player: WrappedPlayer
    let onClose: () -> Void
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    var body: some View {
        HStack(spacing: 8) {
            Button { player.index == 0 ? onClose() : player.step(-1) } label: {
                Label(player.index == 0 ? "Close" : "Back", systemImage: player.index == 0 ? "xmark" : "chevron.left")
            }
            Button { player.toggle() } label: {
                Label(player.paused ? "Play" : "Pause", systemImage: player.paused ? "play.fill" : "pause.fill").frame(minWidth: 62)
            }
            .background {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: player.since == nil)) { timeline in
                    GeometryReader { geo in
                        Rectangle().fill(look.inkColor(theme).opacity(0.18))
                            .frame(width: geo.size.width * player.progress(at: timeline.date))
                    }
                }
                .clipShape(theme.pill)
                .accessibilityHidden(true)
            }
            Button { player.step(1) } label: { Label("Next", systemImage: "chevron.right") }
        }
        .buttonStyle(WrappedButtonStyle())
    }
}

/// A pill in the slide's own ink.
struct WrappedButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.wrappedLook) private var look
    @PanelTheme private var theme

    func makeBody(configuration: Configuration) -> some View {
        let ink = look.inkColor(theme)
        configuration.label
            .font(theme.font(13, .bold))
            .imageScale(.small)
            .foregroundStyle(prominent ? theme.color(look.fill) : ink)
            .padding(.horizontal, 15)
            .frame(height: 36)
            .background(prominent ? ink : ink.opacity(0.12), in: theme.pill)
            .contentShape(theme.pill)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && theme.motionEnabled ? 0.97 : 1)
            .animation(theme.animation(0.12), value: configuration.isPressed)
    }
}
