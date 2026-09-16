//
//  ScreenNoise.swift
//  SecondMind
//
//  Plan §4 OCR: "clean obvious UI noise for retrieval, but retain names, numbers,
//  and evidence spans." Interface chrome — the status bar, tab bars, like counts,
//  an on-screen keyboard — is not what the person saved.
//
//  Conservative on purpose: a line is dropped only when its *shape* and its
//  *position* both say chrome. The original screenshot is always kept, and the
//  recognized text is editable, so a wrong call is visible and fixable.
//  Pure Foundation, so Checks/ can exercise it.
//

import Foundation

nonisolated enum ScreenNoise {
    /// Vision's convention: origin bottom-left, y grows upward.
    static let statusZone = 0.94    // top 6%: clock, battery, signal
    static let barZone = 0.12       // top/bottom 12%: navigation and tab bars
    static let keyboardZone = 0.45  // bottom 45%: an on-screen keyboard

    static var isEnabled: Bool {
        get { ReminderSettings.defaults.object(forKey: "ocr.filterChrome") as? Bool ?? true }
        set { ReminderSettings.defaults.set(newValue, forKey: "ocr.filterChrome") }
    }

    static func isChrome(_ line: String, box: NormalizedBox) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        let top = box.y + box.height

        // Status bar: every token is a clock, a battery level, or a radio indicator.
        if top > statusZone {
            let tokens = lower.split(whereSeparator: { $0 == " " || $0 == "\u{202F}" }).map(String.init)
            if !tokens.isEmpty, tokens.allSatisfy(isStatusToken) { return true }
        }

        // Engagement counts and comment affordances, wherever they sit.
        if engagement.contains(where: { matches(lower, $0) }) { return true }

        // A lone button word in a navigation or tab bar.
        if (top > 1 - barZone || box.y < barZone), navWords.contains(lower) { return true }

        // An on-screen keyboard in the lower half.
        if box.y < keyboardZone {
            let letters = lower.filter(\.isLetter)
            if letters.count >= 5, keyboardRows.contains(where: { $0.contains(letters) }) { return true }
            if keyboardKeys.contains(lower) { return true }
        }

        return false
    }

    // MARK: Shapes

    private static func isStatusToken(_ t: String) -> Bool {
        matches(t, "^\\d{1,2}[:.]\\d{2}$")          // 9:41 · 14.43
            || matches(t, "^(am|pm)$")
            || matches(t, "^\\d{1,3}\\s*%$")        // 87%
            || matches(t, "^[▮▯•·|.\\-_]+$")        // signal glyphs Vision reads as punctuation
            || radioTokens.contains(t)
    }

    private static let radioTokens: Set<String> = [
        "5g", "5g+", "5ge", "lte", "4g", "3g", "e", "wifi", "wi-fi", "sos", "volte", "hd",
    ]

    private static let engagement = [
        "^[\\d.,]+\\s*[km]?\\s+(likes?|comments?|views?|shares?|reposts?|followers?|following)$",
        "^(view|see)\\s+(all\\s+)?[\\d.,]+\\s*[km]?\\s+(comments?|replies)$",
        "^liked by .+$",
        "^[\\d.,]+\\s*(rb|jt)?\\s+(suka|komentar|tayangan|pengikut|mengikuti|dilihat)$",
        "^lihat\\s+(semua\\s+)?[\\d.,]+\\s*(rb|jt)?\\s+(komentar|balasan)$",
        "^disukai oleh .+$",
        "^(reply|balas|add a comment|tambahkan komentar|sponsored|bersponsor)\\.?$",
        "^(suggested for you|disarankan untukmu)$",
    ]

    private static let navWords: Set<String> = [
        "back", "done", "cancel", "edit", "share", "search", "home", "profile", "settings",
        "next", "skip", "close", "menu", "more", "save", "send", "post", "follow", "message",
        "kembali", "selesai", "batal", "ubah", "bagikan", "cari", "beranda", "profil",
        "pengaturan", "lanjut", "lewati", "tutup", "lainnya", "simpan", "kirim", "ikuti", "pesan",
    ]

    private static let keyboardRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    private static let keyboardKeys: Set<String> = ["space", "return", "shift", "delete", "spasi", "123", "abc"]

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
