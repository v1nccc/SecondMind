//
//  Processor.swift
//  SecondMind
//
//  Drains the share-extension inbox, then walks captures through
//  normalize → detect → chunk → ready. Serial and resumable: status is
//  checkpointed before each stage, and an interrupted `.processing` capture is
//  simply picked up again next run. No AFM here — that is build step 5.
//

import Foundation
import SwiftData
import LinkPresentation

@Observable
final class Processor {
    static let shared = Processor()
    static let maxAttempts = 3
    static let ocrLanguages: [Locale.Language] = [.init(identifier: "en"), .init(identifier: "id")]

    private(set) var isRunning = false
    private(set) var lastEnrichmentSummary: String?   // what the shared session cost and reused (§9)
    private var forced = Set<UUID>()   // items whose next enrichment skips the language pre-check

    enum Stage { case baseline, full }   // baseline: OCR/fetch, detect, chunk, index — fits a 30 s refresh

    func run(in ctx: ModelContext, stage: Stage = .full) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        // One-time re-index when what's stored for search changed (not in a 30-second background refresh).
        if stage == .full { await Indexer.upgradeIfNeeded(in: ctx) }

        CaptureStore.drainInbox(in: ctx)

        let all = (try? ctx.fetch(FetchDescriptor<Capture>(sortBy: [SortDescriptor(\.capturedAt)]))) ?? []
        // ponytail: fetch-all + filter; a predicate on the enum when the corpus outgrows a few thousand
        let queue = all.filter {
            switch $0.processingStatus {
            case .pending: true
            case .processing, .failed: $0.processingAttempts < Self.maxAttempts
            default: false
            }
        }
        for capture in queue {
            if Task.isCancelled || ProcessInfo.processInfo.thermalState == .critical { break }  // ponytail: bail; backoff once measured (§9)
            await process(capture, in: ctx)
            try? ctx.save()
        }
        guard stage == .full, !Task.isCancelled else { return }

