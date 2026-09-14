//
//  Detector.swift
//  SecondMind
//
//  Plan §4 "Lightweight detection on every phone": NSDataDetector over normalized
//  text, every match mapped back to a UTF-16 range in the source. Pattern matching,
//  not validation — no match means "not detected", a match is a candidate.
//

import Foundation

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
