import Foundation

/// One reading of another machine, taken over SSH.
struct RemoteReading: Equatable, Sendable {
    struct Volume: Equatable, Sendable {
        let path: String
        let disk: SystemSnapshot.Disk

        /// Like on the Mac, but a small partition only counts as low when it's low for its size.
        /// `warned`: it already shows a warning, which stays until there is a bit more room.
        func level(warned: Bool = false) -> MenuBarImage.Level {
            let free = disk.free - (warned ? min(1_000_000_000, disk.total / 100) : 0)
            if free < min(SystemMonitor.diskFull, disk.total * 3 / 100) { return .full }
            return free < min(SystemMonitor.diskLow, disk.total / 10) ? .warn : .normal
        }
    }

    /// Share of the whole machine busy, 0...100. Nil until two readings exist.
    var cpu: Double?
    var memory: SystemSnapshot.Memory?
    var volumes: [Volume] = []

    /// The volume worth showing: the one running out of space, else the biggest.
    var volume: Volume? { tightest() ?? volumes.max { $0.disk.total < $1.disk.total } }

    /// The volume that is low on space, a full one first. `warned` is the path already warned about.
    func tightest(warned: String? = nil) -> Volume? {
        let low = volumes.filter { $0.level(warned: $0.path == warned) != .normal }
        return (low.filter { $0.level(warned: $0.path == warned) == .full }.min { $0.disk.free < $1.disk.free })
            ?? low.min { $0.disk.free < $1.disk.free }
    }
}

/// Turns the script's output into readings, one per `end` line.
struct RemoteStatsParser {
    private var lastTicks: [UInt64]?
    private var ticks: [UInt64]?
    private var memTotal: UInt64?
    private var memAvailable: UInt64?
    private var volumes: [String: RemoteReading.Volume] = [:]
    private var readOnly: Set<String> = []
    private var writable: Set<String> = []

    /// Devices without room of their own, or full by design like a mounted disc.
    private static let skipped = ["tmpfs", "devtmpfs", "udev", "efivarfs", "overlay", "composefs", "shm", "none", "/dev/loop", "/dev/sr"]

    mutating func feed(_ line: String) -> RemoteReading? {
        if line == "end" { return finish() }
        let f = line.split(separator: " ", omittingEmptySubsequences: true)
        switch f.first {
        case "cpu":
            let values = f.dropFirst().prefix(8).compactMap { UInt64($0) }
            if values.count >= 4 { ticks = values }
        case "MemTotal:": memTotal = Self.kilobytes(f)
        case "MemAvailable:": memAvailable = Self.kilobytes(f)
        case "ro": if f.count == 2 { readOnly.insert(String(f[1])) }
        case "rw": if f.count == 2 { writable.insert(String(f[1])) }
        case let device?:
            // Filesystem, 1024-blocks, Used, Available, Capacity, Mounted on.
            guard f.count >= 6, f[4].hasSuffix("%"), !Self.skipped.contains(where: { device.hasPrefix($0) }),
                  let used = Int64(f[2]), let free = Int64(f[3]), used >= 0, free >= 0, used < 1 << 50, free < 1 << 50
            else { return nil }
            let key = String(device)
            // The same device mounted twice counts once.
            guard volumes[key] == nil, used + free > 0 else { return nil }
            volumes[key] = .init(path: f[5...].joined(separator: " "),
                                 disk: .init(total: (used + free) * 1024, free: free * 1024))
        case nil: break
        }
        return nil
    }

    private static func kilobytes(_ f: [Substring]) -> UInt64? {
        f.count > 1 ? UInt64(f[1]).flatMap { $0 < 1 << 50 ? $0 * 1024 : nil } : nil
    }

    private mutating func finish() -> RemoteReading {
        var reading = RemoteReading()
        if let ticks {
            if let lastTicks { reading.cpu = Self.busyPercent(from: lastTicks, to: ticks) }
            lastTicks = ticks
        }
        if let total = memTotal, let available = memAvailable, total > 0 {
            let share = Double(available) / Double(total)
            reading.memory = .init(used: total - min(available, total), total: total,
                                   pressure: share < 0.04 ? .critical : share < 0.1 ? .warning : .normal)
        }
        // A system image that can't be written to is always full. A device also mounted writable is a real disk.
        let images = readOnly.subtracting(writable)
        reading.volumes = volumes.filter { !images.contains($0.key) }.values.sorted { $0.path < $1.path }
        ticks = nil
        memTotal = nil
        memAvailable = nil
        volumes = [:]
        readOnly = []
        writable = []
        return reading
    }

    /// Ticks are user, nice, system, idle, iowait, irq, softirq, steal. Waiting for a disk is idle time.
    static func busyPercent(from a: [UInt64], to b: [UInt64]) -> Double? {
        let d = zip(a, b).map { $1 >= $0 ? $1 - $0 : 0 }
        let total = d.reduce(0, +)
        guard total > 0, d.count >= 4 else { return nil }
        let idle = d[3] + (d.count > 4 ? d[4] : 0)
        return Double(total - idle) / Double(total) * 100
    }
}

