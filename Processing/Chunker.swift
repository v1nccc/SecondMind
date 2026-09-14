//
//  Chunker.swift
//  SecondMind
//
//  Paragraph-first chunking with exact UTF-16 offsets so every chunk can cite
//  its source. Budget is conservative for a 512-token encoder with prefixes (plan §4).
//

import Foundation

nonisolated enum Chunker {
    static let maxUnits = 1200

    struct Piece: Hashable, Sendable {
        var text: String
        var utf16Offset: Int
        var utf16Length: Int
    }

    static func split(_ text: String) -> [Piece] {
        let ns = text as NSString
        var pieces: [Piece] = []
        var current: NSRange? = nil     // accumulating paragraph run

        func flush() {
            if let r = current, ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                pieces.append(Piece(text: ns.substring(with: r), utf16Offset: r.location, utf16Length: r.length))
            }
            current = nil
        }

        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, lineRange, _, _ in
            let blank = ns.substring(with: lineRange).trimmingCharacters(in: .whitespaces).isEmpty
            if blank { flush(); return }

            // A single line over budget is hard-split on composed-character boundaries.
            if lineRange.length > maxUnits {
                flush()
                var start = lineRange.location
                let end = NSMaxRange(lineRange)
                while start < end {
                    var cut = min(start + maxUnits, end)
                    if cut < end { cut = ns.rangeOfComposedCharacterSequence(at: cut).location }
                    let r = NSRange(location: start, length: cut - start)
                    pieces.append(Piece(text: ns.substring(with: r), utf16Offset: r.location, utf16Length: r.length))
                    start = cut
                }
                return
            }

            if let r = current, NSMaxRange(lineRange) - r.location <= maxUnits {
                current = NSRange(location: r.location, length: NSMaxRange(lineRange) - r.location)
            } else {
                flush()
                current = lineRange
            }
        }
        flush()
        return pieces
    }
}
