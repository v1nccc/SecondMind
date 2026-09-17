//
//  SearchView.swift
//  SecondMind
//
//  Plan §6 primary surface. Two-phase: instant results for the typed query, then the
//  widened set (spelling fix + related terms) merges in. Rows show what a thing *is*
//  before what matched; type chips filter what came back. Latency stays visible for §10.
//

import SwiftUI
import SwiftData

struct SearchView: View {
    @Environment(\.modelContext) private var ctx
    @State private var query = ""
    @State private var backend: Indexer.Backend = .fused
    @State private var result = Indexer.Result()
    @State private var typeFilter: ItemType?
    @State private var rebuilding = false
    @State private var explaining = false
    @State private var isSearching = false
    @State private var expanding = false
    @State private var searchGeneration = 0

    private var afmAvailable: Bool { if case .go = Enricher.route() { true } else { false } }
    private var afmNote: String {
        switch Enricher.route() {
        case .go: ""
        case .unavailable(let why), .deferred(let why): why
        }
    }

    private var visibleHits: [SearchHit] {
        result.hits.filter { hit in
            guard let item = result.items[hit.itemID] else { return false }
            return typeFilter == nil || item.type == typeFilter
        }
    }

    /// Types actually present in the results, most common first — the filter chips.
    private var typeCounts: [(ItemType, Int)] {
        var counts: [ItemType: Int] = [:]
        for hit in result.hits { if let item = result.items[hit.itemID] { counts[item.type, default: 0] += 1 } }
        return counts.sorted { $0.value == $1.value ? $0.key.rawValue < $1.key.rawValue : $0.value > $1.value }
    }

