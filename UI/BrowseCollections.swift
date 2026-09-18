//
//  BrowseCollections.swift
//  SecondMind
//
//  What Browse groups by, and how a group looks. Every grouping is a recorded field the person
//  can correct — never a shifting cluster (plan §6). Groups are resolved live against the store,
//  so a list opened from a tile can't show stale membership after an item is edited.
//

import SwiftUI
import SwiftData

enum BrowseCollection: Hashable {
    case starred, upcoming, needsReview, processing
    case type(ItemType)
    case kind(OpportunityKind?)                      // nil: opportunities not yet sorted by kind
    case entity(UUID, name: String, kind: EntityKind)
    case capture(CaptureKind)

    var title: String {
        switch self {
        case .starred: "Starred"
        case .upcoming: "Upcoming dates"
        case .needsReview: "Needs review"
        case .processing: "Processing or failed"
        case .type(let type): type == .opportunity ? "All opportunities" : type.label
        case .kind(let kind): kind?.plural ?? "Not sorted yet"
        case .entity(_, let name, _): name
        case .capture(let kind): kind.plural
        }
    }

    var systemImage: String {
        switch self {
        case .starred: "star.fill"
        case .upcoming: "calendar"
        case .needsReview: "questionmark.circle"
        case .processing: "clock.arrow.circlepath"
        case .type(let type): type.symbol
        case .kind(let kind): kind?.symbol ?? "tray"
        case .entity(_, _, let kind): kind.symbol
        case .capture(let kind): kind.symbol
        }
    }

    var tint: Color {
        switch self {
        case .starred: .yellow
        case .upcoming: .orange
        case .needsReview: .purple
        case .processing: .gray
        case .type(let type): type.tint
        case .kind(let kind): kind?.tint ?? .gray
        case .entity(_, _, let kind): kind.tint
        case .capture(let kind): kind.tint
        }
    }

    /// `all` is expected newest-first; only Starred and Upcoming impose their own order.
    func items(in all: [Item]) -> [Item] {
        switch self {
        case .starred:
            return all.filter(\.isStarred).sorted { ($0.starredAt ?? .distantPast) > ($1.starredAt ?? .distantPast) }
        case .upcoming:
            let today = Calendar.current.startOfDay(for: .now)
            return all.filter { $0.isOpen && ($0.deadline ?? .distantPast) >= today }
                .sorted { ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
        case .needsReview:
            return all.filter { $0.deadlineResolution == .needsReview || $0.captures.contains { $0.processingStatus == .needsReview } }
        case .processing:
            return all.filter { $0.captures.contains { [.pending, .processing, .failed].contains($0.processingStatus) } }
        case .type(let type):
            return all.filter { $0.type == type }
        case .kind(let kind):
            return all.filter { $0.type == .opportunity && $0.opportunityKind == kind }
        case .entity(let id, _, _):
            return all.filter { $0.entities.contains { $0.id == id } }
        case .capture(let kind):
            return all.filter { $0.captures.contains { $0.kind == kind } }
        }
    }
}

struct CollectionEntry: Identifiable {
    let collection: BrowseCollection
    let items: [Item]
    var id: BrowseCollection { collection }
}

enum BrowseSection: String, Hashable, CaseIterable, Identifiable {
    case pinned, opportunities, types, named, topics
    var id: Self { self }

    var title: String {
        switch self {
        case .pinned: "Pinned"
        case .opportunities: "Opportunities"
        case .types: "Everything else"
        case .named: "Organizations & people"
        case .topics: "Topics"
        }
    }
}

/// Every group Browse can show, computed once per render. Empty groups are left out.
struct BrowseIndex {
    private(set) var sections: [BrowseSection: [CollectionEntry]] = [:]
    private(set) var media: [CollectionEntry] = []
    private(set) var utilities: [CollectionEntry] = []

    init(items: [Item], entities: [Entity]) {
        func entries(_ collections: [BrowseCollection]) -> [CollectionEntry] {
            collections.map { CollectionEntry(collection: $0, items: $0.items(in: items)) }.filter { !$0.items.isEmpty }
        }
        let linked = entities
            .filter { !$0.items.isEmpty }
            .sorted { ($1.items.count, $0.displayName) < ($0.items.count, $1.displayName) }   // most-mentioned first
        func named(_ list: [Entity]) -> [BrowseCollection] {
            list.map { .entity($0.id, name: $0.displayName, kind: $0.kind) }
        }

        sections[.pinned] = entries([.starred, .upcoming])
        sections[.opportunities] = entries([.type(.opportunity)] + OpportunityKind.allCases.map { .kind($0) } + [.kind(nil)])
        sections[.types] = entries(ItemType.allCases.filter { $0 != .opportunity }.map { .type($0) })
        sections[.named] = entries(named(linked.filter { $0.kind != .topic }))
        sections[.topics] = entries(named(linked.filter { $0.kind == .topic }))
        media = entries([CaptureKind.screenshot, .link, .typedText, .file].map { .capture($0) })
        utilities = entries([.needsReview, .processing])
    }
}

// MARK: - Tiles

/// A square that previews what's inside: a mosaic of four screenshots, a single one, or — for
/// groups of links and notes — the symbol and the first few titles.
struct CollectionArtwork: View {
    let entry: CollectionEntry

