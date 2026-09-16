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

    /// True when every content word of `text` occurs in `source` (case/diacritic-folded).
    /// Long words match on a stem-ish prefix so "scholarships" is supported by "scholarship";
    /// a word the source never mentions — a company, a year, a place — fails the whole text.
    static func isSupported(_ text: String, by source: String) -> Bool {
        let src = fold(source)
        let content = tokens(text).filter { $0.count > 2 && !connectives.contains($0) }
        guard !content.isEmpty else { return false }
        return content.allSatisfy { tok in
            let probe = tok.count >= 5 ? String(tok.prefix(max(4, tok.count - 2))) : tok
            return src.contains(probe)
        }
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
