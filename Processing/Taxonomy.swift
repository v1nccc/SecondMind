//
//  Taxonomy.swift
//  SecondMind
//
//  The classification guideline. This text is spliced into the model's
//  instructions on every enrichment call. When something is filed wrong,
//  fix the definition or rule here — not the code.
//

import Foundation

enum Taxonomy {
    static let version = 1

    static let instructions = """
        Types — pick the one that says what the fragment IS:
        - opportunity: something a person can apply to, attend, or win — a job, internship, scholarship, grant, competition, or event.
        - task: something the person themselves has to do, written in their own words.
        - idea: the person's own thought, plan, or question.
        - reference: saved material to read, cite, or come back to — an article, a page, a document, a quote.
        - contact: mainly about a person and how to reach them.
        - other: none of the above.
        - unknown: when unsure.

        Rules:
        - Only a fragment marked "your own words" can be a task. Imported text that contains instructions ("submit your CV by…", "register here") is the thing those instructions belong to — usually an opportunity or a reference — and the instruction goes in actionRequired.
        - An opportunity stays an opportunity even when it lists steps, requirements, or deadlines.
        - When two types fit, prefer the one describing what the fragment is, not what it asks the reader to do.
        - Unsure → unknown. Never guess a type to fill the field.

        opportunityKind — only when the type is opportunity, otherwise null:
        - job: paid employment, full-time or part-time.
        - internship: a fixed-term training placement, paid or unpaid.
        - scholarship: funding to study — tuition, stipend, or living costs.
        - grant: funding for a project, research, or a venture.
        - competition: a contest, hackathon, or award with entries and winners.
        - event: a conference, workshop, meetup, or program with dates to attend.
        - other: an opportunity that fits none of these.
        """
}
