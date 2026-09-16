//
//  CaptureStore.swift
//  SecondMind
//
//  Raw capture persists first. Nothing here runs OCR, fetches, or models.
//

import Foundation
import SwiftData

enum CaptureStore {
    @discardableResult
    static func addText(_ text: String, origin: ContentOrigin, to item: Item? = nil,
                        id: UUID = UUID(), capturedAt: Date = .now, in ctx: ModelContext) -> Capture {
        let c = Capture(id: id, capturedAt: capturedAt, kind: .typedText, contentOrigin: origin, rawText: text)
        attach(c, to: item, title: firstLine(text)?.text ?? "Note", in: ctx)
        return c
    }

    @discardableResult
    static func addLink(_ url: URL, to item: Item? = nil,
                        id: UUID = UUID(), capturedAt: Date = .now, in ctx: ModelContext) -> Capture {
        let c = Capture(id: id, capturedAt: capturedAt, kind: .link, contentOrigin: .imported,
                        rawText: url.absoluteString, sourceURL: url)
        attach(c, to: item, title: url.host() ?? url.absoluteString, in: ctx)
        return c
    }

    @discardableResult
    static func addScreenshot(_ data: Data, ext: String, to item: Item? = nil,
                              id: UUID = UUID(), capturedAt: Date = .now, in ctx: ModelContext) throws -> Capture {
        let name = try InboxEntry.storeAsset(data, ext: ext, id: id)
        return addAsset(name, kind: .screenshot, to: item, id: id, capturedAt: capturedAt, in: ctx)
    }

    @discardableResult
    static func addAsset(_ filename: String?, kind: CaptureKind, to item: Item? = nil,
                         id: UUID = UUID(), capturedAt: Date = .now, in ctx: ModelContext) -> Capture {
        let c = Capture(id: id, capturedAt: capturedAt, kind: kind, contentOrigin: .imported, assetFilename: filename)
        attach(c, to: item, title: kind == .screenshot ? "Screenshot" : "File", in: ctx)
        return c
    }

    /// Idempotent: an inbox entry whose capture already exists is just removed.
    /// The file is removed only after a successful save, so a crash can't lose it.
    static func drainInbox(in ctx: ModelContext) {
        for e in InboxEntry.pending() {
            if !exists(e.id, in: ctx) {
                var created: Capture?
                switch e.kind {
                case .typedText:
                    // A note shared alongside a link or image is the user's own context for it.
                    if let parent = e.attachTo, let item = item(ofCapture: parent, in: ctx) {
                        created = addText(e.text ?? "", origin: .userAuthored, to: item, id: e.id, capturedAt: e.capturedAt, in: ctx)
                    } else {
                        created = addText(e.text ?? "", origin: .unknown, id: e.id, capturedAt: e.capturedAt, in: ctx)
                    }
                case .link: if let url = e.url { created = addLink(url, id: e.id, capturedAt: e.capturedAt, in: ctx) }
                case .screenshot: created = addAsset(e.assetFilename, kind: .screenshot, id: e.id, capturedAt: e.capturedAt, in: ctx)
                case .file: created = addAsset(e.assetFilename, kind: .file, id: e.id, capturedAt: e.capturedAt, in: ctx)
                }
                if e.starred, let item = created?.item { item.starredAt = .now }
            }
            if (try? ctx.save()) != nil { e.remove() }
        }
    }

    // MARK: Editing sources — every change bumps `sourceRevision` so stale evidence can't point at new text.

    static func updateText(_ c: Capture, _ text: String) {
        guard text != c.rawText else { return }
        c.rawText = text
        c.sourceRevision += 1
        c.editedAt = .now
    }

    static func updateLink(_ c: Capture, url: URL) {
        c.sourceURL = url
        c.canonicalURL = nil
        c.sourceTitle = nil
        c.rawText = url.absoluteString
        c.sourceRevision += 1
        c.editedAt = nil
        c.fetchStatus = .pending
        c.fetchAttempts = 0
    }

    /// New image → new file, OCR runs again (a previous hand-correction no longer applies).
    static func replaceAsset(_ c: Capture, data: Data, ext: String, in ctx: ModelContext) {
        if let old = c.assetFilename {
            try? FileManager.default.removeItem(at: AppGroup.assets.appending(path: old))
        }
        c.assetFilename = try? InboxEntry.storeAsset(data, ext: ext, id: UUID())
        c.regions = []
        c.editedAt = nil
        reprocess(c, in: ctx)
    }

    /// Re-runs the baseline (OCR / fetch, detection, chunks, index) for this capture.
    /// Enrichment is left alone — the UI asks the user whether to re-enrich.
    static func reprocess(_ c: Capture, in ctx: ModelContext) {
        c.processingStatus = .pending
        c.processingAttempts = 0
        c.lastProcessingError = nil
        try? ctx.save()
    }

    /// After a capability change (a translation pack arrived), let the next run retry what was unavailable.
    static func requeueUnavailableEnrichment(in ctx: ModelContext) {
        let captures = (try? ctx.fetch(FetchDescriptor<Capture>())) ?? []
        for c in captures where c.enrichmentStatus == .unavailable {
            c.enrichmentStatus = .notRequested
            c.enrichmentAttempts = 0
        }
        try? ctx.save()
    }

    /// Removes one capture from an item that has others; the item and its other evidence stay.
    static func deleteCapture(_ c: Capture, in ctx: ModelContext) {
        guard let item = c.item, item.captures.count > 1 else { return }
        if let name = c.assetFilename {
            try? FileManager.default.removeItem(at: AppGroup.assets.appending(path: name))
        }
        ctx.delete(c)
        try? ctx.save()
        Processor.shared.refresh(item)
        Task { await Indexer.reindex(item) }
    }

    static func delete(_ item: Item, in ctx: ModelContext) {
        for name in item.captures.compactMap(\.assetFilename) {
            try? FileManager.default.removeItem(at: AppGroup.assets.appending(path: name))
        }
        Indexer.remove(item.id)
        Reminders.cancel(item)
        ctx.delete(item)
    }

    /// First nonempty line with its UTF-16 range — the rule-based title and its evidence.
    static func firstLine(_ text: String) -> (text: String, range: NSRange)? {
        let ns = text as NSString
        var found: (String, NSRange)?
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines]) { sub, r, _, stop in
            let t = (sub ?? "").trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { found = (String(t.prefix(80)), r); stop.pointee = true }
        }
        return found
    }

    private static func attach(_ c: Capture, to item: Item?, title: String, in ctx: ModelContext) {
        let target = item ?? { let i = Item(title: title); ctx.insert(i); return i }()
        ctx.insert(c)
        c.item = target
        target.updatedAt = .now
    }

    private static func item(ofCapture id: UUID, in ctx: ModelContext) -> Item? {
        let d = FetchDescriptor<Capture>(predicate: #Predicate { $0.id == id })
        return (try? ctx.fetch(d))?.first?.item
    }

    private static func exists(_ id: UUID, in ctx: ModelContext) -> Bool {
        let d = FetchDescriptor<Capture>(predicate: #Predicate { $0.id == id })
        return ((try? ctx.fetchCount(d)) ?? 0) > 0
    }
}
