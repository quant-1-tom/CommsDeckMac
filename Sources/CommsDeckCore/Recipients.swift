//
//  Recipients.swift
//  CommsDeckCore
//
//  Turns the text of a "to" field into a list of seats.
//

import Foundation

/// Parses the recipients of a note.
///
/// Accepted forms, all case-insensitive:
///
/// - One seat or the pilot role: `claude` or `pilot`
/// - Several seats, separated by commas, spaces or `+`: `claude, grok` or `claude+grok`
/// - Everyone: `all` (every agent seat except the sender)
/// - Drop a seat from a list with a leading minus: `all -grok`
/// - A leading `@` is ignored, so `@claude` works.
enum Recipients {

    /// Returns the seats a note should be delivered to, in order, without duplicates.
    ///
    /// - Parameters:
    ///   - raw: The text of the "to" field.
    ///   - sender: The seat sending the note. `all` never includes the sender.
    /// - Throws: `MailboxError.noRecipients` if nothing is left to send to,
    ///   or `MailboxError.unknownSeat` if a name is not a known seat.
    static func resolve(_ raw: String, sender: String) throws -> [String] {
        // Split on commas, plus signs and whitespace.
        let tokens = raw.split(whereSeparator: { $0 == "," || $0 == "+" || $0.isWhitespace })

        var names: [String] = []
        var excludes: [String] = []
        for token in tokens {
            var name = token.lowercased()
            if name.hasPrefix("@") {
                name.removeFirst()
            }
            if name.hasPrefix("-") {
                excludes.append(String(name.dropFirst()))
            } else if !name.isEmpty {
                names.append(name)
            }
        }

        guard !names.isEmpty else {
            throw MailboxError.noRecipients
        }

        // Expand the names into seats. `all` becomes every agent except the sender.
        var targets: [String] = []
        for name in names {
            if name == Seats.everyone {
                targets += Seats.agents.filter { $0 != sender }
            } else if Seats.known.contains(name) {
                targets.append(name)
            } else {
                throw MailboxError.unknownSeat(name)
            }
        }

        // Apply the exclusions, then remove duplicates while keeping the order.
        var seen = Set<String>()
        let result = targets
            .filter { !excludes.contains($0) }
            .filter { seen.insert($0).inserted }

        guard !result.isEmpty else {
            throw MailboxError.noRecipients
        }
        return result
    }
}
