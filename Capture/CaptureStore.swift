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
                switch e.kind {
                case .typedText: addText(e.text ?? "", origin: .unknown, id: e.id, capturedAt: e.capturedAt, in: ctx)
                case .link: if let url = e.url { addLink(url, id: e.id, capturedAt: e.capturedAt, in: ctx) }
                case .screenshot: addAsset(e.assetFilename, kind: .screenshot, id: e.id, capturedAt: e.capturedAt, in: ctx)
                case .file: addAsset(e.assetFilename, kind: .file, id: e.id, capturedAt: e.capturedAt, in: ctx)
                }
            }
            if (try? ctx.save()) != nil { e.remove() }
        }
    }

    static func delete(_ item: Item, in ctx: ModelContext) {
        for name in item.captures.compactMap(\.assetFilename) {
            try? FileManager.default.removeItem(at: AppGroup.assets.appending(path: name))
        }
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

    private static func exists(_ id: UUID, in ctx: ModelContext) -> Bool {
        let d = FetchDescriptor<Capture>(predicate: #Predicate { $0.id == id })
        return ((try? ctx.fetchCount(d)) ?? 0) > 0
    }
}
