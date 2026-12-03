//
//  SystemMetrics.swift
//  CommsDeckCore
//
//  Reads live machine health: CPU load, memory, free disk space, network
//  throughput, and round-trip latency. Everything here is UI-free so the
//  numbers can be unit-checked and reused by the menu bar or the MCP server.
//
//  Where each number comes from:
//    - CPU      `host_statistics(HOST_CPU_LOAD_INFO)`: cumulative tick counters.
//               Load is the busy share of the ticks since the previous sample.
//    - Memory   `host_statistics64(HOST_VM_INFO64)`: page counts. "Used" follows
//               Activity Monitor: app memory + wired + compressed.
//    - Disk     `URLResourceValues` on the home volume. We report the capacity
//               macOS considers available for important data, which includes
//               space the system can purge. That matches Finder's "available".
//    - Network  `getifaddrs`: cumulative byte counters per interface. Only `en*`
//               interfaces (Wi-Fi, Ethernet, Thunderbolt) are summed, so VPN
//               tunnels that re-carry the same traffic are not counted twice.
//    - Ping     One ICMP echo through `/sbin/ping`. The system tool is used so
//               the app needs no raw-socket privileges.
//

import Darwin
import Foundation

// MARK: - Snapshot

/// One point-in-time reading of the machine's resources.
public struct SystemSnapshot: Equatable, Sendable {
    /// When the reading was taken.
    public let timestamp: Date

    /// Busy share of all CPU cores since the previous sample, `0...100`.
    /// The first sample has nothing to compare against and reports `0`.
    public let cpuPercent: Double

    /// Memory in use (app + wired + compressed), in bytes.
    public let memoryUsedBytes: UInt64

    /// Installed physical memory, in bytes.
    public let memoryTotalBytes: UInt64

    /// Space available to the user on the home volume, in bytes.
    public let diskFreeBytes: UInt64

    /// Total size of the home volume, in bytes.
    public let diskTotalBytes: UInt64

    /// Download throughput in bytes per second, summed over `en*` interfaces.
    public let downBytesPerSecond: Double

    /// Upload throughput in bytes per second, summed over `en*` interfaces.
    public let upBytesPerSecond: Double

    public init(
        timestamp: Date,
        cpuPercent: Double,
        memoryUsedBytes: UInt64,
        memoryTotalBytes: UInt64,
        diskFreeBytes: UInt64,
        diskTotalBytes: UInt64,
        downBytesPerSecond: Double,
        upBytesPerSecond: Double
    ) {
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.diskFreeBytes = diskFreeBytes
        self.diskTotalBytes = diskTotalBytes
        self.downBytesPerSecond = downBytesPerSecond
        self.upBytesPerSecond = upBytesPerSecond
    }

    /// Memory in use as a percentage of installed memory, `0...100`.
    public var memoryPercent: Double {
        SystemMath.percent(part: memoryUsedBytes, whole: memoryTotalBytes)
    }

    /// Share of the home volume that is already used, `0...100`.
    public var diskUsedPercent: Double {
        guard diskTotalBytes > 0 else { return 0 }
        return 100 - SystemMath.percent(part: diskFreeBytes, whole: diskTotalBytes)
    }
}

// MARK: - Pure Math (unit-checked)

/// Arithmetic split out of the OS calls so it can be checked without a live machine.
public enum SystemMath {

    /// `part / whole` as a percentage, clamped to `0...100`. A zero `whole` gives `0`.
    public static func percent(part: UInt64, whole: UInt64) -> Double {
        guard whole > 0 else { return 0 }
        return min(100, max(0, Double(part) / Double(whole) * 100))
    }

    /// Cumulative CPU tick counters, as the kernel reports them.
    public struct CPUTicks: Equatable, Sendable {
        public var user: UInt32
        public var system: UInt32
        public var idle: UInt32
        public var nice: UInt32

