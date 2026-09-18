//
//  Indexer.swift
//  SecondMind
//
//  Plan §3 "Index ownership": SwiftData owns the records; FTS5 and Spotlight are
//  rebuildable indexes keyed by item ID. All index writes go through here, and
//  every returned ID is filtered against current records before display.
//

import Foundation
import SwiftData
import Accelerate
import UIKit

enum Indexer {
    static let fts = FTSIndex.open(at: AppGroup.container.appending(path: "search.sqlite"))
    static let spotlight = SpotlightIndex()
    // Corpus centering provides ranking contrast, not evidence of relevance.
    // SearchRelevance applies the absolute/evidence gate in both corpus sizes.
    static let minCorpusForCentering = 8

    enum Backend: String, CaseIterable, Identifiable {
        case fused = "Hybrid", fts = "FTS5", semantic = "Semantic", spotlight = "Spotlight"
        var id: String { rawValue }

        /// Chosen once in Settings and kept (App Group defaults, alongside the other settings).
        static let settingKey = "search.backend"

        var explanation: String {
            switch self {
            case .fused: "Exact words and meaning together. The best all-round choice."
            case .fts: "Exact words only — names, acronyms, IDs. Fast and predictable, but misses paraphrases."
            case .semantic: "Meaning only. Finds things described differently, but can miss exact names. Shows a similarity score per result."
            case .spotlight: "Apple's system search over your items, for comparison."
            }
        }
    }

    struct Result {
        var hits: [SearchHit] = []
        var items: [UUID: Item] = [:]
        var milliseconds = 0.0            // retrieval only (plan: <200 ms warm target)
        var correctedQuery: String?       // spelling fix that was also searched
        var expandedQueries: [String] = []
        var expansionMilliseconds = 0.0   // reported separately from retrieval
        var semanticNote: String?         // why semantic results are missing, if they are
    }

    static func reindex(_ item: Item) async {
        // Source chunks carry evidence ranges; the fields row has none — it's what the item is *about*.
        let docs = item.captures.flatMap(\.chunks).map { FTSIndex.Doc(text: $0.text, reference: $0.sourceReferences.first) }
            + [FTSIndex.Doc(text: fieldsText(item), reference: nil)]
        try? await fts.replace(itemID: item.id, title: item.title, docs: docs)
        guard showsInSystemSearch else { return }
        try? await spotlight.replace(await spotlightEntry(item))
    }

    // MARK: iPhone Search

    static let systemSearchKey = "spotlight.enabled"
    static let indexVersion = 2   // 2: items no longer expire after a month; descriptions, thumbnails, ranking

    /// On by default. Off removes items from iPhone Search — and from the in-app Spotlight mode,
    /// because both read the same system index; there is no way to index for one and not the other.
    static var showsInSystemSearch: Bool {
        ReminderSettings.defaults.object(forKey: systemSearchKey) as? Bool ?? true
    }

    /// Items indexed before a change to what's stored keep their old form until re-indexed — including
    /// the one-month expiry. A version bump re-indexes everything once.
    static func upgradeIfNeeded(in ctx: ModelContext) async {
        let key = "search.indexVersion"
        guard ReminderSettings.defaults.integer(forKey: key) < indexVersion else { return }
        await rebuildAll(in: ctx)
        ReminderSettings.defaults.set(indexVersion, forKey: key)
    }

