import Foundation

/// One read of one OpenCode session from OpenCode's own database on the
/// Host (ADR 0025). `OpenCodeProbe` turns it into a fixed, read-only script
/// and parses what that script prints.
package struct OpenCodeQuery: Equatable, Sendable {
    package enum Kind: Equatable, Sendable {
        /// The newest rows that fit `budget` bytes of slimmed JSON, with the
        /// session, its inbox and the names of other stores.
        case tail(budget: Int)
        /// What changed since the cursor's read, or only the event counter
        /// when nothing did.
        case poll(OpenCodePollCursor)
        /// The rows below `before`, newest first within `budget`, printed
        /// oldest first.
        case older(before: Int64, budget: Int)
        /// One row again, its tool output cut at `outputLimit` characters
        /// rather than the usual 16 Ki.
        case row(seq: Int64, outputLimit: Int)
        /// The newest root sessions started in a directory, for Chat's candidate
        /// list (ADR 0034). It reads no session, so the query names none.
        case recentSessions(directory: String, limit: Int)
        case savedSessions(since: Int64, before: OpenCodeSessionCursor? = nil, limit: Int)
    }

    /// Which OpenCode's tables hold the session.
    package enum Tables: Equatable, Sendable {
        /// OpenCode 2's `session_v2` and `session_message`, where 2.x also keeps
        /// the sessions it imported from 1.x.
        case v2
        case v2Parts
        case v1
    }

    package var session: OpenCodeSessionID?
    package var kind: Kind
    package var tables: Tables = .v2
    package var readsClosedStore = false
    /// The database the Agent declared (`OpenCodeDeclaration`), or nil for
    /// OpenCode's default one.
    package var database: String?

    package init(
        session: OpenCodeSessionID? = nil, kind: Kind, tables: Tables = .v2, readsClosedStore: Bool = false,
        database: String? = nil
    ) {
        self.session = session
        self.kind = kind
        self.tables = tables
        self.readsClosedStore = readsClosedStore
        self.database = database
    }
}

/// What a poll already holds, so the query reads only what changed.
package struct OpenCodeSessionCursor: Equatable, Hashable, Sendable {
    package var updated: Int64
    package var id: String

    package init(updated: Int64, id: String) {
        self.updated = updated
        self.id = id
    }
}

package struct OpenCodePollCursor: Equatable, Sendable {
    /// The session's event counter at the last read; nil always reads as
    /// changed.
    package var eventSeq: Int64?
    /// The window the source holds: the oldest and newest row it read.
    package var lowSeq: Int64
    package var highSeq: Int64
    /// Rows the source holds in `lowSeq...highSeq`. A store that counts a
    /// different number has deleted rows, as a committed revert does.
    package var knownInWindow: Int
    /// Rows still running, read again on every changed poll. At most 64;
    /// the source reads the tail instead when more are open.
    package var openRows: [Int64]
    /// Milliseconds: the newest `time_updated` seen, minus 2 s, so a row
    /// updated in the same millisecond as the last read is read again.
    package var updatedSince: Int64
    package var budget: Int

    package init(eventSeq: Int64? = nil, lowSeq: Int64, highSeq: Int64, knownInWindow: Int, openRows: [Int64], updatedSince: Int64, budget: Int) {
        self.eventSeq = eventSeq
        self.lowSeq = lowSeq
        self.highSeq = highSeq
        self.knownInWindow = knownInWindow
        self.openRows = openRows
        self.updatedSince = updatedSince
        self.budget = budget
    }
}

package enum OpenCodeQueryResponse: Equatable, Sendable {
    /// The event counter has not moved since the cursor's read.
    case unchanged(eventSeq: Int64?)
    case records(OpenCodeRecords)
    case sessionParts
    /// The store has no such session. `otherStores` names the store files
    /// beside the default one (`opencode-<channel>.db`), on tail reads only.
    case sessionMissing(otherStores: [String])
    case unavailable(OpenCodeStoreProblem)
}

