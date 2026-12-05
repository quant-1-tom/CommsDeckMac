//
//  TerminalLineReader.swift
//  CommsDeckCore
//
//  Full-screen sign-in wizards (Vibe's setup, Devin's login menu) place text with
//  cursor moves and print no newlines at all, so a reader that waits for "\n" never
//  sees a line. This reader ends a line at every move to another row, drops the
//  other escape sequences, and keeps the link of an OSC 8 hyperlink as a line of
//  its own. Box-drawing characters are removed, so a code drawn inside a frame
//  reads as the code alone.
//
//  It keeps its state between chunks, so a sequence split across two reads is
//  still understood. It only reads text; nothing here is written to disk.
//

import Foundation

public struct TerminalLineReader {

    private enum State {
        case text, escape, controlSequence, osc, oscEscape
    }

    private var state = State.text
    private var line = Data()
    private var sequence = Data()

    /// A line this long is passed on even without a break, so memory stays bounded.
    private static let longestLine = 8192
    private static let longestSequence = 4096

    public init() {}

    /// Reads the next chunk of output and returns the lines it completed.
    public mutating func feed(_ data: Data) -> [String] {
        var lines: [String] = []

        func endLine() {
            guard !line.isEmpty else { return }
            let text = Self.clean(line)
            line.removeAll(keepingCapacity: true)
            if !text.isEmpty { lines.append(text) }
        }

        func finishOSC() {
            // OSC 8 ; params ; URI is a hyperlink. Keep the URI; drop every other OSC.
            let text = String(decoding: sequence, as: UTF8.self)
            sequence.removeAll(keepingCapacity: true)
            let parts = text.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count == 3, parts[0] == "8", !parts[2].isEmpty {
                endLine()
                lines.append(String(parts[2]))
            }
        }

        for byte in data {
            switch state {
            case .text:
                switch byte {
                case 0x1B:
                    state = .escape
                case 0x0A, 0x0D:
                    endLine()
                case 0x09:
                    line.append(0x20)
                case 0x00..<0x20, 0x7F:
                    break
                default:
                    line.append(byte)
                    if line.count >= Self.longestLine { endLine() }
                }

            case .escape:
                switch byte {
                case UInt8(ascii: "["):
                    sequence.removeAll(keepingCapacity: true)
                    state = .controlSequence
                case UInt8(ascii: "]"):
                    sequence.removeAll(keepingCapacity: true)
                    state = .osc
                default:
                    state = .text  // a two-byte sequence such as ESC 7
                }

            case .controlSequence:
                guard (0x40...0x7E).contains(byte) else {
                    sequence.append(byte)
                    if sequence.count > Self.longestSequence { state = .text }
                    continue
                }
                switch byte {
                case UInt8(ascii: "H"), UInt8(ascii: "f"), UInt8(ascii: "d"),
                     UInt8(ascii: "A"), UInt8(ascii: "B"), UInt8(ascii: "E"), UInt8(ascii: "F"):
                    endLine()  // the cursor moved to another row
                case UInt8(ascii: "C"), UInt8(ascii: "G"):
                    line.append(0x20)  // the cursor skipped ahead on the same row
                default:
                    break
                }
                state = .text

            case .osc:
                switch byte {
                case 0x07:
                    finishOSC()
                    state = .text
                case 0x1B:
                    state = .oscEscape
                default:
                    sequence.append(byte)
                    if sequence.count > Self.longestSequence {
                        sequence.removeAll(keepingCapacity: true)
                        state = .text
                    }
                }

            case .oscEscape:
                // ESC \ ends an OSC. Any other byte after ESC ends it too.
                finishOSC()
                state = .text
            }
        }
        return lines
    }

    /// The line as text, without box-drawing characters or surrounding space.
    private static func clean(_ data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        let kept = text.unicodeScalars.filter { !(0x2500...0x259F).contains($0.value) }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
    }
}
