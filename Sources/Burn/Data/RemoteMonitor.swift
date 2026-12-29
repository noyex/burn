import Foundation
import Observation

/// CPU, memory and disk of one other machine, read over the user's own SSH setup. Connected only
/// while its card is on screen; the menu bar warning takes one reading a minute.
@MainActor
@Observable
final class RemoteMonitor {
    enum Status: Equatable {
        case connecting, online, offline, unsupported
    }

    private(set) var host: String?
    private(set) var status: Status = .connecting
    /// Nil while there is nothing current to show, so old numbers never pass for live ones.
    private(set) var reading: RemoteReading?
    private(set) var alert: SystemAlert?

    /// Called when `alert` changes.
    @ObservationIgnored var onAlertChange: (() -> Void)?

    @ObservationIgnored private let stream: @Sendable (_ host: String, _ once: Bool) -> AsyncStream<RemoteStats.Event>
    @ObservationIgnored private let retryDelay: Duration
    /// Previews never connect anywhere.
    @ObservationIgnored private let isolated: Bool
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var alertTimer: Timer?
    @ObservationIgnored private var live = false

    init(host: String? = nil, isolated: Bool = false, retryDelay: Duration = .seconds(10),
         stream: @escaping @Sendable (String, Bool) -> AsyncStream<RemoteStats.Event> = { RemoteStats.stream(host: $0, once: $1) }) {
        self.host = host
        self.isolated = isolated
        self.retryDelay = retryDelay
        self.stream = stream
    }

    /// What the card is titled: the host without the user name.
    var name: String { host.map { $0.split(separator: "@").last.map(String.init) ?? $0 } ?? "" }

    /// Shows a fixed reading, for previews on synthetic data.
    func pin(host: String, _ fixture: RemoteReading) {
        self.host = host
        reading = fixture
        status = .online
    }

    func setHost(_ next: String?) {
        guard next != host else { return }
        host = next
        reading = nil
        status = .connecting
        setAlert(nil)
        checkTask?.cancel()
        liveTask?.cancel()
        liveTask = nil
        if live { connect() }
        if alertTimer != nil { check() }
    }

    /// Opens or closes the connection behind the card.
    func setLive(_ next: Bool) {
        guard next != live else { return }
        live = next
        liveTask?.cancel()
        liveTask = nil
        if next { connect() }
    }

    private func connect() {
        guard !isolated, let host else { return }
        // What the last visit left behind is out of date.
        reading = nil
        if status != .offline { status = .connecting }
        liveTask = Task { [weak self, stream, retryDelay] in
            while !Task.isCancelled {
                for await event in stream(host, false) {
                    guard !Task.isCancelled, let self else { return }
                    self.apply(event)
                }
                guard !Task.isCancelled, let self else { return }
                self.lost()
                try? await Task.sleep(for: retryDelay)
            }
        }
    }

    private func apply(_ event: RemoteStats.Event) {
        switch event {
        case .unsupported:
            reading = nil
            status = .unsupported
            setAlert(nil)
        case .reading(var next):
            // The first reading has no CPU load yet; the next one does.
            if next.cpu == nil { next.cpu = reading?.cpu }
            reading = next
            status = .online
            updateAlert(next)
        }
    }

    private func lost() {
        reading = nil
        if status != .unsupported { status = .offline }
        setAlert(nil)
    }

    // MARK: Menu bar warning

    /// Checks disk and memory once a minute while `enabled`; clears the warning otherwise.
    func watchAlerts(_ enabled: Bool) {
        alertTimer?.invalidate()
        alertTimer = nil
        checkTask?.cancel()
        guard !isolated, enabled else { setAlert(nil); return }
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        alertTimer = t
        check()
    }

    private func check() {
        // The live readings refresh the warning themselves.
        guard let host, liveTask == nil else { return }
        checkTask?.cancel()
        checkTask = Task { [weak self, stream] in
            var last: RemoteReading?
            for await event in stream(host, true) {
                if case .reading(let reading) = event { last = reading }
            }
            guard !Task.isCancelled, let self, self.liveTask == nil else { return }
            // A machine that's off has nothing to warn about.
            if let last { self.updateAlert(last) } else { self.setAlert(nil) }
        }
    }

    private func updateAlert(_ reading: RemoteReading) {
        // Like on the Mac: a warning that shows waits for a bit more room before it goes away.
        let margin: Int64 = if case .disk = alert?.kind { 1_000_000_000 } else { 0 }
        setAlert(SystemAlert(remote: reading, machine: name, margin: margin))
    }

    private func setAlert(_ next: SystemAlert?) {
        let next = alertTimer == nil ? nil : next
        guard next != alert else { return }
        alert = next
        onAlertChange?()
    }
}
