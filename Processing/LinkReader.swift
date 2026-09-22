//
//  LinkReader.swift
//  SecondMind
//
//  Plan §4 "Links": save the URL first, then read the page it points to — preview, structured
//  details, main text, and a few pictures to OCR. Only the page the person shared: no following
//  links, no crawling. Everything is bounded (size, count, time) and runs on the phone; the page
//  comes straight from the site, as it would in a browser, with no cookies — a logged-out reader.
//

import Foundation

nonisolated enum LinkReader {
    static let version = 2              // 2: page text, schema.org details, and pictures (1 was title only)
    static let maxAttempts = 3          // automatic tries before it waits for "Read again"
    static let maxHTMLBytes = 3_000_000
    static let maxImageBytes = 6_000_000
    static let maxTextChars = 12_000    // ≈ 10 chunks; enough for a posting, not a whole site
    static let maxImages = 4            // a web page: its preview plus a few from the content
    static let maxPostPhotos = 10       // a social post's own photos

    enum Outcome: Sendable { case fullText, metadataOnly, blocked, failed }

    struct Picture: Sendable {
        var data: Data
        var ext: String
        var url: URL
    }

    struct Result: Sendable {
        var outcome: Outcome
        var page: HTMLPage?
        var text: String?               // the capture's new text, when anything was read
        var pictures: [Picture] = []
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1 SecondMind/1.0",
            "Accept": "text/html,application/xhtml+xml;q=0.9,image/*;q=0.8,*/*;q=0.5",
            "Accept-Language": Locale.preferredLanguages.prefix(3).joined(separator: ","),
        ]
        return URLSession(configuration: config)
    }()

    @concurrent
    static func read(_ shared: URL) async -> Result {
        // Plain http is blocked by App Transport Security; most sites answer on https.
        var url = shared
        if url.scheme == "http", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            url = parts.url ?? url
        }

        // An Instagram post's own photos, full size, replace the page's small cropped preview.
        let postPhotos = await InstagramEmbed.embedURL(for: url).asyncMap(instagramPhotos) ?? []
        var result = await readPage(url, shared: shared, withPictures: postPhotos.isEmpty)
        if !postPhotos.isEmpty {
            result.pictures = await fetchPictures(postPhotos.prefix(maxPostPhotos))
            // The caption and every photo is the post: that's read, not blocked.
            if !result.pictures.isEmpty { result.outcome = .fullText }
        }
        return result
    }

    private static func instagramPhotos(_ embed: URL) async -> [URL] {
        guard let (data, response) = try? await download(URLRequest(url: embed), cap: maxHTMLBytes, truncate: true),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return InstagramEmbed.photoURLs(in: decode(data, encoding: response.textEncodingName))
    }

    private static func readPage(_ url: URL, shared: URL, withPictures: Bool) async -> Result {
        do {
            let (data, response) = try await download(URLRequest(url: url), cap: maxHTMLBytes, truncate: true)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let mime = (response.mimeType ?? "").lowercased()
            let finalURL = response.url ?? url

            if status == 401 || status == 403 { return Result(outcome: .blocked) }
            guard (200..<300).contains(status) else { return Result(outcome: .failed) }

            // A link straight to a picture is read like a screenshot.
            if mime.hasPrefix("image/"), !mime.contains("svg") {
                return Result(outcome: .fullText, pictures: [Picture(data: data, ext: fileExtension(mime: mime, url: finalURL), url: finalURL)])
            }
            guard mime.isEmpty || mime.contains("html") else { return Result(outcome: .metadataOnly) }

            let page = HTMLPage.parse(decode(data, encoding: response.textEncodingName), url: finalURL)
            let blocked = HTMLPage.looksBlocked(host: finalURL.host(), textLength: page.text.count, status: status)
            let outcome: Outcome = blocked ? .blocked
                : (page.text.count >= 200 || !page.structured.isEmpty) ? .fullText
                : .metadataOnly
            // On a sign-in wall only the preview is real content; the rest of the page is the wall itself.
            var wanted = Array(page.previewImages.prefix(1))
            if !blocked { wanted += page.contentImages.prefix(maxImages - wanted.count) }
            return Result(outcome: outcome, page: page,
                          text: page.sourceText(for: shared, maxText: maxTextChars),
                          pictures: withPictures ? await fetchPictures(wanted) : [])
        } catch {
            return Result(outcome: .failed)
        }
    }

    private static func fetchPictures(_ urls: some Sequence<URL>) async -> [Picture] {
        var out: [Picture] = []
        for u in urls {
            if Task.isCancelled { break }
            var request = URLRequest(url: u)
            request.allowsConstrainedNetworkAccess = false   // Low Data Mode: skip pictures, keep the text
            guard let (data, response) = try? await download(request, cap: maxImageBytes, truncate: false) else { continue }
            let mime = (response.mimeType ?? "").lowercased()
            guard mime.hasPrefix("image/"), !mime.contains("svg"), data.count > 2_000 else { continue }
            out.append(Picture(data: data, ext: fileExtension(mime: mime, url: u), url: u))
        }
        return out
    }

    /// Streams with a hard cap so an unexpectedly huge response can't fill memory. A page may be
    /// truncated (its start is what matters); a picture may not (half an image reads as nothing).
    private static func download(_ request: URLRequest, cap: Int, truncate: Bool) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        let expected = response.expectedContentLength
        if !truncate, expected > Int64(cap) { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        data.reserveCapacity(expected > 0 ? Int(min(expected, Int64(cap))) : 64_000)
        for try await byte in bytes {
            data.append(byte)
            if data.count >= cap {
                if truncate { break }
                throw URLError(.dataLengthExceedsMaximum)
            }
        }
        return (data, response)
    }

    private static func decode(_ data: Data, encoding name: String?) -> String {
        if let name = name?.lowercased(), name != "utf-8", name != "utf8" {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId,
               let s = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) {
                return s
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func fileExtension(mime: String, url: URL) -> String {
        switch mime {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/heic": return "heic"
        case "image/gif": return "gif"
        default: return url.pathExtension.isEmpty ? "img" : url.pathExtension.lowercased()
        }
    }
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        guard let self else { return nil }
        return await transform(self)
    }
}
