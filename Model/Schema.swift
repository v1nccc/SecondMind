//
//  Schema.swift
//  SecondMind
//
//  Plan §3: raw capture, extracted meaning, and retrieval chunks are separate.
//  Fields not used yet stay nil; adding optionals later is a lightweight migration.
//

import Foundation
import SwiftData

enum ItemType: String, Codable { case unknown, opportunity, idea, reference, task, contact, other }
enum OpportunityKind: String, Codable, CaseIterable { case job, internship, scholarship, grant, competition, event, other }
enum ItemStatus: String, Codable { case active, done, dismissed, archived }
enum ApplicationState: String, Codable { case unknown, notApplied, applied, interviewing, accepted, rejected }
enum DateRole: String, Codable { case applicationClose, eventStart, other }
enum DateResolution: String, Codable { case absent, needsReview, resolved, confirmed }
enum CaptureKind: String, Codable { case typedText, link, screenshot, file }
enum ContentOrigin: String, Codable { case userAuthored, imported, unknown }
enum ProcessingStatus: String, Codable { case pending, processing, ready, needsReview, unsupported, failed }
enum EnrichmentStatus: String, Codable { case notRequested, pending, enriched, unavailable, failed }
enum FetchStatus: String, Codable { case notApplicable, pending, metadataOnly, fullText, failed, blocked }
enum EntityKind: String, Codable { case company, person, org, topic }
enum InteractionKind: String, Codable { case surfaced, opened, dismissed, actioned, foundViaSearch }

@Model
final class Item {
    @Attribute(.unique) var id: UUID
    var createdAt: Date
    var updatedAt: Date

    var type: ItemType
    var opportunityKind: OpportunityKind?           // only meaningful when type == .opportunity
    var suggestedRelations: [SuggestedRelation]?    // model-proposed links to other items
    var title: String
    var summary: String?                 // absent without successful enrichment
    var searchText: String               // derived index material, never the only evidence
    var extractorVersion: Int?
    var enrichmentLanguage: String?      // "id→en" when the model read a translation, else nil
    var fieldProvenance: [String: FieldProvenance]

    // Primary actionable deadline; other dates stay in the source.
    var deadlineExpression: String?
    var deadline: Date?
    var deadlineRole: DateRole?
    var deadlineEvidence: SourceReference?
    var deadlineAnchor: Date?
    var deadlineTimeZoneID: String?
    var deadlineResolution: DateResolution
    var actionRequired: String?

    var status: ItemStatus
    var applicationState: ApplicationState
    var progressUpdatedAt: Date?         // last user progress change (Today/fatigue input, §7)
    var notificationIDs: [String]?       // pending reminder identifiers we own

    var contextEmbedding: Data?
    var contextEmbeddingVersion: Int?

    var starredAt: Date?                 // the user marked this as one that matters; nil = not starred
    var snoozedUntil: Date?              // kept out of Today until then; scheduled reminders still fire
    var lastSurfacedAt: Date?
    var lastOpenedAt: Date?
    var surfaceCount: Int

    @Relationship(deleteRule: .cascade, inverse: \Capture.item) var captures: [Capture]
    @Relationship(inverse: \Entity.items) var entities: [Entity]
    @Relationship(deleteRule: .cascade, inverse: \Interaction.item) var interactions: [Interaction]

    init(title: String) {
        id = UUID()
        createdAt = .now
        updatedAt = .now
        type = .unknown
        self.title = title
        searchText = ""
        fieldProvenance = [:]
        deadlineResolution = .absent
        status = .active
        applicationState = .unknown
        surfaceCount = 0
        captures = []
        entities = []
        interactions = []
    }
}

@Model
final class Capture {
    @Attribute(.unique) var id: UUID
    var capturedAt: Date
    var kind: CaptureKind
    var contentOrigin: ContentOrigin
    var rawText: String                  // typed / OCR / page text
    var sourceRevision: Int              // bumps whenever rawText is replaced; evidence is keyed to it
    var sourceTitle: String?             // page metadata title, when a fetch provided one
    var sourcePublishedAt: Date?
    var sourceURL: URL?
    var assetFilename: String?           // in AppGroup.assets
    var item: Item?

    var processingStatus: ProcessingStatus
    var processingAttempts: Int
    var lastProcessingError: String?
    var detectedFields: [DetectedField]
    var detectorVersion: Int?
    var regions: [TextRegion]            // OCR line locations
    var filteredLineCount: Int?          // interface chrome dropped by the last OCR pass
    var enrichmentStatus: EnrichmentStatus
    var enrichmentAttempts: Int?         // optional: added after first store; lightweight migration
    var enrichmentNote: String?          // why enrichment is unavailable / failed, for the UI
    var editedAt: Date?                  // user corrected rawText by hand; OCR must not overwrite it
    var derivedFrom: UUID?               // a picture read from this item's linked page (the link capture's id)

    var canonicalURL: URL?
    var fetchStatus: FetchStatus
    var fetchAttempts: Int
    var lastFetchAt: Date?

    @Relationship(deleteRule: .cascade, inverse: \Chunk.capture) var chunks: [Chunk]

    init(id: UUID = UUID(), capturedAt: Date = .now, kind: CaptureKind, contentOrigin: ContentOrigin,
         rawText: String = "", sourceURL: URL? = nil, assetFilename: String? = nil) {
        self.id = id
        self.capturedAt = capturedAt
        self.kind = kind
        self.contentOrigin = contentOrigin
        self.rawText = rawText
        self.sourceURL = sourceURL
        self.assetFilename = assetFilename
        sourceRevision = 1
        processingStatus = .pending
        processingAttempts = 0
        detectedFields = []
        regions = []
        enrichmentStatus = .notRequested
        fetchStatus = kind == .link ? .pending : .notApplicable
        fetchAttempts = 0
        chunks = []
    }
}

@Model
final class Chunk {
    @Attribute(.unique) var id: UUID
    var ordinal: Int
    var text: String
    var sourceReferences: [SourceReference]
    var embedding: Data?
    var embeddingVersion: Int?
    var capture: Capture?

    init(ordinal: Int, text: String, sourceReferences: [SourceReference]) {
        id = UUID()
        self.ordinal = ordinal
        self.text = text
        self.sourceReferences = sourceReferences
    }
}

@Model
final class Entity {
    @Attribute(.unique) var id: UUID
    var displayName: String
    var normalizedName: String
    var aliases: [String]?               // other verbatim names seen in sources, lowercased
    var kind: EntityKind
    var items: [Item]

    init(displayName: String, kind: EntityKind) {
        id = UUID()
        self.displayName = displayName
        normalizedName = displayName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        self.kind = kind
        items = []
    }
}

@Model
final class Interaction {
    @Attribute(.unique) var id: UUID
    var timestamp: Date
    var kind: InteractionKind
    var item: Item?

    init(kind: InteractionKind, item: Item) {
        id = UUID()
        timestamp = .now
        self.kind = kind
        self.item = item
    }
}
