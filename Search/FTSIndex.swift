//
//  FTSIndex.swift
//  SecondMind
//
//  Plan §5 FTS5: app-controlled BM25 over chunk text and titles. Exact words,
//  names, acronyms, IDs. A rebuildable index keyed by item ID — never the source
//  of truth. Pure Foundation + SQLite so Checks/ can run it on macOS.
//

import Foundation
import SQLite3

nonisolated(unsafe) private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

actor FTSIndex: SearchBackend {
    nonisolated let name = "FTS5"
    private var db: OpaquePointer?

    struct Doc: Sendable {
        var text: String
        var reference: SourceReference?   // nil for the title row
    }

    init(url: URL) throws {
        guard sqlite3_open(url.path(), &db) == SQLITE_OK else { throw FTSError.open(url) }
        // ponytail: unicode61 only; evaluate Indonesian stemming against real queries (§5)
        let schema = """
            CREATE VIRTUAL TABLE IF NOT EXISTS docs USING fts5(
                text, item_id UNINDEXED, capture_id UNINDEXED, revision UNINDEXED,
                offset UNINDEXED, length UNINDEXED,
                tokenize = 'unicode61 remove_diacritics 2'
            );
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw FTSError.sql(String(cString: sqlite3_errmsg(db)))
        }
    }

    deinit { sqlite3_close(db) }

    /// Opens the index, discarding and recreating it if the file is unusable. It is rebuildable.
    static func open(at url: URL) -> FTSIndex {
        if let index = try? FTSIndex(url: url) { return index }
        try? FileManager.default.removeItem(at: url)
        do { return try FTSIndex(url: url) } catch { fatalError("Cannot open search index: \(error)") }
    }

    func replace(itemID: UUID, title: String, docs: [Doc]) throws {
        try exec("BEGIN")
        do {
            try remove(itemID: itemID)
            let rows = [Doc(text: title, reference: nil)] + docs
            let insert = try prepare("INSERT INTO docs(text, item_id, capture_id, revision, offset, length) VALUES (?,?,?,?,?,?)")
            defer { sqlite3_finalize(insert) }
            for d in rows {
                sqlite3_reset(insert)
                sqlite3_bind_text(insert, 1, d.text, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(insert, 2, itemID.uuidString, -1, SQLITE_TRANSIENT)
                if let r = d.reference {
                    sqlite3_bind_text(insert, 3, r.captureID.uuidString, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_int(insert, 4, Int32(r.sourceRevision))
                    sqlite3_bind_int(insert, 5, Int32(r.utf16Offset))
                    sqlite3_bind_int(insert, 6, Int32(r.utf16Length))
                } else {
                    for i in 3...6 { sqlite3_bind_null(insert, Int32(i)) }
                }
                guard sqlite3_step(insert) == SQLITE_DONE else { throw FTSError.sql(message) }
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    func remove(itemID: UUID) throws {
        let stmt = try prepare("DELETE FROM docs WHERE item_id = ?")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, itemID.uuidString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw FTSError.sql(message) }
    }

    func clear() throws { try exec("DELETE FROM docs") }

    func search(_ query: String, limit: Int) async throws -> [SearchHit] {
        let match = Self.matchExpression(query)
        guard !match.isEmpty else { return [] }

        let stmt = try prepare("""
            SELECT item_id, capture_id, revision, offset, length, bm25(docs),
                   snippet(docs, 0, '', '', '…', 12)
            FROM docs WHERE docs MATCH ? ORDER BY bm25(docs) LIMIT ?
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, match, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 2, Int32(limit * 4))   // over-fetch, then collapse chunks into items

        var hits: [SearchHit] = []
        var seen = Set<UUID>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let itemID = UUID(uuidString: String(cString: sqlite3_column_text(stmt, 0))),
                  seen.insert(itemID).inserted else { continue }
            var ref: SourceReference?
            if sqlite3_column_type(stmt, 1) != SQLITE_NULL,
               let captureID = UUID(uuidString: String(cString: sqlite3_column_text(stmt, 1))) {
                ref = SourceReference(captureID: captureID,
                                      sourceRevision: Int(sqlite3_column_int(stmt, 2)),
                                      utf16Offset: Int(sqlite3_column_int(stmt, 3)),
                                      utf16Length: Int(sqlite3_column_int(stmt, 4)))
            }
            hits.append(SearchHit(itemID: itemID,
                                  score: -sqlite3_column_double(stmt, 5),   // bm25 is "lower is better"
                                  snippet: String(cString: sqlite3_column_text(stmt, 6)),
                                  reference: ref))
            if hits.count == limit { break }
        }
        return hits
    }

    /// Every token quoted (so user text can't become FTS5 syntax), implicit AND,
    /// prefix match on the last token for as-you-type search.
    nonisolated static func matchExpression(_ query: String) -> String {
        let tokens = query
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { $0.replacingOccurrences(of: "\"", with: "") }
            .filter { !$0.isEmpty }
        guard let last = tokens.last else { return "" }
        return (tokens.dropLast().map { "\"\($0)\"" } + ["\"\(last)\"*"]).joined(separator: " ")
    }

    // MARK: - SQLite plumbing

    private var message: String { String(cString: sqlite3_errmsg(db)) }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw FTSError.sql(message) }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw FTSError.sql(message) }
        return stmt
    }
}

nonisolated enum FTSError: LocalizedError {
    case open(URL)
    case sql(String)
    var errorDescription: String? {
        switch self {
        case .open(let url): "Could not open \(url.lastPathComponent)"
        case .sql(let m): m
        }
    }
}
