//
//  Evidence.swift
//  SecondMind
//
//  Plain Codable values that tie derived data back to source text.
//  Pure Foundation so Checks/ can compile them without SwiftData.
//

import Foundation

/// Normalized image rectangle in Vision's convention: origin bottom-left, 0…1.
nonisolated struct NormalizedBox: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    func union(_ o: NormalizedBox) -> NormalizedBox {
        let x0 = min(x, o.x), y0 = min(y, o.y)
        let x1 = max(x + width, o.x + o.width), y1 = max(y + height, o.y + o.height)
        return NormalizedBox(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

/// A UTF-16 range in one revision of one capture's text, optionally with the
/// image region that text was read from. Every derived value points at one of these.
nonisolated struct SourceReference: Codable, Hashable, Sendable {
    var captureID: UUID
    var sourceRevision: Int
    var utf16Offset: Int
    var utf16Length: Int
    var page: Int?
    var box: NormalizedBox?

    var nsRange: NSRange { NSRange(location: utf16Offset, length: utf16Length) }
}

/// One OCR line: which UTF-16 range of `rawText` sits in which image region.
nonisolated struct TextRegion: Codable, Hashable, Sendable {
    var utf16Offset: Int
    var utf16Length: Int
    var box: NormalizedBox

    var nsRange: NSRange { NSRange(location: utf16Offset, length: utf16Length) }
}

nonisolated enum DetectedFieldKind: String, Codable, Sendable {
    case link, phoneNumber, address, date, transit
}

/// An `NSDataDetector` candidate. A proposal with evidence, never a validated fact.
nonisolated struct DetectedField: Codable, Hashable, Sendable {
    var kind: DetectedFieldKind
    var text: String                // literal matched span
    var value: String?              // normalized value when the detector offers one
    var proposedDate: Date?         // detector interpretation; anchor/year/zone unverified
    var timeZoneID: String?
    var duration: TimeInterval?
    var reference: SourceReference
}

nonisolated enum ProvenanceOrigin: String, Codable, Sendable {
    case sourceMetadata, detector, rule, model, user
}

nonisolated enum ValidationState: String, Codable, Sendable {
    case unvalidated, needsReview, validated, confirmed
}

/// A model-proposed connection to another item. A suggestion until the user keeps or removes it.
nonisolated struct SuggestedRelation: Codable, Hashable, Sendable {
    var itemID: UUID
    var kind: String        // sameThing | sameTopic
    var createdAt: Date = .now
}

/// Who set a field and on what evidence. A later pass must not overwrite `.user`.
nonisolated struct FieldProvenance: Codable, Hashable, Sendable {
    var origin: ProvenanceOrigin
    var evidence: SourceReference?
    var validation: ValidationState = .unvalidated
    var updatedAt: Date = .now
}