/// Everything one query printed between its markers, as lines for the
/// reducer (`{"k":"session",…}`, `{"k":"inbox",…}` and `{"k":"row",…}`).
package struct OpenCodeRecords: Equatable, Sendable {
    package var sqliteVersion: String?
    package var eventSeq: Int64?
    package var sessionLine: Data?
    package var inboxLine: Data?
    /// Ascending `seq`.
    package var rows: [OpenCodeRowLine]
    /// The session's oldest row, on tail, poll and older reads.
    package var firstSeq: Int64?
    /// Rows the store holds in the poll cursor's window, on polls only.
    package var windowCount: Int?
    /// The poll found more than its budget, or the output was cut before the
    /// reader's exit line: read the tail instead.
    package var overflow: Bool
    /// Blank or untagged lines between the markers, such as a row cut at
    /// the output cap.
    package var ignoredLines: Int
    /// On a `recentSessions` read, newest first.
    package var recentSessions: [OpenCodeRecentSession] = []

    package init(sqliteVersion: String? = nil, eventSeq: Int64? = nil, sessionLine: Data? = nil, inboxLine: Data? = nil, rows: [OpenCodeRowLine], firstSeq: Int64? = nil, windowCount: Int? = nil, overflow: Bool, ignoredLines: Int, recentSessions: [OpenCodeRecentSession] = []) {
        self.sqliteVersion = sqliteVersion
        self.eventSeq = eventSeq
        self.sessionLine = sessionLine
        self.inboxLine = inboxLine
        self.rows = rows
        self.firstSeq = firstSeq
        self.windowCount = windowCount
        self.overflow = overflow
        self.ignoredLines = ignoredLines
        self.recentSessions = recentSessions
    }
}

/// One row of a `recentSessions` read.
package struct OpenCodeRecentSession: Decodable, Equatable, Sendable {
    package let id: String
    package let title: String?
    /// Milliseconds since the epoch.
    package let updated: Int64
    package var directory: String?

    package init(id: String, title: String?, updated: Int64, directory: String? = nil) {
        self.id = id
        self.title = title
        self.updated = updated
        self.directory = directory
    }
}

package struct OpenCodeRowLine: Equatable, Sendable {
    package var id: String
    package var seq: Int64
    package var timeUpdated: Int64
    /// The row cannot change any more: a completed step, compaction or shell
    /// command, or a row type OpenCode never updates.
    package var isFinal: Bool
    package var line: Data

    package init(id: String, seq: Int64, timeUpdated: Int64, isFinal: Bool, line: Data) {
        self.id = id
        self.seq = seq
        self.timeUpdated = timeUpdated
        self.isFinal = isFinal
        self.line = line
    }
}

/// Why a Host's OpenCode store cannot answer, before any session is read.
package enum OpenCodeStoreProblem: Equatable, Sendable {
    /// No database at the default path, shown with `~` for the home directory.
    case noStore(path: String)
    /// No database at the path the Agent declared, shown the same way.
    case noDeclaredStore(path: String)
    /// The Host has neither `sqlite3` nor a usable `python3`.
    case noReader
    /// The reader's SQLite is older than 3.25, lacks JSON1, or cannot parse
    /// the statements on its parser stack.
    case readerTooOld(String)
    /// The database's `-wal` or `-shm` file is missing: OpenCode is not
    /// running, and a read-only open would create them or fail.
    case storeClosed
    /// Only OpenCode 1.x tables exist, or on a tail read, the session is not in
    /// OpenCode 2's tables while 1.x tables are there: read them instead.
    case olderOpenCode
    /// Tables or columns Chat reads are missing (`table.column`).
    case layout(missing: [String])
}

/// The same bounded, read-only session query on any SSH backend that serves OpenCode history.
package protocol OpenCodeReading: Sendable {
    /// Reads one OpenCode session from OpenCode's own database on the Host
    /// (ADR 0025): one read-only script over one exec, one query at a time
    /// per connection. A query past its deadline throws `.hostFileTimedOut`
    /// and never redials the Host; a reader failure that is no store problem
    /// Chat can name throws `.hostStoreUnreadable`.
    func queryOpenCode(_ query: OpenCodeQuery) async throws -> OpenCodeQueryResponse
}

package extension OpenCodeReading {
    func queryOpenCode(_ query: OpenCodeQuery) async throws -> OpenCodeQueryResponse {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }
}
