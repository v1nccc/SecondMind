//
//  Brief.swift
//  SecondMind
//
//  Plan §7: an explainable heuristic for what to put in front of the person today.
//
//      score = time-sensitive relevance + rediscovery value + the user's own mark − fatigue
//
//  The context-relevance term is deliberately absent: item-level semantic relatedness isn't
//  computed yet, and the plan is explicit that an unavailable term is omitted rather than
//  guessed ("do not claim inferred topical relevance without evidence"). Every reason a card
//  gives is therefore a recorded fact — a date, a star, a gap since it was last opened.
//
//  The brief is a daily thing: urgent dates are always live, the rediscovery half is picked
//  once per calendar day and kept, and "not today" lasts until tomorrow. Fatigue decides which
//  items rotate into the capped half; it never removes an item from consideration for good.
//
//  Pure Foundation, so Checks/ can pin the behaviour.
//

import Foundation

nonisolated struct BriefSignals: Sendable {
    var category: ReminderCategory
    var isOpen: Bool
    var deadline: Date?
    var deadlineUsable: Bool          // confirmed by the user, or auto-confirmed
    var starred: Bool
    var createdAt: Date
    var lastOpenedAt: Date?
    var lastSurfacedAt: Date?
    var surfaceCount: Int
    var snoozedUntil: Date?
}