    private static func spotlightEntry(_ item: Item) async -> SpotlightEntry {
        var facts = [item.opportunityKind?.label ?? item.type.singular]
        if let deadline = item.deadline, item.deadlineIsUsable, item.isOpen, deadline >= Calendar.current.startOfDay(for: .now) {
            let verb = item.reminderCategory == .event ? "starts" : item.reminderCategory == .task ? "due" : "closes"
            facts.append("\(verb) \(deadline.formatted(.dateTime.day().month(.abbreviated)))")
        }
        if item.isStarred { facts.append("Starred") }
        let excerpt = (item.summary ?? item.searchText)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        let description = facts.joined(separator: " · ") + (excerpt.isEmpty ? "" : " — " + String(excerpt.prefix(160)))

        var thumbnail: Data?
        if let asset = item.previewAsset {
            thumbnail = await Thumbnail.load(asset, maxPixel: 180)?.jpegData(compressionQuality: 0.7)
        }

        // Starred first, open items above finished ones; a date coming up nudges it higher.
        var rank = 50
        if item.isStarred { rank += 30 }
        if item.wantsReminders { rank += 10 }
        if !item.isOpen { rank -= 30 }

        return SpotlightEntry(itemID: item.id, title: item.title,
                              text: item.searchText + "\n\n" + fieldsText(item),
                              description: description,
                              keywords: item.entities.map(\.displayName) + [item.type.singular] + [item.opportunityKind?.label].compactMap { $0 },
                              thumbnail: thumbnail,
                              created: item.createdAt, modified: item.updatedAt,
                              due: item.deadlineIsUsable ? item.deadline : nil,
                              rank: rank)
    }

    /// Extracted and user-set fields worth finding by (plan §5 "index source text as well as useful
    /// extracted fields"): entities and their aliases, summary, action, type and kind, deadline phrase.
    static func fieldsText(_ item: Item) -> String {
        var parts = item.entities.map(\.displayName) + item.entities.flatMap { $0.aliases ?? [] }
        if let s = item.summary { parts.append(s) }
        if let a = item.actionRequired { parts.append(a) }
        parts.append(item.type.singular)
        if let k = item.opportunityKind { parts.append(k.label) }
        if let e = item.deadlineExpression { parts.append(e) }
        return parts.joined(separator: "\n")
    }

    static func remove(_ itemID: UUID) {
        Task {
            try? await fts.remove(itemID: itemID)
            try? await spotlight.remove(itemID: itemID)
        }
    }

    static func rebuildAll(in ctx: ModelContext) async {
        try? await fts.clear()
        try? await spotlight.clear()
        for item in (try? ctx.fetch(FetchDescriptor<Item>())) ?? [] {
            await reindex(item)
        }
    }

