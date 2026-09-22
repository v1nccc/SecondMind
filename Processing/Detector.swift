//
//  Detector.swift
//  SecondMind
//
//  Plan §4 "Lightweight detection on every phone": NSDataDetector over normalized
//  text, every match mapped back to a UTF-16 range in the source. Pattern matching,
//  not validation — no match means "not detected", a match is a candidate.
//

import Foundation

/// What the words around a detected date say it is. The plan (§4) is explicit that a date is a
/// candidate, not a deadline — this is how a closing date is told apart from "posted 2 days ago".
/// Every candidate stays in `detectedFields`; this only decides which ones are worth proposing.
nonisolated enum DateCue: String, Sendable {
    case deadline, event, published, none

    static let before = 40   // UTF-16 units of context; cues usually precede the date
    static let after = 25

    /// The window never crosses into the next line: "Application deadline: 30 Sept" followed by
    /// "Posted on 1 Sept" must not read as a posting date. A label on the line above still counts,
    /// because screenshots often put "Deadline" on one line and the date under it.
    static func around(_ field: DetectedField, in text: String) -> DateCue {
        let ns = text as NSString
        let range = field.reference.nsRange
        guard range.location != NSNotFound, NSMaxRange(range) <= ns.length else { return .none }

        let line = ns.lineRange(for: range)
        let start = max(line.location, range.location - before)
        let end = min(NSMaxRange(line), NSMaxRange(range) + after)
        if let cue = classify(ns.substring(with: NSRange(location: start, length: end - start))) { return cue }

        guard line.location > 0 else { return .none }
        let previous = ns.lineRange(for: NSRange(location: line.location - 1, length: 0))
        let tail = max(previous.location, NSMaxRange(previous) - before)
        return classify(ns.substring(with: NSRange(location: tail, length: NSMaxRange(previous) - tail))) ?? .none
    }

    /// Publication first: "Posted 30 September" is a timestamp even though it looks like a date.
    private static func classify(_ window: String) -> DateCue? {
        let w = window.lowercased()
        if publishedCues.contains(where: w.contains) { return .published }
        if deadlineCues.contains(where: w.contains) { return .deadline }
        if eventCues.contains(where: w.contains) { return .event }
        return nil
    }

    /// Worth proposing as a deadline when the words say it is something to act on, or — with no
    /// cue either way — when it had not already passed by the time the capture was saved.
    func isActionable(proposedDate: Date?, capturedAt: Date) -> Bool {
        guard self != .published else { return false }
        guard let proposedDate else { return true }   // an unresolved phrase is still worth reviewing
        guard self == .none else { return true }
        return proposedDate >= Calendar(identifier: .gregorian).startOfDay(for: capturedAt)
    }

    private static let publishedCues = [
        "posted", "published", "uploaded", "shared", "updated", "last edited", " ago", "edited",
        "diposting", "diunggah", "diperbarui", "dibagikan", " lalu", "yang lalu",
    ]
    private static let deadlineCues = [
        "deadline", "closes", "closing", "close on", "due", "expires", "ends", "ending",
        "last day", "apply by", "applications", "submit by", "register by", "registration closes",
        "batas", "ditutup", "paling lambat", "terakhir", "berakhir", "pendaftaran", "tenggat",
    ]
    private static let eventCues = [
        "starts", "start on", "begins", "beginning", "held", "takes place", "interview", "session",
        "mulai", "dimulai", "dilaksanakan", "acara", "wawancara", "berlangsung",
    ]
}

nonisolated enum Detector {
    static let version = 1
    static let maxUnits = 200_000   // bound input size (plan §9)

    private static let types: NSTextCheckingResult.CheckingType = [.link, .phoneNumber, .address, .date, .transitInformation]

    @concurrent
    static func run(_ text: String, captureID: UUID, revision: Int) async -> [DetectedField] {
        detect(text, captureID: captureID, revision: revision)
    }

    static func detect(_ text: String, captureID: UUID, revision: Int) -> [DetectedField] {
        guard let detector = try? NSDataDetector(types: types.rawValue) else { return [] }
        let ns = text as NSString
        let range = NSRange(location: 0, length: min(ns.length, maxUnits))

        return detector.matches(in: text, options: [], range: range).compactMap { m in
            let ref = SourceReference(captureID: captureID, sourceRevision: revision,
                                      utf16Offset: m.range.location, utf16Length: m.range.length)
            let literal = ns.substring(with: m.range)
            switch m.resultType {
            case .link:
                return DetectedField(kind: .link, text: literal, value: m.url?.absoluteString, reference: ref)
            case .phoneNumber:
                return DetectedField(kind: .phoneNumber, text: literal, value: m.phoneNumber, reference: ref)
            case .address:
                let parts = (m.addressComponents ?? [:]).sorted { $0.key.rawValue < $1.key.rawValue }.map(\.value)
                return DetectedField(kind: .address, text: literal, value: parts.isEmpty ? nil : parts.joined(separator: ", "), reference: ref)
            case .date:
                return DetectedField(kind: .date, text: literal, proposedDate: m.date,
                                     timeZoneID: m.timeZone?.identifier,
                                     duration: m.duration == 0 ? nil : m.duration, reference: ref)
            case .transitInformation:
                let parts = [m.components?[.airline], m.components?[.flight]].compactMap { $0 }
                return DetectedField(kind: .transit, text: literal, value: parts.isEmpty ? nil : parts.joined(separator: " "), reference: ref)
            default:
                return nil
            }
        }
    }
}
