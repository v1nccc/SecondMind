//
//  BrowseView.swift
//  SecondMind
//
//  Plan §6 "Entities" surface plus stable groupings: by type, by named entity,
//  by capture kind, by deadline, and what needs attention. Nothing here is a
//  shifting cluster — every group is a recorded field a person can correct.
//

import SwiftUI
import SwiftData

struct BrowseView: View {
    @Query(sort: \Item.updatedAt, order: .reverse) private var items: [Item]
    @Query(sort: \Entity.displayName) private var entities: [Entity]

    struct Bucket: Hashable {
        var title: String
        var items: [Item]
    }

    var body: some View {
        NavigationStack {
            List {
                starred
                attention
                types
                entityGroups
                kinds
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("Nothing to browse yet", systemImage: "square.grid.2x2",
                                           description: Text("Groups appear as captures are processed."))
                }
            }
            .navigationTitle("Browse")
            .navigationDestination(for: Bucket.self) { ItemListView(bucket: $0) }
            .navigationDestination(for: Item.self) { ItemDetailView(item: $0) }
        }
    }

    // MARK: Sections

    /// Most recently starred first — the user's own ordering, not the app's.
    @ViewBuilder private var starred: some View {
        let picked = items.filter(\.isStarred).sorted { ($0.starredAt ?? .distantPast) > ($1.starredAt ?? .distantPast) }
        if !picked.isEmpty {
            Section { bucketRow("Starred", systemImage: "star.fill", picked) }
        }
    }

    @ViewBuilder private var attention: some View {
        let deadlines = items.filter { $0.deadline != nil && $0.isOpen }.sorted { $0.deadline! < $1.deadline! }
        let review = items.filter { $0.deadlineResolution == .needsReview || $0.captures.contains { $0.processingStatus == .needsReview } }
        let stuck = items.filter { $0.captures.contains { [.pending, .processing, .failed].contains($0.processingStatus) } }
        if !deadlines.isEmpty || !review.isEmpty || !stuck.isEmpty {
            Section("Needs attention") {
                bucketRow("Upcoming deadlines", systemImage: "calendar.badge.exclamationmark", deadlines)
                bucketRow("Needs review", systemImage: "questionmark.circle", review)
                bucketRow("Still processing or failed", systemImage: "clock.arrow.circlepath", stuck)
            }
        }
    }

    @ViewBuilder private var types: some View {
        Section("By type") {
            ForEach(ItemType.allCases, id: \.self) { type in
                bucketRow(type.label, systemImage: type.symbol, items.filter { $0.type == type })
                if type == .opportunity {
                    let opportunities = items.filter { $0.type == .opportunity }
                    ForEach(OpportunityKind.allCases, id: \.self) { kind in
                        bucketRow(kind.plural, systemImage: kind.symbol, opportunities.filter { $0.opportunityKind == kind })
                            .padding(.leading, 24)
                    }
                    bucketRow("Opportunities (unsorted)", systemImage: "tray", opportunities.filter { $0.opportunityKind == nil })
                        .padding(.leading, 24)
                }
            }
        }
    }

    @ViewBuilder private var entityGroups: some View {
        let linked = entities.filter { !$0.items.isEmpty }
        if !linked.isEmpty {
            ForEach(EntityKind.allCases, id: \.self) { kind in
                let group = linked.filter { $0.kind == kind }
                if !group.isEmpty {
                    Section(kind.label) {
                        ForEach(group) { entity in
                            NavigationLink(value: Bucket(title: entity.displayName, items: entity.items.sorted { $0.updatedAt > $1.updatedAt })) {
                                Label(entity.displayName, systemImage: kind.symbol).badge(entity.items.count)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var kinds: some View {
        Section("By capture") {
            ForEach([CaptureKind.screenshot, .link, .typedText, .file], id: \.self) { kind in
                bucketRow(kind.label + "s", systemImage: kind.symbol, items.filter { $0.captures.contains { $0.kind == kind } })
            }
        }
    }

    @ViewBuilder private func bucketRow(_ title: String, systemImage: String, _ bucket: [Item]) -> some View {
        if !bucket.isEmpty {
            NavigationLink(value: Bucket(title: title, items: bucket)) {
                Label(title, systemImage: systemImage).badge(bucket.count)
            }
        }
    }
}

struct ItemListView: View {
    @Environment(\.modelContext) private var ctx
    let bucket: BrowseView.Bucket

    var body: some View {
        List(bucket.items) { item in
            NavigationLink(value: item) {
                VStack(alignment: .leading, spacing: 4) {
                    ItemRow(item: item)
                    if let d = item.deadline {
                        Text("Deadline \(d, format: .dateTime.day().month().year()) · \(item.deadlineResolution.rawValue)")
                            .font(.caption2)
                            .foregroundStyle(!item.isOpen ? Color.secondary : item.deadlineResolution == .confirmed ? Color.green : Color.orange)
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
        .navigationTitle(bucket.title)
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
