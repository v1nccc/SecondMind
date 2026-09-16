//
//  OCR.swift
//  SecondMind
//
//  Plan §4 OCR: Vision `RecognizeDocumentsRequest`, keeping recognized text and
//  where each line sits in the image. Paragraphs become blank-line-separated text
//  so the chunker keeps the document's structure. Interface chrome is dropped
//  before the text is assembled, so offsets and evidence stay consistent.
//

import Foundation
import Vision

nonisolated enum OCR {
    struct Output: Sendable {
        var text: String
        var regions: [TextRegion]
        var filteredLines = 0
    }

    static func recognize(imageURL: URL, languages: [Locale.Language], filterChrome: Bool = true) async throws -> Output {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.recognitionLanguages = languages
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        let docs = try await request.perform(on: imageURL)

        // Recognize and filter first; assemble afterwards, so a paragraph that was
        // entirely chrome leaves no blank gap and every offset matches the final text.
        var paragraphs: [[(text: String, box: NormalizedBox)]] = []
        var filtered = 0
        for doc in docs {
            let blocks = doc.document.paragraphs.isEmpty ? [doc.document.text] : doc.document.paragraphs
            for block in blocks {
                var lines: [(text: String, box: NormalizedBox)] = []
                for line in block.lines {
                    let rect = line.boundingRegion.normalizedPath.boundingBoxOfPath
                    let box = NormalizedBox(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
                    if filterChrome, ScreenNoise.isChrome(line.transcript, box: box) {
                        filtered += 1
                        continue
                    }
                    lines.append((line.transcript, box))
                }
                if !lines.isEmpty { paragraphs.append(lines) }
            }
        }

        var text = ""
        var units = 0                  // running UTF-16 length of `text`
        var regions: [TextRegion] = []
        func append(_ s: String) {
            text += s
            units += s.utf16.count
        }

        for (p, lines) in paragraphs.enumerated() {
            if p > 0 { append("\n\n") }
            for (i, line) in lines.enumerated() {
                if i > 0 { append("\n") }
                let offset = units
                append(line.text)
                regions.append(TextRegion(utf16Offset: offset, utf16Length: line.text.utf16.count, box: line.box))
            }
        }
        return Output(text: text, regions: regions, filteredLines: filtered)
    }
}
