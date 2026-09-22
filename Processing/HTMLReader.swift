//
//  HTMLReader.swift
//  SecondMind
//
//  Reads a web page the person shared the way a careful reader would (plan §4 "Links"): the page's
//  own preview (title, description, picture), any job or event details it publishes as schema.org
//  data, and the main text — without menus, footers, cookie banners, scripts, or anything hidden
//  from view. Hidden text matters for safety as much as tidiness: it's a common way to slip
//  instructions to an AI reading the page (§8).
//
//  Pure Foundation, so Checks/ can exercise it on sample pages.
//

import Foundation

nonisolated struct HTMLPage: Sendable {
    var title: String?
    var siteName: String?
    var description: String?
    var canonicalURL: URL?
    var previewImages: [URL] = []    // the picture the page chose for link previews
    var contentImages: [URL] = []    // pictures inside the main content, in order
    var structured: [String] = []    // job / event facts from schema.org data, as labeled lines
    var text = ""                    // the main readable text

    static func parse(_ html: String, url: URL) -> HTMLPage {
        var scan = HTMLScanner(bytes: Array(html.utf8))
        scan.run()

        let base = scan.base.flatMap { URL(string: $0, relativeTo: url)?.absoluteURL } ?? url
        func resolve(_ s: String?) -> URL? {
            guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
                  let u = URL(string: s, relativeTo: base)?.absoluteURL,
                  u.scheme == "https" || u.scheme == "http" else { return nil }
            return u
        }

        var page = HTMLPage()
        let meta = scan.metas
        page.title = clean(meta["og:title"] ?? meta["twitter:title"] ?? scan.title)
        page.siteName = clean(meta["og:site_name"])
        page.description = clean(meta["og:description"] ?? meta["twitter:description"] ?? meta["description"])
        page.canonicalURL = resolve(scan.canonical)

        let previews = [meta["og:image:secure_url"], meta["og:image"], meta["twitter:image"], meta["twitter:image:src"]]
        page.previewImages = unique(previews.compactMap(resolve).filter { isPicture($0, strict: false) })
        let found = scan.sawMain ? scan.images.filter(\.inMain) : scan.images
        page.contentImages = unique(found.compactMap { resolve($0.src) }.filter { isPicture($0, strict: true) })
            .filter { !page.previewImages.contains($0) }

        page.structured = StructuredData.lines(scan.jsonLD)

        let main = normalize(scan.main), all = normalize(scan.all)
        page.text = scan.sawMain && main.count >= 80 ? main : all
        return page
    }

    /// The capture's text: what the page is, the structured facts (kept near the top so a long page
    /// can't push them out of the model's budget), then the page itself, then the address.
    func sourceText(for url: URL, maxText: Int) -> String {
        var parts: [String] = []
        if let title { parts.append(title) }
        if let siteName, siteName != title { parts.append(siteName) }
        if let description, !text.contains(description.prefix(60)) { parts.append(description) }
        if !structured.isEmpty { parts.append(structured.joined(separator: "\n")) }
        if !text.isEmpty { parts.append(String(text.prefix(maxText))) }
        parts.append(url.absoluteString)
        return parts.joined(separator: "\n\n")
    }

    // MARK: Login walls

    static let signInHosts = ["instagram.com", "facebook.com", "fb.com", "x.com", "twitter.com",
                              "threads.net", "threads.com", "linkedin.com", "tiktok.com"]

    /// Sites that show logged-out visitors a sign-in page instead of the content. Only their preview
    /// is readable; a screenshot captures the rest. A long text on such a site means it did load.
    static func looksBlocked(host: String?, textLength: Int, status: Int) -> Bool {
        if status == 401 || status == 403 { return true }
        guard let host = host?.lowercased() else { return false }
        let walled = signInHosts.contains { host == $0 || host.hasSuffix("." + $0) }
        return walled && textLength < 400
    }

    // MARK: Helpers

    static func clean(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = decodeEntities(s).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.isEmpty ? nil : t
    }

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    /// Vector art, icons, and logos carry no text worth reading. The page's chosen preview is kept
    /// even when it's a logo — it's still the right thumbnail.
    private static func isPicture(_ url: URL, strict: Bool) -> Bool {
        let path = url.path().lowercased()
        if path.hasSuffix(".svg") || path.hasSuffix(".ico") { return false }
        guard strict else { return true }
        if path.hasSuffix(".gif") { return false }
        let decoration = ["logo", "icon", "avatar", "sprite", "pixel", "badge", "emoji", "spacer", "tracking", "favicon"]
        return !decoration.contains { path.contains($0) }
    }

    /// Lines trimmed and collapsed; any run of blank lines becomes one, which is where the chunker splits.
    static func normalize(_ s: String) -> String {
        var lines: [String] = []
        var pendingBreak = false
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if t.isEmpty { pendingBreak = !lines.isEmpty; continue }
            if pendingBreak { lines.append(""); pendingBreak = false }
            lines.append(t)
        }
        return lines.joined(separator: "\n")
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";"),
               let decoded = entity(String(s[s.index(after: i)..<semi])) {
                out += decoded
                i = s.index(after: semi)
            } else {
                out.append(s[i])
                i = s.index(after: i)
            }
        }
        return out
    }

    private static func entity(_ name: String) -> String? {
        if name.hasPrefix("#x") || name.hasPrefix("#X") {
            return UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
        if name.hasPrefix("#") {
            return UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
        return named[name]
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”",
        "middot": "·", "bull": "•", "copy": "©", "reg": "®", "trade": "™", "euro": "€", "laquo": "«", "raquo": "»",
    ]
}

// MARK: - Instagram

/// A logged-out Instagram post page offers only a small cropped thumbnail (341×340 when measured).
/// The post's public embed page — the one other websites use to show a post — carries every photo,
/// full size and uncropped, so a post's pictures come from there.
nonisolated enum InstagramEmbed {
    /// instagram.com/p/<code>, /reel/<code>, /tv/<code> (also under /<user>/…) → its public embed page.
    static func embedURL(for url: URL) -> URL? {
        guard let host = url.host()?.lowercased(), host == "instagram.com" || host.hasSuffix(".instagram.com") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let i = parts.firstIndex(where: { ["p", "reel", "reels", "tv"].contains($0) }), i + 1 < parts.count else { return nil }
        let code = parts[i + 1]
        guard code.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
        return URL(string: "https://www.instagram.com/p/\(code)/embed/captioned/")
    }

    /// Every photo of the post, in order. A multi-photo post lists each one in the page's data; a
    /// single photo is the embedded image. The same photo is served from several hosts and sizes,
    /// so duplicates are recognised by file name, not address.
    static func photoURLs(in html: String) -> [URL] {
        var found: [String] = []
        // "display_url" values, JSON-escaped once or twice inside a script.
        if let regex = try? NSRegularExpression(pattern: #"display_url\\*"\s*:\s*\\*"(.*?)\\*""#) {
            let ns = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                if let url = unescapeJSON(ns.substring(with: match.range(at: 1))) { found.append(url) }
            }
        }
        if found.isEmpty, let regex = try? NSRegularExpression(pattern: #"<img[^>]*EmbeddedMediaImage[^>]*>"#) {
            let ns = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                let tag = ns.substring(with: match.range)
                if let src = tag.range(of: #"src="([^"]+)""#, options: .regularExpression) {
                    found.append(HTMLPage.decodeEntities(String(tag[src].dropFirst(5).dropLast())))
                }
            }
        }

        var seen = Set<String>()
        return found.compactMap { s -> URL? in
            guard let url = URL(string: s), url.scheme == "https" || url.scheme == "http" else { return nil }
            return seen.insert(url.lastPathComponent).inserted ? url : nil
        }
    }

    private static func unescapeJSON(_ raw: String) -> String? {
        var value = raw
        for _ in 0..<3 where value.contains("\\") {
            guard let data = "\"\(value)\"".data(using: .utf8),
                  let decoded = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String else { return nil }
            value = decoded
        }
        return value
    }
}

