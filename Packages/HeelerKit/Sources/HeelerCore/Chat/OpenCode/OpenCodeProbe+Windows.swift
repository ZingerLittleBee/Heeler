import Foundation

package extension OpenCodeProbe {
    static func windowsRequest(_ query: OpenCodeQuery, nonce: String) -> Data {
        windowsRequest(
            statements: statements(query), database: query.database, readsClosedStore: query.readsClosedStore,
            listsOtherStores: query.listsOtherStores, nonce: nonce)
    }

    static func windowsRequest(
        statements: [String], database: String?, readsClosedStore: Bool, listsOtherStores: Bool, nonce: String
    ) -> Data {
        let flags = [readsClosedStore, listsOtherStores].map { $0 ? "1" : "0" }.joined()
        let database = database.flatMap(OpenCodeDeclaration.windowsDatabasePath) ?? ""
        var statements = statements
        statements.insert("BEGIN", at: 1)
        statements.insert("PRAGMA query_only = 1", at: 0)
        statements.append("COMMIT")
        let lines = [nonce, flags, database, statements.joined(separator: ";\n"), windowsRequestEnd]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    static func windowsAnswerEnd(nonce: String) -> Data {
        Data("\(windowsDoneMarker)\(nonce)\n".utf8)
    }

    static func parseWindows(
        _ answer: Data, exitStatus: Int32, nonce: String, query: OpenCodeQuery
    ) throws -> OpenCodeQueryResponse {
        try parse(
            stdout: answer, stderr: windowsFailure(in: answer, nonce: nonce), exitStatus: exitStatus, nonce: nonce,
            query: query)
    }

    static func windowsFailure(in answer: Data, nonce: String) -> Data {
        answer.range(of: Data("\n\(endMarker(nonce: nonce))\n".utf8)).map {
            Data(answer[$0.upperBound...].dropLast(windowsAnswerEnd(nonce: nonce).count))
        } ?? Data()
    }

    private static let windowsRequestEnd = "#__HEELER_OC_REQUEST_END__"
    private static let windowsDoneMarker = "__HEELER_OC_DONE_"
    private static let windowsIdleMilliseconds = 120_000
    private static let windowsQueryMilliseconds = 20_000

    static let windowsReader = """
        $ErrorActionPreference='Stop'
        Add-Type -ReferencedAssemblies System.Core -TypeDefinition @'
        using System;
        using System.Collections.Generic;
        using System.Diagnostics;
        using System.IO;
        using System.Linq;
        using System.Runtime.InteropServices;
        using System.Text;
        using System.Text.RegularExpressions;
        using System.Threading;
        public static class HeelerStore {
            [DllImport("winsqlite3")] static extern int sqlite3_open_v2(byte[] file, out IntPtr db, int flags, IntPtr vfs);
            [DllImport("winsqlite3")] static extern int sqlite3_close(IntPtr db);
            [DllImport("winsqlite3", CallingConvention = CallingConvention.Cdecl)] static extern int sqlite3_db_config(IntPtr db, int option, int value, IntPtr previous);
            [DllImport("winsqlite3")] static extern int sqlite3_busy_timeout(IntPtr db, int milliseconds);
            [DllImport("winsqlite3")] static extern IntPtr sqlite3_errmsg(IntPtr db);
            [DllImport("winsqlite3")] static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int length, out IntPtr statement, IntPtr tail);
            [DllImport("winsqlite3")] static extern int sqlite3_step(IntPtr statement);
            [DllImport("winsqlite3")] static extern IntPtr sqlite3_column_text(IntPtr statement, int column);
            [DllImport("winsqlite3")] static extern int sqlite3_column_bytes(IntPtr statement, int column);
            [DllImport("winsqlite3")] static extern int sqlite3_finalize(IntPtr statement);
            const int ReadOnly = 1, Uri = 0x40, NoCheckpointOnClose = 1006, Row = 100, Done = 101;

            static byte[] Terminated(string text) { return Encoding.UTF8.GetBytes(text + "\\0"); }
            static byte[] Copy(IntPtr source, int count) {
                var bytes = new byte[count];
                if (count > 0) Marshal.Copy(source, bytes, 0, count);
                return bytes;
            }
            static string Failure(IntPtr db) {
                IntPtr message = sqlite3_errmsg(db);
                int count = 0;
                while (Marshal.ReadByte(message, count) != 0) count++;
                return "Error: " + Encoding.UTF8.GetString(Copy(message, count)) + "\\n";
            }
            static void Put(Stream answer, string text) {
                var bytes = Encoding.UTF8.GetBytes(text);
                answer.Write(bytes, 0, bytes.Length);
            }

            static string Run(Stream rows, long limit, IntPtr db, string[] statements) {
                foreach (var sql in statements) {
                    IntPtr statement;
                    if (sqlite3_prepare_v2(db, Terminated(sql), -1, out statement, IntPtr.Zero) != 0) return Failure(db);
                    int code;
                    while ((code = sqlite3_step(statement)) == Row && rows.Length < limit) {
                        IntPtr text = sqlite3_column_text(statement, 0);
                        if (text == IntPtr.Zero) continue;
                        var bytes = Copy(text, sqlite3_column_bytes(statement, 0));
                        rows.Write(bytes, 0, bytes.Length);
                        rows.WriteByte(10);
                    }
                    string failure = code == Row || code == Done ? null : Failure(db);
                    sqlite3_finalize(statement);
                    if (failure != null || code == Row) return failure;
                }
                return null;
            }

            static string Read(MemoryStream answer, string file, bool immutable, string[] statements) {
                IntPtr db;
                long limit = answer.Length + \(outputCap);
                string source = immutable ? "file:///" + file.Replace('\\\\', '/') + "?mode=ro&immutable=1" : file;
                string failure;
                try {
                    if (sqlite3_open_v2(Terminated(source), out db, immutable ? ReadOnly | Uri : ReadOnly, IntPtr.Zero) != 0) failure = Failure(db);
                    else {
                        sqlite3_db_config(db, NoCheckpointOnClose, 1, IntPtr.Zero);
                        sqlite3_busy_timeout(db, 1000);
                        failure = Run(answer, limit, db, statements);
                    }
                    sqlite3_close(db);
                } catch (TypeLoadException) {
                    Put(answer, "P noreader\\n");
                    return null;
                }
                Put(answer, "Z " + (failure == null ? 0 : 1) + "\\n");
                if (answer.Length > limit) answer.SetLength(limit);
                return failure;
            }

            static void Answer(Stream output, string nonce, string flags, string declared, string[] statements) {
                string home = Environment.GetEnvironmentVariable("USERPROFILE");
                string data = Environment.GetEnvironmentVariable("XDG_DATA_HOME");
                if (data == null || !Regex.IsMatch(data, @"^([A-Za-z]:|\\\\)[\\\\/]")) data = home + @"\\.local\\share";
                string folder = data + @"\\opencode";
                string file = declared.Length == 0 ? folder + @"\\opencode.db"
                    : declared[0] == '~' ? home + declared.Substring(1).Replace('/', '\\\\') : declared;
                bool open = File.Exists(file + "-wal") && File.Exists(file + "-shm");
                bool immutable = flags[0] == '1' && !File.Exists(file + "-wal") && !File.Exists(file + "-shm")
                    && Regex.IsMatch(file, "^[A-Za-z]:[^?#%]*$");
                var answer = new MemoryStream();
                string failure = null;
                Put(answer, "\(beginMarker(nonce: ""))" + nonce + "\\n");
                if (!File.Exists(file)) {
                    string shown = file.StartsWith(home + @"\\", StringComparison.OrdinalIgnoreCase) ? "~" + file.Substring(home.Length) : file;
                    Put(answer, "P nodb " + Regex.Replace(shown, "[^ -~]", "?") + "\\n");
                } else if (!open && !immutable) Put(answer, "P closed\\n");
                else failure = Read(answer, file, immutable, statements);
                Put(answer, "W " + (File.Exists(file + "-wal") ? 1 : 0) + " " + (File.Exists(file + "-shm") ? 1 : 0) + "\\n");
                if (flags[1] == '1' && Directory.Exists(folder)) {
                    var names = Directory.GetFiles(folder, "opencode-*.db").Select(Path.GetFileName)
                        .Where(name => Regex.IsMatch(name, "^[A-Za-z0-9._-]+$")).OrderBy(name => name, StringComparer.Ordinal).Take(8).ToArray();
                    if (names.Length > 0) Put(answer, "O " + string.Join(" ", names) + "\\n");
                }
                Put(answer, "\\n\(endMarker(nonce: ""))" + nonce + "\\n" + failure + "\(windowsDoneMarker)" + nonce + "\\n");
                answer.WriteTo(output);
                output.Flush();
            }

            static string Next(TextReader input) {
                var line = input.ReadLineAsync();
                return line.Wait(\(windowsIdleMilliseconds)) ? line.Result : null;
            }

            public static void Serve(TextReader input, Stream output) {
                while (true) {
                    var lines = new List<string>();
                    string line;
                    while ((line = Next(input)) != "\(windowsRequestEnd)") {
                        if (line == null) return;
                        lines.Add(line);
                    }
                    using (new Timer(late => Process.GetCurrentProcess().Kill(), null, \(windowsQueryMilliseconds), Timeout.Infinite))
                        Answer(output, lines[0], lines[1], lines[2],
                            string.Join("\\n", lines.Skip(3)).Split(new[] { ";\\n" }, StringSplitOptions.None));
                }
            }
        }
        '@
        [HeelerStore]::Serve(\(PowerShellCommand.inputReader),[Console]::OpenStandardOutput())
        exit 0
        """
}
