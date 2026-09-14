//
//  OCR.swift
//  SecondMind
//
//  Plan §4 OCR: Vision `RecognizeDocumentsRequest`, keeping recognized text and
//  where each line sits in the image. Paragraphs become blank-line-separated text
//  so the chunker keeps the document's structure.
//

import Foundation
import Vision

nonisolated enum OCR {
    struct Output: Sendable {
        var text: String
        var regions: [TextRegion]
    }

    static func recognize(imageURL: URL, languages: [Locale.Language]) async throws -> Output {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.recognitionLanguages = languages
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        let docs = try await request.perform(on: imageURL)

        var text = ""
        var units = 0                  // running UTF-16 length of `text`
        var regions: [TextRegion] = []

        func append(_ s: String) {
            text += s
            units += s.utf16.count
        }

        for doc in docs {
            let paragraphs = doc.document.paragraphs.isEmpty ? [doc.document.text] : doc.document.paragraphs
            for paragraph in paragraphs {
                if !text.isEmpty { append("\n\n") }
                for (i, line) in paragraph.lines.enumerated() {
                    if i > 0 { append("\n") }
                    let offset = units
                    let t = line.transcript
                    append(t)
                    let b = line.boundingRegion.normalizedPath.boundingBoxOfPath
                    regions.append(TextRegion(
                        utf16Offset: offset, utf16Length: t.utf16.count,
                        box: NormalizedBox(x: b.minX, y: b.minY, width: b.width, height: b.height)))
                }
            }
        }
        return Output(text: text, regions: regions)
    }
}