    var body: some View {
        let tint = entry.collection.tint
        let assets = Array(entry.items.lazy.compactMap(\.previewAsset).prefix(4))
        ZStack {
            LinearGradient(colors: [tint.opacity(0.30), tint.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if assets.count == 4 {
                VStack(spacing: 2) {
                    HStack(spacing: 2) { ThumbnailView(filename: assets[0]); ThumbnailView(filename: assets[1]) }
                    HStack(spacing: 2) { ThumbnailView(filename: assets[2]); ThumbnailView(filename: assets[3]) }
                }
            } else if let first = assets.first {
                ThumbnailView(filename: first, maxPixel: 540)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Image(systemName: entry.collection.systemImage).font(.title2).foregroundStyle(tint)
                    Spacer(minLength: 0)
                    ForEach(entry.items.prefix(3)) { item in
                        Text(item.title)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.primary.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(12)
            }
        }
        .overlay(alignment: .topLeading) {
            if !assets.isEmpty {   // over a photo, a small badge keeps the group recognisable
                Image(systemName: entry.collection.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(6)
                    .background(.black.opacity(0.35), in: Circle())
                    .padding(8)
            }
        }
    }
}

struct CollectionTile: View {
    let entry: CollectionEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CollectionArtwork(entry: entry)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 16))
                .contentShape(.rect(cornerRadius: 16))
            Text(entry.collection.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(countText(entry.items.count))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.collection.title), \(countText(entry.items.count))")
    }
}

/// Like People in Photos: a monogram, since organizations and people have no photo of their own.
struct EntityAvatar: View {
    let entry: CollectionEntry

    private var name: String { entry.collection.title }
    private var kind: EntityKind {
        if case .entity(_, _, let kind) = entry.collection { return kind }
        return .topic
    }

    private var initials: String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.count >= 2 { return words.prefix(2).compactMap(\.first).map(String.init).joined().uppercased() }
        return String(name.prefix(2)).uppercased()
    }

    var body: some View {
        VStack(spacing: 6) {
            Circle()
                .fill(kind.tint.gradient)
                .overlay(Text(initials).font(.title2.weight(.semibold)).foregroundStyle(.white))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: kind.symbol)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(kind.tint)
                        .padding(5)
                        .background(.background, in: Circle())
                }
                .frame(width: 76, height: 76)
            Text(name).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
            Text(countText(entry.items.count)).font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 92)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(kind.singular), \(countText(entry.items.count))")
    }
}

/// The optional look inside, on long press — without leaving the page.
struct CollectionPeek: View {
    let entry: CollectionEntry
    static let shown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: entry.collection.systemImage).foregroundStyle(entry.collection.tint)
                Text(entry.collection.title).font(.headline)
                Spacer()
                Text("\(entry.items.count)").foregroundStyle(.secondary)
            }
            ForEach(entry.items.prefix(Self.shown)) { item in
                HStack(spacing: 10) {
                    ItemThumb(item: item, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.subheadline).lineLimit(1)
                        Text(item.peekLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            if entry.items.count > Self.shown {
                Text("and \(entry.items.count - Self.shown) more").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

func countText(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }

extension Item {
    var peekLine: String {
        var parts = [opportunityKind?.label ?? type.singular]
        if let deadline { parts.append(deadline.formatted(.dateTime.day().month(.abbreviated))) }
        if isStarred { parts.append("Starred") }
        return parts.joined(separator: " · ")
    }
}

extension OpportunityKind {
    var tint: Color {
        switch self {
        case .job: .blue
        case .internship: .teal
        case .scholarship: .indigo
        case .grant: .green
        case .competition: .pink
        case .event: .red
        case .other: .orange
        }
    }
}

extension EntityKind {
    var singular: String {
        switch self {
        case .company: "Company"
        case .org: "Organization"
        case .person: "Person"
        case .topic: "Topic"
        }
    }

    var tint: Color {
        switch self {
        case .company: .blue
        case .org: .indigo
        case .person: .teal
        case .topic: .orange
        }
    }
}

extension CaptureKind {
    var plural: String { label + "s" }

    var tint: Color {
        switch self {
        case .screenshot: .cyan
        case .link: .blue
        case .typedText: .yellow
        case .file: .gray
        }
    }
}
