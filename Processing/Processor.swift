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

    func run(in ctx: ModelContext) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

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
            if ProcessInfo.processInfo.thermalState == .critical { break }  // ponytail: bail; backoff once measured (§9)
            await process(capture, in: ctx)
            try? ctx.save()
        }
    }

    func retry(_ capture: Capture, in ctx: ModelContext) async {
        capture.processingAttempts = 0
        capture.processingStatus = .pending
        await run(in: ctx)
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
                let out = try await OCR.recognize(imageURL: AppGroup.assets.appending(path: name), languages: Self.ocrLanguages)
                replaceText(of: c, with: out.text)
                c.regions = out.regions
            case .link:
                await fetchMetadata(for: c)   // the URL is already searchable; metadata is a bonus
            case .file:
                c.processingStatus = .unsupported
                return
            }

            c.detectedFields = await Detector.run(c.rawText, captureID: c.id, revision: c.sourceRevision)
            c.detectorVersion = Detector.version
            rebuildChunks(of: c, in: ctx)
            if let item = c.item { refresh(item) }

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

    /// Source-derived title (page metadata, else first line) unless the user set one.
    private func refresh(_ item: Item) {
        let captures = item.captures.sorted { $0.capturedAt < $1.capturedAt }
        if item.fieldProvenance["title"]?.origin != .user {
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
