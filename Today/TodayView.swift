//
//  TodayView.swift
//  SecondMind
//
//  Plan §6/§7: a short brief, not an inbox. One card at a time so nothing feels like a
//  backlog, page dots so the size is never a mystery, and a reason on every card. Actions
//  are buttons rather than swipe-to-destroy: nothing here should be lost by a flick.
//

import SwiftUI
import SwiftData

struct TodayView: View {
    @Environment(\.modelContext) private var ctx
    @Query private var items: [Item]
    @State private var cards: [Item] = []
    @State private var openItem: Item?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if cards.isEmpty {
                        clear
                    } else {
                        TabView {
                            ForEach(cards) { item in
                                BriefCard(item: item, onSnooze: { snooze(item) }, onOpen: { openItem = item })
                                    .padding(.horizontal, 20)
                                    .padding(.bottom, 44)   // room for the page dots
                            }
                        }
                        .tabViewStyle(.page)
                        .frame(height: 320)
                    }
                    waiting
                }
                .padding(.vertical)
            }
            .navigationTitle("Today")
            .navigationDestination(for: Item.self) { ItemDetailView(item: $0) }
            .navigationDestination(item: $openItem) { ItemDetailView(item: $0) }
            .task { build() }
            .refreshable { build() }
        }
    }

    // MARK: Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide))
                .font(.subheadline).foregroundStyle(.secondary)
            Text(summary).font(.title2.weight(.semibold))
        }
        .padding(.horizontal, 20)
    }

    private var summary: String {
        guard !cards.isEmpty else { return "You're clear" }
        let urgent = cards.filter { $0.wantsReminders && Brief.daysUntil($0.deadline ?? .distantFuture, from: .now) <= Brief.urgentWithinDays }.count
        switch urgent {
        case 0: return "\(cards.count) worth a look"
        case cards.count: return urgent == 1 ? "1 date coming up" : "\(urgent) dates coming up"
        default: return "\(urgent) coming up · \(cards.count - urgent) to revisit"
        }
    }

    private var clear: some View {
        ContentUnavailableView {
            Label("Nothing needs you today", systemImage: "checkmark.circle")
        } description: {
            Text(items.isEmpty
                 ? "Share a link or a screenshot and it will show up here when it matters."
                 : "No dates coming up and nothing waiting to be revisited.")
        }
        .frame(height: 260)
    }

    @ViewBuilder private var waiting: some View {
        let pending = items.filter { $0.isOpen && $0.deadline != nil && !cards.contains($0) }.count
        if pending > 0 {
            Text("\(pending) more with dates further out — see Browse")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 20)
        }
    }

    // MARK: Brief

    private func build() {
        let candidates = items.filter { $0.isOpen }
        let picked = Brief.select(candidates.map(\.briefSignals)).map { candidates[$0] }
        cards = picked
        record(picked)
    }

    /// An appearance is logged as `surfaced`, never as `opened` — the plan is explicit that being
    /// on screen is not evidence of being read. Re-opening the tab within a few hours doesn't re-count.
    private func record(_ shown: [Item]) {
        let cutoff = Date.now.addingTimeInterval(-Double(Brief.resurfaceGapHours) * 3600)
        for item in shown where (item.lastSurfacedAt ?? .distantPast) < cutoff {
            item.lastSurfacedAt = .now
            item.surfaceCount += 1
            ctx.insert(Interaction(kind: .surfaced, item: item))
        }
        try? ctx.save()
    }

    private func snooze(_ item: Item) {
        item.snoozedUntil = Calendar.current.date(byAdding: .day, value: Brief.snoozeDays, to: .now)
        ctx.insert(Interaction(kind: .dismissed, item: item))
        try? ctx.save()
        withAnimation { cards.removeAll { $0.id == item.id } }
    }
}

/// One item, one reason, and the action it is actually asking for.
struct BriefCard: View {
    @Environment(\.modelContext) private var ctx
    let item: Item
    let onSnooze: () -> Void
    let onOpen: () -> Void

    private var signals: BriefSignals { item.briefSignals }
    private var urgent: Bool { Brief.isUrgent(signals, now: .now) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: item.type.symbol).foregroundStyle(item.type.tint)
                Text(item.opportunityKind?.label ?? item.type.singular)
                    .font(.caption.weight(.semibold)).foregroundStyle(item.type.tint)
                if item.isStarred { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                Spacer()
            }

            Text(Brief.reason(signals))
                .font(.headline)
                .foregroundStyle(urgent ? Color.orange : Color.primary)

            Text(item.title).font(.title3.weight(.semibold)).lineLimit(2)
            if let summary = item.summary {
                Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            }

            Spacer(minLength: 0)

            HStack {
                primaryAction
                Button("Snooze", systemImage: "clock.arrow.circlepath", action: onSnooze)
                    .buttonStyle(.bordered)
                Spacer()
                Button("Open", action: onOpen).buttonStyle(.bordered)
            }
            .font(.subheadline)
            .labelStyle(.titleOnly)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(urgent ? Color.orange.opacity(0.4) : .clear))
    }

    /// The date still needs a look before anything else can be asked of it.
    @ViewBuilder private var primaryAction: some View {
        if item.deadline != nil, !item.deadlineIsUsable {
            Button("Confirm date") {
                item.deadlineResolution = .confirmed
                item.fieldProvenance["deadline"] = FieldProvenance(origin: .user, evidence: item.deadlineEvidence, validation: .confirmed)
                item.updatedAt = .now
                Task { await Reminders.sync(item) }
            }
            .buttonStyle(.borderedProminent)
        } else {
            Button(progressTitle) {
                switch item.reminderCategory {
                case .opportunity: item.applicationState = .applied
                default: item.status = .done
                }
                item.progressUpdatedAt = .now
                item.updatedAt = .now
                ctx.insert(Interaction(kind: .actioned, item: item))
                Task { await Reminders.sync(item) }
                onSnooze()   // acted on: it leaves the brief the same way
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var progressTitle: String {
        switch item.reminderCategory {
        case .opportunity: "Applied"
        case .event: "Attended"
        case .task, .other: "Done"
        }
    }
}

extension Item {
    var briefSignals: BriefSignals {
        BriefSignals(category: reminderCategory, isOpen: isOpen, deadline: deadline,
                     deadlineUsable: deadlineIsUsable, starred: isStarred, createdAt: createdAt,
                     lastOpenedAt: lastOpenedAt, lastSurfacedAt: lastSurfacedAt,
                     surfaceCount: surfaceCount, snoozedUntil: snoozedUntil)
    }
}
