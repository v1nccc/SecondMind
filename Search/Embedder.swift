//
//  Embedder.swift
//  SecondMind
//
//  Plan §5 semantic baseline via Apple's on-device NLContextualEmbedding (no model
//  bundled by the app; Latin-script model covers English and Indonesian). Token
//  vectors are mean-pooled and L2-normalized, so cosine is a dot product.
//  Symmetric encoding: queries and passages go through the same path.
//  Swap for the E5 Core ML encoder behind the same `vector(for:)` if quality falls short (§5).
//

import Foundation
import NaturalLanguage
import Accelerate

actor Embedder {
    static let shared = Embedder()
    static let version = 1
    static let maxChars = 2_000   // ponytail: maximumSequenceLength is in tokens; chars are a safe proxy

    private var model: NLContextualEmbedding?
    private(set) var note: String?

    /// Loads the model, fetching its system assets once if needed. False means "no semantic search yet".
    func prepare() async -> Bool {
        if model != nil { return true }
        guard let m = NLContextualEmbedding(script: .latin) else {
            note = "No contextual embedding model for Latin script on this device."
            return false
        }
        if !m.hasAvailableAssets {
            let result = try? await m.requestAssets()
            guard result == .available else {
                note = "Embedding assets aren't downloaded yet — semantic search will start once they are."
                return false
            }
        }
        do {
            try m.load()
        } catch {
            note = error.localizedDescription
            return false
        }
        model = m
        note = nil
        return true
    }

    func vector(for text: String) async -> [Float]? {
        guard await prepare(), let model else { return nil }
        let clipped = String(text.prefix(Self.maxChars))
        guard let result = try? model.embeddingResult(for: clipped, language: nil),
              result.sequenceLength > 0 else { return nil }

        var sum = [Double](repeating: 0, count: model.dimension)
        var count = 0.0
        result.enumerateTokenVectors(in: clipped.startIndex..<clipped.endIndex) { tokenVector, _ in
            sum = vDSP.add(sum, tokenVector)   // not the in-place overload: aliasing `sum` as input and output crashes
            count += 1
            return true
        }
        guard count > 0 else { return nil }
        var mean = vDSP.divide(sum, count)
        let norm = sqrt(vDSP.dot(mean, mean))
        if norm > 0 { mean = vDSP.divide(mean, norm) }
        return mean.map(Float.init)
    }
}

extension Array where Element == Float {
    var data: Data { withUnsafeBufferPointer { Data(buffer: $0) } }

    init?(embedding data: Data) {
        guard data.count % MemoryLayout<Float>.size == 0 else { return nil }
        self = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