        await embedMissing(in: ctx)         // semantic index; missing vectors never block search
        await enrichPending(all, in: ctx)   // optional; baseline above never waits for it
        await Reminders.syncAll(in: ctx)    // past reminders roll off; setting changes apply
    }

    /// Embeds every chunk without a vector — new ones from this run and older captures alike.
    private func embedMissing(in ctx: ModelContext) async {
        let chunks = (try? ctx.fetch(FetchDescriptor<Chunk>(predicate: #Predicate { $0.embedding == nil }))) ?? []
        guard !chunks.isEmpty, await Embedder.shared.prepare() else { return }
        for chunk in chunks {
            if Task.isCancelled || ProcessInfo.processInfo.thermalState == .critical { break }
            if let v = await Embedder.shared.vector(for: chunk.text) {
                chunk.embedding = v.data
                chunk.embeddingVersion = Embedder.version   // ponytail: bump + Rebuild index re-embeds when the encoder changes
            }
        }
        try? ctx.save()
    }

    func retry(_ capture: Capture, in ctx: ModelContext) async {
        capture.processingAttempts = 0
        capture.processingStatus = .pending
        await run(in: ctx)
    }

    func reEnrich(_ item: Item, in ctx: ModelContext) async {
        for c in item.captures {
            c.enrichmentAttempts = 0
            c.enrichmentStatus = .notRequested
        }
        forced.insert(item.id)
        await run(in: ctx)
    }

    // MARK: - AFM enrichment (build step 5)

    /// Capability-routed. Unavailable/deferred states are recorded, not retried against the model;
    /// real attempts are bounded. A capture that is ready to search stays ready whatever happens here.
    private func enrichPending(_ captures: [Capture], in ctx: ModelContext) async {
        // Everything not yet enriched, whether or not the user ever opened it. Unavailable items are
        // re-checked every run (a pack or a setting may have changed); failed ones retry up to the cap.
        let wanting = captures.filter {
            $0.processingStatus == .ready
                && [.notRequested, .pending, .unavailable, .failed].contains($0.enrichmentStatus)
                && ($0.enrichmentAttempts ?? 0) < Enricher.maxAttempts
        }
        guard !wanting.isEmpty else { return }

        switch Enricher.route() {
        case .unavailable(let why):
            wanting.forEach { $0.enrichmentStatus = .unavailable; $0.enrichmentNote = why }
            try? ctx.save()
            return
        case .deferred(let why):
            wanting.forEach { $0.enrichmentStatus = .pending; $0.enrichmentNote = why }
            try? ctx.save()
            return
        case .go:
            break
        }

        let batch = Enricher.Batch()   // one session for the whole run: instructions sent once
        var seen = Set<UUID>()
        for item in wanting.compactMap(\.item) where seen.insert(item.id).inserted {
            if Task.isCancelled || ProcessInfo.processInfo.thermalState == .critical { break }
            let targets = item.captures.filter { $0.processingStatus == .ready }
            for c in targets {
                c.enrichmentStatus = .pending
                c.enrichmentAttempts = (c.enrichmentAttempts ?? 0) + 1
            }
            try? ctx.save()

            let force = forced.remove(item.id) != nil
            let context = Indexer.related(to: item, in: ctx)   // metadata-only RAG context
            let (status, note) = await Enricher.enrich(item, context: context, batch: batch, skippingLanguageCheck: force, in: ctx)
            for c in targets {
                c.enrichmentStatus = status
                c.enrichmentNote = note
                // "Unavailable" never called the model — don't let it burn the retry budget.
                if status == .unavailable { c.enrichmentAttempts = max(0, (c.enrichmentAttempts ?? 1) - 1) }
            }
            if status == .enriched { await Indexer.reindex(item) }
            try? ctx.save()
        }
        if let summary = batch.summary { lastEnrichmentSummary = summary }
    }

    private func process(_ c: Capture, in ctx: ModelContext) async {
        c.processingStatus = .processing
        c.processingAttempts += 1
        try? ctx.save()

        do {
            switch c.kind {
            case .typedText:
                break
            case .screenshot:
                guard let name = c.assetFilename else { throw ProcessingError.missingAsset }
                if c.editedAt == nil {   // a hand-corrected OCR text is the user's; don't overwrite it
                    let out = try await OCR.recognize(imageURL: AppGroup.assets.appending(path: name),
                                                      languages: Self.ocrLanguages,
                                                      filterChrome: ScreenNoise.isEnabled)
                    replaceText(of: c, with: out.text)
                    c.regions = out.regions
                    c.filteredLineCount = out.filteredLines
                }
            case .link:
                await fetchMetadata(for: c)   // the URL is already searchable; metadata is a bonus
            case .file:
                c.processingStatus = .unsupported
                return
            }

            c.detectedFields = await Detector.run(c.rawText, captureID: c.id, revision: c.sourceRevision)
            c.detectorVersion = Detector.version
            rebuildChunks(of: c, in: ctx)
            if let item = c.item {
                refresh(item)
                if c.contentOrigin == .userAuthored { Self.applyStatedDeadline(item, from: c) }
                await Indexer.reindex(item)
            }

            c.lastProcessingError = nil
            let empty = c.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            c.processingStatus = empty ? .needsReview : .ready
        } catch {
            c.processingStatus = .failed
            c.lastProcessingError = error.localizedDescription
        }
    }

    /// Replacing the text invalidates every reference written against the old revision.
    private func replaceText(of c: Capture, with text: String) {
        guard text != c.rawText else { return }
        c.rawText = text
        c.sourceRevision += 1
    }

    private func fetchMetadata(for c: Capture) async {
        guard let url = c.sourceURL, c.fetchStatus == .pending || c.fetchStatus == .failed else { return }
        c.fetchAttempts += 1
        c.lastFetchAt = .now
        let provider = LPMetadataProvider()
        provider.timeout = 10
        do {
            let md = try await provider.startFetchingMetadata(for: url)
            c.sourceTitle = md.title
            c.canonicalURL = md.url
            c.fetchStatus = .metadataOnly
            replaceText(of: c, with: [md.title, url.absoluteString].compactMap { $0 }.joined(separator: "\n"))
        } catch {
            c.fetchStatus = .failed
        }
    }

    private func rebuildChunks(of c: Capture, in ctx: ModelContext) {
        c.chunks.forEach { ctx.delete($0) }
        c.chunks = Chunker.split(c.rawText).enumerated().map { i, p in
            var ref = SourceReference(captureID: c.id, sourceRevision: c.sourceRevision,
                                      utf16Offset: p.utf16Offset, utf16Length: p.utf16Length)
            ref.box = c.regions
                .filter { NSIntersectionRange($0.nsRange, ref.nsRange).length > 0 }
                .map(\.box)
                .reduce(NormalizedBox?.none) { $0?.union($1) ?? $1 }
            let chunk = Chunk(ordinal: i, text: p.text, sourceReferences: [ref])
            ctx.insert(chunk)
            return chunk
        }
    }

    /// A date the user wrote in their own note is their statement, not a detector guess (plan §4:
    /// user confirmation). Exactly one date in the note and no user-set deadline → confirmed deadline,
    /// anchored at capture time, which is justified for a freshly authored note. Two dates → left for review.
    static func applyStatedDeadline(_ item: Item, from note: Capture) {
        guard item.fieldProvenance["deadline"]?.origin != .user else { return }
        // Same discrimination as enrichment: a date the note only cites as "posted 14 Sept" is not a deadline.
        let dates = Enricher.dateCandidates(in: [note]).filter { $0.field.proposedDate != nil }
        guard dates.count == 1, let field = dates.first?.field else { return }
        item.deadline = field.proposedDate
        item.deadlineExpression = field.text
        item.deadlineEvidence = field.reference
        item.deadlineTimeZoneID = field.timeZoneID
        item.deadlineAnchor = note.capturedAt
        item.deadlineResolution = .confirmed
        item.fieldProvenance["deadline"] = FieldProvenance(origin: .user, evidence: field.reference, validation: .confirmed)
        item.updatedAt = .now
    }

    /// Source-derived title (page metadata, else first line). Only replaces another
    /// source-derived title — never a user's or the model's (provenance ladder: rule < model < user).
    func refresh(_ item: Item) {
        let captures = item.captures.sorted { $0.capturedAt < $1.capturedAt }
        let origin = item.fieldProvenance["title"]?.origin
        if origin == nil || origin == .rule || origin == .sourceMetadata {
            if let t = captures.lazy.compactMap(\.sourceTitle).first(where: { !$0.isEmpty }) {
                item.title = t
                item.fieldProvenance["title"] = FieldProvenance(origin: .sourceMetadata)
            } else if let c = captures.first(where: { !$0.rawText.isEmpty }), let line = CaptureStore.firstLine(c.rawText) {
                item.title = line.text
                item.fieldProvenance["title"] = FieldProvenance(
                    origin: .rule,
                    evidence: SourceReference(captureID: c.id, sourceRevision: c.sourceRevision,
                                              utf16Offset: line.range.location, utf16Length: line.range.length))
            }
        }
        item.searchText = captures.map(\.rawText).joined(separator: "\n\n")
        item.updatedAt = .now
    }
}

enum ProcessingError: LocalizedError {
    case missingAsset
    var errorDescription: String? { "The original file is missing." }
}