        public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
            self.user = user
            self.system = system
            self.idle = idle
            self.nice = nice
        }
    }

    /// CPU load between two tick readings, `0...100`.
    ///
    /// The kernel counters are 32-bit and wrap. Each counter is therefore
    /// differenced on its own in 32 bits (which is correct across one wrap)
    /// and only then widened and summed. Identical readings give `0`.
    public static func cpuPercent(previous: CPUTicks, current: CPUTicks) -> Double {
        let user = UInt64(current.user &- previous.user)
        let system = UInt64(current.system &- previous.system)
        let nice = UInt64(current.nice &- previous.nice)
        let idle = UInt64(current.idle &- previous.idle)
        let busy = user + system + nice
        let total = busy + idle
        guard total > 0 else { return 0 }
        return Double(busy) / Double(total) * 100
    }

    /// Cumulative byte counters for one network interface.
    ///
    /// `getifaddrs` exposes 32-bit counters, which wrap at 4 GiB. Differences
    /// therefore use wrapping subtraction, which stays correct across one wrap.
    public struct InterfaceCounters: Equatable, Sendable {
        public var received: UInt32
        public var sent: UInt32

        public init(received: UInt32, sent: UInt32) {
            self.received = received
            self.sent = sent
        }
    }

    /// Anything above this is treated as a counter reset, not real traffic.
    ///
    /// A 32-bit counter cannot tell a reset (interface down and up) from a wrap,
    /// and a reset reads as a delta near 4 GiB. 2.5 GB/s (20 Gbit/s) is above
    /// what a Mac's Wi-Fi, Ethernet, or Thunderbolt-bridge port sustains, so a
    /// reading beyond it is discarded instead of drawing a false spike.
    static let maxPlausibleBytesPerSecond: Double = 2_500_000_000

    /// Download and upload bytes per second between two counter readings.
    ///
    /// Interfaces present in only one reading are skipped, since there is no
    /// baseline for them. A jump beyond `maxPlausibleBytesPerSecond` means the
    /// interface was reset (down and up again), and is reported as zero.
    public static func throughput(
        previous: [String: InterfaceCounters],
        current: [String: InterfaceCounters],
        seconds: Double
    ) -> (down: Double, up: Double) {
        guard seconds > 0 else { return (0, 0) }
        var down = 0.0
        var up = 0.0
        for (name, now) in current {
            guard let before = previous[name] else { continue }
            let receivedDelta = Double(now.received &- before.received) / seconds
            let sentDelta = Double(now.sent &- before.sent) / seconds
            if receivedDelta <= maxPlausibleBytesPerSecond { down += receivedDelta }
            if sentDelta <= maxPlausibleBytesPerSecond { up += sentDelta }
        }
        return (down, up)
    }
}

// MARK: - Human-Readable Formatting

/// Turns raw numbers into short labels such as `12.4 Mbps` or `1.8 TB`.
public enum SystemFormat {

    /// Network speed as bits per second with a decimal prefix (the unit ISPs and
    /// speed tests use), e.g. `0 bps`, `850 Kbps`, `12.4 Mbps`, `1.2 Gbps`.
    public static func bitrate(bytesPerSecond: Double) -> String {
        let bits = max(0, bytesPerSecond) * 8
        switch bits {
        case ..<1_000:
            return "\(Int(bits.rounded())) bps"
        case ..<1_000_000:
            return String(format: "%.0f Kbps", bits / 1_000)
        case ..<1_000_000_000:
            return String(format: "%.1f Mbps", bits / 1_000_000)
        default:
            return String(format: "%.2f Gbps", bits / 1_000_000_000)
        }
    }

    /// Storage size using Finder's decimal units, e.g. `16 GB`, `1.8 TB`.
    public static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }

    /// Whole-number percentage, e.g. `37%`.
    public static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    /// Latency, e.g. `14 ms` or `0.8 ms` for very fast replies.
    public static func milliseconds(_ value: Double) -> String {
        value < 10 ? String(format: "%.1f ms", value) : String(format: "%.0f ms", value)
    }
}

// MARK: - Ping

/// Outcome of one ping attempt.
public enum PingResult: Equatable, Sendable {
    /// The host answered; the value is the round-trip time in milliseconds.
    case reply(milliseconds: Double)
    /// No answer arrived within the timeout.
    case timeout
    /// The probe could not run (for example, no network or the tool is missing).
    case failure(String)
}

/// Measures round-trip latency with the system `ping` tool.
public enum PingProbe {

    /// Pulls the round-trip time out of `ping` output such as
    /// `64 bytes from 1.1.1.1: icmp_seq=0 ttl=57 time=14.213 ms`.
    /// Returns `nil` when the output has no reply line.
    public static func parseReplyTime(from output: String) -> Double? {
        guard let range = output.range(of: #"time[=<]([0-9]+(?:\.[0-9]+)?)\s*ms"#, options: .regularExpression) else {
            return nil
        }
        let match = String(output[range])
        let digits = match.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber || $0 == "." })
        return Double(digits)
    }

    /// Sends one echo request and waits for the reply.
    ///
    /// This blocks for up to roughly `timeoutSeconds`, so call it off the main thread.
    ///
    /// - Parameters:
    ///   - host: A hostname or IP address. Only letters, digits, dots, colons,
    ///     and hyphens are accepted, so the value can never be read as a flag.
    ///   - timeoutSeconds: How long to wait before giving up.
    public static func measure(host: String, timeoutSeconds: Int = 2) -> PingResult {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.:-")
        guard !host.isEmpty,
              !host.hasPrefix("-"),
              host.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return .failure("Invalid ping target")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/ping")
        // -c 1: one packet. -W: per-reply wait in milliseconds. -t: hard stop in seconds.
        process.arguments = ["-c", "1", "-W", "\(timeoutSeconds * 1000)", "-t", "\(timeoutSeconds)", host]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return .failure("Could not start ping: \(error.localizedDescription)")
        }
        // Read before waiting so a full pipe can never stall the child.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(decoding: data, as: UTF8.self)
        if let milliseconds = parseReplyTime(from: output) {
            return .reply(milliseconds: milliseconds)
        }
        if output.contains("cannot resolve") || output.contains("Unknown host") || output.contains("No route to host") {
            return .failure("Network unreachable")
        }
        return .timeout
    }
}