enum RemoteStats {
    enum Event: Equatable, Sendable {
        case reading(RemoteReading)
        /// The machine answered, but it isn't Linux.
        case unsupported
    }

    /// `name`, `user@name` or an alias from `~/.ssh/config`; nil for anything `ssh` could take
    /// for an option or a shell could take for more than a name.
    static func host(from text: String) -> String? {
        let host = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = host.unicodeScalars.first, first != "-", first != "@", host.count <= 255,
              host.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return host
    }

    private static let allowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-@:")

    /// Never asks for a password or an unknown host's key: Burn has nowhere to show the question.
    /// Never becomes the shared connection either, or closing the panel would drop the user's own sessions.
    static func arguments(host: String, once: Bool) -> [String] {
        ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=5",
         "-o", "ServerAliveCountMax=2", "-o", "ClearAllForwardings=yes",
         "-o", "ControlMaster=no", "-o", "RemoteCommand=none", "--", host, command(once: once)]
    }

    /// Reads counters every Linux has, so nothing needs installing there. The second reading comes
    /// quickly, because CPU load is the difference between two. In single quotes for any login shell.
    static func command(once: Bool) -> String {
        let next = once ? "exit 0" : "sleep $d; d=2"
        return "sh -c '[ -r /proc/stat ] || { echo unsupported; exit 0; }; d=1; while :; do "
            + "head -n 1 /proc/stat; grep -E \"^Mem(Total|Available):\" /proc/meminfo; "
            + "sed -n -e \"s/^\\([^ ]*\\) [^ ]* [^ ]* \\(r[ow]\\)[, ].*/\\2 \\1/p\" /proc/mounts; "
            // Local disks only. BusyBox may not know -l and then prints nothing.
            + "o=$(df -Pkl 2>/dev/null); [ -n \"$o\" ] || o=$(df -Pk 2>/dev/null); echo \"$o\"; echo end; \(next); done'"
    }

    /// Readings over one connection until it drops or the caller stops listening, which ends `ssh`.
    static func stream(host: String, once: Bool = false, executable: String = "/usr/bin/ssh") -> AsyncStream<Event> {
        AsyncStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments(host: host, once: once)
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            let box = RemoteProcess(process)
            let lines = LineReader()
            out.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    continuation.finish()
                    return
                }
                for event in lines.read(data) { continuation.yield(event) }
            }
            continuation.onTermination = { _ in box.stop() }
            do { try process.run() } catch {
                out.fileHandleForReading.readabilityHandler = nil
                continuation.finish()
            }
        }
    }
}

extension AsyncStream where Element: Sendable {
    /// Ends when nothing arrives for a while: a connection can stay open and silent, for example
    /// when a dead network drive blocks the machine's answer.
    func endingOnSilence(first: Duration, next: Duration) -> AsyncStream {
        AsyncStream { continuation in
            let deadline = Deadline(first)
            let reader = Task {
                for await element in self {
                    deadline.move(next)
                    continuation.yield(element)
                }
                continuation.finish()
            }
            let watchdog = Task {
                while !Task.isCancelled {
                    guard let left = deadline.left else { return continuation.finish() }
                    // An element may bring the deadline closer than the first one was.
                    try? await Task.sleep(for: Swift.min(left, next))
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                watchdog.cancel()
            }
        }
    }
}

private final class Deadline: @unchecked Sendable {
    private let lock = NSLock()
    private var end: ContinuousClock.Instant
    init(_ after: Duration) { end = .now + after }
    func move(_ after: Duration) { lock.withLock { end = .now + after } }
    /// Nil once it has passed.
    var left: Duration? {
        let left = lock.withLock { ContinuousClock.now.duration(to: end) }
        return left > .zero ? left : nil
    }
}

private final class RemoteProcess: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }
    func stop() { if process.isRunning { process.terminate() } }
}

/// Cuts the output into lines. Only touched from the pipe's handler, which runs one call at a time.
private final class LineReader: @unchecked Sendable {
    private var rest = Data()
    private var parser = RemoteStatsParser()

    func read(_ data: Data) -> [RemoteStats.Event] {
        rest.append(data)
        var events: [RemoteStats.Event] = []
        while let newline = rest.firstIndex(of: 0x0A) {
            let line = String(decoding: rest[rest.startIndex..<newline], as: UTF8.self)
            rest = Data(rest[rest.index(after: newline)...])
            if line == "unsupported" { events.append(.unsupported) }
            else if let reading = parser.feed(line) { events.append(.reading(reading)) }
        }
        // A machine that never ends a line isn't sending readings.
        if rest.count > 65_536 { rest = Data() }
        return events
    }
}
