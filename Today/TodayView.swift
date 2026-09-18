//
//  TodayView.swift
//  SecondMind
//
//  Plan §6/§7: a short brief, not an inbox. One card at a time so nothing feels like a
//  backlog, page dots so the size is never a mystery, and a reason on every card. Actions
//  are buttons rather than swipe-to-destroy: nothing here should be lost by a flick.
//
//  The deck holds a few cards at a time. Finishing one or setting it aside brings the next in,
//  "Show more" adds another handful, and Reset returns to this morning's picks. It is rebuilt
//  whenever the tab or the app becomes visible and at midnight; a new day starts fresh.
//

import SwiftUI
import SwiftData

struct TodayView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.scenePhase) private var phase
    @Query private var items: [Item]
    @State private var cards: [Item] = []
    @State private var remaining = 0
    @State private var page: UUID?
    @State private var openItem: Item?

    private var setAside: Int {
        let now = Date.now
        return items.filter { $0.isOpen && ($0.snoozedUntil ?? .distantPast) > now }.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if cards.isEmpty {
                        clear
                    } else {
                        TabView(selection: $page) {
                            ForEach(cards) { item in
                                BriefCard(item: item,
                                          onSetAside: { setAside(item) },
                                          onActed: { advance(past: item) },
                                          onOpen: { openItem = item })
                                    .padding(.horizontal, 20)
                                    .padding(.bottom, 44)   // room for the page dots
                                    .tag(item.id as UUID?)
                            }
                        }
                        .tabViewStyle(.page)
                        .frame(height: 320)
                    }
                    moreControl
                }
                .padding(.vertical)
            }
            .navigationTitle("Today")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Reset today", systemImage: "arrow.counterclockwise") { withAnimation { build(reset: true) } }
                        .accessibilityHint("Returns to this morning's cards and brings back everything set aside")
                }
            }
            .navigationDestination(for: Item.self) { ItemDetailView(item: $0) }
            .navigationDestination(item: $openItem) { ItemDetailView(item: $0) }
            .onAppear { build() }
            .onChange(of: phase) { _, now in if now == .active { build() } }
            .task {
                // Midnight while the app is open: the day turns over without anything else happening.
                for await _ in NotificationCenter.default.notifications(named: UIApplication.significantTimeChangeNotification) {
                    build()
                }
            }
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
        guard !cards.isEmpty else { return setAside > 0 ? "All set aside for today" : "You're clear" }
        let urgent = cards.filter { Brief.isUrgent($0.briefSignals, now: .now) }.count
        switch urgent {
        case 0: return "\(cards.count) to look at"
        case cards.count: return urgent == 1 ? "1 date coming up" : "\(urgent) dates coming up"
        default: return "\(urgent) coming up · \(cards.count - urgent) more"
        }
    }

    /// Only shown once the deck is genuinely empty, which means nothing open is left to bring in.
    @ViewBuilder private var clear: some View {
        if setAside > 0 {
            ContentUnavailableView {
                Label("Set aside for today", systemImage: "moon.zzz")
            } description: {
                Text("You set \(setAside) aside and there's nothing else open. \(setAside == 1 ? "It comes" : "They come") back tomorrow.")
            } actions: {
                Button("Bring them back") { withAnimation { build(reset: true) } }
                    .buttonStyle(.bordered)
            }
            .frame(height: 280)
        } else {
            ContentUnavailableView {
                Label("Nothing needs you today", systemImage: "checkmark.circle")
            } description: {
                Text(items.isEmpty
                     ? "Share a link or a screenshot and it will show up here when it matters."
                     : "Everything you've saved is done, applied, or dismissed.")
            }
            .frame(height: 260)
        }
    }

    @ViewBuilder private var moreControl: some View {
        if remaining > 0 {
            HStack {
                Text("\(remaining) more open")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("Show more", systemImage: "plus.rectangle.on.rectangle") { showMore() }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: Deck

    private func build(reset: Bool = false, more: Bool = false) {
        let now = Date.now
        let today = Brief.dayKey(now)
        let isNewDay = BriefStore.day != today

        if isNewDay || reset {
            for item in items where item.snoozedUntil != nil { item.snoozedUntil = nil }
        }

        var picked = isNewDay ? [] : BriefStore.ids
        var extra = isNewDay ? 0 : BriefStore.extra
        if reset {
            picked = Array(picked.prefix(BriefStore.morning))
            extra = 0
        }
        if more { extra += Brief.deckSize }

        let open = items.filter(\.isOpen)
        let deck = Brief.deck(open.map(\.briefSignals), ids: open.map(\.id), picked: picked, extra: extra, now: now)
        let morning = isNewDay ? deck.picked.count : BriefStore.morning
        BriefStore.save(day: today, ids: deck.picked, morning: morning, extra: extra)

        cards = deck.cards.map { open[$0] }
        remaining = deck.remaining
        if !cards.contains(where: { $0.id == page }) { page = cards.first?.id }
        record(cards, now: now)
        try? ctx.save()
    }

    /// The card that follows moves into the same place, so the next one is right there.
    private func advance(past item: Item) {
        let position = cards.firstIndex { $0.id == item.id } ?? 0
        withAnimation {
            build()
            if !cards.isEmpty { page = cards[min(position, cards.count - 1)].id }
        }
    }

    private func showMore() {
        let before = cards.count
        withAnimation {
            build(more: true)
            if cards.count > before { page = cards[before].id }   // jump to the first new card
        }
    }

    /// An appearance is logged as `surfaced`, never as `opened` — the plan is explicit that being
    /// on screen is not evidence of being read. Counted at most once per item per day.
    private func record(_ shown: [Item], now: Date) {
        let startOfToday = Calendar(identifier: .gregorian).startOfDay(for: now)
        for item in shown where (item.lastSurfacedAt ?? .distantPast) < startOfToday {
            item.lastSurfacedAt = now
            item.surfaceCount += 1
            ctx.insert(Interaction(kind: .surfaced, item: item))
        }
    }

    /// Until midnight, not for a week. Scheduled reminders are unaffected.
    private func setAside(_ item: Item) {
        item.snoozedUntil = Brief.startOfTomorrow(after: .now)
        ctx.insert(Interaction(kind: .dismissed, item: item))
        advance(past: item)
    }
}

/// One item, one reason, and the action it is actually asking for.
struct BriefCard: View {
    @Environment(\.modelContext) private var ctx
    let item: Item
    let onSetAside: () -> Void
    let onActed: () -> Void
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
                Button("Not today", systemImage: "moon.zzz", action: onSetAside)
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
                ctx.insert(Interaction(kind: .actioned, item: item))   // acted on — not also logged as dismissed
                Task { await Reminders.sync(item) }
                onActed()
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