// MARK: - Scanner

/// A forgiving single pass over the markup. Real pages are rarely valid HTML, so this never fails:
/// unknown tags pass through, and unclosed ones just end where the page ends.
private nonisolated struct HTMLScanner {
    let bytes: [UInt8]
    var i = 0
    var all = ""
    var main = ""
    var mainDepth = 0
    var sawMain = false
    var skipName: String?
    var skipDepth = 0
    var title: String?
    var canonical: String?
    var base: String?
    var metas: [String: String] = [:]
    var images: [(src: String, inMain: Bool)] = []
    var jsonLD: [String] = []

    static let voids: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
                                     "param", "source", "track", "wbr"]
    /// Never the thing the person saved.
    static let skipped: Set<String> = ["nav", "aside", "footer", "form", "button", "select", "noscript", "template",
                                       "svg", "iframe", "canvas", "video", "audio", "object", "dialog"]
    static let paragraphs: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article", "main",
                                          "ul", "ol", "table", "blockquote", "pre", "figure", "dl", "header", "hr"]
    static let lines: Set<String> = ["div", "li", "br", "tr", "dd", "dt", "figcaption"]
    /// Class and id words that mark page furniture rather than content.
    static let clutter: Set<String> = ["cookie", "cookies", "consent", "gdpr", "modal", "popup", "newsletter", "subscribe",
                                       "ad", "ads", "advert", "advertisement", "sidebar", "share", "sharing", "social",
                                       "related", "breadcrumb", "breadcrumbs", "menu", "navbar", "nav", "comments", "comment"]

    mutating func run() {
        let n = bytes.count
        while i < n {
            if bytes[i] == ascii("<") {
                tag()
            } else {
                let start = i
                while i < n, bytes[i] != ascii("<") { i += 1 }
                if skipName == nil { emit(String(decoding: bytes[start..<i], as: UTF8.self)) }
            }
        }
    }

    private mutating func tag() {
        let n = bytes.count
        if starts("<!--") { i = find("-->", from: i + 4).map { $0 + 3 } ?? n; return }
        if i + 1 < n, bytes[i + 1] == ascii("!") || bytes[i + 1] == ascii("?") {
            i = find(">", from: i).map { $0 + 1 } ?? n
            return
        }

        var j = i + 1
        let closing = j < n && bytes[j] == ascii("/")
        if closing { j += 1 }
        let nameStart = j
        while j < n, isNameByte(bytes[j]) { j += 1 }
        guard j > nameStart else {             // a stray "<" in the text
            if skipName == nil { emit("<") }
            i += 1
            return
        }
        let name = String(decoding: bytes[nameStart..<j], as: UTF8.self).lowercased()

        var quote: UInt8?
        let attrStart = j
        while j < n {
            let c = bytes[j]
            if let q = quote { if c == q { quote = nil } }
            else if c == ascii("\"") || c == ascii("'") { quote = c }
            else if c == ascii(">") { break }
            j += 1
        }
        let attrBytes = bytes[attrStart..<min(j, n)]
        let selfClosing = attrBytes.last(where: { !isSpace($0) }) == ascii("/")
        i = min(j + 1, n)

        // Raw-text elements: their content is never markup, even inside a skipped region.
        if !closing, ["script", "style", "textarea", "title"].contains(name) {
            let end = find("</\(name)", from: i, caseInsensitive: true) ?? n
            let content = String(decoding: bytes[i..<end], as: UTF8.self)
            i = find(">", from: end).map { $0 + 1 } ?? n
            guard skipName == nil else { return }
            if name == "script", Self.attributes(attrBytes)["type"]?.lowercased().contains("ld+json") == true {
                jsonLD.append(content)
            } else if name == "title", title == nil {
                title = content
            }
            return
        }

        if let skipping = skipName {
            guard name == skipping, !Self.voids.contains(name), !selfClosing else { return }
            skipDepth += closing ? -1 : 1
            if skipDepth == 0 { skipName = nil }
            return
        }

        if closing {
            if name == "main" || name == "article" { mainDepth = max(0, mainDepth - 1) }
            if Self.paragraphs.contains(name) { newline(paragraph: true) }
            else if Self.lines.contains(name) { newline(paragraph: false) }
            return
        }

        let attrs = Self.attributes(attrBytes)
        switch name {
        case "meta":
            if let key = (attrs["property"] ?? attrs["name"])?.lowercased(), let content = attrs["content"], metas[key] == nil {
                metas[key] = content
            }
        case "link":
            if attrs["rel"]?.lowercased().split(separator: " ").contains("canonical") == true { canonical = attrs["href"] }
        case "base":
            if base == nil { base = attrs["href"] }
        case "img":
            let src = attrs["src"] ?? attrs["data-src"] ?? attrs["srcset"]?.split(separator: " ").first.map(String.init)
            if !Self.isHidden(attrs), let src { images.append((src, mainDepth > 0)) }
        default:
            break
        }

        if Self.voids.contains(name) || selfClosing {
            if name == "br" { newline(paragraph: false) }
            if name == "hr" { newline(paragraph: true) }
            return
        }
        // A header inside an article usually holds its title; outside, it's the site's masthead.
        if Self.skipped.contains(name) || (name == "header" && mainDepth == 0)
            || Self.isHidden(attrs) || Self.isClutter(attrs) {
            skipName = name
            skipDepth = 1
            return
        }
        if name == "main" || name == "article" {
            mainDepth += 1
            sawMain = true
        }
        if Self.paragraphs.contains(name) { newline(paragraph: true) }
        else if Self.lines.contains(name) { newline(paragraph: false) }
    }

    /// Whitespace in HTML is collapsible; line structure comes only from block elements.
    private mutating func emit(_ raw: String) {
        guard let first = raw.first, let last = raw.last else { return }
        let words = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let text = words.isEmpty ? " " : (first.isWhitespace ? " " : "") + HTMLPage.decodeEntities(words) + (last.isWhitespace ? " " : "")
        all += text
        if mainDepth > 0 { main += text }
    }

    private mutating func newline(paragraph: Bool) {
        let breakText = paragraph ? "\n\n" : "\n"
        all += breakText
        if mainDepth > 0 { main += breakText }
    }

    static func isHidden(_ attrs: [String: String]) -> Bool {
        if attrs["hidden"] != nil || attrs["aria-hidden"]?.lowercased() == "true" { return true }
        let style = (attrs["style"] ?? "").lowercased().filter { !$0.isWhitespace } + ";"
        return ["display:none", "visibility:hidden", "font-size:0;", "font-size:0px", "font-size:0!", "opacity:0;", "opacity:0!"]
            .contains { style.contains($0) }
    }

    static func isClutter(_ attrs: [String: String]) -> Bool {
        let words = ((attrs["class"] ?? "") + " " + (attrs["id"] ?? ""))
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.contains { clutter.contains(String($0)) }
    }

    static func attributes(_ slice: ArraySlice<UInt8>) -> [String: String] {
        let s = String(decoding: slice, as: UTF8.self)
        var out: [String: String] = [:]
        var k = s.startIndex
        func step() { k = s.index(after: k) }
        while k < s.endIndex {
            while k < s.endIndex, s[k].isWhitespace || s[k] == "/" { step() }
            guard k < s.endIndex else { break }
            let nameStart = k
            while k < s.endIndex, !s[k].isWhitespace, s[k] != "=", s[k] != "/", s[k] != ">" { step() }
            let name = s[nameStart..<k].lowercased()
            guard !name.isEmpty else { step(); continue }
            while k < s.endIndex, s[k].isWhitespace { step() }
            var value = ""
            if k < s.endIndex, s[k] == "=" {
                step()
                while k < s.endIndex, s[k].isWhitespace { step() }
                if k < s.endIndex, s[k] == "\"" || s[k] == "'" {
                    let q = s[k]
                    step()
                    let valueStart = k
                    while k < s.endIndex, s[k] != q { step() }
                    value = String(s[valueStart..<k])
                    if k < s.endIndex { step() }
                } else {
                    let valueStart = k
                    while k < s.endIndex, !s[k].isWhitespace, s[k] != ">" { step() }
                    value = String(s[valueStart..<k])
                }
            }
            if out[name] == nil { out[name] = HTMLPage.decodeEntities(value) }
        }
        return out
    }

    private func starts(_ s: String) -> Bool {
        let needle = Array(s.utf8)
        return i + needle.count <= bytes.count && Array(bytes[i..<(i + needle.count)]) == needle
    }

    /// `needle` must be lowercase when `caseInsensitive` is set.
    private func find(_ needle: String, from start: Int, caseInsensitive: Bool = false) -> Int? {
        let n = Array(needle.utf8)
        guard !n.isEmpty, start >= 0, bytes.count >= n.count else { return nil }
        var k = start
        while k <= bytes.count - n.count {
            var m = 0
            while m < n.count {
                var c = bytes[k + m]
                if caseInsensitive, c >= 65, c <= 90 { c += 32 }
                if c != n[m] { break }
                m += 1
            }
            if m == n.count { return k }
            k += 1
        }
        return nil
    }

    private func isNameByte(_ c: UInt8) -> Bool {
        (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == ascii("-") || c == ascii(":") || c == ascii("_")
    }

    private func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 12 || c == 13 }
}

