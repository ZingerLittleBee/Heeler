import Foundation

package extension GrokStoreProbe {
    static let toolLimit = 16_384
    static let editLimit = 98_304
    static let promptLimit = 131_072
    static let textLimit = 262_144
    static let tailLength = 1_024
    static let fieldLimit = 131_072
    static let turnsPerRead = 64
    static let itemsPerRead = 512
    static let shellEndLimit = 64
    static let checkedItems = 8

    private static let chunk = 4_096
    private static let chunkMargin = 64
    private static let runLength = 34 * 100
    private static let blobKey = "'agentKv:blob:'"
    private static let promptMark = "x'0A20'"
    private static let stepMark = "x'1220'"

    static func statements(_ query: GrokStoreQuery) -> [String] {
        let check = "SELECT 'E ' || coalesce((\(manifest("latestRootBlobIdHex"))), '')"
        switch query.kind {
        case .tail(let budget, let turns):
            return [
                OpenCodeProbe.versionStatement, check,
                page(
                    turns: "SELECT i, h FROM a ORDER BY i DESC LIMIT \(max(turns, 1))", bound: nil, budget: budget,
                    rootFields: true),
            ]
        case .poll(let cursor):
            return [OpenCodeProbe.versionStatement, check, changes(cursor)]
        case .older(let before, let budget):
            let last = before.item > 0 ? before.turn : before.turn - 1
            return [
                OpenCodeProbe.versionStatement, check,
                page(
                    turns: "SELECT i, h FROM a WHERE i BETWEEN \(last - turnsPerRead + 1) AND \(last)",
                    bound: before.item > 0 ? before : nil, budget: budget, rootFields: false),
            ]
        case .item(let hash, let limit):
            let key = hash.filter(\.isHexDigit).lowercased()
            return [
                OpenCodeProbe.versionStatement, check,
                """
                SELECT \(itemLine("0", "0", "'\(key)'", value: "value", size: "length(value)", limit: "\(max(limit, 0))"))
                  FROM cursorDiskKV WHERE key = \(blobKey) || '\(key)'
                """,
            ]
        }
    }

    private static func manifest(_ field: String) -> String {
        """
        SELECT json_extract(CAST(value AS TEXT), '$.\(field)') FROM ItemTable WHERE key = 'agentHost:sessionManifest'
        """
    }

    private static func byte(_ text: String, _ position: String) -> String {
        "(instr(d.x, substr(\(text), \(position), 1)) - 1)"
    }

    private static func varint(_ text: String, _ position: String) -> String {
        let bytes = (0..<4).map { byte(text, "\(position) + \($0)") }
        return """
            CASE WHEN \(bytes[0]) < 128 THEN \(bytes[0])
             WHEN \(bytes[1]) < 128 THEN (\(bytes[0]) & 127) + \(bytes[1]) * 128
             WHEN \(bytes[2]) < 128 THEN (\(bytes[0]) & 127) + (\(bytes[1]) & 127) * 128 + \(bytes[2]) * 16384
             ELSE (\(bytes[0]) & 127) + (\(bytes[1]) & 127) * 128 + (\(bytes[2]) & 127) * 16384 + \(bytes[3]) * 2097152 END
            """
    }

    private static func varintLength(_ text: String, _ position: String) -> String {
        let cases = (0..<9).map { "WHEN \(byte(text, "\(position) + \($0)")) < 128 THEN \($0 + 1)" }
        return "CASE \(cases.joined(separator: " ")) ELSE 10 END"
    }

    private static func rootTables(unless root: String?) -> String {
        let table = (0...255).map { String(format: "%02X", $0) }.joined()
        let position = "(w.at - w.base + 1)"
        let next = """
            CASE WHEN w.s = 2 THEN w.at + w.l
             WHEN w.s = 1 AND w.t & 7 = 1 THEN w.at + 8
             WHEN w.s = 1 AND w.t & 7 = 5 THEN w.at + 4
             ELSE w.at + \(varintLength("w.c", position)) END
            """
        let leavesChunk = "(\(next)) - w.base + \(chunkMargin) > \(chunk)"
        let header = "(\((0..<4).map { "\(byte("k.value", "\($0 + 1)")) * \(1 << ($0 * 8))" }.joined(separator: " + ")))"
        return """
            d(x) AS (SELECT x'\(table)'),
            m(h, k) AS (SELECT lower((\(manifest("latestRootBlobIdHex")))), coalesce((\(manifest("manifestVersion"))), 1)),
            r(v, z, b) AS (SELECT k.value, length(k.value), CASE m.k WHEN 2 THEN 5 + \(header) ELSE 1 END
              FROM m, d, cursorDiskKV k WHERE k.key = \(blobKey) || m.h\(root.map { " AND m.h <> '\($0)'" } ?? "")),
            j(t) AS (SELECT CAST(substr(r.v, 5, r.b - 5) AS TEXT) FROM r WHERE r.b > 5),
            w(s, at, t, l, base, c, n) AS (
              SELECT 0, b, 0, 0, b, substr(v, b, \(chunk)), 0 FROM r
              UNION ALL
              SELECT CASE w.s WHEN 0 THEN 1 WHEN 1 THEN CASE w.t & 7 WHEN 2 THEN 2 ELSE 0 END ELSE 0 END,
                \(next),
                CASE w.s WHEN 0 THEN \(varint("w.c", position)) ELSE w.t END,
                CASE w.s WHEN 1 THEN \(varint("w.c", position)) ELSE 0 END,
                CASE WHEN \(leavesChunk) THEN \(next) ELSE w.base END,
                CASE WHEN \(leavesChunk) THEN substr(r.v, \(next), \(chunk)) ELSE w.c END,
                w.n + (w.s = 1 AND w.t = 66)
               FROM w, d, r WHERE w.at <= r.z),
            a(i, h) AS (
              SELECT n - 1, lower(hex(substr(c, at - base + 1, 32)))
                FROM w WHERE s = 2 AND t = 66 AND l = 32 AND NOT EXISTS (SELECT 1 FROM j)
              UNION ALL
              SELECT CAST(substr(k.key, 17) AS INTEGER), lower(hex(k.value)) FROM j, cursorDiskKV k
               WHERE k.key >= 'agentHost:turns:' || printf('%012d', json_extract(j.t, '$.turns[0]'))
                 AND k.key < 'agentHost:turns:' || printf('%012d', json_extract(j.t, '$.turns[1]'))
              UNION ALL
              SELECT json_extract(j.t, '$.turns[1]'), lower(json_extract(j.t, '$.lastTurn')) FROM j
               WHERE json_extract(j.t, '$.lastTurn') IS NOT NULL)
            """
    }

    private static func turnTables(_ turns: String, bound: GrokStorePosition?, from cursor: GrokStoreCursor?) -> String {
        let marks = "(\(promptMark), \(stepMark))"
        let start = (3...6).map { "WHEN substr(k.value, \($0), 2) IN \(marks) THEN \($0)" }.joined(separator: " ")
        let first = cursor.map { "CASE u.i WHEN \($0.turn) THEN \(max($0.items - checkedItems, 0)) ELSE 0 END" } ?? "0"
        let limit = bound.map { " AND (q.i < \($0.turn) OR q.n + 1 < \($0.item))" } ?? ""
        let leavesRun = "q.p + 34 - q.b >= \(runLength)"
        return """
            u(i, h, p) AS (SELECT a.i, a.h, CASE \(start) ELSE 0 END
              FROM (\(turns)) a JOIN cursorDiskKV k ON k.key = \(blobKey) || a.h),
            q(i, n, p, h, b, c) AS (
              SELECT u.i, \(first), u.p + 34 * (\(first)), u.h, u.p + 34 * (\(first)),
                substr(k.value, u.p + 34 * (\(first)), \(runLength + 2))
               FROM u JOIN cursorDiskKV k ON k.key = \(blobKey) || u.h
               WHERE u.p > 0 AND substr(k.value, u.p + 34 * (\(first)), 2) IN \(marks)
              UNION ALL
              SELECT q.i, q.n + 1, q.p + 34, q.h, CASE WHEN \(leavesRun) THEN q.p + 34 ELSE q.b END,
                CASE WHEN \(leavesRun) THEN (SELECT substr(k.value, q.p + 34, \(runLength + 2)) FROM cursorDiskKV k
                  WHERE k.key = \(blobKey) || q.h) ELSE q.c END
               FROM q WHERE substr(q.c, q.p + 35 - q.b, 2) = \(stepMark)\(limit)),
            g(i, n, h) AS (SELECT i, n, lower(hex(substr(c, p - b + 3, 32))) FROM q)
            """
    }

    private static func sizes(_ source: String, newestFirst: Bool) -> String {
        let order = newestFirst ? "y.i DESC, y.n DESC" : "y.i, y.n"
        return """
            y(i, n, h, z, c) AS (SELECT s.i, s.n, s.h, coalesce(length(k.value), 0),
              CASE WHEN s.n = 0 THEN \(promptLimit)
               WHEN substr(k.value, 1, 1) = x'12'
                THEN CASE WHEN instr(substr(k.value, 3, 4), x'62') > 0 THEN \(editLimit) ELSE \(toolLimit) END
               ELSE \(textLimit) END
              FROM (\(source)) s LEFT JOIN cursorDiskKV k ON k.key = \(blobKey) || s.h),
            o(i, n, h, z, c, e) AS (SELECT y.i, y.n, y.h, y.z, y.c, sum(min(y.z, y.c) + 128) OVER (ORDER BY \(order)) FROM y)
            """
    }

    private static func itemLine(
        _ turn: String, _ item: String, _ hash: String, value: String, size: String, limit: String
    ) -> String {
        """
        'B ' || \(turn) || ' ' || \(item) || ' ' || \(hash) || ' ' || \(size) || ' ' || hex(substr(\(value), 1, \(limit)))
          || ' ' || CASE WHEN \(size) > \(limit) THEN hex(substr(\(value), -\(tailLength))) ELSE '' END
        """
    }

    private static let turnCount = """
        SELECT 'N ' || coalesce(min(i), 0) || ' ' || coalesce(max(i) + 1, 0) FROM a WHERE EXISTS (SELECT 1 FROM r)
        """

    private static let rootFields = """
        SELECT 'G ' || (w.t >> 3) || ' ' || hex(substr(r.v, w.at, min(w.l, \(fieldLimit)))) FROM w, r
         WHERE w.s = 2 AND w.t IN (34, 74)
        UNION ALL
        SELECT * FROM (SELECT 'G 1000 ' || hex(substr(r.v, w.at, min(w.l, \(tailLength)))) FROM w, r
         WHERE w.s = 2 AND w.t = 8002 ORDER BY w.at DESC LIMIT \(shellEndLimit))
        """

    private static func turnLines(_ filter: String) -> String {
        """
        SELECT 'U ' || u.i || ' ' || hex(substr(k.value, 1, 1)) || ' '
          || CASE WHEN u.p > 0 THEN hex(substr(k.value, u.p, 1)) ELSE '-' END || ' ' || coalesce(x.n, 0) || ' '
          || hex(substr(k.value, CASE WHEN u.p > 0 THEN u.p + 34 * coalesce(x.n, 0) ELSE 1 END, \(toolLimit)))
          FROM u JOIN cursorDiskKV k ON k.key = \(blobKey) || u.h
          LEFT JOIN (SELECT i, max(n) + 1 AS n FROM q GROUP BY i) x ON x.i = u.i\(filter)
        """
    }

    private static func page(
        turns: String, bound: GrokStorePosition?, budget: Int, rootFields: Bool
    ) -> String {
        let shown = bound.map { " AND u.i < \($0.turn)" } ?? ""
        var parts = [turnCount]
        if rootFields { parts.append(self.rootFields) }
        parts += [
            turnLines(
                " WHERE u.i >= coalesce((SELECT min(i) FROM o WHERE e - min(z, c) < \(budget)), (SELECT max(i) FROM u))\(shown)"),
            """
            SELECT \(itemLine("o.i", "o.n", "o.h", value: "k.value", size: "o.z", limit: "o.c"))
              FROM o LEFT JOIN cursorDiskKV k ON k.key = \(blobKey) || o.h WHERE o.e - min(o.z, o.c) < \(budget)
            """,
        ]
        let newest = "SELECT i, n, h FROM g ORDER BY i DESC, n DESC LIMIT \(itemsPerRead)"
        return """
            WITH RECURSIVE \(rootTables(unless: nil)),
            \(turnTables(turns, bound: bound, from: nil)),
            \(sizes(newest, newestFirst: true))
            \(parts.joined(separator: "\nUNION ALL\n"))
            """
    }

    private static func changes(_ cursor: GrokStoreCursor) -> String {
        let root = cursor.root.filter(\.isHexDigit).lowercased()
        let isNew = "(i > \(cursor.turn) OR n >= \(cursor.items))"
        let parts = [
            turnCount, rootFields, turnLines(""),
            "SELECT 'H ' || i || ' ' || n || ' ' || h FROM g WHERE NOT \(isNew)",
            """
            SELECT 'H ' || u.i || ' 0 ' || lower(hex(substr(k.value, u.p + 2, 32)))
              FROM u JOIN cursorDiskKV k ON k.key = \(blobKey) || u.h
             WHERE u.i = \(cursor.turn) AND u.p > 0 AND \(cursor.items) > \(checkedItems)
            """,
            """
            SELECT CASE WHEN o.e - min(o.z, o.c) < \(cursor.budget)
             THEN \(itemLine("o.i", "o.n", "o.h", value: "k.value", size: "o.z", limit: "o.c")) ELSE 'X' END
              FROM o LEFT JOIN cursorDiskKV k ON k.key = \(blobKey) || o.h
            """,
        ]
        return """
            WITH RECURSIVE \(rootTables(unless: root)),
            \(turnTables("SELECT i, h FROM a WHERE i >= \(cursor.turn)", bound: nil, from: cursor)),
            \(sizes("SELECT i, n, h FROM g WHERE \(isNew)", newestFirst: false))
            \(parts.joined(separator: "\nUNION ALL\n"))
            """
    }
}
