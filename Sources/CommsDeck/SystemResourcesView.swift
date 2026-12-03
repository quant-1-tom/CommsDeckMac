//
//  SystemResourcesView.swift
//  CommsDeck
//
//  The System screen: live CPU, memory, free disk space, network throughput,
//  and ping, each as a card with a one-minute sparkline where it makes sense.
//

import CommsDeckCore
import SwiftUI

struct SystemResourcesView: View {

    @ObservedObject var monitor: SystemMonitorModel

    /// The Warp Core inspector is a narrow column. The System screen keeps the wide cards.
    var fitsNarrowColumn = false

    var body: some View {
        VStack(alignment: .leading, spacing: fitsNarrowColumn ? 10 : 16) {
            if fitsNarrowColumn {
                Text("THIS MAC")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("System")
                        .font(.title2.bold())
                    Text("Live resources on this Mac, refreshed every second.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if fitsNarrowColumn {
                VStack(spacing: 8) {
                    cpuCard
                    memoryCard
                    diskCard
                    networkCard
                    pingCard
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                    cpuCard
                    memoryCard
                    diskCard
                    networkCard
                    pingCard
                }
            }
        }
        // Sample only while this screen is on screen.
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    // MARK: - Cards

    private var cpuCard: some View {
        let value = monitor.snapshot?.cpuPercent ?? 0
        return MetricCard(
            title: "CPU",
            symbol: "cpu",
            value: monitor.snapshot == nil ? "–" : SystemFormat.percent(value),
            detail: "\(ProcessInfo.processInfo.activeProcessorCount) cores",
            tint: Self.loadColor(value),
            compact: fitsNarrowColumn
        ) {
            Sparkline(values: monitor.cpuHistory, ceiling: 100, color: Self.loadColor(value), height: chartHeight)
        }
    }

    private var memoryCard: some View {
        let snapshot = monitor.snapshot
        let percent = snapshot?.memoryPercent ?? 0
        return MetricCard(
            title: "Memory",
            symbol: "memorychip",
            value: snapshot == nil ? "–" : SystemFormat.percent(percent),
            detail: snapshot.map { "\(SystemFormat.bytes($0.memoryUsedBytes)) of \(SystemFormat.bytes($0.memoryTotalBytes))" } ?? "",
            tint: Self.loadColor(percent),
            compact: fitsNarrowColumn
        ) {
            Sparkline(values: monitor.memoryHistory, ceiling: 100, color: Self.loadColor(percent), height: chartHeight)
        }
    }

    private var diskCard: some View {
        let snapshot = monitor.snapshot
        let usedPercent = snapshot?.diskUsedPercent ?? 0
        return MetricCard(
            title: "Free Space",
            symbol: "internaldrive",
            value: snapshot.map { SystemFormat.bytes($0.diskFreeBytes) } ?? "–",
            detail: snapshot.map { "of \(SystemFormat.bytes($0.diskTotalBytes)) • \(SystemFormat.percent(usedPercent)) used" } ?? "",
            tint: Self.loadColor(usedPercent),
            compact: fitsNarrowColumn
        ) {
            // Disk space barely moves, so a fill bar reads better than a history line.
            UsageBar(fraction: usedPercent / 100, color: Self.loadColor(usedPercent), compact: fitsNarrowColumn)
        }
    }

    private var networkCard: some View {
        let snapshot = monitor.snapshot
        // Share one scale so download and upload lines are comparable. The floor keeps
        // idle background noise from filling the chart.
        let ceiling = max(monitor.downHistory.max() ?? 0, monitor.upHistory.max() ?? 0, 12_500)
        return MetricCard(
            title: "Network",
            symbol: "arrow.up.arrow.down",
            value: snapshot.map { "↓ " + SystemFormat.bitrate(bytesPerSecond: $0.downBytesPerSecond) } ?? "–",
            detail: snapshot.map { "↑ " + SystemFormat.bitrate(bytesPerSecond: $0.upBytesPerSecond) } ?? "",
            tint: DeckTheme.brandPurple,
            compact: fitsNarrowColumn
        ) {
            ZStack {
                Sparkline(values: monitor.downHistory, ceiling: ceiling, color: DeckTheme.brandPurple, height: chartHeight)
                Sparkline(values: monitor.upHistory, ceiling: ceiling, color: Color.orange, fill: false, height: chartHeight)
            }
        }
    }

    private var pingCard: some View {
        let (value, detail, tint) = pingSummary
        return MetricCard(
            title: "Ping",
            symbol: "dot.radiowaves.left.and.right",
            value: value,
            detail: detail,
            tint: tint,
            compact: fitsNarrowColumn
        ) {
            VStack(alignment: .leading, spacing: fitsNarrowColumn ? 6 : 8) {
                Sparkline(
                    values: monitor.pingHistory,
                    ceiling: max(monitor.pingHistory.max() ?? 0, 50),
                    color: tint,
                    height: chartHeight
                )
                HStack(spacing: 6) {
                    Text("Target")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("1.1.1.1", text: $monitor.pingTarget)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .autocorrectionDisabled()
                }
                Text(fitsNarrowColumn
                     ? "One packet every 3 seconds."
                     : "Sends one small packet to this host every 3 seconds while this screen is open.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var chartHeight: CGFloat { fitsNarrowColumn ? 28 : 46 }

    /// Headline, subtitle, and colour for the ping card.
    private var pingSummary: (String, String, Color) {
        switch monitor.ping {
        case .none:
            return ("–", "Waiting for first reply", .secondary)
        case .reply(let milliseconds):
            let tint: Color = milliseconds < 60 ? .green : (milliseconds < 150 ? .orange : .red)
            return (SystemFormat.milliseconds(milliseconds), "to \(monitor.pingTarget)", tint)
        case .timeout:
            return ("Timeout", "No reply from \(monitor.pingTarget)", .red)
        case .failure(let reason):
            return ("Offline", reason, .red)
        }
    }

    /// Green when comfortable, amber when busy, red when nearly full.
    private static func loadColor(_ percent: Double) -> Color {
        percent < 60 ? .green : (percent < 85 ? .orange : .red)
    }
}

// MARK: - Building Blocks

/// A titled card with a large value, a detail line, and a custom chart area.
private struct MetricCard<Chart: View>: View {
    let title: String
    let symbol: String
    let value: String
    let detail: String
    let tint: Color
    var compact = false
    @ViewBuilder let chart: () -> Chart

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            if compact {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .foregroundStyle(tint)
                    Text(title.uppercased())
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(value)
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .foregroundStyle(tint)
                    Text(title.uppercased())
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(minHeight: 14, alignment: .leading)
            }
            chart()
        }
        .padding(compact ? 10 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
    }
}

/// A line chart of recent values, drawn right-aligned so new data enters from the right.
private struct Sparkline: View {
    let values: [Double]
    /// Value that maps to the top of the chart.
    let ceiling: Double
    let color: Color
    var fill: Bool = true
    var height: CGFloat = 46

    var body: some View {
        GeometryReader { proxy in
            let points = Self.points(values: values, ceiling: ceiling, size: proxy.size)
            ZStack {
                if fill, points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: proxy.size.height))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: proxy.size.height))
                        path.closeSubpath()
                    }
                    .fill(color.opacity(0.14))
                }
                if points.count > 1 {
                    Path { path in
                        path.move(to: points[0])
                        points.dropFirst().forEach { path.addLine(to: $0) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
            }
        }
        .frame(height: height)
    }

    private static func points(values: [Double], ceiling: Double, size: CGSize) -> [CGPoint] {
        guard ceiling > 0 else { return [] }
        let slots = max(SystemMonitorModel.historyLength - 1, 1)
        let step = size.width / CGFloat(slots)
        // Right-align: the newest value sits on the right edge.
        let offset = slots - (values.count - 1)
        return values.enumerated().map { index, value in
            let x = CGFloat(index + offset) * step
            let y = size.height * (1 - CGFloat(min(max(value / ceiling, 0), 1)))
            return CGPoint(x: x, y: y)
        }
    }
}

/// A horizontal fill bar for values that change slowly, such as disk usage.
private struct UsageBar: View {
    let fraction: Double
    let color: Color
    var compact = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(color)
                    .frame(width: proxy.size.width * CGFloat(min(max(fraction, 0), 1)))
            }
        }
        .frame(height: compact ? 6 : 8)
        .padding(.vertical, compact ? 4 : 19)
    }
}
