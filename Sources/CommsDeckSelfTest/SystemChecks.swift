//
//  SystemChecks.swift
//  CommsDeckSelfTest
//
//  Checks for `SystemMetrics`: the arithmetic and parsing run on fixed inputs,
//  and one live check confirms the OS reads return sane values on this Mac.
//  None of these send network traffic.
//

import CommsDeckCore
import Foundation

let systemChecks: [Check] = [

    Check(name: "cpu percent is the busy share of ticks since the last sample") {
        let before = SystemMath.CPUTicks(user: 100, system: 50, idle: 850, nice: 0)
        let after = SystemMath.CPUTicks(user: 160, system: 80, idle: 910, nice: 0)
        // 90 busy ticks out of 150 total.
        try expectEqual(SystemMath.cpuPercent(previous: before, current: after), 60.0, "cpu percent")
    },

    Check(name: "cpu percent is zero when no ticks have passed") {
        let ticks = SystemMath.CPUTicks(user: 1, system: 2, idle: 3, nice: 4)
        try expectEqual(SystemMath.cpuPercent(previous: ticks, current: ticks), 0.0, "idle sample")
    },

    Check(name: "cpu percent survives a 32-bit counter wrap") {
        let before = SystemMath.CPUTicks(user: UInt32.max - 10, system: 0, idle: 0, nice: 0)
        // The user counter wraps past zero: 10 ticks to the top, 1 to wrap, 9 more = 20 busy.
        // Idle advances by 20, so the machine was half busy.
        let after = SystemMath.CPUTicks(user: 9, system: 0, idle: 20, nice: 0)
        try expectEqual(SystemMath.cpuPercent(previous: before, current: after), 50.0, "wrapped cpu percent")
    },

    Check(name: "percent clamps and tolerates a zero total") {
        try expectEqual(SystemMath.percent(part: 5, whole: 0), 0.0, "zero whole")
        try expectEqual(SystemMath.percent(part: 50, whole: 200), 25.0, "quarter")
        try expectEqual(SystemMath.percent(part: 300, whole: 200), 100.0, "clamped high")
    },

    Check(name: "throughput sums interfaces and divides by elapsed time") {
        let before = ["en0": SystemMath.InterfaceCounters(received: 1_000, sent: 500)]
        let after = ["en0": SystemMath.InterfaceCounters(received: 3_000, sent: 1_500)]
        let rate = SystemMath.throughput(previous: before, current: after, seconds: 2)
        try expectEqual(rate.down, 1_000.0, "down bytes/s")
        try expectEqual(rate.up, 500.0, "up bytes/s")
    },

    Check(name: "throughput handles a 32-bit byte counter wrap") {
        let before = ["en0": SystemMath.InterfaceCounters(received: UInt32.max - 99, sent: 0)]
        let after = ["en0": SystemMath.InterfaceCounters(received: 100, sent: 0)]
        let rate = SystemMath.throughput(previous: before, current: after, seconds: 1)
        // 99 bytes to the top, 1 to wrap to zero, then 100 more = 200.
        try expectEqual(rate.down, 200.0, "wrapped down bytes/s")
    },

    Check(name: "throughput skips new interfaces and ignores implausible resets") {
        let before = ["en0": SystemMath.InterfaceCounters(received: 5_000_000, sent: 0)]
        let after = [
            "en0": SystemMath.InterfaceCounters(received: 0, sent: 0),  // reset: huge wrapped delta
            "en1": SystemMath.InterfaceCounters(received: 999, sent: 999),  // no baseline
        ]
        let rate = SystemMath.throughput(previous: before, current: after, seconds: 1)
        try expectEqual(rate.down, 0.0, "reset and new interface add nothing")
    },

    Check(name: "bitrate formats in bits per second with decimal prefixes") {
        try expectEqual(SystemFormat.bitrate(bytesPerSecond: 0), "0 bps", "zero")
        try expectEqual(SystemFormat.bitrate(bytesPerSecond: 125), "1 Kbps", "kilobit")
        try expectEqual(SystemFormat.bitrate(bytesPerSecond: 1_550_000), "12.4 Mbps", "megabit")
        try expectEqual(SystemFormat.bitrate(bytesPerSecond: 125_000_000), "1.00 Gbps", "gigabit")
    },

    Check(name: "ping parser reads the reply time") {
        let output = """
        PING 1.1.1.1 (1.1.1.1): 56 data bytes
        64 bytes from 1.1.1.1: icmp_seq=0 ttl=57 time=14.213 ms

        --- 1.1.1.1 ping statistics ---
        1 packets transmitted, 1 packets received, 0.0% packet loss
        """
        try expectEqual(PingProbe.parseReplyTime(from: output), 14.213, "reply time")
    },

    Check(name: "ping parser returns nil when there was no reply") {
        let output = "PING 10.255.255.1 (10.255.255.1): 56 data bytes\n--- statistics ---\n1 packets transmitted, 0 packets received, 100.0% packet loss"
        try expect(PingProbe.parseReplyTime(from: output) == nil, "no reply line means no time")
    },

    Check(name: "ping refuses targets that could be read as flags or shell text") {
        for bad in ["", "-f", "1.1.1.1; rm -rf /", "host name", "$(whoami)"] {
            let result = PingProbe.measure(host: bad)
            try expectEqual(result, .failure("Invalid ping target"), "target '\(bad)'")
        }
    },

    Check(name: "live system sample returns values in range") {
        let monitor = SystemMonitor()
        _ = monitor.sample()
        Thread.sleep(forTimeInterval: 0.2)
        let snapshot = monitor.sample()

        try expect(snapshot.cpuPercent >= 0 && snapshot.cpuPercent <= 100, "cpu in range: \(snapshot.cpuPercent)")
        try expect(snapshot.memoryTotalBytes > 0, "total memory is known")
        try expect(snapshot.memoryUsedBytes > 0, "used memory is known")
        try expect(snapshot.memoryUsedBytes <= snapshot.memoryTotalBytes, "used memory fits in total")
        try expect(snapshot.diskTotalBytes > 0, "disk size is known")
        try expect(snapshot.diskFreeBytes <= snapshot.diskTotalBytes, "free space fits in disk")
        try expect(snapshot.downBytesPerSecond >= 0 && snapshot.upBytesPerSecond >= 0, "rates are not negative")
    },
]
