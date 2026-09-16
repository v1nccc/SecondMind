//
//  SynthesisView.swift
//  SecondMind
//
//  Plan §5 step 6/7: a view over retrieved evidence, not an inventory of the
//  user's mind. Every theme cites passages; basis is labeled; unavailable
//  synthesis leaves the ranked evidence in place.
//

import SwiftUI
import SwiftData

struct SynthesisView: View {
    let question: String
    let passages: [Passage]
    let items: [UUID: Item]

    @State private var synthesis: Grounding.Synthesis?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let synthesis {
                    ForEach(synthesis.themes, id: \.self) { theme in
                        Section {
                            Text(theme.claim)
                            HStack {
                                ForEach(theme.evidence, id: \.self) { i in
                                    if let p = passages.first(where: { $0.index == i }), let item = items[p.itemID] {
                                        NavigationLink(value: item) {
                                            Text("[\(i)] \(p.title)").font(.caption).lineLimit(1)
                                        }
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
                    if synthesis.themes.isEmpty {
                        ContentUnavailableView("Nothing supported", systemImage: "link.badge.plus",
                                               description: Text("No theme survived the evidence check. The ranked results are still there."))
                    }
                } else if let error {
                    ContentUnavailableView("Explanation unavailable", systemImage: "cpu",
                                           description: Text(error + "\nThe ranked results are still there."))
                } else {
                    ProgressView("Reading \(passages.count) passages…")
                }
            }
            .navigationTitle(question)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Item.self) { ItemDetailView(item: $0) }
            .safeAreaInset(edge: .bottom) {
                Text("Generated on device from \(passages.count) passages · suggested connections are labeled")
                    .font(.caption2).foregroundStyle(.secondary).padding(6)
            }
            .task {
                do { synthesis = try await Synthesizer.synthesize(question: question, passages: passages) }
                catch { self.error = error.localizedDescription }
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
