//
//  ResultFacts.swift
//  SecondMind
//
//  Exact facts about a set of search results — what kinds of things are there, how their dates
//  spread out, how far along the person is — computed from recorded fields, never generated.
//
//  Counting and ordering dates are precisely where an on-device model goes wrong, and a wrong
//  "earliest deadline" does real harm. So these are computed here, shown as-is, and handed to the
//  model as ground truth for the written overview (plan §5 step 6, §8.3).
//  Pure Foundation, so Checks/ can pin them.
//

import Foundation

/// One result, reduced to the fields facts are computed from. Labels come from the app so this
/// file doesn't depend on the data model.
nonisolated struct FactInput: Sendable {
    var id: UUID
    var title: String
    var typeSingular: String
    var typePlural: String
    var kindSingular: String?        // opportunities only
    var kindPlural: String?
    var isOpportunity: Bool
    var deadline: Date?
    var deadlineConfirmed: Bool      // confirmed by the user or auto-confirmed
    var applied: Bool                // applied, or further along
    var starred: Bool
    var entities: [String]
}

nonisolated struct ResultFacts: Sendable {
    struct Count: Hashable, Sendable {
        var singular: String
        var plural: String
        var count: Int
        var text: String { "\(count) \((count == 1 ? singular : plural).lowercased())" }
    }

    struct Dated: Hashable, Sendable, Identifiable {
        var id: UUID
        var title: String
        var kind: String?
        var date: Date
        var daysLeft: Int
        var confirmed: Bool
    }

    var total = 0
    var types: [Count] = []
    var kinds: [Count] = []          // within opportunities
    var upcoming: [Dated] = []       // today or later, soonest first
    var passed = 0
    var opportunities = 0
    var applied = 0
    var starred = 0
    var mentioned: [Count] = []      // named things across results, most frequent first

    var earliest: Dated? { upcoming.first }
    var latest: Dated? { upcoming.count > 1 ? upcoming.last : nil }
    var withinWeek: Int { upcoming.filter { $0.daysLeft <= 7 }.count }
    var unconfirmed: Int { upcoming.filter { !$0.confirmed }.count }

    static let maxMentioned = 6

    static func compute(_ inputs: [FactInput], now: Date = .now) -> ResultFacts {
        var f = ResultFacts()
        f.total = inputs.count
        f.types = tally(inputs.map { ($0.typeSingular, $0.typePlural) })
        f.kinds = tally(inputs.compactMap { i in i.isOpportunity ? i.kindSingular.map { ($0, i.kindPlural ?? $0) } : nil })
        f.opportunities = inputs.filter(\.isOpportunity).count
        f.applied = inputs.filter { $0.isOpportunity && $0.applied }.count
        f.starred = inputs.filter(\.starred).count

        for input in inputs {
            guard let date = input.deadline else { continue }
            let days = daysUntil(date, from: now)
            if days < 0 {
                f.passed += 1
            } else {
                f.upcoming.append(Dated(id: input.id, title: input.title, kind: input.kindSingular,
                                        date: date, daysLeft: days, confirmed: input.deadlineConfirmed))
            }
        }
        f.upcoming.sort { ($0.date, $0.title) < ($1.date, $1.title) }

        // Each item counts a name once; spelling is taken from its first appearance.
        var spelling: [String: String] = [:]
        var names: [(String, String)] = []
        for input in inputs {
            for key in Set(input.entities.map { $0.lowercased() }) {
                let shown = spelling[key] ?? input.entities.first { $0.lowercased() == key } ?? key
                spelling[key] = shown
                names.append((shown, shown))
            }
        }
        f.mentioned = Array(tally(names).prefix(maxMentioned))
        return f
    }

    /// The same facts as text, for the model. Every number and date the overview may use is here,
    /// which is what lets the overview check reject any it invents.
    var prompt: String {
        var lines = ["Facts computed exactly from all \(total) results. They are ground truth: copy numbers and dates from them as written."]
        lines.append("- What's here: " + types.map(\.text).joined(separator: ", "))
        if !kinds.isEmpty {
            lines.append("- Opportunities by kind: " + kinds.map(\.text).joined(separator: ", "))
        }
        if let first = earliest {
            var dates = "- Dates: \(upcoming.count) upcoming, \(withinWeek) within 7 days. "
            dates += "Earliest: \"\(first.title)\" on \(Self.dateText(first.date)) (\(Self.when(first.daysLeft)))."
            if let last = latest {
                dates += " Latest: \"\(last.title)\" on \(Self.dateText(last.date)) (\(Self.when(last.daysLeft)))."
            }
            if unconfirmed > 0 { dates += " \(unconfirmed) of these dates not yet confirmed." }
            lines.append(dates)
        } else {
            lines.append("- Dates: none upcoming.")
        }
        if passed > 0 { lines.append("- Dates already passed: \(passed)") }
        if opportunities > 0 { lines.append("- Progress: applied to \(applied) of \(opportunities) opportunities") }
        if starred > 0 { lines.append("- Starred by the person: \(starred)") }
        if !mentioned.isEmpty {
            lines.append("- Named most often: " + mentioned.map { "\($0.singular) (\($0.count))" }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Helpers

    private static func tally(_ labels: [(String, String)]) -> [Count] {
        var counts: [String: Count] = [:]
        for (singular, plural) in labels {
            counts[singular, default: Count(singular: singular, plural: plural, count: 0)].count += 1
        }
        return counts.values.sorted { ($1.count, $0.singular) < ($0.count, $1.singular) }
    }

    static func daysUntil(_ date: Date, from now: Date) -> Int {
        let cal = Calendar(identifier: .gregorian)
        return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 0
    }

    static func when(_ days: Int) -> String {
        switch days {
        case 0: "today"
        case 1: "in 1 day"
        default: "in \(days) days"
        }
    }

    /// Unambiguous and detectable: weekday, day, full month, year.
    static func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "EEEE d MMMM yyyy"
        return f.string(from: date)
    }
}
