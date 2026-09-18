//
//  BrowseView.swift
//  SecondMind
//
//  Plan §6 "Entities" surface plus stable groupings, laid out like Collections in Photos:
//  named sections, each a row of tiles that preview what's inside. Tap a tile to open it,
//  long-press to peek without leaving, tap a section title to see all of its groups at once.
//

import SwiftUI
import SwiftData

struct BrowseView: View {
    @Query(sort: \Item.updatedAt, order: .reverse) private var items: [Item]
    @Query(sort: \Entity.displayName) private var entities: [Entity]
    @State private var path = NavigationPath()

    var body: some View {
        let index = BrowseIndex(items: items, entities: entities)
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    ForEach(BrowseSection.allCases) { section in
                        if let entries = index.sections[section], !entries.isEmpty {
                            carousel(section, entries)
                        }
                    }
                    listSection("Media types", index.media)
                    listSection("Utilities", index.utilities)
                }
                .padding(.vertical, 12)
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("Nothing to browse yet", systemImage: "square.grid.2x2",
                                           description: Text("Groups appear as captures are processed."))
                }
            }
            .navigationTitle("Browse")
            .navigationDestination(for: BrowseSection.self) { CollectionGridView(section: $0, path: $path) }
            .navigationDestination(for: BrowseCollection.self) { ItemListView(collection: $0) }
            .navigationDestination(for: Item.self) { ItemDetailView(item: $0) }
        }
    }

    // MARK: Sections

    private func carousel(_ section: BrowseSection, _ entries: [CollectionEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(section)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(entries) { entry in
                        BrowseTileLink(entry: entry, section: section, path: $path)
                            .modifier(TileWidth(section: section))
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
        }
    }

    /// Pinned is short by design; every other section opens to show all of its groups.
    @ViewBuilder private func header(_ section: BrowseSection) -> some View {
        let title = Text(section.title).font(.title3.weight(.bold))
        Group {
            if section == .pinned {
                title
            } else {
                NavigationLink(value: section) {
                    HStack(spacing: 4) {
                        title
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows all \(section.title.lowercased())")
            }
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder private func listSection(_ title: String, _ entries: [CollectionEntry]) -> some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.weight(.bold)).padding(.horizontal, 20)
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { position, entry in
                        NavigationLink(value: entry.collection) {
                            HStack(spacing: 12) {
                                Image(systemName: entry.collection.systemImage)
                                    .foregroundStyle(entry.collection.tint)
                                    .frame(width: 28)
                                Text(entry.collection.title).foregroundStyle(.primary)
                                Spacer()
                                Text("\(entry.items.count)").foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if position < entries.count - 1 {
                            Divider().padding(.leading, 56)
                        }
                    }
                }
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 20)
            }
        }
    }
}

/// Two big tiles for Pinned, two-and-a-half elsewhere so the row visibly scrolls; avatars keep their own size.
private struct TileWidth: ViewModifier {
    let section: BrowseSection

    func body(content: Content) -> some View {
        switch section {
        case .pinned: content.containerRelativeFrame(.horizontal, count: 2, spacing: 12)
        case .named, .topics: content
        default: content.containerRelativeFrame(.horizontal, count: 5, span: 2, spacing: 12)
        }
    }
}

/// A tile that opens its group on tap and peeks on long press.
struct BrowseTileLink: View {
    let entry: CollectionEntry
    let section: BrowseSection
    @Binding var path: NavigationPath

    var body: some View {
        NavigationLink(value: entry.collection) {
            switch section {
            case .named, .topics: EntityAvatar(entry: entry)
            default: CollectionTile(entry: entry)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open", systemImage: "arrow.up.forward.app") { path.append(entry.collection) }
        } preview: {
            CollectionPeek(entry: entry)
        }
    }
}

/// "See all": every group in a section, as a grid.
struct CollectionGridView: View {
    @Query(sort: \Item.updatedAt, order: .reverse) private var items: [Item]
    @Query(sort: \Entity.displayName) private var entities: [Entity]
    let section: BrowseSection
    @Binding var path: NavigationPath

