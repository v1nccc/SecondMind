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
        var themes: [Theme]
        var openQuestions: [String]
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
        let questions = s.openQuestions.filter { isSupported($0, by: userText) }
        return Synthesis(themes: themes, openQuestions: questions)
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
