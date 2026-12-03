//
//  WarpCoreScene.swift
//  CommsDeckCore
//
//  The Warp Core as positions, not pixels. Planets sit on a unit circle (positive y
//  down, first seat at the top). Notes are comets through the core, or one broadcast
//  when a note has several recipients. The view draws this. It does not decide it.
//

import Foundation

/// A snapshot of the Warp Core. Coordinates use a unit orbit around (0, 0), with positive y down.
public struct WarpCoreScene: Equatable, Sendable {
    public struct Seat: Equatable, Sendable {
        public let id: String
        public let presence: SeatPresence
        public let pendingCount: Int

        public init(id: String, presence: SeatPresence, pendingCount: Int) {
            self.id = id
            self.presence = presence
            self.pendingCount = pendingCount
        }
    }

    public struct Point: Equatable, Sendable {
        public let x: Double
        public let y: Double

        public static let center = Point(x: 0, y: 0)
    }

    public struct Planet: Identifiable, Equatable, Sendable {
        public let id: String
        public let angle: Double
        public let position: Point
        public let brightness: Double
        public let moonCount: Int
        public let showsWorkingRing: Bool
    }

    public struct Comet: Identifiable, Equatable, Sendable {
        /// The source note ID.
        public let id: String
        public let senderID: String
        public let recipientID: String
        /// Ordered waypoints, from sender through the core to the recipient.
        public let path: [Point]
    }

    public struct Broadcast: Identifiable, Equatable, Sendable {
        /// The source note ID.
        public let id: String
        public let senderID: String
        public let recipientIDs: [String]
        public let origin: Point
    }

    public let planets: [Planet]
    public let comets: [Comet]
    public let broadcasts: [Broadcast]

    /// Seat order determines positions. Pass the recent notes in the desired playback order.
    /// Owner traffic starts or ends at the core.
    public init(seats: [Seat], recentNotes: [Note]) {
        var seenSeats: Set<String> = [Seats.owner]
        let agents = seats.filter { seenSeats.insert($0.id).inserted }
        planets = agents.enumerated().map { index, seat in
            let angle = -.pi / 2 + 2 * .pi * Double(index) / Double(agents.count)
            let brightness: Double
            switch seat.presence {
            case .active: brightness = 1
            case .idle: brightness = 0.65
            case .away: brightness = 0.25
            case .spent: brightness = 0.35
            }
            return Planet(
                id: seat.id,
                angle: angle,
                position: Point(x: cos(angle), y: sin(angle)),
                brightness: brightness,
                moonCount: max(0, seat.pendingCount),
                showsWorkingRing: seat.presence == .active
            )
        }

        var positions = Dictionary(uniqueKeysWithValues: planets.map { ($0.id, $0.position) })
        positions[Seats.owner] = .center

        var direct: [Comet] = []
        var broadcasts: [Broadcast] = []
        var seenNotes = Set<String>()
        for note in recentNotes {
            guard seenNotes.insert(note.id).inserted, let origin = positions[note.from] else { continue }

            var seenRecipients = Set<String>()
            let recipients = note.recipientSeats.filter { seenRecipients.insert($0).inserted }
            if recipients.count > 1 {
                broadcasts.append(Broadcast(
                    id: note.id, senderID: note.from, recipientIDs: recipients, origin: origin
                ))
            } else if let recipient = recipients.first, let destination = positions[recipient],
                      recipient != note.from {
                let path = origin == .center || destination == .center
                    ? [origin, destination]
                    : [origin, .center, destination]
                direct.append(Comet(id: note.id, senderID: note.from, recipientID: recipient, path: path))
            }
        }
        comets = direct
        self.broadcasts = broadcasts
    }
}
