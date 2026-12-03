//
//  SystemMonitorModel.swift
//  CommsDeck
//
//  Drives the System screen: samples machine resources once per second, keeps a
//  rolling history for the sparklines, and pings a host every few seconds.
//
//  Polling runs only while the System screen is visible (`start()` on appear,
//  `stop()` on disappear), so the app costs nothing when you are looking at Comms.
//

import CommsDeckCore
import Foundation

@MainActor
final class SystemMonitorModel: ObservableObject {

    /// Seconds between resource samples.
    static let sampleInterval: TimeInterval = 1

    /// Samples between pings. At 1 s per sample this pings every 3 seconds.
    static let samplesPerPing = 3

    /// Points kept per sparkline (one minute at one sample per second).
    static let historyLength = 60

    /// Latest reading, or `nil` until the first sample lands.
    @Published private(set) var snapshot: SystemSnapshot?

    /// Rolling histories, oldest first, newest last.
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var memoryHistory: [Double] = []
    @Published private(set) var downHistory: [Double] = []
    @Published private(set) var upHistory: [Double] = []
    @Published private(set) var pingHistory: [Double] = []

    /// Result of the most recent ping, or `nil` before the first one finishes.
    @Published private(set) var ping: PingResult?

    /// Host to ping. Applied on the next ping; validated by `PingProbe`.
    @Published var pingTarget: String = "1.1.1.1"

    private var monitor = SystemMonitor()
    private var timer: Timer?
    private var samplesSincePing = SystemMonitorModel.samplesPerPing
    private var isPinging = false

    /// Starts sampling. Safe to call repeatedly.
    func start() {
        guard timer == nil else { return }
        // A fresh monitor, so the first rates are not averaged over the time the screen was hidden.
        monitor = SystemMonitor()
        samplesSincePing = Self.samplesPerPing
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    /// Stops sampling. History is kept, so returning to the screen shows the last minute.
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        let reading = monitor.sample()
        snapshot = reading
        Self.append(reading.cpuPercent, to: &cpuHistory)
        Self.append(reading.memoryPercent, to: &memoryHistory)
        Self.append(reading.downBytesPerSecond, to: &downHistory)
        Self.append(reading.upBytesPerSecond, to: &upHistory)

        samplesSincePing += 1
        if samplesSincePing >= Self.samplesPerPing {
            samplesSincePing = 0
            startPing()
        }
    }

    /// Pings on a background task so a slow or lost reply never freezes the window.
    /// Only one ping runs at a time; a due ping is skipped while one is still waiting.
    private func startPing() {
        guard !isPinging else { return }
        isPinging = true
        let host = pingTarget
        Task.detached {
            let result = PingProbe.measure(host: host)
            await MainActor.run { [weak self] in self?.finishPing(result) }
        }
    }

    private func finishPing(_ result: PingResult) {
        isPinging = false
        ping = result
        if case .reply(let milliseconds) = result {
            Self.append(milliseconds, to: &pingHistory)
        }
    }

    private static func append(_ value: Double, to history: inout [Double]) {
        history.append(value)
        if history.count > historyLength {
            history.removeFirst(history.count - historyLength)
        }
    }
}