    var body: some View {
        let entries = BrowseIndex(items: items, entities: entities).sections[section] ?? []
        let minimum: CGFloat = (section == .named || section == .topics) ? 96 : 150
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12, alignment: .top)], spacing: 20) {
                ForEach(entries) { BrowseTileLink(entry: $0, section: section, path: $path) }
            }
            .padding(20)
        }
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("Nothing here now", systemImage: "square.grid.2x2")
            }
        }
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// What's inside a group. Resolved live, so an item edited into another group leaves this one.
struct ItemListView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Item.updatedAt, order: .reverse) private var all: [Item]
    let collection: BrowseCollection

    var body: some View {
        let items = collection.items(in: all)
        List(items) { item in
            NavigationLink(value: item) {
                HStack(spacing: 12) {
                    ItemThumb(item: item, size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        ItemRow(item: item)
                        if let d = item.deadline {
                            Text("Deadline \(d, format: .dateTime.day().month().year()) · \(item.deadlineResolution.rawValue)")
                                .font(.caption2)
                                .foregroundStyle(!item.isOpen ? Color.secondary : item.deadlineResolution == .confirmed ? Color.green : Color.orange)
                        }
                    }
                }
            }
            .swipeActions(edge: .leading) {
                StarButton(item: item)
                Button("Re-enrich", systemImage: "sparkles") { Task { await Processor.shared.reEnrich(item, in: ctx) } }
                    .tint(.purple)
            }
            .swipeActions(edge: .trailing) {
                if item.isOpen { ProgressSwipeButton(item: item) }
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("Nothing here now", systemImage: collection.systemImage,
                                       description: Text("Items leave a group when they're edited, finished, or deleted."))
            }
        }
        .navigationTitle(collection.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension ItemType: CaseIterable {
    static var allCases: [ItemType] { [.opportunity, .task, .idea, .reference, .contact, .other, .unknown] }

    var label: String {
        switch self {
        case .opportunity: "Opportunities"
        case .idea: "Ideas"
        case .reference: "References"
        case .task: "Tasks"
        case .contact: "Contacts"
        case .other: "Other"
        case .unknown: "Not yet categorized"
        }
    }

    var symbol: String {
        switch self {
        case .opportunity: "star"
        case .idea: "lightbulb"
        case .reference: "book"
        case .task: "checkmark.circle"
        case .contact: "person.crop.circle"
        case .other: "tray"
        case .unknown: "questionmark.folder"
        }
    }
}

extension ItemType {
    var singular: String {
        switch self {
        case .opportunity: "Opportunity"
        case .idea: "Idea"
        case .reference: "Reference"
        case .task: "Task"
        case .contact: "Contact"
        case .other: "Other"
        case .unknown: "Uncategorized"
        }
    }

    var tint: Color {
        switch self {
        case .opportunity: .orange
        case .task: .blue
        case .idea: .yellow
        case .reference: .indigo
        case .contact: .teal
        case .other, .unknown: .gray
        }
    }
}

extension OpportunityKind {
    var label: String { rawValue.capitalized }
    var plural: String { self == .other ? "Other opportunities" : label + "s" }

    var symbol: String {
        switch self {
        case .job: "briefcase"
        case .internship: "person.badge.clock"
        case .scholarship: "graduationcap"
        case .grant: "banknote"
        case .competition: "trophy"
        case .event: "calendar"
        case .other: "star"
        }
    }
}

extension EntityKind: CaseIterable {
    static var allCases: [EntityKind] { [.company, .org, .person, .topic] }

    var label: String {
        switch self {
        case .company: "Companies"
        case .org: "Organizations"
        case .person: "People"
        case .topic: "Topics"
        }
    }

    var symbol: String {
        switch self {
        case .company: "building.2"
        case .org: "building.columns"
        case .person: "person"
        case .topic: "tag"
        }
    }
}
