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
    @Query(sort: \Item.updatedAt, order: .reverse) private var items: [Item]
    @State private var capturing = false
    @State private var probing = false
    @State private var settings = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { item in
                    NavigationLink(value: item) { ItemRow(item: item) }
                        .swipeActions(edge: .leading) {
                            StarButton(item: item)
                            Button("Re-enrich", systemImage: "sparkles") { Task { await Processor.shared.reEnrich(item, in: ctx) } }
                                .tint(.purple)
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Delete", systemImage: "trash", role: .destructive) { CaptureStore.delete(item, in: ctx) }
                            if item.isOpen { ProgressSwipeButton(item: item) }
                        }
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
                    Button("Settings", systemImage: "gearshape") { settings = true }
                }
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
            .sheet(isPresented: $settings) { SettingsView() }
            .sheet(isPresented: $probing) {
                if #available(iOS 27, *) {
                    AFMProbeView()
                } else {
                    ContentUnavailableView("Probe needs iOS 27", systemImage: "cpu")
                }
            }
            .refreshable { await Processor.shared.run(in: ctx) }
        }
    }
}

struct ItemRow: View {
    let item: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if item.isStarred {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                }
                Text(item.title).lineLimit(2)
            }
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

extension Item {
    var isStarred: Bool { starredAt != nil }

    /// Starring is a signal, not an edit: it deliberately leaves `updatedAt` alone so a star
    /// never reshuffles Recently saved.
    func toggleStar() {
        starredAt = isStarred ? nil : .now
    }
}

/// One tap to mark an item as one that matters. Used in every list and in the detail toolbar.
struct StarButton: View {
    let item: Item
    var labelled = true

    var body: some View {
        Button {
            withAnimation { item.toggleStar() }
        } label: {
            let label = Label(item.isStarred ? "Unstar" : "Star", systemImage: item.isStarred ? "star.fill" : "star")
            if labelled { label } else { label.labelStyle(.iconOnly) }   // the title stays as the accessible name
        }
        .tint(.yellow)
    }
}

/// The one-swipe progress mark for a list row: Applied / Done / Attended by kind.
struct ProgressSwipeButton: View {
    @Environment(\.modelContext) private var ctx
    let item: Item

    var body: some View {
        let (title, symbol) = label
        Button(title, systemImage: symbol) {
            switch item.reminderCategory {
            case .opportunity: item.applicationState = .applied
            default: item.status = .done
            }
            item.progressUpdatedAt = .now
            item.updatedAt = .now
            ctx.insert(Interaction(kind: .actioned, item: item))
            Task { await Reminders.sync(item) }
        }
        .tint(.green)
    }

    private var label: (String, String) {
        switch item.reminderCategory {
        case .opportunity: ("Applied", "paperplane")
        case .event: ("Attended", "checkmark.circle")
        case .task, .other: ("Done", "checkmark.circle")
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
