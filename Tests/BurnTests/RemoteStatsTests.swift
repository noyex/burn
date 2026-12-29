import Foundation
import Testing
@testable import Burn

struct RemoteStatsTests {
    private static let gb: Int64 = 1_000_000_000

    private static func sample(cpu: String, available: Int = 30_000_000) -> [String] {
        """
        cpu  \(cpu)
        MemTotal:       32000000 kB
        MemAvailable:   \(available) kB
        Filesystem                        1024-blocks     Used Available Capacity Mounted on
        tmpfs                                 3200000     2000   3198000       1% /run
        /dev/mapper/vg-root                 102000000  8700000  88000000       9% /
        /dev/nvme0n1p2                        2000000   190000   1700000      11% /boot
        /dev/mapper/vg-home                 269000000 26000000 243000000      10% /home
        /dev/mapper/vg-home                 269000000 26000000 243000000      10% /mnt/my copy
        /dev/loop3                              70000    70000         0     100% /snap/core/1
        end
        """.components(separatedBy: "\n")
    }

    private static func volume(_ path: String, total: Int64, free: Int64) -> RemoteReading.Volume {
        .init(path: path, disk: .init(total: total * gb / 10, free: free * gb / 10))
    }

    @Test func parsesTwoReadings() throws {
        var parser = RemoteStatsParser()
        let first = try #require(Self.sample(cpu: "100 0 100 800 0 0 0 0 0 0").compactMap { parser.feed($0) }.first)
        #expect(first.cpu == nil)
        #expect(first.memory == .init(used: 2_000_000 * 1024, total: 32_000_000 * 1024, pressure: .normal))
        #expect(first.volumes.map(\.path) == ["/", "/boot", "/home"])
        #expect(first.volume?.path == "/home")
        // 50 busy, 100 idle, 50 waiting for a disk.
        let second = try #require(Self.sample(cpu: "130 0 120 900 50 0 0 0 0 0", available: 1_000_000)
            .compactMap { parser.feed($0) }.first)
        #expect(second.cpu == 25)
        #expect(second.memory?.pressure == .critical)
    }

    @Test func survivesGarbage() {
        var parser = RemoteStatsParser()
        for line in ["", "Welcome!", "cpu", "cpu x y", "MemTotal:", "MemTotal: 99999999999999999999 kB",
                     "/dev/sda1 1 9223372036854775807 9223372036854775807 1% /", "/dev/sda1 1 -5 -5 1% /"] {
            #expect(parser.feed(line) == nil)
        }
        #expect(parser.feed("end") == RemoteReading())
    }

    @Test func showsTheVolumeThatRunsOut() {
        let home = Self.volume("/home", total: 2760, free: 2500)
        let smallButFine = Self.volume("/boot", total: 20, free: 16)
        #expect(RemoteReading(volumes: [smallButFine, home]).tightest() == nil)
        let root = Self.volume("/", total: 1000, free: 60)
        let reading = RemoteReading(volumes: [home, root, smallButFine])
        #expect(reading.volume == root)
        let alert = SystemAlert(remote: reading, machine: "box")
        #expect(alert?.level == .warn)
        #expect(alert?.text == "box 6 GB")
        #expect(alert?.description == "box: Disk almost full, 6 GB free")
        #expect(RemoteReading(volumes: [root, Self.volume("/data", total: 5000, free: 10)]).volume?.path == "/data")
    }

    @Test func theUrgentMachineWins() {
        let mac = SystemAlert(kind: .memory, level: .warn)
        let low = SystemAlert(kind: .memory, level: .warn, machine: "box")
        let full = SystemAlert(kind: .memory, level: .full, machine: "box")
        #expect(SystemAlert.first(nil, low) == low)
        #expect(SystemAlert.first(mac, nil) == mac)
        #expect(SystemAlert.first(mac, low) == mac)
        #expect(SystemAlert.first(mac, full) == full)
    }

    @Test func takesOnlyHostNames() {
        #expect(RemoteStats.host(from: " me@build-box.local ") == "me@build-box.local")
        for bad in ["", "  ", "-oProxyCommand=evil", "a b", "box;reboot", "$(id)", "box\nother", "@box"] {
            #expect(RemoteStats.host(from: bad) == nil)
        }
        let args = RemoteStats.arguments(host: "box", once: true)
        #expect(args[args.count - 3] == "--")
        #expect(args.contains("BatchMode=yes"))
    }

    /// Stands in for `ssh`: a script that ignores its arguments.
    private static func fakeSSH(_ body: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("burn-ssh-\(UUID().uuidString)")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    @Test func streamsUntilTheConnectionDrops() async throws {
        let ssh = try Self.fakeSSH("cat <<'X'\n\(Self.sample(cpu: "1 0 1 8").joined(separator: "\n"))\nX\nexit 255")
        defer { try? FileManager.default.removeItem(atPath: ssh) }
        var events: [RemoteStats.Event] = []
        for await event in RemoteStats.stream(host: "box", executable: ssh) { events.append(event) }
        #expect(events.count == 1)
    }

    @Test func saysWhenItIsNotLinux() async throws {
        // Runs the real script here: a Mac has no /proc.
        let ssh = try Self.fakeSSH("for last; do :; done; eval \"$last\"")
        defer { try? FileManager.default.removeItem(atPath: ssh) }
        var events: [RemoteStats.Event] = []
        for await event in RemoteStats.stream(host: "box", executable: ssh) { events.append(event) }
        #expect(events == [.unsupported])
    }

    @Test func missingSSHJustEnds() async {
        for await _ in RemoteStats.stream(host: "box", executable: "/nonexistent/ssh") { Issue.record("no events expected") }
    }

    @MainActor private func until(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @MainActor @Test func dropsOldNumbersWhenTheMachineGoesAway() async {
        let (events, feed) = AsyncStream<RemoteStats.Event>.makeStream()
        let monitor = RemoteMonitor(host: "me@box", retryDelay: .seconds(60)) { _, _ in events }
        #expect(monitor.name == "box")
        monitor.setLive(true)
        feed.yield(.reading(RemoteReading(cpu: 12)))
        await until { monitor.status == .online }
        #expect(monitor.reading?.cpu == 12)
        feed.finish()
        await until { monitor.status == .offline }
        #expect(monitor.status == .offline)
        #expect(monitor.reading == nil)
        monitor.setLive(false)
    }

    @MainActor @Test func warnsInTheBackgroundAndClears() async {
        let low = RemoteReading(volumes: [Self.volume("/", total: 1000, free: 20)])
        let monitor = RemoteMonitor(host: "box") { _, once in
            AsyncStream { if once { $0.yield(.reading(low)) }; $0.finish() }
        }
        monitor.watchAlerts(true)
        await until { monitor.alert != nil }
        #expect(monitor.alert?.level == .full)
        monitor.setHost(nil)
        #expect(monitor.alert == nil)
        monitor.watchAlerts(false)
    }

    @MainActor @Test func isolatedNeverConnects() async {
        let monitor = RemoteMonitor(host: "box", isolated: true) { _, _ in
            Issue.record("connected")
            return AsyncStream { $0.finish() }
        }
        monitor.setLive(true)
        monitor.watchAlerts(true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(monitor.status == .connecting)
    }

    @MainActor @Test func aWarningNeverSpreadsToASmallHealthyPartition() async {
        func reading(rootFree: Int64) -> RemoteStats.Event {
            .reading(RemoteReading(volumes: [Self.volume("/", total: 1000, free: rootFree),
                                             Self.volume("/boot/efi", total: 5, free: 4)]))
        }
        let (events, feed) = AsyncStream<RemoteStats.Event>.makeStream()
        let monitor = RemoteMonitor(host: "box") { _, once in once ? AsyncStream { $0.finish() } : events }
        monitor.setLive(true)
        monitor.watchAlerts(true)
        feed.yield(reading(rootFree: 95))
        await until { monitor.alert != nil }
        feed.yield(reading(rootFree: 94))
        await until { monitor.alert?.kind == .disk(free: 9_400_000_000) }
        #expect(monitor.alert?.level == .warn)
        // Just over the line it stays, well over it goes.
        feed.yield(reading(rootFree: 105))
        await until { monitor.alert?.kind == .disk(free: 10_500_000_000) }
        #expect(monitor.alert?.level == .warn)
        feed.yield(reading(rootFree: 200))
        await until { monitor.alert == nil }
        #expect(monitor.alert == nil)
        monitor.setLive(false)
        monitor.watchAlerts(false)
    }

    @Test func skipsSystemImagesButKeepsTheirDisk() throws {
        var parser = RemoteStatsParser()
        let lines = ["rw /dev/sda3", "ro /dev/sda3", "ro /dev/fuse-image", "composefs 14336 14336 0 100% /",
                     "/dev/fuse-image 90000 90000 0 100% /tmp/.mount_App", "/dev/sda3 100000000 40000000 60000000 40% /sysroot", "end"]
        let reading = try #require(lines.compactMap { parser.feed($0) }.first)
        #expect(reading.volumes.map(\.path) == ["/sysroot"])
    }

    @MainActor @Test func silenceCountsAsGone() async {
        let (events, feed) = AsyncStream<RemoteStats.Event>.makeStream()
        let monitor = RemoteMonitor(host: "box", retryDelay: .seconds(60), silence: (.seconds(5), .milliseconds(100))) { _, _ in events }
        monitor.setLive(true)
        feed.yield(.reading(RemoteReading(cpu: 12)))
        await until { monitor.status == .online }
        #expect(monitor.status == .online)
        await until { monitor.status == .offline }
        #expect(monitor.status == .offline)
        #expect(monitor.reading == nil)
        monitor.setLive(false)
    }

    @Test func endingTheStreamEndsSSH() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("burn-pid-\(UUID().uuidString)")
        let ssh = try Self.fakeSSH("echo $$ > '\(pidFile.path)'\necho end\nexec sleep 30")
        defer {
            try? FileManager.default.removeItem(atPath: ssh)
            try? FileManager.default.removeItem(at: pidFile)
        }
        for await _ in RemoteStats.stream(host: "box", executable: ssh).endingOnSilence(first: .seconds(5), next: .seconds(5)) { break }
        let pid = try #require(pid_t(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        for _ in 0..<200 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(kill(pid, 0) != 0)
    }

    @MainActor @Test func changingTheMachineReconnects() async {
        let monitor = RemoteMonitor(host: "one") { host, _ in
            AsyncStream { $0.yield(.reading(RemoteReading(cpu: host == "one" ? 1 : 2))) }
        }
        monitor.setLive(true)
        await until { monitor.reading?.cpu == 1 }
        monitor.setHost("two")
        #expect(monitor.reading == nil)
        await until { monitor.reading?.cpu == 2 }
        #expect(monitor.reading?.cpu == 2)
        monitor.setLive(false)
    }

    /// Runs the real script with stand-ins for the tools a Mac lacks.
    @Test func readsNetworkDrivesOnlyWithoutALocalOption() async throws {
        let script = RemoteStats.command(once: true)
            .replacingOccurrences(of: "[ -r /proc/stat ]", with: "true")
            .replacingOccurrences(of: "/proc/stat", with: "/dev/null").replacingOccurrences(of: "/proc/mounts", with: "/dev/null")
            .replacingOccurrences(of: "/proc/meminfo", with: "/dev/null")
        func paths(_ df: String) async throws -> [String] {
            let ssh = try Self.fakeSSH("df() { \(df); }\n" + script.dropFirst("sh -c '".count).dropLast())
            defer { try? FileManager.default.removeItem(atPath: ssh) }
            for await case .reading(let r) in RemoteStats.stream(host: "box", executable: ssh) { return r.volumes.map(\.path) }
            return []
        }
        let local = "echo '/dev/sda1 100 40 60 40% /'", nas = "echo 'nas:/x 100 99 1 99% /nas'"
        #expect(try await paths("\(local); [ $1 = -Pkl ] || \(nas); return 1") == ["/"])
        #expect(try await paths("[ $1 = -Pkl ] && return 1; \(local)") == ["/"])
    }
}
