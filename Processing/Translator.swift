//
//  Translator.swift
//  SecondMind
//
//  Apple's on-device Translation as a bridge for languages the foundation model
//  doesn't list yet. Headless on iOS 26 once the language pack is installed;
//  the pack itself is downloaded from Settings (that part needs SwiftUI's
//  `.translationTask`). Output is always labeled "read via translation".
//

import Foundation
import Translation

enum Translator {
    static let english = Locale.Language(identifier: "en")

    static func status(_ lang: String) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: Locale.Language(identifier: lang), to: english)
    }

    static func canReturn(to lang: String) async -> Bool {
        await LanguageAvailability().status(from: english, to: Locale.Language(identifier: lang)) == .installed
    }

    /// Batch translation, order preserved; an input the framework skips keeps its original text.
    static func toEnglish(_ texts: [String], from lang: String) async throws -> [String] {
        let session = TranslationSession(installedSource: Locale.Language(identifier: lang), target: english)
        let requests = texts.enumerated()
            .filter { !$0.element.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
        guard !requests.isEmpty else { return texts }
        var out = texts
        for response in try await session.translations(from: requests) {
            if let i = response.clientIdentifier.flatMap(Int.init), texts.indices.contains(i) {
                out[i] = response.targetText
            }
        }
        return out
    }

    static func fromEnglish(_ text: String, to lang: String) async throws -> String {
        try await TranslationSession(installedSource: english, target: Locale.Language(identifier: lang))
            .translate(text).targetText
    }

    static func displayName(_ lang: String) -> String {
        Locale.current.localizedString(forLanguageCode: lang) ?? lang
    }
}