private nonisolated func ascii(_ c: Unicode.Scalar) -> UInt8 { UInt8(c.value) }

// MARK: - schema.org data

/// Job and event pages often publish their facts for search engines: the role, the company, the
/// deadline, the start date. These are read as labeled lines, so they flow through the same date
/// detection, cues, and review as anything else — a strongly supported date, never an automatic one.
private nonisolated enum StructuredData {
    static func lines(_ blocks: [String]) -> [String] {
        var out: [String] = []
        for block in blocks {
            let cleaned = block
                .replacingOccurrences(of: "<![CDATA[", with: "")
                .replacingOccurrences(of: "]]>", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = cleaned.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            for node in nodes(json, depth: 0) {
                let types = typeNames(node["@type"])
                if types.contains("jobposting") { out += job(node) }
                else if types.contains(where: { $0.hasSuffix("event") }) { out += event(node) }
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    private static func nodes(_ value: Any, depth: Int) -> [[String: Any]] {
        guard depth < 6 else { return [] }
        if let array = value as? [Any] { return array.flatMap { nodes($0, depth: depth + 1) } }
        guard let dict = value as? [String: Any] else { return [] }
        return [dict] + dict.keys.sorted().flatMap { nodes(dict[$0]!, depth: depth + 1) }
    }

    private static func typeNames(_ value: Any?) -> [String] {
        let raw = (value as? [String]) ?? [(value as? String)].compactMap { $0 }
        return raw.map { $0.split(whereSeparator: { $0 == "/" || $0 == "#" }).last.map(String.init)?.lowercased() ?? "" }
    }

    private static func job(_ node: [String: Any]) -> [String] {
        var lines: [String] = []
        if let title = text(node["title"]) { lines.append("Job posting: \(title)") }
        if let org = text(node["hiringOrganization"]) { lines.append("Organization: \(org)") }
        if let type = employment(node["employmentType"]) { lines.append("Employment type: \(type)") }
        let remote = (text(node["jobLocationType"]) ?? "").uppercased().contains("TELECOMMUTE")
        if let place = place(node["jobLocation"]) {
            lines.append("Location: \(place)\(remote ? " (remote possible)" : "")")
        } else if remote {
            lines.append("Location: Remote")
        }
        if let posted = date(node["datePosted"]) { lines.append("Posted on \(ResultFacts.dateText(posted))") }
        if let closes = date(node["validThrough"]) { lines.append("Application deadline: \(ResultFacts.dateText(closes))") }
        return lines
    }

    private static func event(_ node: [String: Any]) -> [String] {
        var lines: [String] = []
        if let name = text(node["name"]) { lines.append("Event: \(name)") }
        if let organizer = text(node["organizer"]) { lines.append("Organizer: \(organizer)") }
        if let start = date(node["startDate"]) { lines.append("Event starts \(ResultFacts.dateText(start))") }
        if let place = place(node["location"]) { lines.append("Location: \(place)") }
        return lines
    }

    private static func text(_ value: Any?) -> String? {
        if let array = value as? [Any] { return array.lazy.compactMap { text($0) }.first }
        if let dict = value as? [String: Any] { return text(dict["name"]) }
        guard let s = value as? String else { return nil }
        let plain = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return HTMLPage.clean(plain)
    }

    private static func place(_ value: Any?) -> String? {
        if let s = value as? String { return HTMLPage.clean(s) }
        if let array = value as? [Any] { return array.lazy.compactMap { place($0) }.first }
        guard let dict = value as? [String: Any] else { return nil }
        if let address = dict["address"] {
            if let s = address as? String, let cleaned = HTMLPage.clean(s) { return cleaned }
            if let a = address as? [String: Any] {
                var seen = Set<String>()
                let parts = ["addressLocality", "addressRegion", "addressCountry"]
                    .compactMap { text(a[$0]) }
                    .filter { seen.insert($0).inserted }
                if !parts.isEmpty { return parts.joined(separator: ", ") }
            }
        }
        return text(dict["name"])
    }

    private static func employment(_ value: Any?) -> String? {
        let raw = (value as? [String]) ?? [(value as? String)].compactMap { $0 }
        let names: [String: String] = ["FULL_TIME": "Full time", "PART_TIME": "Part time", "CONTRACTOR": "Contract",
                                       "TEMPORARY": "Temporary", "INTERN": "Internship", "VOLUNTEER": "Volunteer",
                                       "PER_DIEM": "Per diem", "OTHER": "Other"]
        let labels = raw.map { names[$0.uppercased()] ?? $0.replacingOccurrences(of: "_", with: " ").capitalized }
        return labels.isEmpty ? nil : labels.joined(separator: ", ")
    }

    /// The calendar date as written. A deadline stamped "2026-09-30T23:59:59Z" is the 30th for the
    /// person reading it, not the 1st because of the viewer's time zone.
    private static func date(_ value: Any?) -> Date? {
        guard let s = value as? String, s.count >= 10,
              let y = Int(s.prefix(4)), let m = Int(s.dropFirst(5).prefix(2)), let d = Int(s.dropFirst(8).prefix(2)) else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: y, month: m, day: d, hour: 12))
    }
}