nonisolated enum Brief {
    static let horizonDays = 30       // beyond this a deadline isn't yet today's problem
    static let urgentWithinDays = 7   // inside this it always shows, whatever else scores higher
    static let maxRediscovery = 3     // the plan's 3–5 cap applies to the non-urgent half
    static let deckSize = 4           // cards at a time on Today; "Show more" adds another deck's worth

    // MARK: Today's deck

    struct Deck: Sendable {
        var cards: [Int]        // indices into the signals, in display order
        var picked: [UUID]      // everything that has entered the deck today, in order — the input next time
        var remaining: Int      // open items not yet in the deck
    }

    /// Urgent dates always show, uncapped. The rest of the deck is what was already picked today, then
    /// the best not yet shown — so a card set aside or finished makes room for the next, until nothing
    /// is left. Items already picked are never re-added: setting one aside can't bring it straight back.
    static func deck(_ signals: [BriefSignals], ids: [UUID], picked: [UUID], extra: Int = 0, now: Date = .now) -> Deck {
        let dated = urgent(signals, now: now)
        let position = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let pickedIndices = picked.compactMap { position[$0] }
        var shown = pickedIndices.filter {
            signals[$0].isOpen && !isSnoozed(signals[$0], now: now) && !isUrgent(signals[$0], now: now)
        }

        let taken = Set(dated).union(pickedIndices)
        let best = worthRevisiting(signals, excluding: taken, limit: .max, now: now)
        let candidates = best + more(signals, excluding: taken.union(best), now: now)
        let slots = max(deckSize, dated.count) + extra - dated.count - shown.count
        let next = Array(candidates.prefix(max(0, slots)))
        shown += next

        return Deck(cards: dated + shown, picked: picked + next.map { ids[$0] }, remaining: candidates.count - next.count)
    }

    /// Everything else still open, for when the scored picks run out. No score is claimed for these,
    /// so they're ordered by plain facts: a date however far off, a star, never opened, newest saved.
    static func more(_ signals: [BriefSignals], excluding taken: Set<Int> = [], now: Date = .now) -> [Int] {
        signals.indices
            .filter { !taken.contains($0) && signals[$0].isOpen && !isSnoozed(signals[$0], now: now) && !isUrgent(signals[$0], now: now) }
            .sorted { order(signals[$0], index: $0, now: now) < order(signals[$1], index: $1, now: now) }
    }

    private static func order(_ s: BriefSignals, index: Int, now: Date) -> (Int, Double, Int, Int, Double, Int) {
        let upcoming = s.deadline.flatMap { daysUntil($0, from: now) >= 0 ? $0 : nil }
        return (upcoming == nil ? 1 : 0, upcoming?.timeIntervalSince1970 ?? .greatestFiniteMagnitude,
                s.starred ? 0 : 1, s.lastOpenedAt == nil ? 0 : 1, -s.createdAt.timeIntervalSince1970, index)
    }

    // MARK: Selection

    /// Urgent dates first (soonest first), then the best few worth revisiting.
    /// Urgent items are not subject to the cap — a ranking must never hide a closing date.
    static func select(_ signals: [BriefSignals], now: Date = .now) -> [Int] {
        let dated = urgent(signals, now: now)
        return dated + worthRevisiting(signals, excluding: Set(dated), now: now)
    }

    static func urgent(_ signals: [BriefSignals], now: Date = .now) -> [Int] {
        signals.indices
            .filter { isUrgent(signals[$0], now: now) }
            .sorted { (signals[$0].deadline ?? .distantFuture, $0) < (signals[$1].deadline ?? .distantFuture, $1) }
    }

    /// The capped half. Fatigue orders it, so recently shown items give way to others — but an
    /// eligible item is never scored out of existence: with few candidates, it simply shows again.
    static func worthRevisiting(_ signals: [BriefSignals], excluding taken: Set<Int> = [],
                                limit: Int = maxRediscovery, now: Date = .now) -> [Int] {
        Array(signals.indices
            .filter { !taken.contains($0) && isEligible(signals[$0], now: now) && !isUrgent(signals[$0], now: now) }
            .sorted { (raw(signals[$0], now: now), -$0) > (raw(signals[$1], now: now), -$1) }
            .prefix(limit))
    }

    static func isUrgent(_ s: BriefSignals, now: Date) -> Bool {
        guard s.isOpen, !isSnoozed(s, now: now), s.deadlineUsable, let deadline = s.deadline else { return false }
        let days = daysUntil(deadline, from: now)
        return days >= 0 && days <= urgentWithinDays
    }

    /// Has a reason to be here at all: a date in range, time enough to be worth rediscovering, or a star.
    static func isEligible(_ s: BriefSignals, now: Date) -> Bool {
        guard s.isOpen, !isSnoozed(s, now: now) else { return false }
        return timeSensitive(s, now: now) > 0 || rediscovery(s, now: now) > 0 || s.starred
    }

    static func isSnoozed(_ s: BriefSignals, now: Date) -> Bool {
        (s.snoozedUntil ?? .distantPast) > now
    }

    // MARK: Score

    static func score(_ s: BriefSignals, now: Date = .now) -> Double {
        guard s.isOpen, !isSnoozed(s, now: now) else { return 0 }
        return max(0, raw(s, now: now))
    }

    /// Unclamped, for ordering: two worn-out items still need an order between them.
    private static func raw(_ s: BriefSignals, now: Date) -> Double {
        timeSensitive(s, now: now) + rediscovery(s, now: now) + (s.starred ? 10 : 0) - fatigue(s, now: now)
    }

    /// Rises as the date approaches. An unconfirmed date still counts, at less than half weight —
    /// enough to ask for a look, never enough to outrank a date the person confirmed.
    static func timeSensitive(_ s: BriefSignals, now: Date) -> Double {
        guard let deadline = s.deadline else { return 0 }
        let days = daysUntil(deadline, from: now)
        guard days >= 0, days <= horizonDays else { return 0 }
        let closeness = Double(horizonDays - days) / Double(horizonDays)
        return (s.deadlineUsable ? 60 : 25) * closeness
    }

    /// Older material that hasn't been revisited. Age alone is not enough — the plan says so —
    /// so nothing counts until a fortnight has passed.
    static func rediscovery(_ s: BriefSignals, now: Date) -> Double {
        let rested = daysSince(s.lastOpenedAt ?? s.createdAt, now: now)
        guard rested >= 14 else { return 0 }
        return min(12, 4 + Double(rested) / 30 * 8) + (s.lastOpenedAt == nil ? 3 : 0)
    }

    /// Repetition after a recent appearance, dismissal, or action.
    static func fatigue(_ s: BriefSignals, now: Date) -> Double {
        var fatigue = Double(min(s.surfaceCount, 6)) * 1.5
        if let surfaced = s.lastSurfacedAt {
            fatigue += max(0, 12 - Double(daysSince(surfaced, now: now)) * 4)
        }
        return fatigue
    }

    // MARK: Reason — always a recorded fact, never an inference

    static func reason(_ s: BriefSignals, now: Date = .now) -> String {
        if let deadline = s.deadline, s.deadlineUsable {
            let days = daysUntil(deadline, from: now)
            return days >= 0 ? s.category.body(daysLeft: days) : "The date has passed"
        }
        if s.deadline != nil { return "Has a date you haven't confirmed" }
        if s.starred { return "You starred this" }
        guard let opened = s.lastOpenedAt else { return "Saved but not opened yet" }
        let rested = daysSince(opened, now: now)
        if rested >= 14 { return "Not opened in \(rested) days" }
        switch daysSince(s.createdAt, now: now) {
        case 0: return "Saved today"
        case 1: return "Saved yesterday"
        case let days: return "Saved \(days) days ago"
        }
    }

    // MARK: Calendar days, not elapsed hours

    static func daysUntil(_ date: Date, from now: Date) -> Int {
        let cal = Calendar(identifier: .gregorian)
        return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 0
    }

    static func daysSince(_ date: Date, now: Date) -> Int {
        max(0, -daysUntil(date, from: now))
    }

    /// "Not today" ends at midnight, not after a fixed number of hours.
    static func startOfTomorrow(after now: Date) -> Date {
        let cal = Calendar(identifier: .gregorian)
        return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
    }

    static func dayKey(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// Today's deck, kept for the calendar day so it doesn't reshuffle every time the tab opens.
/// `morning` is how many were picked at the first look of the day — what Reset returns to.
nonisolated enum BriefStore {
    private static var defaults: UserDefaults { ReminderSettings.defaults }

    static var day: String? { defaults.string(forKey: "brief.day") }
    static var morning: Int { defaults.integer(forKey: "brief.morning") }
    static var extra: Int { defaults.integer(forKey: "brief.extra") }

    static var ids: [UUID] {
        (defaults.stringArray(forKey: "brief.ids") ?? []).compactMap(UUID.init(uuidString:))
    }

    static func save(day: String, ids: [UUID], morning: Int, extra: Int) {
        defaults.set(day, forKey: "brief.day")
        defaults.set(ids.map(\.uuidString), forKey: "brief.ids")
        defaults.set(morning, forKey: "brief.morning")
        defaults.set(extra, forKey: "brief.extra")
    }
}