    var body: some View {
        NavigationStack {
            List {
                if !query.isEmpty { header }
                ForEach(visibleHits) { hit in
                    if let item = result.items[hit.itemID] {
                        NavigationLink(value: item) {
                            ResultRow(item: item, hit: hit, showScore: backend == .semantic)
                        }
                        .swipeActions(edge: .leading) { StarButton(item: item) }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if query.isEmpty {
                    ContentUnavailableView("Find something", systemImage: "magnifyingglass",
                                           description: Text("Describe it in your own words — a topic, a name, what it was about. Typos and related terms are handled for you."))
                } else if isSearching {
                    ProgressView("Searching…")
                } else if result.hits.isEmpty && !expanding {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, prompt: "Search your fragments")
            .task(id: "\(query)|\(backend.rawValue)") { await run() }
            .navigationTitle("Search")
            .navigationDestination(for: Item.self) { item in
                ItemDetailView(item: item)
                    .onAppear { ctx.insert(Interaction(kind: .foundViaSearch, item: item)) }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Backend", selection: $backend) {
                            ForEach(Indexer.Backend.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Button("Rebuild index", systemImage: "arrow.clockwise") {
                            Task { rebuilding = true; await Indexer.rebuildAll(in: ctx); rebuilding = false; await run() }
                        }
                        .disabled(rebuilding)
                    } label: {
                        Label(backend.rawValue, systemImage: "slider.horizontal.3")
                    }
                }
            }
            .sheet(isPresented: $explaining) {
                SynthesisView(question: query, passages: Indexer.passages(from: result), items: result.items)
            }
            .safeAreaInset(edge: .bottom) {
                if !query.isEmpty && !result.hits.isEmpty {
                    Text(footer).font(.caption2).foregroundStyle(.tertiary).padding(4)
                }
            }
        }
    }

    // MARK: Header: filters, what else was searched, explain

    @ViewBuilder private var header: some View {
        Section {
            if result.hits.count > 1 && typeCounts.count > 1 {
                chips {
                    chip("All", systemImage: "line.3.horizontal.decrease", count: result.hits.count,
                         selected: typeFilter == nil, tint: .accentColor) { typeFilter = nil }
                    ForEach(typeCounts, id: \.0) { type, count in
                        chip(type.singular, systemImage: type.symbol, count: count,
                             selected: typeFilter == type, tint: type.tint) { typeFilter = typeFilter == type ? nil : type }
                    }
                }
            }
            if expanding {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finding related terms…")
                }
                .font(.caption).foregroundStyle(.secondary)
            } else if result.correctedQuery != nil || !result.expandedQueries.isEmpty {
                chips {
                    Text("Also searched").font(.caption).foregroundStyle(.secondary)
                    if let c = result.correctedQuery {
                        chip("“\(c)”", systemImage: "textformat.abc.dottedunderline", count: nil, selected: false, tint: .secondary) { query = c }
                    }
                    ForEach(result.expandedQueries, id: \.self) { term in
                        chip(term, systemImage: nil, count: nil, selected: false, tint: .secondary) { query = term }
                    }
                }
            }
            // Facts need no model, so Explain is always there; only the written overview needs one.
            if !result.hits.isEmpty {
                Button("Explain these \(result.hits.count) results", systemImage: "text.book.closed") { explaining = true }
                    .font(.subheadline)
            }
            if !afmAvailable {
                Text("Related terms and the written overview need Apple Intelligence: \(afmNote)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let note = result.semanticNote {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .listRowSeparator(.hidden)
    }

    private func chips<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8, content: content)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    private func chip(_ title: String, systemImage: String?, count: Int?, selected: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
                if let count { Text("\(count)").foregroundStyle(selected ? .white.opacity(0.8) : .secondary) }
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(selected ? tint : Color(.secondarySystemFill), in: Capsule())
            .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var footer: String {
        var s = "\(result.hits.count) results · \(backend.rawValue) · \(Int(result.milliseconds)) ms"
        if result.expansionMilliseconds > 0 { s += " · +\(Int(result.expansionMilliseconds)) ms expansion" }
        return s
    }

    // MARK: Two-phase search

    private func run() async {
        searchGeneration += 1
        let generation = searchGeneration
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = backend
        result = Indexer.Result()
        typeFilter = nil
        expanding = false
        isSearching = !q.isEmpty
        guard isSearching else { return }

        try? await Task.sleep(for: .milliseconds(150))   // debounce; .task(id:) cancels on the next keystroke
        guard !Task.isCancelled, generation == searchGeneration else { return }

        // Phase 1: the typed query, instantly.
        let plain = await Indexer.search(q, backend: b, expand: false, in: ctx)
        guard !Task.isCancelled, generation == searchGeneration else { return }
        result = plain
        isSearching = false

        // Phase 2: spelling fix + related terms, merged in when they arrive.
        expanding = true
        let widened = await Indexer.search(q, backend: b, expand: true, in: ctx)
        guard !Task.isCancelled, generation == searchGeneration else { expanding = false; return }
        result = widened
        expanding = false
    }
}

/// What the thing is, then what matched, then where it came from — one glance per row.
struct ResultRow: View {
    let item: Item
    let hit: SearchHit
    var showScore = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.type.symbol)
                .font(.title3)
                .foregroundStyle(item.type.tint)
                .frame(width: 28, height: 28)
                .background(item.type.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if item.isStarred {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                    }
                    Text(item.title).font(.body).lineLimit(2)
                }
                if !hit.snippet.isEmpty {
                    Text(hit.snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 8) {
                    Text(item.opportunityKind?.label ?? item.type.singular)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(item.type.tint.opacity(0.15), in: Capsule())
                        .foregroundStyle(item.type.tint)
                    if let d = item.deadline {
                        Label(d.formatted(.dateTime.day().month()), systemImage: "calendar")
                            .foregroundStyle(!item.isOpen ? Color.secondary : item.deadlineResolution == .confirmed ? Color.primary : Color.orange)
                    }
                    Spacer(minLength: 0)
                    ForEach(Array(Set(item.captures.map(\.kind))).sorted { $0.rawValue < $1.rawValue }, id: \.self) { kind in
                        Image(systemName: kind.symbol)
                    }
                    Text(item.updatedAt, format: .relative(presentation: .named))
                    if showScore {
                        Text(hit.score, format: .number.precision(.fractionLength(2))).monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }
}
