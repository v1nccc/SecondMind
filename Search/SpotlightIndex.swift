//
//  SpotlightIndex.swift
//  SecondMind
//
//  Plan §5 Core Spotlight baseline: one searchable item per Item, queried with
//  `CSUserQuery` (lexical + semantic, system-ranked). No model bundled by the app.
//  Ranking is opaque, so hits carry rank order only.
//

import Foundation
import CoreSpotlight

nonisolated struct SpotlightIndex: SearchBackend {
    let name = "Spotlight"
    static let domain = "items"
    static let maxText = 20_000

    func replace(itemID: UUID, title: String, text: String, keywords: [String] = []) async throws {
        let attrs = CSSearchableItemAttributeSet(contentType: .text)
        attrs.title = title
        attrs.textContent = String(text.prefix(Self.maxText))
        attrs.keywords = keywords.isEmpty ? nil : keywords
        let item = CSSearchableItem(uniqueIdentifier: itemID.uuidString, domainIdentifier: Self.domain, attributeSet: attrs)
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
