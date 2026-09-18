//
//  SpotlightIndex.swift
//  SecondMind
//
//  Plan §5 Core Spotlight baseline: one searchable item per Item, queried with
//  `CSUserQuery` (lexical + semantic, system-ranked). No model bundled by the app.
//  Ranking is opaque, so hits carry rank order only.
//
//  The same index is what iPhone Search reads (plan §5 "system discovery"), so each item also
//  carries what that screen shows: a description, a thumbnail, dates, and a ranking hint.
//

import Foundation
import CoreSpotlight

/// One item as iPhone Search and the in-app Spotlight mode see it.
nonisolated struct SpotlightEntry: Sendable {
    var itemID: UUID
    var title: String
    var text: String           // searched, never shown
    var description: String    // shown under the title in iPhone Search
    var keywords: [String]
    var thumbnail: Data?
    var created: Date
    var modified: Date
    var due: Date?
    var rank: Int              // 0–100, higher is more important among this app's items
}

nonisolated struct SpotlightIndex: SearchBackend {
    let name = "Spotlight"
    static let domain = "items"
    static let maxText = 20_000

    func replace(_ entry: SpotlightEntry) async throws {
        let attrs = CSSearchableItemAttributeSet(contentType: .text)
        attrs.title = entry.title
        attrs.displayName = entry.title
        attrs.contentDescription = entry.description
        attrs.textContent = String(entry.text.prefix(Self.maxText))
        attrs.keywords = entry.keywords.isEmpty ? nil : entry.keywords
        attrs.thumbnailData = entry.thumbnail
        attrs.contentCreationDate = entry.created
        attrs.contentModificationDate = entry.modified
        attrs.dueDate = entry.due
        attrs.rankingHint = NSNumber(value: min(100, max(0, entry.rank)))
        let item = CSSearchableItem(uniqueIdentifier: entry.itemID.uuidString, domainIdentifier: Self.domain, attributeSet: attrs)
        // Spotlight drops items a month after indexing unless told otherwise; a saved item must not
        // quietly disappear from search.
        item.expirationDate = .distantFuture
        try await CSSearchableIndex.default().indexSearchableItems([item])
    }

    func remove(itemID: UUID) async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [itemID.uuidString])
    }

    func clear() async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [Self.domain])
    }

    func search(_ query: String, limit: Int) async throws -> [SearchHit] {
        let context = CSUserQueryContext()
        context.enableRankedResults = true
        context.maxResultCount = limit
        context.maxRankedResultCount = limit
        context.fetchAttributes = ["title"]
        let q = CSUserQuery(userQueryString: query, userQueryContext: context)

        var hits: [SearchHit] = []
        for try await response in q.responses {
            guard case .item(let r) = response, let id = UUID(uuidString: r.item.uniqueIdentifier) else { continue }
            // Snippet is filled in by Indexer from the live record; Spotlight doesn't return matched text.
            hits.append(SearchHit(itemID: id, score: Double(limit - hits.count), snippet: "", reference: nil))
        }
        return hits
    }
}
