//
//  RecentView.swift
//  SecondMind
//
//  Plan §6 "Recently saved": confirm capture, see pending work, get to originals.
//

import SwiftUI
import SwiftData

struct RecentView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.scenePhase) private var phase
    @Query(sort: \Item.updatedAt, order: .reverse) private var items: [Item]
    @State private var capturing = false
    @State private var probing = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { item in
                    NavigationLink(value: item) { ItemRow(item: item) }
                }
                .onDelete { offsets in
                    offsets.map { items[$0] }.forEach { CaptureStore.delete($0, in: ctx) }
                }
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("Nothing saved yet", systemImage: "tray",
                                           description: Text("Share a link, screenshot, or text to Second Mind — or tap +."))
                }
            }
            .navigationTitle("Recently saved")
            .navigationDestination(for: Item.self) { ItemDetailView(item: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if Processor.shared.isRunning { ProgressView() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Capture", systemImage: "plus") { capturing = true }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Device probe", systemImage: "cpu") { probing = true }
                }
            }
            .sheet(isPresented: $capturing) { CaptureSheet() }
            .sheet(isPresented: $probing) {
                if #available(iOS 27, *) {
                    AFMProbeView()
                } else {
                    ContentUnavailableView("Probe needs iOS 27", systemImage: "cpu")
                }
            }
            .refreshable { await Processor.shared.run(in: ctx) }
            .task(id: phase) { if phase == .active { await Processor.shared.run(in: ctx) } }
        }
    }
}

struct ItemRow: View {
    let item: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title).lineLimit(2)
            HStack(spacing: 6) {
                ForEach(item.captures.sorted { $0.capturedAt < $1.capturedAt }) { c in
                    Image(systemName: c.kind.symbol)
                }
                Text(item.statusLabel)
                Spacer()
                Text(item.updatedAt, format: .relative(presentation: .named))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

extension CaptureKind {
    var symbol: String {
        switch self {
        case .typedText: "text.alignleft"
        case .link: "link"
        case .screenshot: "photo"
        case .file: "doc"
        }
    }
    var label: String {
        switch self {
        case .typedText: "Note"
        case .link: "Link"
        case .screenshot: "Screenshot"
        case .file: "File"
        }
    }
}

extension ProcessingStatus {
    var label: String {
        switch self {
        case .pending: "Saved — processing pending"
        case .processing: "Processing"
        case .ready: "Ready"
        case .needsReview: "Needs review"
        case .unsupported: "Unsupported file"
        case .failed: "Failed"
        }
    }
}

extension Item {
    /// Worst capture state wins so a pending or failed capture is never hidden by a ready sibling.
    var statusLabel: String {
        let states = captures.map(\.processingStatus)
        for k: ProcessingStatus in [.failed, .processing, .pending, .needsReview, .unsupported] where states.contains(k) {
            return k.label
        }
        return ProcessingStatus.ready.label
    }
}