// MARK: - Sampler

/// Takes `SystemSnapshot`s, remembering the previous counters so it can report
/// rates. Create one and call `sample()` on a steady timer (1 second works well).
///
/// Not thread-safe: call it from one thread or actor.
public final class SystemMonitor {

    private var lastCPUTicks: SystemMath.CPUTicks?
    private var lastInterfaces: [String: SystemMath.InterfaceCounters]?
    private var lastSampleTime: Date?

    public init() {}

    /// Reads every metric once. Rates and CPU load compare against the previous call.
    public func sample(now: Date = Date()) -> SystemSnapshot {
        // CPU load.
        var cpuPercent = 0.0
        if let ticks = Self.readCPUTicks() {
            if let previous = lastCPUTicks {
                cpuPercent = SystemMath.cpuPercent(previous: previous, current: ticks)
            }
            lastCPUTicks = ticks
        }

        // Network throughput.
        var down = 0.0
        var up = 0.0
        let interfaces = Self.readInterfaceCounters()
        if let previous = lastInterfaces, let previousTime = lastSampleTime {
            let rates = SystemMath.throughput(
                previous: previous,
                current: interfaces,
                seconds: now.timeIntervalSince(previousTime)
            )
            down = rates.down
            up = rates.up
        }
        lastInterfaces = interfaces
        lastSampleTime = now

        let memory = Self.readMemory()
        let disk = Self.readDisk()

        return SystemSnapshot(
            timestamp: now,
            cpuPercent: cpuPercent,
            memoryUsedBytes: memory.used,
            memoryTotalBytes: memory.total,
            diskFreeBytes: disk.free,
            diskTotalBytes: disk.total,
            downBytesPerSecond: down,
            upBytesPerSecond: up
        )
    }

    // MARK: Raw OS Reads

    /// Cumulative CPU ticks across all cores, or `nil` if the kernel call fails.
    static func readCPUTicks() -> SystemMath.CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        // cpu_ticks is a C array imported as a tuple, indexed by CPU_STATE_*.
        return SystemMath.CPUTicks(
            user: info.cpu_ticks.0,    // CPU_STATE_USER
            system: info.cpu_ticks.1,  // CPU_STATE_SYSTEM
            idle: info.cpu_ticks.2,    // CPU_STATE_IDLE
            nice: info.cpu_ticks.3     // CPU_STATE_NICE
        )
    }

    /// Memory in use and installed, matching Activity Monitor's "Memory Used".
    static func readMemory() -> (used: UInt64, total: UInt64) {
        let total = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return (0, total) }

        let pageSize = UInt64(sysconf(_SC_PAGESIZE))
        // App memory excludes purgeable pages, which the system gives back on demand.
        let appPages = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
        let pages = appPages &+ UInt64(stats.wire_count) &+ UInt64(stats.compressor_page_count)
        return (min(pages &* pageSize, total), total)
    }

    /// Free and total space on the volume that holds the user's home folder.
    static func readDisk() -> (free: UInt64, total: UInt64) {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return (0, 0) }
        let total = UInt64(max(0, values.volumeTotalCapacity ?? 0))
        let free = UInt64(max(0, values.volumeAvailableCapacityForImportantUsage ?? 0))
        return (min(free, total), total)
    }

    /// Cumulative byte counters for each active `en*` interface.
    static func readInterfaceCounters() -> [String: SystemMath.InterfaceCounters] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [:] }
        defer { freeifaddrs(head) }

        var result: [String: SystemMath.InterfaceCounters] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let item = entry.pointee
            cursor = item.ifa_next

            // Link-layer records carry the byte counters; other families repeat the name.
            guard let address = item.ifa_addr,
                  Int32(address.pointee.sa_family) == AF_LINK,
                  let data = item.ifa_data else { continue }

            let flags = Int32(item.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }

            let name = String(cString: item.ifa_name)
            guard name.hasPrefix("en") else { continue }

            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            result[name] = SystemMath.InterfaceCounters(
                received: counters.ifi_ibytes,
                sent: counters.ifi_obytes
            )
        }
        return result
    }
}
