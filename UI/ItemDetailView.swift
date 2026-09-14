//
//  ItemDetailView.swift
//  SecondMind
//
//  Originals, source text, detected candidates, and corrections. Everything shown
//  is either the user's words, imported text, or a labeled detector proposal.
//

import SwiftUI
import SwiftData

struct ItemDetailView: View {
    @Environment(\.modelContext) private var ctx
    @Bindable var item: Item
    @State private var attaching = false

    var body: some View {
        List {
            Section {
                TextField("Title", text: $item.title)
                    .onSubmit {
                        item.fieldProvenance["title"] = FieldProvenance(origin: .user)
                        item.updatedAt = .now
                    }
                if let p = item.fieldProvenance["title"] {
                    Text("Title from \(p.origin.rawValue)").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(item.captures.sorted { $0.capturedAt < $1.capturedAt }) { capture in
                Section {
                    CaptureCard(capture: capture)
                } header: {
                    Label(capture.kind.label, systemImage: capture.kind.symbol)
                }
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Attach", systemImage: "plus") { attaching = true }
        }
        .sheet(isPresented: $attaching) { CaptureSheet(item: item) }
        .onAppear {
            item.lastOpenedAt = .now
            ctx.insert(Interaction(kind: .opened, item: item))
        }
    }
}

struct CaptureCard: View {
    @Environment(\.modelContext) private var ctx
    let capture: Capture
    @State private var expanded = false

    var body: some View {
        if let name = capture.assetFilename,
           let ui = UIImage(contentsOfFile: AppGroup.assets.appending(path: name).path()) {
            Image(uiImage: ui).resizable().scaledToFit().frame(maxHeight: 220)
        }
        if let url = capture.sourceURL {
            Link(destination: url) {
                Label(capture.sourceTitle ?? url.absoluteString, systemImage: "safari").lineLimit(2)
            }
        }

        LabeledContent("Status", value: capture.processingStatus.label)
        if let e = capture.lastProcessingError {
            Text(e).font(.caption).foregroundStyle(.red)
        }
        if capture.processingStatus == .failed || capture.processingStatus == .needsReview {
            Button("Retry processing") { Task { await Processor.shared.retry(capture, in: ctx) } }
        }

        if !capture.rawText.isEmpty {
            Text(capture.rawText)
                .font(.callout)
                .lineLimit(expanded ? nil : 6)
                .onTapGesture { expanded.toggle() }
            Text(capture.contentOrigin == .userAuthored ? "Your words" : "Imported text")
                .font(.caption2).foregroundStyle(.secondary)
        }

        if !capture.detectedFields.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(capture.detectedFields, id: \.self) { FieldChip(field: $0) }
                }
            }
        }
    }
}

struct FieldChip: View {
    let field: DetectedField

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(field.kind.rawValue).font(.caption2).foregroundStyle(.secondary)
            Text(field.text).font(.caption).lineLimit(1)
            if let d = field.proposedDate {
                Text(d, format: .dateTime.day().month().year()).font(.caption2)
            }
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}