    static func search(_ query: String, backend: Backend, expand: Bool = false, limit: Int = 20, in ctx: ModelContext) async -> Result {
        let clock = ContinuousClock()
        var result = Result()

        // Step 4: expansion — spelling fix (deterministic) + related terms (AFM). The typed query
        // leads at full weight; expansions add candidates at a discount and can never outrank it.
        var queries: [(text: String, weight: Double)] = [(query, 1.0)]
        var expansion = Duration.zero
        if expand {
            let t0 = clock.now
            let e = await Expander.expand(query)
            if let c = e.corrected { queries.append((c, 0.9)); result.correctedQuery = c }
            queries += e.related.map { ($0, 0.75) }
            result.expandedQueries = e.related
            expansion = clock.now - t0
        }

        let start = clock.now
        let useFTS = backend == .fts || backend == .fused
        let useSpotlight = backend == .spotlight || backend == .fused
        let useSemantic = backend == .semantic || backend == .fused

        // FTS5 and Spotlight are independent of the main-actor store — fan every query out at once.
        let fts = self.fts, spotlight = self.spotlight
        var lexical: [Int: [SearchHit]] = [:]
        await withTaskGroup(of: (Int, [SearchHit]).self) { group in
            for (qi, q) in queries.enumerated() {
                let text = q.text
                if useFTS { group.addTask { (qi * 2, (try? await fts.search(text, limit: limit)) ?? []) } }
                if useSpotlight { group.addTask { (qi * 2 + 1, (try? await spotlight.search(text, limit: limit)) ?? []) } }
            }
            for await (i, list) in group { lexical[i] = list }
        }

        var lists: [[SearchHit]] = []
        var weights: [Double] = []
        for (qi, q) in queries.enumerated() {
            if useFTS { lists.append(lexical[qi * 2] ?? []); weights.append(q.weight) }
            if useSpotlight { lists.append(lexical[qi * 2 + 1] ?? []); weights.append(q.weight) }
            if useSemantic { lists.append(await semanticHits(q.text, limit: limit, in: ctx)); weights.append(q.weight) }
        }
        if useSemantic { result.semanticNote = await Embedder.shared.note }
        var hits = lists.count == 1 ? lists[0] : Fusion.rrf(lists, weights: weights, limit: limit)

        // Stale IDs (deleted items, half-finished rebuilds) never reach the UI.
        let ids = hits.map(\.itemID)
        let found = (try? ctx.fetch(FetchDescriptor<Item>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
        let items = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
        hits = hits.filter { items[$0.itemID] != nil }
        for i in hits.indices where hits[i].snippet.isEmpty {
            hits[i].snippet = Snippet.around(query, in: items[hits[i].itemID]!.searchText)
        }

        result.hits = hits
        result.items = items
        result.milliseconds = ms(clock.now - start)
        result.expansionMilliseconds = ms(expansion)
        return result
    }

    /// Bounded evidence for synthesis: the matched chunk per hit (else the item's opening text),
    /// each tagged with whether it is the user's own words.
    static func passages(from result: Result, limit: Int = Synthesizer.maxPassages) -> [Passage] {
        let found = result.hits.prefix(limit).compactMap { hit -> Passage? in
            guard let item = result.items[hit.itemID] else { return nil }
            let capture = hit.reference.flatMap { r in item.captures.first { $0.id == r.captureID } } ?? item.captures.first
            let chunk = hit.reference.flatMap { r in capture?.chunks.first { $0.sourceReferences.first?.utf16Offset == r.utf16Offset } }
            let text = chunk?.text ?? item.searchText
            return Passage(index: 0, itemID: item.id, title: item.title,
                           text: String(text.prefix(Synthesizer.maxPassageChars)),
                           userAuthored: capture?.contentOrigin == .userAuthored,
                           reference: hit.reference,
                           meta: passageMeta(item))
        }
        // Indices assigned after filtering, so citations always run 0..<count.
        return found.enumerated().map { i, p in var p = p; p.index = i; return p }
    }

    /// The recorded fields a passage stands for, so themes can say "an internship closing in October"
    /// from data rather than from guessing at the text.
    private static func passageMeta(_ item: Item) -> String {
        var parts = [item.type.singular]
        if let kind = item.opportunityKind { parts.append(kind.label) }
        if let deadline = item.deadline {
            let verb = item.reminderCategory == .event ? "starts" : item.reminderCategory == .task ? "due" : "closes"
            parts.append("\(verb) \(ResultFacts.dateText(deadline))\(item.deadlineIsUsable ? "" : " (unconfirmed)")")
        }
        if item.isOpportunity, item.hasApplied { parts.append("applied") }
        if item.isStarred { parts.append("starred") }
        return parts.joined(separator: " · ")
    }

    /// Brute-force cosine over every embedded chunk (plan §5: start here, benchmark before anything cleverer).
    /// Vectors are centered on the corpus mean at query time — stored vectors stay encoder-pure, and the
    /// centroid tracks the corpus as it grows. Chunks collapse into items by max similarity.
    private static func semanticHits(_ query: String, limit: Int, in ctx: ModelContext) async -> [SearchHit] {
        guard !SearchRelevance.contentWords(in: query).isEmpty else { return [] }
        guard let rawQuery = await Embedder.shared.vector(for: query) else { return [] }
        return semanticHits(vector: rawQuery, queryText: query, excluding: nil, limit: limit, in: ctx)
    }

    // MARK: - Enrichment context (plan §3 aliases, §4 connections)

    /// Metadata only. No other item's text or summary is ever handed to the model (§8).
    struct EnrichmentContext {
        var knownEntities: [Entity] = []
        var similar: [Item] = []
        var examples: [Item] = []   // corrected items that resemble this one — the user's own judgments as few-shot
    }

    /// Items whose chunks sit closest to this item's first embedded chunk, plus the entities already on
    /// record — those mentioned in the source always, then the most-used. Empty without embeddings.
    static func related(to item: Item, limit: Int = 3, in ctx: ModelContext) -> EnrichmentContext {
        var context = EnrichmentContext()

        let linked = ((try? ctx.fetch(FetchDescriptor<Entity>())) ?? []).filter { !$0.items.isEmpty }
        let source = item.searchText.lowercased()
        let mentioned = linked.filter { e in source.contains(e.normalizedName) || (e.aliases ?? []).contains { source.contains($0) } }
        let frequent = linked.sorted { $0.items.count > $1.items.count }.prefix(40)
        var seen = Set<UUID>()
        context.knownEntities = (mentioned + frequent).filter { seen.insert($0.id).inserted }

        let chunks = item.captures.sorted { $0.capturedAt < $1.capturedAt }.flatMap { $0.chunks.sorted { $0.ordinal < $1.ordinal } }
        if let chunk = chunks.first(where: { $0.embedding != nil }), let data = chunk.embedding, let v = [Float](embedding: data) {
            // One ranked pass: the top few as naming/type hints, and the nearest *corrected* ones as examples.
            let ids = semanticHits(vector: v, queryText: chunk.text, excluding: item.id, limit: 12, in: ctx).map(\.itemID)
            let found = (try? ctx.fetch(FetchDescriptor<Item>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
            let byID = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
            let ranked = ids.compactMap { byID[$0] }
            context.similar = Array(ranked.prefix(limit))
            context.examples = Array(ranked.filter { $0.isCorrected }.prefix(2))
        }
        return context
    }

    /// Shared core: centering + relevance gate + collapse to items. `queryText` feeds the evidence gate;
    /// for item-to-item lookups it is the item's own chunk text.
    private static func semanticHits(vector rawQuery: [Float], queryText query: String, excluding excluded: UUID?,
                                     limit: Int, in ctx: ModelContext) -> [SearchHit] {
        let chunks = (try? ctx.fetch(FetchDescriptor<Chunk>(predicate: #Predicate { $0.embedding != nil }))) ?? []

        var entries: [(chunk: Chunk, itemID: UUID, title: String, v: [Float])] = []
        for chunk in chunks {
            guard let data = chunk.embedding, let v = [Float](embedding: data), v.count == rawQuery.count,
                  let item = chunk.capture?.item, item.id != excluded else { continue }
            entries.append((chunk, item.id, item.title, v))
        }
        guard !entries.isEmpty else { return [] }

        let center = entries.count >= minCorpusForCentering
        let centroid = center ? vDSP.divide(entries.map(\.v).reduce([Float](repeating: 0, count: rawQuery.count), vDSP.add), Float(entries.count)) : []
        func prep(_ v: [Float]) -> [Float] { center ? unit(vDSP.subtract(v, centroid)) : v }
        let q = prep(rawQuery)

        var best: [UUID: SearchHit] = [:]
        for e in entries {
            let rawScore = Double(vDSP.dot(rawQuery, e.v))
            let centeredScore = center ? Double(vDSP.dot(q, prep(e.v))) : nil
            guard SearchRelevance.accepts(query: query, text: e.title + "\n" + e.chunk.text,
                                          rawSimilarity: rawScore, centeredSimilarity: centeredScore) else { continue }
            let score = centeredScore ?? rawScore
            guard score > (best[e.itemID]?.score ?? -1) else { continue }
            best[e.itemID] = SearchHit(itemID: e.itemID, score: score,
                                       snippet: Snippet.around(query, in: e.chunk.text),
                                       reference: e.chunk.sourceReferences.first)
        }
        return Array(best.values.sorted { $0.score > $1.score }.prefix(limit))
    }

    private static func unit(_ v: [Float]) -> [Float] {
        let n = sqrt(vDSP.dot(v, v))
        return n > 0 ? vDSP.divide(v, n) : v
    }

    private static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}
