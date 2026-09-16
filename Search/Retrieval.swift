//
//  Retrieval.swift
//  SecondMind
//
//  Plan §2: one retrieval interface returning item IDs, evidence, snippets, and
//  rank, so backends can be swapped and compared with the same evaluation code.
//

import Foundation

nonisolated struct SearchHit: Hashable, Sendable, Identifiable {
    var itemID: UUID
    var score: Double               // backend-specific; only the order is comparable across backends
    var snippet: String
    var reference: SourceReference? // best matching chunk, when the backend knows one

    var id: UUID { itemID }
}

nonisolated protocol SearchBackend: Sendable {
    var name: String { get }
    func search(_ query: String, limit: Int) async throws -> [SearchHit]
}

nonisolated enum Fusion {
    /// Reciprocal rank fusion (k = 60). Keeps the snippet/reference from each item's best-ranked list.
    /// `weights` scales each list's contribution — expansions add candidates at a discount so an
    /// exact match on the typed query always outranks a match on a related term.
    static func rrf(_ lists: [[SearchHit]], weights: [Double]? = nil, k: Double = 60, limit: Int) -> [SearchHit] {
        var merged: [UUID: SearchHit] = [:]
        var bestRank: [UUID: Int] = [:]
        var firstSeen: [UUID: Int] = [:]
        for (li, list) in lists.enumerated() {
            let weight = weights?[li] ?? 1
            for (rank, hit) in list.enumerated() {
                let add = weight / (k + Double(rank + 1))
                if var m = merged[hit.itemID] {
                    m.score += add
                    if rank < bestRank[hit.itemID, default: .max] {
                        m.snippet = hit.snippet
                        m.reference = hit.reference
                        bestRank[hit.itemID] = rank
                    }
                    merged[hit.itemID] = m
                } else {
                    firstSeen[hit.itemID] = firstSeen.count
                    var h = hit
                    h.score = add
                    merged[hit.itemID] = h
                    bestRank[hit.itemID] = rank
                }
            }
        }
        // Equal ranks are common when only one backend matches. Keep the first
        // list's ordering (the original lexical query in Hybrid), not dictionary order.
        return Array(merged.values.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return firstSeen[$0.itemID, default: .max] < firstSeen[$1.itemID, default: .max]
        }.prefix(limit))
    }
}

nonisolated enum SearchRelevance {
    // NLContextualEmbedding v1 is a pooled token encoder, not a calibrated
    // relevance classifier. Centering alone makes unrelated outliers look good.
    // Require an absolute cosine as well; covering most query content words in
    // the source/title supports weaker matches. One generic shared word does not.
    // Calibrated on Checks/Search;
    // re-evaluate these values when the encoder or development corpus changes.
    static let minRawSimilarity = 0.79
    static let minAnchoredRawSimilarity = 0.65
    static let minCenteredSimilarity = 0.25
    static let minAnchoredCenteredSimilarity = 0.15

    static func accepts(query: String, text: String, rawSimilarity: Double, centeredSimilarity: Double?) -> Bool {
        let terms = contentWords(in: query)
        guard !terms.isEmpty, rawSimilarity.isFinite else { return false }
        let matchingTerms = terms.intersection(words(in: text))
        let anchored = matchingTerms.count * 3 >= terms.count * 2
        let rawFloor = anchored ? minAnchoredRawSimilarity : minRawSimilarity
        guard rawSimilarity >= rawFloor else { return false }
        if let centeredSimilarity {
            let centeredFloor = anchored ? minAnchoredCenteredSimilarity : minCenteredSimilarity
            guard centeredSimilarity.isFinite, centeredSimilarity >= centeredFloor else { return false }
        }
        return true
    }

    static func contentWords(in text: String) -> Set<String> {
        words(in: text).subtracting(connectives)
    }

    private static func words(in text: String) -> Set<String> {
        let normalized = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return Set(normalized.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }

    // These words may still match in FTS5; they cannot justify a weak semantic hit.
    // Preserve content words, names, and short identifiers instead of rejecting
    // a query for being unfamiliar to an English dictionary.
    private static let connectives: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "been", "but", "by", "can", "do", "for", "from",
        "had", "has", "have", "how", "i", "in", "is", "it", "its", "me", "my", "of", "on", "or",
        "our", "that", "the", "their", "them", "there", "these", "they", "this", "those", "to",
        "was", "we", "were", "what", "when", "where", "which", "who", "with", "you", "your",
        "ada", "adalah", "aku", "apa", "atau", "bagaimana", "bagi", "dalam", "dan", "dari",
        "dengan", "di", "ini", "itu", "kamu", "ke", "kita", "mereka", "oleh", "pada", "saya",
        "sebagai", "tentang", "untuk", "yang",
    ]
}

nonisolated enum Snippet {
    /// A window of `width` characters around the first query term found; the start otherwise.
    static func around(_ query: String, in text: String, width: Int = 120) -> String {
        let terms = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let lower = text.lowercased()
        var start = text.startIndex
        for t in terms {
            if let r = lower.range(of: t) {
                start = text.index(r.lowerBound, offsetBy: -min(40, text.distance(from: text.startIndex, to: r.lowerBound)))
                break
            }
        }
        let end = text.index(start, offsetBy: width, limitedBy: text.endIndex) ?? text.endIndex
        let window = text[start..<end].replacingOccurrences(of: "\n", with: " ")
        return (start > text.startIndex ? "…" : "") + window + (end < text.endIndex ? "…" : "")
    }
}
