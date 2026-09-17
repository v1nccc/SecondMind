//
//  SynthesisView.swift
//  SecondMind
//
//  Plan §5 step 6/7: a view over retrieved evidence, not an inventory of the user's mind.
//
//  Two layers, kept visibly apart. The facts — what kinds of things are here, how the dates
//  spread out, how far along the person is — are computed from recorded fields, so they are
//  exact, instant, and available without Apple Intelligence. The overview and themes are
//  written on device from those facts and the best passages, and any sentence stating a
//  number, date, or name the evidence doesn't contain is removed before it is shown.
//

import SwiftUI
import SwiftData

struct SynthesisView: View {
    let question: String
    let passages: [Passage]
    let items: [UUID: Item]
    let facts: ResultFacts

    @State private var synthesis: Grounding.Synthesis?
    @State private var error: String?

    init(question: String, passages: [Passage], items: [UUID: Item]) {
        self.question = question
        self.passages = passages
        self.items = items
        facts = ResultFacts.compute(items.values.sorted { $0.title < $1.title }.map(\.factInput))
    }

    var body: some View {
        NavigationStack {
            List {
                overview
                glance
                dates
                mentioned
                themes
            }
            .navigationTitle(question)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Item.self) { ItemDetailView(item: $0) }
            .task {
                do { synthesis = try await Synthesizer.synthesize(question: question, passages: passages, facts: facts) }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    // MARK: Written overview

    @ViewBuilder private var overview: some View {
        Section {
            if let synthesis {
                if synthesis.overview.isEmpty {
                    Text("No overview survived the checks. The facts below are exact.")
                        .foregroundStyle(.secondary)
                } else {
                    Text(synthesis.overview)
                        .font(.body)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                }
                if synthesis.removedClaims > 0 {
                    Label("\(synthesis.removedClaims) statement\(synthesis.removedClaims == 1 ? "" : "s") removed — \(synthesis.removedClaims == 1 ? "it" : "they") stated a number, date, or name these results don't contain.",
                          systemImage: "checkmark.shield")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if let error {
                Label("Overview unavailable: \(error)", systemImage: "cpu")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Writing an overview of \(facts.total) results…").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Overview")
        } footer: {
            if synthesis != nil {
                Text("Written on device from the facts below and the \(passages.count) closest matches.")
            }
        }
    }

    // MARK: Exact facts

    @ViewBuilder private var glance: some View {
        Section {
            fact("What's here", facts.types.map(\.text).joined(separator: " · "), systemImage: "square.stack")
            if !facts.kinds.isEmpty {
                fact("Opportunities", facts.kinds.map(\.text).joined(separator: " · "), systemImage: "star")
            }
            if facts.opportunities > 0 {
                fact("Your progress", progressText, systemImage: "paperplane")
            }
            if facts.starred > 0 {
                fact("Starred", "\(facts.starred) of \(facts.total)", systemImage: "star.fill")
            }
        } header: {
            Text("At a glance")
        } footer: {
            Text("Counted from all \(facts.total) results — exact, not generated.")
        }
    }

    private var progressText: String {
        let open = facts.opportunities - facts.applied
        switch (facts.applied, open) {
        case (0, _): return "Not applied to any of \(facts.opportunities) yet"
        case (_, 0): return "Applied to all \(facts.opportunities)"
        default: return "Applied to \(facts.applied) of \(facts.opportunities) · \(open) not yet"
        }
    }

    @ViewBuilder private var dates: some View {
        if !facts.upcoming.isEmpty || facts.passed > 0 {
            Section {
                if let first = facts.earliest {
                    datedRow(first, label: facts.latest == nil ? "Only date" : "Comes first", emphasis: true)
                }
                if let last = facts.latest {
                    datedRow(last, label: "Comes last", emphasis: false)
                }
                Text(dateSummary).font(.caption).foregroundStyle(.secondary)

                if facts.upcoming.count > 2 {
                    DisclosureGroup("All \(facts.upcoming.count) upcoming dates") {
                        ForEach(facts.upcoming) { datedRow($0, label: nil, emphasis: false) }
                    }
                }
            } header: {
                Text("Dates")
            }
        }
    }

    private var dateSummary: String {
        var parts = ["\(facts.upcoming.count) upcoming"]
        if facts.withinWeek > 0 { parts.append("\(facts.withinWeek) within 7 days") }
        if facts.unconfirmed > 0 { parts.append("\(facts.unconfirmed) not confirmed yet") }
        if facts.passed > 0 { parts.append("\(facts.passed) already passed") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func datedRow(_ d: ResultFacts.Dated, label: String?, emphasis: Bool) -> some View {
        let row = HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Text(d.date, format: .dateTime.day()).font(.title3.weight(.semibold)).monospacedDigit()
                Text(d.date, format: .dateTime.month(.abbreviated)).font(.caption2).textCase(.uppercase)
            }
            .frame(width: 40)
            .foregroundStyle(emphasis && d.daysLeft <= 7 ? Color.orange : Color.primary)

            VStack(alignment: .leading, spacing: 2) {
                if let label { Text(label).font(.caption).foregroundStyle(.secondary) }
                Text(d.title).lineLimit(2)
                HStack(spacing: 6) {
                    Text(ResultFacts.when(d.daysLeft).capitalizedFirst)
                    if let kind = d.kind { Text("· \(kind)") }
                    if !d.confirmed { Text("· not confirmed").foregroundStyle(.orange) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        if let item = items[d.id] {
            NavigationLink(value: item) { row }
        } else {
            row
        }
    }

    @ViewBuilder private var mentioned: some View {
        if !facts.mentioned.isEmpty {
            Section("Named most often") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(facts.mentioned, id: \.self) { name in
                            HStack(spacing: 4) {
                                Text(name.singular)
                                if name.count > 1 { Text("\(name.count)").foregroundStyle(.secondary) }
                            }
                            .font(.subheadline)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color(.secondarySystemFill), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    private func fact(_ label: String, _ value: String, systemImage: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: systemImage).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value)
            }
        }
    }

    // MARK: Written themes

    @ViewBuilder private var themes: some View {
        if let synthesis {
            ForEach(synthesis.themes, id: \.self) { theme in
                Section {
                    Text(theme.claim)
                    ForEach(theme.evidence, id: \.self) { i in
                        if let p = passages.first(where: { $0.index == i }), let item = items[p.itemID] {
                            NavigationLink(value: item) {
                                Text("[\(i)] \(p.title)").font(.caption).lineLimit(1)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(theme.title)
                        Spacer()
                        Text(label(theme.basis)).font(.caption2).textCase(nil)
                    }
                }
            }
            if !synthesis.openQuestions.isEmpty {
                Section("Questions you wrote") {
                    ForEach(synthesis.openQuestions, id: \.self) { Text($0) }
                }
            }
        }
    }

    private func label(_ basis: String) -> String {
        switch basis {
        case "statedByUser": "You wrote this"
        case "importedClaim": "From a saved source"
        default: "Suggested connection"
        }
    }
}

extension Item {
    var factInput: FactInput {
        FactInput(id: id, title: title,
                  typeSingular: type.singular, typePlural: type.label,
                  kindSingular: opportunityKind?.label, kindPlural: opportunityKind?.plural,
                  isOpportunity: isOpportunity,
                  deadline: deadline, deadlineConfirmed: deadlineIsUsable,
                  applied: hasApplied, starred: isStarred,
                  entities: entities.map(\.displayName))
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
