//
//  Grounding.swift
//  SecondMind
//
//  Plan §8.3 evidence checks, kept pure so Checks/ can exercise them.
//  Generated text is only shown as fact when the source actually contains it.
//

import Foundation

nonisolated enum Grounding {
    /// Words that carry no claim; ignored when checking support.
    static let connectives: Set<String> = [
        "a", "an", "the", "of", "for", "and", "or", "in", "at", "to", "on", "by", "with", "from", "as", "is",
        "dan", "di", "untuk", "ke", "dari", "yang", "dengan", "atau", "pada",
    ]

    /// Prose paraphrases, so a summary can't be held to every word — but most of what it
    /// names must still be in the source.
    static let minSummarySupport = 0.6

    /// How much of `text` the source actually backs: the share of its content words that occur
    /// in `source` (case/diacritic-folded). Long words match on a stem-ish prefix so
    /// "scholarships" is supported by "scholarship".
    static func supportRatio(_ text: String, by source: String) -> Double {
        let src = fold(source)
        let content = contentWords(text)
        guard !content.isEmpty else { return 0 }
        let supported = content.filter { src.contains(probe($0)) }.count
        return Double(supported) / Double(content.count)
    }

    /// For a value shown as fact — a title, an entity name. One word the source never mentions,
    /// a company, a year, a place, fails the whole thing.
    static func isSupported(_ text: String, by source: String) -> Bool {
        supportRatio(text, by: source) >= 1
    }

    /// For prose. Rejects a summary that says substantially more than the source does.
    static func isMostlySupported(_ text: String, by source: String) -> Bool {
        supportRatio(text, by: source) >= minSummarySupport
    }

    /// Enough material for a reading to mean anything. A photo of a scene, a logo, or words on
    /// clothing yields a handful of tokens with no structure; asked to interpret that, a model
    /// will invent the context it lacks — so it isn't asked. A detected date, link, or phone
    /// number counts as an anchor, which is what makes a business card or a flyer worth reading.
    static let minContentWords = 12
    static let minAnchoredWords = 4

    static func hasEnoughEvidence(_ text: String, detectedFields: Int) -> Bool {
        let words = contentWords(text).count
        if words >= minContentWords { return true }
        return words >= minAnchoredWords && detectedFields > 0
    }

    static func contentWords(_ text: String) -> Set<String> {
        Set(tokens(text).filter { $0.count > 2 && !connectives.contains($0) })
    }

    private static func probe(_ token: String) -> String {
        token.count >= 5 ? String(token.prefix(max(4, token.count - 2))) : token
    }

    struct Theme: Hashable, Sendable {
        var title: String
        var claim: String
        var evidence: [Int]
        var basis: String     // statedByUser | importedClaim | inferredConnection
    }

    struct Synthesis: Hashable, Sendable {
        var overview = ""
        var themes: [Theme]
        var openQuestions: [String]
        var removedClaims = 0     // overview sentences and themes dropped by `checkClaims`
    }

    /// Drops citations that don't exist, themes left without evidence, "statedByUser" claims
    /// whose evidence isn't the user's own words, and open questions the user never wrote.
    static func validate(_ s: Synthesis, passageCount: Int, userAuthored: Set<Int>, userText: String) -> Synthesis {
        var themes: [Theme] = []
        for var t in s.themes {
            t.evidence = Array(Set(t.evidence.filter { (0..<passageCount).contains($0) })).sorted()
            guard !t.evidence.isEmpty else { continue }
            if t.basis == "statedByUser", !t.evidence.contains(where: { userAuthored.contains($0) }) {
                t.basis = "inferredConnection"
            }
            themes.append(t)
        }
        var out = s
        out.themes = themes
        out.openQuestions = s.openQuestions.filter { isSupported($0, by: userText) }
        return out
    }

    // MARK: Claims in generated prose

    /// Written prose can't be held to every word, but the claims that do harm when wrong can be
    /// checked mechanically: numbers, explicit dates, and names. A sentence stating any of these
    /// that the evidence doesn't contain is removed; a theme whose claim does is dropped.
    ///
    /// Known gaps, deliberately left: numbers written as words ("three jobs") and relative dates
    /// without digits ("tomorrow") aren't checked — the instructions ask for digits, and the facts
    /// the model receives already carry "in N days".
    static func checkClaims(_ s: Synthesis, evidence: String) -> Synthesis {
        let allowed = Allowed(evidence: evidence)
        var out = s
        let (overview, removed) = keepSupportedSentences(stripCitations(s.overview), allowed: allowed)
        out.overview = overview
        let themes = s.themes.filter { keepSupportedSentences($0.claim, allowed: allowed).removed == 0 }
        out.removedClaims = s.removedClaims + removed + (s.themes.count - themes.count)
        out.themes = themes
        return out
    }

    struct Allowed {
        let folded: String
        let numbers: Set<Int>
        let dates: [Date]

        init(evidence: String) {
            folded = Grounding.fold(evidence)
            numbers = Grounding.numbers(in: evidence)
            dates = Grounding.explicitDates(in: evidence)
        }
    }

    static func isGrounded(sentence: String, allowed: Allowed) -> Bool {
        if !numbers(in: sentence).isSubset(of: allowed.numbers) { return false }
        let cal = Calendar(identifier: .gregorian)
        for date in explicitDates(in: sentence) where !allowed.dates.contains(where: { cal.isDate($0, inSameDayAs: date) }) {
            return false
        }
        return properNames(in: sentence).allSatisfy { allowed.folded.contains(probe(fold($0))) }
    }

    /// Paragraphs survive; only the offending sentences go.
    static func keepSupportedSentences(_ text: String, allowed: Allowed) -> (text: String, removed: Int) {
        var paragraphs: [String] = []
        var removed = 0
        for paragraph in text.components(separatedBy: .newlines) {
            let ns = paragraph as NSString
            var kept: [String] = []
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .bySentences) { sub, _, _, _ in
                let sentence = (sub ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sentence.isEmpty else { return }
                if isGrounded(sentence: sentence, allowed: allowed) { kept.append(sentence) } else { removed += 1 }
            }
            if !kept.isEmpty { paragraphs.append(kept.joined(separator: " ")) }
        }
        return (paragraphs.joined(separator: "\n\n"), removed)
    }

    static func numbers(in text: String) -> Set<Int> {
        var out = Set<Int>()
        var digits = ""
        for ch in text + " " {
            if ch.isASCII, ch.isNumber { digits.append(ch) }
            else if !digits.isEmpty { if let n = Int(digits.prefix(12)) { out.insert(n) }; digits = "" }
        }
        return out
    }

    /// Dates written with digits ("18 September", "18/9"). Relative phrases are left to the number check.
    static func explicitDates(in text: String) -> [Date] {
        Detector.detect(text, captureID: UUID(), revision: 0)
            .filter { $0.kind == .date && $0.text.contains(where: \.isNumber) }
            .compactMap(\.proposedDate)
    }

    /// Capitalized words that aren't opening a sentence and aren't calendar words — the names of
    /// organizations, people, programs, and places.
    static func properNames(in sentence: String) -> [String] {
        let words = sentence.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return words.dropFirst().filter { word in
            word.count >= 3 && (word.first?.isUppercase ?? false)
                && word.contains(where: \.isLetter)
                && !calendarWords.contains(fold(word))
        }
    }

    private static let calendarWords: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "januari", "februari", "maret", "mei", "juni", "juli", "agustus", "oktober", "desember",
        "senin", "selasa", "rabu", "kamis", "jumat", "sabtu", "minggu",
    ]

    private static func stripCitations(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s*\\[\\d+(\\s*,\\s*\\d+)*\\]", with: "", options: .regularExpression)
    }

    /// Citations into a numbered list: in range, unique, ordered. Anything else is dropped.
    static func validIndices(_ indices: [Int], count: Int) -> [Int] {
        Array(Set(indices.filter { (0..<count).contains($0) })).sorted()
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func tokens(_ s: String) -> [String] {
        fold(s).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}
