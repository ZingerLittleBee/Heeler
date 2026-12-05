import Foundation

/// One exec's worth of Host Helper work (ADR 0033): the POSIX script, and the
/// step it carries out, so a scripted Host can act on the step while the script
/// itself runs against real shells in `scripts/test-host-helper-scripts.py`.
package struct HostHelperScript: Sendable, Equatable {
    package enum Step: Sendable, Equatable {
        /// Everything the app needs to know, in one read that changes nothing.
        case probe
        /// Only the directories the Helper's paths come from.
        case locate
        /// Runs the Helper's `extensions/extension-folders.js`, by its text since
        /// the Helper may not be on this Host yet.
        case listExtensionFolders(node: String, lister: String, home: String)
        /// Creates each folder that is missing, parents first, and says which.
        /// `privateFolder` ends at 0700 whether or not it was new.
        case makeFolders([String], privateFolder: String)
        /// Clears what an interrupted install left, then makes a private
        /// staging directory and its subfolders.
        case prepareStaging(directory: String, staging: String, folders: [String])
        /// Each regular file's SHA-256 under `root`, but its `manifest.json`.
        case hashTree(root: String)
        /// Moves `staging` to `app`, replacing whatever was there.
        case promote(staging: String, app: String)
        case systemctl([String])
        case launchctl([String])
        /// A LaunchAgent's own fields from `launchctl print`, and its exit status.
        case launchdHealth(service: String)
        /// Boots a LaunchAgent out and, once it is gone, deletes its property list
        /// in the same exec, so no read in between finds a list to load back.
        case bootOutAndRemove(service: String, propertyList: String)
        case enableLinger(user: String)
        case removeFiles([String])
        /// Removes each folder that is empty, in the order given.
        case removeEmptyFolders([String])
        case removeTree(String, keeping: [String] = [])
        /// Clears what an install that never finished left in the Helper directory
        /// and beside the files `record` names: staging folders, a previous `app`
        /// and half-written temporary files. With a record, and no Helper in place, no
        /// file it names on the Host and nothing else in the directory, the record
        /// goes too, with each of its folders that is then empty. With `quietMinutes`,
        /// anything of those written more recently may be an install still running,
        /// and the step leaves everything as it is.
        case tidyInterruptedInstall(directory: String, record: RecordedPaths?, quietMinutes: Int?)
        /// Runs the Helper's own Usage query for a session, whose folder it makes
        /// so the Helper comes to follow that session's core. The whole answer
        /// is framed and capped, so a cut-off report can never read as complete.
        case usageQuery(
            timeZone: String, claudeLimits: Bool, codexLimits: Bool = true,
            agyLimits: Bool = true, session: String)
        /// Runs the Helper's own Usage query for a tmux server, whose stored
        /// paths live under `tmux/<socket>`, and writes `storedPaths` there when
        /// the Helper is installed so it comes to follow that server too. Makes
        /// no core session folder.
        case tmuxUsageQuery(
            timeZone: String, claudeLimits: Bool, codexLimits: Bool = true,
            agyLimits: Bool = true, socket: String, storedPaths: String? = nil)
        case refreshTmuxPaths(socket: String, storedPaths: String)
        case rexUsageQuery(
            timeZone: String, claudeLimits: Bool, codexLimits: Bool = true,
            agyLimits: Bool = true, socketPath: String? = nil)
        case refreshRexSocket(socketPath: String)
    }

    /// What an install record names, for `tidyInterruptedInstall`.
    package struct RecordedPaths: Sendable, Equatable {
        package var files: [String]
        /// The record's folders and the Helper directory, deepest first.
        package var folders: [String]

        package init(files: [String], folders: [String]) {
            self.files = files
            self.folders = folders
        }
    }

    /// The unit's name, one per SSH user.
    package static let unitName = "heeler-host-helper.service"
    /// The Helper directory under the user's data home.
    package static let helperDirectorySuffix = "heeler/host-helper"
    /// Where the Helper's files sit in that directory, apart from the
    /// registrations and seen marks that outlive a replacement.
    package static let appFolderName = "app"
    package static let manifestFileName = "manifest.json"
    package static let stagingPrefix = "staging-"
    /// The install record, which the Helper directory holds.
    package static let recordFileName = "installed.json"
    /// What an SFTP write names its file until it renames it into place.
    package static let temporarySuffix = ".tmp-"
    /// How long a leftover has to lie untouched before a read takes it for one. An
    /// install writes each file within one SFTP request's deadline of the last.
    package static let quietMinutesBeforeTidying = 5
    /// What the Helper places in each folder Pi and Oh My Pi load extensions from.
    package static let extensionFileName = "heeler-session.js"
    /// That folder's name in an Agent's own directory.
    package static let extensionFolderName = "extensions"
    /// Beside it, where the extension keeps a Rex terminal's session, one
    /// `<pid>.json` per process (ADR 0056).
    package static let rexSessionFolderName = "heeler-session"
    /// What every extension that reports inside a Rex terminal reads, so a
    /// copy without it is one from before it could.
    package static let rexExtensionMark = "Rex session report format v2"
    /// That file in the Helper's tree.
    package static let extensionPath = "extensions/\(extensionFileName)"
    /// The script that finds those folders, in the Helper's tree.
    package static let extensionFoldersPath = "extensions/extension-folders.js"
    package static let limitsOnlyUnsupportedLine = "limits-only-unsupported"

    package struct UsageQueryOptions: Sendable, Equatable {
        package var forceRefresh: Bool = false
        package var limitsOnly: Bool = false
        package var skipFlagProbes: Bool = false

        package init(forceRefresh: Bool = false, limitsOnly: Bool = false, skipFlagProbes: Bool = false) {
            self.forceRefresh = forceRefresh
            self.limitsOnly = limitsOnly
            self.skipFlagProbes = skipFlagProbes
        }
    }

    package let step: Step
    package let nonce: String
    package let usageOptions: UsageQueryOptions
    package let text: String

    package init(_ step: Step, nonce: String, usageOptions: UsageQueryOptions = .init()) {
        self.step = step
        self.nonce = nonce
        self.usageOptions = usageOptions
        text = Self.text(for: step, nonce: nonce, usageOptions: usageOptions)
    }

    /// A user unit's `systemctl` under the runtime directory a login would
    /// have, since a Host without `pam_systemd` leaves it unset. Every
    /// `systemctl --user` the app runs starts this way.
    package static func systemctlCommand(_ arguments: [String]) -> String {
        let quoted = arguments.map(quote).joined(separator: " ")
        return "XDG_RUNTIME_DIR=\"${XDG_RUNTIME_DIR:-/run/user/$(id -u)}\" systemctl --user \(quoted)"
    }

    package static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func text(for step: Step, nonce: String, usageOptions: UsageQueryOptions) -> String {
        let lines: [String]
        switch step {
        case .probe: lines = probe
        case .locate: lines = locations
        case .listExtensionFolders(let node, let lister, let home):
            // The script itself is this shell's stdin, so Node must not read it.
            lines = ["\(quote(node)) --input-type=module -e \(quote(lister)) \(quote(home)) </dev/null"]
        case .makeFolders(let folders, let privateFolder):
            // A function, so a failure still ends the frame and the app learns
            // which folders it would otherwise leave behind.
            lines = ["umask 077", "__h_make() {"]
                + folders.map { folder in
                    let path = quote(folder)
                    return "if [ ! -d \(path) ]; then mkdir -- \(path) || return 1; "
                        + "printf 'created %s\\n' \(path); fi"
                }
                // Paths are absolute, and BSD chmod takes no `--`.
                + ["chmod 700 \(quote(privateFolder)) || return 1", "}", "__h_make"]
        case .prepareStaging(let directory, let staging, let folders):
            let dir = quote(directory)
            lines = [
                "umask 077",
                "rm -rf -- \(dir)/\(stagingPrefix)* \(dir)/\(appFolderName).old-*",
                "mkdir -p -- \(([staging] + folders).map(quote).joined(separator: " ")) || exit 1",
            ]
        case .hashTree(let root):
            lines = hashes(under: quote(root))
        case .promote(let staging, let app):
            let old = quote("\(app).old-\(nonce)")
            lines = [
                "if [ -e \(quote(app)) ]; then mv -- \(quote(app)) \(old) || exit 1; fi",
                "if ! mv -- \(quote(staging)) \(quote(app)); then "
                    + "[ ! -e \(old) ] || mv -- \(old) \(quote(app)); exit 1; fi",
                "rm -rf -- \(old)",
            ]
        case .systemctl(let arguments):
            lines = ["LC_ALL=C; export LC_ALL", systemctlCommand(arguments)]
        case .launchctl(let arguments):
            lines = ["LC_ALL=C; export LC_ALL", "launchctl \(arguments.map(quote).joined(separator: " "))"]
        case .launchdHealth(let service):
            lines = [
                "LC_ALL=C; export LC_ALL",
                "__h_print=$(launchctl print \(quote(service)))",
                "__h_print_status=$?",
                ownFieldsOfPrint(prefix: ""),
                "(exit \"$__h_print_status\")",
            ]
        case .bootOutAndRemove(let service, let propertyList):
            let done = HostHelperLaunchAgent.bootoutDone.map(String.init).joined(separator: "|")
            lines = [
                "LC_ALL=C; export LC_ALL",
                "launchctl bootout \(quote(service))",
                "__h_bootout=$?",
                "case \"$__h_bootout\" in \(done)) rm -f -- \(quote(propertyList)) ;; esac",
                "(exit \"$__h_bootout\")",
            ]
        case .enableLinger(let user):
            // Never waits on an administrator's password: a refusal comes back.
            lines = ["LC_ALL=C; export LC_ALL", "loginctl --no-ask-password enable-linger \(quote(user))"]
        case .removeFiles(let files):
            lines = files.isEmpty ? [":"] : ["rm -f -- \(files.map(quote).joined(separator: " "))"]
        case .removeEmptyFolders(let folders):
            lines = folders.isEmpty ? [":"] : folders.map { "rmdir -- \(quote($0)) 2>/dev/null || :" }
        case .removeTree(let path, let keeping):
            if keeping.isEmpty {
                lines = ["rm -rf -- \(quote(path))"]
            } else {
                let keep = keeping.map { "! -name \(quote($0))" }.joined(separator: " ")
                lines = [
                    "if [ -d \(quote(path)) ]; then",
                    "  (cd \(quote(path)) && find . -mindepth 1 -maxdepth 1 \(keep) -exec rm -rf -- {} +) || exit 1",
                    "  rmdir -- \(quote(path)) 2>/dev/null || :",
                    "fi",
                ]
            }
        case .tidyInterruptedInstall(let directory, let record, let quietMinutes):
            lines = tidy(directory: directory, record: record, quietMinutes: quietMinutes)
        case .usageQuery(let timeZone, let claudeLimits, let codexLimits, let agyLimits, let session):
            lines = usageQuery(
                timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                agyLimits: agyLimits, folder: "sessions", flag: "--session",
                name: session, prepare: ["  mkdir -p -- \"$__h_target\" || return 1"],
                nonce: nonce, options: usageOptions)
        case .tmuxUsageQuery(let timeZone, let claudeLimits, let codexLimits, let agyLimits, let socket, let storedPaths):
            let prepare: [String] =
                if let storedPaths, !storedPaths.isEmpty {
                    writeStoredTmuxPaths(storedPaths, nonce: nonce, failCommand: nil)
                } else {
                    []
                }
            lines = usageQuery(
                timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                agyLimits: agyLimits, folder: "tmux", flag: "--tmux",
                name: socket, prepare: prepare, nonce: nonce, options: usageOptions)
        case .refreshTmuxPaths(let socket, let storedPaths):
            lines = [
                "LC_ALL=C; export LC_ALL",
                "umask 077",
                dataHome,
                "__h_dir=\"$__h_data\"/\(quote(helperDirectorySuffix))",
                "__h_app=\"$__h_dir\"/\(quote(appFolderName))",
                "__h_target=\"$__h_dir\"/tmux/\(quote(socket))",
                "if [ -f \"$__h_app/main.js\" ] || [ -f \"$__h_target/paths.json\" ]; then",
            ] + writeStoredTmuxPaths(storedPaths, nonce: nonce, failCommand: "exit 1") + [
                "fi",
            ]
        case .rexUsageQuery(let timeZone, let claudeLimits, let codexLimits, let agyLimits, let socketPath):
            var prepare = [
                "  [ -f \"$__h_app/rex/follower.js\" ] || { printf 'helper-outdated\\n'; return 0; }",
                "  mkdir -p -- \"$__h_target\" || return 1",
            ]
            if let socketPath, !socketPath.isEmpty, let stored = storedRexSocketText(path: socketPath) {
                prepare += writeStoredRexSocket(stored, nonce: nonce, failCommand: nil)
            }
            lines = usageQuery(
                timeZone: timeZone, claudeLimits: claudeLimits, codexLimits: codexLimits,
                agyLimits: agyLimits, folder: "rex", flag: "--rex",
                name: nil, prepare: prepare, nonce: nonce, options: usageOptions)
        case .refreshRexSocket(let socketPath):
            if let stored = storedRexSocketText(path: socketPath) {
                lines = [
                    "LC_ALL=C; export LC_ALL",
                    "umask 077",
                    dataHome,
                    "__h_dir=\"$__h_data\"/\(quote(helperDirectorySuffix))",
                    "__h_app=\"$__h_dir\"/\(quote(appFolderName))",
                    "__h_target=\"$__h_dir\"/rex",
                    "if [ -f \"$__h_app/main.js\" ]; then",
                ] + writeStoredRexSocket(stored, nonce: nonce, failCommand: "exit 1") + [
                    "fi",
                ]
            } else {
                lines = [":"]
            }
        }
        return (["printf '%s begin\\n' \(quote(nonce))"] + lines
            + ["__h_status=$?", "printf '%s end\\n' \(quote(nonce))", "exit \"$__h_status\""])
            .joined(separator: "\n") + "\n"
    }

    /// Application Support on a Mac, whatever `XDG_DATA_HOME` an SSH login has.
    private static let dataHome =
        "case \"$(uname -s)\" in Darwin) __h_data=\"$HOME/Library/Application Support\";; "
        + "*) case \"$XDG_DATA_HOME\" in /*) __h_data=\"$XDG_DATA_HOME\";; *) __h_data=\"$HOME/.local/share\";; esac;; esac"

    private static let locations = [
        dataHome,
        "case \"$XDG_CONFIG_HOME\" in /*) __h_config=\"$XDG_CONFIG_HOME\";; *) __h_config=\"$HOME/.config\";; esac",
        "printf 'home %s\\n' \"$HOME\"",
        "printf 'data %s\\n' \"$__h_data\"",
        "printf 'config %s\\n' \"$__h_config\"",
    ]

    private static func writeStoredTmuxPaths(
        _ storedPaths: String, nonce: String, failCommand: String?
    ) -> [String] {
        let want = storedPaths.trimmingCharacters(in: .newlines)
        guard let failCommand else {
            return [
                "  if mkdir -p -- \"$__h_target\" 2>/dev/null; then",
                "    __h_paths=\"$__h_target/paths.json\"",
                "    __h_want=\(quote(want))",
                "    if [ ! -f \"$__h_paths\" ] || [ \"$(cat \"$__h_paths\" 2>/dev/null)\" != \"$__h_want\" ]; then",
                "      __h_tmp=\"$__h_paths\(temporarySuffix)\(nonce)\"",
                "      (printf '%s\\n' \"$__h_want\" > \"$__h_tmp\" && [ ! -d \"$__h_paths\" ] && mv -f -- \"$__h_tmp\" \"$__h_paths\") 2>/dev/null || rm -f -- \"$__h_tmp\" 2>/dev/null || :",
                "    fi",
                "  fi",
            ]
        }
        return [
            "  mkdir -p -- \"$__h_target\" || \(failCommand)",
            "  __h_paths=\"$__h_target/paths.json\"",
            "  __h_want=\(quote(want))",
            "  if [ ! -f \"$__h_paths\" ] || [ \"$(cat \"$__h_paths\" 2>/dev/null)\" != \"$__h_want\" ]; then",
            "    __h_tmp=\"$__h_paths\(temporarySuffix)\(nonce)\"",
            "    if printf '%s\\n' \"$__h_want\" > \"$__h_tmp\" && [ ! -d \"$__h_paths\" ] && mv -f -- \"$__h_tmp\" \"$__h_paths\"; then :; else rm -f -- \"$__h_tmp\"; \(failCommand); fi",
            "  fi",
        ]
    }

    package static func storedRexSocket(_ socket: RexSocket) -> Data? {
        guard !socket.isWindowsPipe else { return nil }
        return storedRexSocketText(path: socket.path).map { Data(($0 + "\n").utf8) }
    }

    private static func storedRexSocketText(path: String) -> String? {
        guard !RexSocket.isWindowsPipeAddress(path), RemoteShellPath.isQuotableAbsolute(path), !path.hasSuffix("/")
        else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(["socket": path]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func writeStoredRexSocket(
        _ storedSocket: String, nonce: String, failCommand: String?
    ) -> [String] {
        let want = storedSocket.trimmingCharacters(in: .newlines)
        guard let failCommand else {
            return [
                "  if mkdir -p -- \"$__h_target\" 2>/dev/null; then",
                "    __h_sock=\"$__h_target/socket.json\"",
                "    __h_want=\(quote(want))",
                "    if [ ! -f \"$__h_sock\" ] || [ \"$(cat \"$__h_sock\" 2>/dev/null)\" != \"$__h_want\" ]; then",
                "      __h_tmp=\"$__h_sock\(temporarySuffix)\(nonce)\"",
                "      (printf '%s\\n' \"$__h_want\" > \"$__h_tmp\" && [ ! -d \"$__h_sock\" ] && mv -f -- \"$__h_tmp\" \"$__h_sock\") 2>/dev/null || rm -f -- \"$__h_tmp\" 2>/dev/null || :",
                "    fi",
                "  fi",
            ]
        }
        return [
            "  mkdir -p -- \"$__h_target\" || \(failCommand)",
            "  __h_sock=\"$__h_target/socket.json\"",
            "  __h_want=\(quote(want))",
            "  if [ ! -f \"$__h_sock\" ] || [ \"$(cat \"$__h_sock\" 2>/dev/null)\" != \"$__h_want\" ]; then",
            "    __h_tmp=\"$__h_sock\(temporarySuffix)\(nonce)\"",
            "    if printf '%s\\n' \"$__h_want\" > \"$__h_tmp\" && [ ! -d \"$__h_sock\" ] && mv -f -- \"$__h_tmp\" \"$__h_sock\"; then :; else rm -f -- \"$__h_tmp\"; \(failCommand); fi",
            "  fi",
        ]
    }

    private static func usageQuery(
        timeZone: String, claudeLimits: Bool, codexLimits: Bool, agyLimits: Bool,
        folder: String, flag: String, name: String?,
        prepare: [String], nonce: String, options: UsageQueryOptions
    ) -> [String] {
        let missing = "printf '%s\\n' '{\"version\":1,\"runtime\":\"missing\"}'"
        var flags = claudeLimits ? " --claude-limits" : ""
        if options.limitsOnly {
            flags += " --limits-only"
            if !codexLimits { flags += " --no-codex-limits" }
            if !agyLimits { flags += " --no-agy-limits" }
            if options.forceRefresh { flags += " --refresh" }
        } else if options.skipFlagProbes {
            if !codexLimits { flags += " --no-codex-limits" }
            if !agyLimits { flags += " --no-agy-limits" }
            if options.forceRefresh { flags += " --refresh" }
        }
        let targetFlag = name.map { "\(flag) \(quote($0))" } ?? flag
        let query = "\"$__h_app/usage-query.js\" --tz \(quote(timeZone)) \(targetFlag)\(flags)"
        let targetLine =
            if let name {
                "__h_target=\"$__h_dir\"/\(folder)/\(quote(name))"
            } else {
                "__h_target=\"$__h_dir\"/\(folder)"
            }
        var setupExtra: [String] = []
        let runRecorded: [String]
        let runService: [String]
        if options.limitsOnly {
            if !options.skipFlagProbes {
                setupExtra.append(
                    "  grep -q 'limits-only' \"$__h_app/usage-query.js\" 2>/dev/null || { printf '\(Self.limitsOnlyUnsupportedLine)\\n'; return 0; }"
                )
            }
            runRecorded = ["  \"$__h_node\" \(query)"]
            runService = ["      \"$__h_service_node\" \(query)"]
        } else if options.skipFlagProbes || (codexLimits && agyLimits && !options.forceRefresh) {
            runRecorded = ["  \"$__h_node\" \(query)"]
            runService = ["      \"$__h_service_node\" \(query)"]
        } else {
            setupExtra.append("  __h_extra=''")
            if !codexLimits {
                setupExtra.append(
                    "  grep -q 'no-codex-limits' \"$__h_app/usage-query.js\" 2>/dev/null && __h_extra=\"$__h_extra --no-codex-limits\""
                )
            }
            if !agyLimits {
                setupExtra.append(
                    "  grep -q 'no-agy-limits' \"$__h_app/usage-query.js\" 2>/dev/null && __h_extra=\"$__h_extra --no-agy-limits\""
                )
            }
            if options.forceRefresh {
                setupExtra.append(
                    "  grep -q 'limits-only' \"$__h_app/usage-query.js\" 2>/dev/null && __h_extra=\"$__h_extra --refresh\""
                )
            }
            runRecorded = ["  \"$__h_node\" \(query)$__h_extra"]
            runService = ["      \"$__h_service_node\" \(query)$__h_extra"]
        }
        return [
            "LC_ALL=C; export LC_ALL",
            "umask 077",
            "(",
            "printf '%s\\n' \(quote("__HEELER_USAGE_BEGIN_\(nonce)"))",
            dataHome,
            "__h_dir=\"$__h_data\"/\(quote(helperDirectorySuffix))",
            "__h_app=\"$__h_dir\"/\(quote(appFolderName))",
            targetLine,
            nodeGoneFunction,
            "__h_usage() {",
            "  [ -f \"$__h_app/main.js\" ] || { printf 'helper-absent\\n'; return 0; }",
            "  [ -f \"$__h_app/usage-query.js\" ] || { printf 'helper-outdated\\n'; return 0; }",
        ] + prepare + [
            "  if ! IFS= read -r __h_node < \"$__h_target/runtime-node\"; then \(missing); return 0; fi 2>/dev/null",
            "  case \"$__h_node\" in /*) ;; *) \(missing); return 0 ;; esac",
        ] + setupExtra + runRecorded + [
            "  __h_result=$?",
            "  case \"$__h_result\" in 126|127) ;; *) return \"$__h_result\" ;; esac",
            "  case \"$(uname -s)\" in",
            "  Darwin) __h_service_node=$(launchctl print \"user/$(id -u)/\(HostHelperLaunchAgent.label)\" 2>/dev/null | \(programOfPrint)) ;;",
            "  *) case \"$XDG_CONFIG_HOME\" in /*) __h_config=\"$XDG_CONFIG_HOME\";; *) __h_config=\"$HOME/.config\";; esac",
            "     __h_service_node=$(\(programOfUnit)) ;;",
            "  esac",
            "  case \"$__h_service_node\" in *\\\\*) ;; /*)",
            "    if [ \"$__h_service_node\" != \"$__h_node\" ] && [ -f \"$__h_service_node\" ] && [ -x \"$__h_service_node\" ]; then",
        ] + runService + [
            "      __h_result=$?",
            "      case \"$__h_result\" in 126|127) ;; *) return \"$__h_result\" ;; esac",
            "    fi ;;",
            "  esac",
            "  if __h_node_gone \"$__h_service_node\"; then printf '\(serviceNodeGoneLine)\\n'; else \(missing); fi",
            "  return 0",
            "}",
            "__h_usage",
            "__h_result=$?",
            "printf '\\n%s:%s\\n' \(quote("__HEELER_USAGE_END_\(nonce)")) \"$__h_result\"",
            "printf '%s:%s\\n' \(quote("__HEELER_USAGE_DIR_\(nonce)")) \"$__h_target\"",
            ") | head -c 1048576",
        ]
    }

    /// What the probe and a Usage read say of a service whose Node.js has gone.
    package static let serviceNodeGoneLine = "helper-node-gone"
    /// What the probe says of a Helper directory holding something an install
    /// leaves only when it stops partway.
    package static let leftoverLine = "leftover"
    /// What `tidyInterruptedInstall` says when something it would remove may still
    /// be an install's, or once it has removed the record.
    package static let busyLine = "busy"
    package static let recordRemovedLine = "record-removed"

    /// A failed `find` reads as busy, so a Host that cannot say what is recent
    /// loses nothing. A function, so that stopping early still ends the frame and
    /// the app reads `busy`.
    private static func tidy(directory: String, record: RecordedPaths?, quietMinutes: Int?) -> [String] {
        ["__h_tidy() {"] + tidyBody(directory: directory, record: record, quietMinutes: quietMinutes)
            + ["}", "__h_tidy"]
    }

    private static func tidyBody(directory: String, record: RecordedPaths?, quietMinutes: Int?) -> [String] {
        let files = record?.files ?? []
        let busy = "{ printf '\(busyLine)\\n'; return 0; }"
        let leftovers = "./\(stagingPrefix)* ./\(appFolderName).old-* ./\(recordFileName)\(temporarySuffix)*"
        var lines = ["umask 077", "cd \(quote(directory)) 2>/dev/null || return 0"]
        if let quietMinutes {
            let recent = "-mmin -\(quietMinutes) -print"
            lines += [
                "__h_recent=$(find . \\( -path './\(stagingPrefix)*' -o -path './\(appFolderName).old-*' "
                    + "-o -path './\(recordFileName)*' \\) \(recent)) || \(busy)",
                "[ -z \"$__h_recent\" ] || \(busy)",
            ]
            for file in files {
                let folder = quote((file as NSString).deletingLastPathComponent)
                let pattern = quote((file as NSString).lastPathComponent + temporarySuffix + "*")
                lines.append(
                    "if [ -d \(folder) ]; then __h_recent=$(find \(folder) -maxdepth 1 -name \(pattern) \(recent)) "
                        + "|| \(busy); [ -z \"$__h_recent\" ] || \(busy); fi")
            }
        }
        lines.append("rm -rf -- \(leftovers) || return 1")
        if !files.isEmpty {
            lines.append("rm -f -- \(files.map { quote($0) + "\(temporarySuffix)*" }.joined(separator: " ")) || return 1")
        }
        guard let record else { return lines }
        let app = quote(appFolderName)
        let conditions =
            ["[ -z \"$__h_others\" ]", "[ ! -e \(app) ]", "[ ! -h \(app) ]", "[ -f \(quote(recordFileName)) ]"]
            + files.map { "[ ! -e \(quote($0)) ]" } + files.map { "[ ! -h \(quote($0)) ]" }
        return lines + [
            "__h_others=$(find . -mindepth 1 -maxdepth 1 ! -name \(quote(recordFileName)) ! -name 'tmux' -print) || __h_others=unread",
            "if \(conditions.joined(separator: " && ")); then",
            "rm -f -- \(quote(recordFileName)) || return 1",
            "cd /",
        ] + record.folders.map { "rmdir -- \(quote($0)) 2>/dev/null || :" } + [
            "printf '\(recordRemovedLine)\\n'",
            "fi",
            ":",
        ]
    }

    private static func ownFieldsOfPrint(prefix: String) -> String {
        if prefix.isEmpty {
            return "printf '%s\\n' \"$__h_print\" | sed '/^\t\t/d'"
        }
        return "printf '%s\\n' \"$__h_print\" | sed -e '/^\t\t/d' -e 's/^/\(prefix)/'"
    }

    /// The Node.js a loaded LaunchAgent would start next, from `launchctl print`.
    private static let programOfPrint = "sed -n 's/^\tprogram = //p'"
    /// The same from the unit as `HostHelperUnit` wrote it. `__h_node_gone` reads
    /// nothing into a path that still holds a backslash, which this does not undo.
    private static let programOfUnit =
        "sed -n 's/^ExecStart=\"\\(.*\\)\" \".*$/\\1/p' \"$__h_config/systemd/user/\(unitName)\" 2>/dev/null "
        + "| sed 's/%%/%/g; s/\\$\\$/$/g'"
    /// True for a path a service names that cannot run now.
    private static let nodeGoneFunction =
        "__h_node_gone() { case \"$1\" in *\\\\*) return 1 ;; /*) "
        + "if [ -f \"$1\" ] && [ -x \"$1\" ]; then return 1; fi; return 0 ;; esac; return 1; }"

    /// A tree's hashes as `hash <sum> <path under root>` lines, or one
    /// `hash-tool-missing` line on a Host with neither tool.
    private static func hashes(under root: String) -> [String] {
        [
            "if command -v sha256sum >/dev/null 2>&1; then __h_sum=sha256sum; "
                + "elif command -v shasum >/dev/null 2>&1; then __h_sum='shasum -a 256'; else __h_sum=; fi",
            "if [ -z \"$__h_sum\" ]; then printf 'hash-tool-missing\\n'; else "
                + "__h_root=\(root); "
                + "find \"$__h_root\" -type f ! -path \"$__h_root/\(manifestFileName)\" -exec $__h_sum {} + 2>/dev/null "
                + "| while read -r __h_hash __h_path; do "
                + "printf 'hash %s %s\\n' \"$__h_hash\" \"${__h_path#\"$__h_root\"/}\"; done; fi",
            ":",
        ]
    }

    private static let probe: [String] = [
        "LC_ALL=C; export LC_ALL",
        "__h_kernel=$(uname -s)",
        "printf 'kernel %s\\n' \"$__h_kernel\"",
        "__h_user=$(id -un)",
        "printf 'user %s\\n' \"$__h_user\"",
    ] + locations + [
        nodeGoneFunction,
        "if [ \"$__h_kernel\" = Darwin ]; then",
        "__h_uid=$(id -u)",
        "printf 'uid %s\\n' \"$__h_uid\"",
        "if [ -f \"$HOME/Library/LaunchAgents/\(HostHelperLaunchAgent.fileName)\" ]; then printf 'launch-agent-file\\n'; fi",
        "__h_print=$(launchctl print \"user/$__h_uid/\(HostHelperLaunchAgent.label)\" 2>&1)",
        "printf 'launchd-exit %s\\n' \"$?\"",
        ownFieldsOfPrint(prefix: "launchd "),
        "__h_service_node=$(printf '%s\\n' \"$__h_print\" | \(programOfPrint))",
        "else",
        "__h_linger=$(loginctl show-user \"$__h_user\" -p Linger 2>/dev/null)",
        "case \"$__h_linger\" in Linger=yes) printf 'linger yes\\n';; Linger=no) printf 'linger no\\n';; "
            + "*) if [ -e \"/var/lib/systemd/linger/$__h_user\" ]; then printf 'linger yes\\n'; "
            + "else printf 'linger no\\n'; fi;; esac",
        "if command -v systemctl >/dev/null 2>&1; then "
            + "if __h_unit=$(\(systemctlCommand(["show", unitName, "-p", "LoadState", "-p", "ActiveState", "-p", "Result", "-p", "NRestarts"])) 2>/dev/null); then "
            + "printf '%s\\n' \"$__h_unit\" | while IFS= read -r __h_line; do printf 'unit %s\\n' \"$__h_line\"; done; "
            + "else printf 'unit-unreachable\\n'; fi; else printf 'no-systemd\\n'; fi",
        "__h_service_node=$(\(programOfUnit))",
        "fi",
        "if __h_node_gone \"$__h_service_node\"; then printf '\(serviceNodeGoneLine)\\n'; fi",
        "( \(NodeToolchainProbe.nodeOnlyScript(preferredPathVars: ["__h_service_node"])) )",
        "__h_dir=\"$__h_data/\(helperDirectorySuffix)\"",
        "__h_app=\"$__h_dir/\(appFolderName)\"",
        "__h_hex() { od -An -v -tx1 \"$1\" | tr -d ' \\n'; }",
        "if [ -f \"$__h_dir/\(recordFileName)\" ]; then printf 'record %s\\n' \"$(__h_hex \"$__h_dir/\(recordFileName)\")\"; fi",
        "if [ -f \"$__h_dir/ready.json\" ]; then printf 'ready %s\\n' \"$(tr -d '\\r\\n' < \"$__h_dir/ready.json\" 2>/dev/null)\"; fi",
        "for __h_left in \"$__h_dir\"/\(stagingPrefix)* \"$__h_dir\"/\(appFolderName).old-* "
            + "\"$__h_dir\"/\(recordFileName)\(temporarySuffix)*; do "
            + "if [ -e \"$__h_left\" ] || [ -h \"$__h_left\" ]; then printf '\(leftoverLine)\\n'; break; fi; done",
        "if [ -e \"$__h_app\" ]; then printf 'app-present\\n'; "
            + "if [ -f \"$__h_app/\(manifestFileName)\" ]; then printf 'manifest %s\\n' \"$(__h_hex \"$__h_app/\(manifestFileName)\")\"; fi; fi",
        "if [ -d \"$__h_app\" ]; then",
    ] + hashes(under: "\"$__h_app\"") + [
        "fi",
        "__h_ext() { if [ -e \"$1/\(extensionFileName)\" ]; then printf 'ext 1 %s\\n' \"$1\"; else printf 'ext 0 %s\\n' \"$1\"; fi; }",
        "__h_ext \"$HOME/.pi/agent/\(extensionFolderName)\"",
        "__h_ext \"$HOME/.omp/agent/\(extensionFolderName)\"",
        "if [ -d \"$HOME/.omp/profiles\" ]; then "
            + "for __h_pd in \"$HOME/.omp/profiles\"/*; do "
            + "[ -d \"$__h_pd\" ] || continue; "
            + "__h_pn=\"${__h_pd##*/}\"; "
            + "case \"$__h_pn\" in default|*[!a-z0-9._-]*|*.) continue ;; [a-z0-9]*) ;; *) continue ;; esac; "
            + "[ \"${#__h_pn}\" -le 64 ] || continue; "
            + "__h_ext \"$__h_pd/agent/\(extensionFolderName)\"; done; fi",
    ]
}

/// What registers the Helper's service on a Host.
package enum HostHelperServiceManager: Sendable, Equatable {
    case systemd
    case launchd
}

/// The service's state: a user unit's as `systemctl show` gives it, or a
/// LaunchAgent's as `launchctl print` does.
package struct HostHelperHealth: Sendable, Equatable {
    package var loadState: String
    package var activeState: String
    package var result: String
    package var restarts: Int
    /// Nil under systemd.
    package var launchd: Launchd?

    /// What only launchd's answer has. In a VM of macOS 26.5 launchd reported no
    /// failed state in the longest watch, about five minutes, and one read could
    /// catch a run about to die (ADR 0033).
    package struct Launchd: Sendable, Equatable {
        package var pid: Int?
        /// Whether two reads over ten seconds apart found one run. Nil until asked.
        package var staysRunning: Bool?

        package init(pid: Int? = nil, staysRunning: Bool? = nil) {
            self.pid = pid
            self.staysRunning = staysRunning
        }
    }

    package static let launchdNotFound = "not-found"
    /// What `launchctl print` exits with for a label the domain does not hold.
    package static let launchctlNotLoadedStatus: Int32 = 113

    /// Running, or between two runs of a restart that may yet work. On launchd,
    /// the moment before a run counts too, unless two reads have said otherwise.
    package var isUp: Bool {
        if let launchd {
            return launchd.staysRunning ?? (activeState == "running" || activeState == "xpcproxy")
        }
        return activeState == "active" || activeState == "activating" || activeState == "reloading"
    }
    package var isLoaded: Bool { loadState == "loaded" }

    package init(loadState: String, activeState: String, result: String, restarts: Int, launchd: Launchd? = nil) {
        self.loadState = loadState
        self.activeState = activeState
        self.result = result
        self.restarts = restarts
        self.launchd = launchd
    }

    /// One read of `launchctl print`. Only the service's own fields count: its
    /// nested dictionaries carry a `state` of their own, one tab deeper.
    package init(launchctlPrint text: String, exitStatus: Int32) {
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n") where line.hasPrefix("\t") && !line.hasPrefix("\t\t") {
            guard let separator = line.range(of: " = ") else { continue }
            fields[String(line[line.index(after: line.startIndex)..<separator.lowerBound])] =
                String(line[separator.upperBound...])
        }
        let state = exitStatus == 0 ? fields["state"] : nil
        let runs = Int(fields["runs"] ?? "") ?? 0
        let result: String
        if let signal = fields["last terminating signal"] {
            result = "signal \(signal)"
        } else if let code = fields["last exit code"], code != "(never exited)" {
            result = "exit \(code)"
        } else if exitStatus != 0, exitStatus != Self.launchctlNotLoadedStatus {
            result = "launchctl exit \(exitStatus)"
        } else {
            result = ""
        }
        self.init(
            loadState: exitStatus == Self.launchctlNotLoadedStatus ? Self.launchdNotFound : (state == nil ? "unknown" : "loaded"),
            activeState: state ?? "inactive",
            result: result,
            restarts: max(runs, 1) - 1,
            launchd: Launchd(pid: Int(fields["pid"] ?? "")))
    }

    /// Whether this read and a later one are both running, as the same process.
    package func isSameRun(as later: HostHelperHealth) -> Bool {
        guard activeState == "running", later.activeState == "running", let pid = launchd?.pid else { return false }
        return pid == later.launchd?.pid
    }
}

/// What a probe found. Nothing here has been interpreted yet.
package struct HostHelperProbe: Sendable, Equatable {
    package enum Node: Sendable, Equatable {
        case found(path: String)
        case tooOld(version: String)
        case missing
    }

    package var kernel = ""
    package var user = ""
    /// Only a Mac's probe says, for naming launchd's domain.
    package var uid = ""
    package var locations: Locations
    package var node = Node.missing
    package var lingerOn = false
    package var hasSystemd = true
    /// Nil when systemd's user manager could not be reached.
    package var health: HostHelperHealth?
    /// Whether the LaunchAgent's property list is in the user's LaunchAgents folder.
    package var launchAgentFilePresent = false
    /// The Node.js the service names cannot run now. A process already running on
    /// it carries on, so nothing else about the service shows this.
    package var serviceNodeGone = false
    package var appPresent = false
    package var manifest: Data?
    package var record: Data?
    /// Something only an install stopped partway leaves is in the Helper directory.
    package var leftovers = false
    package var hashToolMissing = false
    package var hashes: [String: String] = [:]
    /// Nil when nothing asked, or the Host could not say.
    package var extensionFolders: [ExtensionFolder]?

    package struct Locations: Sendable, Equatable {
        package var home: String
        package var dataHome: String
        package var configHome: String

        package init(home: String, dataHome: String, configHome: String) {
            self.home = home
            self.dataHome = dataHome
            self.configHome = configHome
        }
    }

    /// A folder Pi or Oh My Pi loads extensions from, which need not exist yet.
    package struct ExtensionFolder: Decodable, Sendable, Equatable {
        package var path: String
        /// Whether Heeler's extension is in it.
        package var installed: Bool

        package init(path: String, installed: Bool) {
            self.path = path
            self.installed = installed
        }
    }

    package struct Unreadable: Error, Equatable {}

    /// The word this file's script tests `uname -s` against. It stays a literal
    /// because scripts/test-host-helper-scripts.py compiles this file without the locator.
    package var manager: HostHelperServiceManager { kernel == "Darwin" ? .launchd : .systemd }

    /// Reads the bytes between the script's markers, so shell startup output
    /// around them is ignored.
    package static func framedLines(stdout: Data, nonce: String) throws -> [String] {
        let lines = String(decoding: stdout, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard let begin = lines.lastIndex(of: "\(nonce) begin"[...]),
            let end = lines[begin...].lastIndex(of: "\(nonce) end"[...])
        else { throw Unreadable() }
        return lines[(begin + 1)..<end].map(String.init)
    }

    package static func parseLocations(_ lines: [String]) throws -> Locations {
        var home: String?
        var data: String?
        var config: String?
        for line in lines {
            let (key, value) = split(line)
            switch key {
            case "home": home = value
            case "data": data = value
            case "config": config = value
            default: break
            }
        }
        guard let home, let data, let config, home.hasPrefix("/"), data.hasPrefix("/"), config.hasPrefix("/")
        else { throw Unreadable() }
        return Locations(home: home, dataHome: data, configHome: config)
    }

    package init(locations: Locations) {
        self.locations = locations
    }

    package init(stdout: Data, nonce: String) throws {
        struct ReadyMarker: Decodable {
            let pid: Int
            let version: String
        }
        struct ManifestHeader: Decodable {
            let version: String
        }
        let lines = try Self.framedLines(stdout: stdout, nonce: nonce)
        self.init(locations: try Self.parseLocations(lines))
        var unit: [String: String] = [:]
        var unitReachable = false
        var launchdExit: Int32?
        var launchdLines: [String] = []
        var launchdReady = false
        var readyMarker: ReadyMarker?
        var parsedExtensionFolders: [ExtensionFolder] = []
        for line in lines {
            let (key, value) = Self.split(line)
            switch key {
            case "kernel": kernel = value
            case "user": user = value
            case "uid": uid = value
            case "launch-agent-file": launchAgentFilePresent = true
            case "launchd-exit": launchdExit = Int32(value)
            case "launchd": launchdLines.append(value)
            case "launchd-ready": launchdReady = value == "1"
            case "ready":
                readyMarker = try? JSONDecoder().decode(ReadyMarker.self, from: Data(value.utf8))
            case "node": node = .found(path: value)
            case "node-old": node = .tooOld(version: value)
            case "node-missing": node = .missing
            case "linger": lingerOn = value == "yes"
            case "no-systemd": hasSystemd = false
            case "unit":
                unitReachable = true
                let pair = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if pair.count == 2 { unit[String(pair[0])] = String(pair[1]) }
            case HostHelperScript.serviceNodeGoneLine: serviceNodeGone = true
            case "app-present": appPresent = true
            case "manifest": manifest = Self.bytes(hex: value)
            case "record": record = Self.bytes(hex: value)
            case HostHelperScript.leftoverLine: leftovers = true
            case "hash-tool-missing": hashToolMissing = true
            case "hash":
                let pair = value.split(separator: " ", maxSplits: 1)
                if pair.count == 2 { hashes[String(pair[1])] = String(pair[0]) }
            case "ext":
                let pair = value.split(separator: " ", maxSplits: 1)
                if pair.count == 2 {
                    let path = String(pair[1])
                    if path.hasPrefix("/") {
                        parsedExtensionFolders.append(ExtensionFolder(path: path, installed: pair[0] == "1"))
                    }
                }
            default: break
            }
        }
        if !parsedExtensionFolders.isEmpty {
            extensionFolders = parsedExtensionFolders
        }
        if unitReachable {
            health = HostHelperHealth(
                loadState: unit["LoadState"] ?? "",
                activeState: unit["ActiveState"] ?? "",
                result: unit["Result"] ?? "",
                restarts: Int(unit["NRestarts"] ?? "") ?? 0)
        }
        if let launchdExit {
            var launchdHealth = HostHelperHealth(
                launchctlPrint: launchdLines.joined(separator: "\n"), exitStatus: launchdExit)
            if launchdHealth.activeState == "running", let pid = launchdHealth.launchd?.pid {
                if launchdReady {
                    launchdHealth.launchd?.staysRunning = true
                } else if let ready = readyMarker,
                    ready.pid == pid,
                    let manifestData = manifest,
                    let manifestHeader = try? JSONDecoder().decode(ManifestHeader.self, from: manifestData),
                    manifestHeader.version == ready.version
                {
                    launchdHealth.launchd?.staysRunning = true
                }
            }
            health = launchdHealth
        }
    }

    private static func split(_ line: String) -> (key: String, value: String) {
        guard let space = line.firstIndex(of: " ") else { return (line, "") }
        return (String(line[..<space]), String(line[line.index(after: space)...]))
    }

    private static func bytes(hex: String) -> Data? {
        // Counted in bytes: the Host chooses this text, so it need not be ASCII.
        let digits = Array(hex.utf8)
        guard digits.count.isMultiple(of: 2) else { return nil }
        var data = Data(capacity: digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = Character(UnicodeScalar(digits[index])).hexDigitValue,
                let low = Character(UnicodeScalar(digits[index + 1])).hexDigitValue
            else { return nil }
            data.append(UInt8(high << 4 | low))
        }
        return data
    }

    /// The JSON line of a `.listExtensionFolders` run.
    package static func parseExtensionFolders(stdout: Data, nonce: String) throws -> [ExtensionFolder] {
        struct Listing: Decodable { let folders: [ExtensionFolder] }
        let line = try framedLines(stdout: stdout, nonce: nonce).first { $0.hasPrefix("{") }
        guard let line, let listing = try? JSONDecoder().decode(Listing.self, from: Data(line.utf8)),
            listing.folders.allSatisfy({ $0.path.hasPrefix("/") })
        else { throw Unreadable() }
        return listing.folders
    }

    /// `hash <sum> <path>` lines of a `.hashTree` run.
    package static func parseHashes(stdout: Data, nonce: String) throws -> [String: String]? {
        var hashes: [String: String] = [:]
        for line in try framedLines(stdout: stdout, nonce: nonce) {
            let (key, value) = split(line)
            if key == "hash-tool-missing" { return nil }
            guard key == "hash" else { continue }
            let pair = value.split(separator: " ", maxSplits: 1)
            if pair.count == 2 { hashes[String(pair[1])] = String(pair[0]) }
        }
        return hashes
    }
}

/// The Helper as a LaunchAgent (ADR 0033): one per SSH user, in `user/<uid>`, the
/// only domain a plain SSH exec could use with or without a desktop login in a VM
/// of macOS 26.5. There that domain refused a property list without
/// `LimitLoadToSessionType`.
package enum HostHelperLaunchAgent {
    package static let label = "dev.bybee.heeler.host-helper"
    package static let fileName = "\(label).plist"
    /// Beside the Helper's other files, and not in the `app` folder an update replaces.
    package static let logFileName = "helper.log"
    /// In a VM of macOS 26.5, launchd's minimum runtime was ten seconds and a run
    /// that died sooner was not restarted before it had passed, so two reads this
    /// far apart should not meet the same pid in a Helper that dies at start (ADR 0033).
    package static let healthGap = Duration.seconds(11)
    /// `bootout`'s answers for stopped now, or nothing to stop. A VM of macOS 26.5
    /// answered 3 for a label it did not hold. 113, `launchctl print`'s answer for
    /// that, was not seen here, and can only mean the same.
    package static let bootoutDone: [Int32] = [0, 3, HostHelperHealth.launchctlNotLoadedStatus]

    package static func domain(uid: String) -> String { "user/\(uid)" }
    package static func service(uid: String) -> String { "\(domain(uid: uid))/\(label)" }

    /// Node.js by its absolute path, as launchd's `PATH` holds only system directories.
    package static func propertyList(nodePath: String, mainPath: String, logPath: String) throws -> Data {
        let list: [String: Any] = [
            "Label": label,
            "ProgramArguments": [nodePath, mainPath],
            "KeepAlive": true,
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Background",
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath,
        ]
        return try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
    }
}

/// The user unit: the absolute Node.js path, because a user unit's `PATH` holds
/// only system directories, and a restart whenever it stops. A Helper that
/// cannot even start, for example after Node.js moved, hits the start limit
/// within seconds and ends failed for good, which Host detail shows.
package enum HostHelperUnit {
    package static func text(nodePath: String, mainPath: String) -> String {
        """
        [Unit]
        Description=Heeler Host Helper
        StartLimitIntervalSec=10
        StartLimitBurst=5

        [Service]
        ExecStart=\(argument(nodePath)) \(argument(mainPath))
        Restart=always
        RestartSec=1

        [Install]
        WantedBy=default.target

        """
    }

    /// A word of `ExecStart`: systemd's own quoting, and `%` and `$` escaped
    /// because it would expand them.
    private static func argument(_ word: String) -> String {
        let escaped = word
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "%", with: "%%")
            .replacingOccurrences(of: "$", with: "$$")
        return "\"\(escaped)\""
    }
}

package struct HostHelperFastInstallHeader: Codable, Sendable, Equatable {
    package var nonce: String
    package var bundledVersion: String
    package var hintNodePath: String?
    package var tmuxSocketName: String?
    package var tmuxPathsJSON: String?
    package var rexSocketJSON: String?

    package init(nonce: String, bundledVersion: String, hintNodePath: String? = nil, tmuxSocketName: String? = nil, tmuxPathsJSON: String? = nil, rexSocketJSON: String? = nil) {
        self.nonce = nonce
        self.bundledVersion = bundledVersion
        self.hintNodePath = hintNodePath
        self.tmuxSocketName = tmuxSocketName
        self.tmuxPathsJSON = tmuxPathsJSON
        self.rexSocketJSON = rexSocketJSON
    }
}

package struct HostHelperBinaryScript: Sendable, Equatable {
    package enum Step: Sendable, Equatable {
        case fastInstall
    }

    package let step: Step
    package let nonce: String
    package let command: String

    package static func fastInstall(nonce: String, hintNodePath: String?) -> HostHelperBinaryScript {
        let qNonce = HostHelperScript.quote(nonce)
        let qHint = HostHelperScript.quote(hintNodePath ?? "")
        let qUnit = HostHelperScript.unitName
        let qLabel = HostHelperLaunchAgent.label
        let nodeSearch = NodeToolchainProbe.nodeOnlyScript(preferredPathVars: ["__h_hint", "__h_service_node"])
        let lines = [
            "LC_ALL=C; export LC_ALL",
            "umask 077",
            "printf '%s begin\\n' \(qNonce)",
            "__h_kernel=$(uname -s </dev/null)",
            "case \"$__h_kernel\" in Darwin|Linux) ;; *) cat >/dev/null 2>&1; printf 'fast-error unsupported-platform %s\\n' \"$__h_kernel\"; printf '%s end\\n' \(qNonce); exit 0 ;; esac",
            "if [ \"$__h_kernel\" = Linux ] && ! command -v systemctl >/dev/null 2>&1; then cat >/dev/null 2>&1; printf 'fast-error no-systemd\\n'; printf '%s end\\n' \(qNonce); exit 0; fi",
            "__h_hint=\(qHint)",
            "if [ \"$__h_kernel\" = Darwin ]; then "
                + "__h_service_node=$(launchctl print \"user/$(id -u </dev/null)/\(qLabel)\" </dev/null 2>/dev/null | sed -n 's/^\tprogram = //p'); "
                + "else case \"$XDG_CONFIG_HOME\" in /*) __h_config=\"$XDG_CONFIG_HOME\";; *) __h_config=\"$HOME/.config\";; esac; "
                + "__h_service_node=$(sed -n 's/^ExecStart=\"\\(.*\\)\" \".*$/\\1/p' \"$__h_config/systemd/user/\(qUnit)\" </dev/null 2>/dev/null | sed 's/%%/%/g; s/\\$\\$/$/g'); fi",
            "__h_find_node() ( \(nodeSearch) )",
            "__h_node_line=$(__h_find_node </dev/null)",
            "case \"$__h_node_line\" in "
                + "\"node \"*) __h_node=\"${__h_node_line#node }\" ;; "
                + "\"node-old \"*) cat >/dev/null 2>&1; printf 'fast-error node-old %s\\n' \"${__h_node_line#node-old }\"; printf '%s end\\n' \(qNonce); exit 0 ;; "
                + "*) cat >/dev/null 2>&1; printf 'fast-error node-missing\\n'; printf '%s end\\n' \(qNonce); exit 0 ;; esac",
            "__H_NODE=\"$__h_node\" \"$__h_node\" -e \(HostHelperScript.quote(fastInstallNodeSource))",
            "__h_status=$?",
            "printf '%s end\\n' \(qNonce)",
            "exit \"$__h_status\"",
        ]
        return HostHelperBinaryScript(step: .fastInstall, nonce: nonce, command: lines.joined(separator: "\n"))
    }

    package static func fastInstallInput(header: HostHelperFastInstallHeader, compressedArchive: Data) throws -> Data {
        let headerData = try JSONEncoder().encode(header)
        var payload = Data(capacity: 4 + headerData.count + compressedArchive.count)
        var headerLength = UInt32(headerData.count).bigEndian
        withUnsafeBytes(of: &headerLength) { payload.append(contentsOf: $0) }
        payload.append(headerData)
        payload.append(compressedArchive)
        return payload
    }

    private static let fastInstallNodeSource = ###"""
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const zlib = require('node:zlib');
const crypto = require('node:crypto');
const cp = require('node:child_process');

const rawIn = fs.readFileSync(0);

(async () => {
  process.umask(0o077);
  if (rawIn.length < 4) throw new Error('truncated header');
  const hdrLen = rawIn.readUInt32BE(0);
  if (rawIn.length < 4 + hdrLen) throw new Error('truncated payload');
  const cfg = JSON.parse(rawIn.subarray(4, 4 + hdrLen).toString('utf8'));
  const archiveZlib = rawIn.subarray(4 + hdrLen);

  const sanitize = (s) => String(s || '').replace(/[\r\n]+/g, ' ').trim();
  const fail = (kind, detail) => {
    const msg = sanitize(detail);
    process.stdout.write(msg ? 'fast-error ' + kind + ' ' + msg + '\n' : 'fast-error ' + kind + '\n');
    process.exit(0);
  };

  const isDarwin = process.platform === 'darwin';
  const isLinux = process.platform === 'linux';
  if (!isDarwin && !isLinux) fail('unsupported-platform', process.platform);

  const nodePath = process.env.__H_NODE || process.execPath;
  const home = process.env.HOME || os.homedir();
  const dataHome = isDarwin
    ? path.join(home, 'Library', 'Application Support')
    : (process.env.XDG_DATA_HOME && process.env.XDG_DATA_HOME.startsWith('/') ? process.env.XDG_DATA_HOME : path.join(home, '.local', 'share'));
  const configHome = (process.env.XDG_CONFIG_HOME && process.env.XDG_CONFIG_HOME.startsWith('/'))
    ? process.env.XDG_CONFIG_HOME
    : path.join(home, '.config');

  const helperDir = path.join(dataHome, 'heeler', 'host-helper');
  const appDir = path.join(helperDir, 'app');
  const recordFile = path.join(helperDir, 'installed.json');
  const readyFile = path.join(helperDir, 'ready.json');
  const logFile = path.join(helperDir, 'helper.log');
  const unitName = 'heeler-host-helper.service';
  const unitDir = path.join(configHome, 'systemd', 'user');
  const unitFile = path.join(unitDir, unitName);
  const wantsDir = path.join(unitDir, 'default.target.wants');
  const wantsLink = path.join(wantsDir, unitName);
  const launchAgentLabel = 'dev.bybee.heeler.host-helper';
  const launchAgentDir = path.join(home, 'Library', 'LaunchAgents');
  const launchAgentFile = path.join(launchAgentDir, launchAgentLabel + '.plist');
  const uid = String(process.getuid());
  let user = '';
  try { user = os.userInfo().username; } catch { user = process.env.USER || ''; }
  const launchdEnv = { ...process.env, LC_ALL: 'C' };
  const systemdEnv = { ...process.env, LC_ALL: 'C', XDG_RUNTIME_DIR: process.env.XDG_RUNTIME_DIR || ('/run/user/' + uid) };
  const launchdDomain = 'user/' + uid;
  const launchdService = launchdDomain + '/' + launchAgentLabel;

  const runCmd = (cmd, args, env) => cp.spawnSync(cmd, args, { env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  const parseVer = (s) => {
    if (typeof s !== 'string') return null;
    const p = s.split('.');
    if (p.length !== 3) return null;
    const n = p.map((x) => (/^\d+$/.test(x) ? Number(x) : -1));
    return n.every((x) => Number.isSafeInteger(x) && x >= 0) ? n : null;
  };
  const cmpVer = (a, b) => (a[0] - b[0]) || (a[1] - b[1]) || (a[2] - b[2]);
  const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
  const existsOrLink = (p) => { try { fs.lstatSync(p); return true; } catch { return false; } };
  const deepestFirst = (a, b) => {
    const da = a.split('/').filter(Boolean).length;
    const db = b.split('/').filter(Boolean).length;
    return da === db ? (a < b ? -1 : a > b ? 1 : 0) : db - da;
  };
  const takeBack = (dirs) => {
    for (const d of [...dirs].sort(deepestFirst)) {
      try { fs.rmdirSync(d); } catch {}
    }
  };
  let tmpSeq = 0;
  const writeAtomic = (filePath, buf, mode = 0o600) => {
    const tmp = filePath + '.tmp-' + cfg.nonce + '-' + (++tmpSeq);
    try {
      fs.writeFileSync(tmp, buf, { mode });
      fs.chmodSync(tmp, mode);
      fs.renameSync(tmp, filePath);
    } catch (err) {
      try { fs.unlinkSync(tmp); } catch {}
      throw err;
    }
  };
  const writeIfChanged = (filePath, buf, mode = 0o600) => {
    try {
      const existing = fs.readFileSync(filePath);
      if (existing.equals(buf)) {
        try { fs.chmodSync(filePath, mode); } catch {}
        return false;
      }
    } catch {}
    writeAtomic(filePath, buf, mode);
    return true;
  };
  const walkHashes = (rootDir) => {
    const map = new Map();
    const walk = (dir, prefix) => {
      let entries;
      try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
      for (const e of entries) {
        const rel = prefix ? prefix + '/' + e.name : e.name;
        const full = path.join(dir, e.name);
        if (e.isDirectory()) walk(full, rel);
        else if (e.isFile() && rel !== 'manifest.json') map.set(rel, sha256(fs.readFileSync(full)));
      }
    };
    walk(rootDir, '');
    return map;
  };
  const matchesManifest = (map, m) => {
    if (!m || !Array.isArray(m.files) || map.size !== m.files.length) return false;
    for (const f of m.files) {
      if (map.get(f.path) !== f.sha256) return false;
    }
    return true;
  };

  const bundledVer = parseVer(cfg.bundledVersion);
  if (!bundledVer) throw new Error('invalid bundled version');

  const appExisted = existsOrLink(appDir);
  let previousRecord = null;
  try { previousRecord = JSON.parse(fs.readFileSync(recordFile, 'utf8')); } catch {}

  let existingManifestBuf = null;
  let existingManifest = null;
  try {
    existingManifestBuf = fs.readFileSync(path.join(appDir, 'manifest.json'));
    existingManifest = JSON.parse(existingManifestBuf.toString('utf8'));
  } catch {}

  const installedVer = existingManifest ? parseVer(existingManifest.version) : null;
  if (installedVer && cmpVer(installedVer, bundledVer) > 0) {
    fail('newer', existingManifest.version);
  }

  let entries;
  try {
    const inflated = zlib.inflateRawSync(archiveZlib);
    entries = new Map();
    let off = 0;
    while (off < inflated.length) {
      if (off + 4 > inflated.length) throw new Error('corrupt archive');
      const nLen = inflated.readUInt32BE(off); off += 4;
      if (off + nLen > inflated.length) throw new Error('corrupt archive');
      const name = inflated.subarray(off, off + nLen).toString('utf8'); off += nLen;
      if (off + 4 > inflated.length) throw new Error('corrupt archive');
      const dLen = inflated.readUInt32BE(off); off += 4;
      if (off + dLen > inflated.length) throw new Error('corrupt archive');
      const data = inflated.subarray(off, off + dLen); off += dLen;
      if (!name || name.startsWith('/') || name.split('/').includes('..')) throw new Error('unsafe archive path');
      entries.set(name, data);
    }
  } catch (err) {
    fail('step staging', err.message);
  }

  const bundledManifestBuf = entries.get('manifest.json');
  const extensionBytes = entries.get('extensions/heeler-session.js');
  if (!bundledManifestBuf || !extensionBytes) {
    fail('step staging', 'missing archive entries');
  }
  const bundledManifest = JSON.parse(bundledManifestBuf.toString('utf8'));

  let replacesHelper = true;
  let finalHashes = null;
  let finalManifestBuf = null;
  if (installedVer && cmpVer(installedVer, bundledVer) === 0) {
    const currentHashes = walkHashes(appDir);
    if (matchesManifest(currentHashes, bundledManifest)) {
      replacesHelper = false;
      finalHashes = currentHashes;
      finalManifestBuf = existingManifestBuf;
    }
  }

  const profileRe = /^[a-z0-9][a-z0-9._-]{0,63}$/;
  const profilesDir = path.join(home, '.omp', 'profiles');
  let profileNames = [];
  try {
    profileNames = fs.readdirSync(profilesDir)
      .filter((n) => profileRe.test(n) && !n.endsWith('.') && n !== 'default')
      .filter((n) => { try { return fs.statSync(path.join(profilesDir, n)).isDirectory(); } catch { return false; } })
      .sort();
  } catch {}
  const extensionFolders = [
    path.join(home, '.pi', 'agent', 'extensions'),
    path.join(home, '.omp', 'agent', 'extensions'),
    ...profileNames.map((n) => path.join(profilesDir, n, 'agent', 'extensions')),
  ];
  const extensionFiles = extensionFolders.map((f) => path.join(f, 'heeler-session.js'));
  const tmuxPathsFile = (cfg.tmuxSocketName && cfg.tmuxPathsJSON)
    ? path.join(helperDir, 'tmux', cfg.tmuxSocketName, 'paths.json')
    : null;
  const rexSocketFile = cfg.rexSocketJSON
    ? path.join(helperDir, 'rex', 'socket.json')
    : null;

  const deepestTargets = [helperDir, isDarwin ? launchAgentDir : wantsDir, ...extensionFolders];
  if (tmuxPathsFile) deepestTargets.push(path.dirname(tmuxPathsFile));
  if (rexSocketFile) deepestTargets.push(path.dirname(rexSocketFile));
  const chain = [];
  const seenChain = new Set();
  for (const target of deepestTargets) {
    let cur = '';
    for (const part of target.split('/').filter(Boolean)) {
      cur += '/' + part;
      if (!seenChain.has(cur)) {
        seenChain.add(cur);
        chain.push(cur);
      }
    }
  }

  const createdFolders = [];
  try {
    for (const dir of chain) {
      if (!fs.existsSync(dir)) {
        fs.mkdirSync(dir, { mode: 0o700 });
        createdFolders.push(dir);
      }
    }
    fs.chmodSync(helperDir, 0o700);
  } catch (err) {
    takeBack(createdFolders);
    fail('step folders', err.message);
  }

  const serviceFiles = isDarwin ? [launchAgentFile] : [unitFile, wantsLink];
  const outsideFiles = [...serviceFiles, ...extensionFiles];
  const outsideCreated = createdFolders.filter((f) => f !== helperDir && !f.startsWith(helperDir + '/'));
  const prevFiles = Array.isArray(previousRecord && previousRecord.files) ? previousRecord.files : [];
  const prevFolders = Array.isArray(previousRecord && previousRecord.folders) ? previousRecord.folders : [];
  const recordObj = {
    files: Array.from(new Set([...prevFiles, ...outsideFiles])).sort(),
    folders: Array.from(new Set([...prevFolders, ...outsideCreated])).sort(),
    version: 1,
  };
  if (isDarwin) recordObj.launchAgentLabel = launchAgentLabel;
  else if (previousRecord && typeof previousRecord.launchAgentLabel === 'string') recordObj.launchAgentLabel = previousRecord.launchAgentLabel;
  const recordBuf = Buffer.from(JSON.stringify(recordObj, null, 2) + '\n', 'utf8');
  try {
    writeAtomic(recordFile, recordBuf, 0o600);
  } catch (err) {
    takeBack(createdFolders);
    fail('step record', err.message);
  }

  const rollbackFirstInstall = () => {
    if (previousRecord === null && !appExisted) {
      takeBack(createdFolders.filter((f) => f.startsWith(helperDir + '/')));
      try {
        const rem = fs.readdirSync(helperDir).filter((n) => n !== 'installed.json' && n !== 'tmux');
        if (rem.length === 0 && !existsOrLink(appDir)) {
          try { fs.unlinkSync(recordFile); } catch {}
          takeBack([...createdFolders, helperDir]);
        }
      } catch {}
    }
  };

  let isLoaded = false;
  if (isDarwin) {
    isLoaded = runCmd('launchctl', ['print', launchdService], launchdEnv).status === 0;
  } else {
    const preShow = runCmd('systemctl', ['--user', 'show', unitName, '-p', 'LoadState'], systemdEnv);
    isLoaded = preShow.status === 0 && (preShow.stdout || '').includes('LoadState=loaded');
  }
  let stoppedAlready = false;

  if (replacesHelper) {
    const stagingDir = path.join(helperDir, 'staging-' + cfg.nonce);
    try {
      for (const name of fs.readdirSync(helperDir)) {
        if (name.startsWith('staging-') || name.startsWith('app.old-')) {
          fs.rmSync(path.join(helperDir, name), { recursive: true, force: true });
        }
      }
      fs.mkdirSync(stagingDir, { mode: 0o700 });
      const madeDirs = new Set([stagingDir]);
      for (const [rel, data] of entries) {
        const dest = path.join(stagingDir, rel);
        const dir = path.dirname(dest);
        if (!madeDirs.has(dir)) {
          fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
          madeDirs.add(dir);
        }
        fs.writeFileSync(dest, data, { mode: 0o600 });
      }
    } catch (err) {
      try { fs.rmSync(stagingDir, { recursive: true, force: true }); } catch {}
      rollbackFirstInstall();
      fail('step staging', err.message);
    }

    const stagedHashes = walkHashes(stagingDir);
    if (!matchesManifest(stagedHashes, bundledManifest)) {
      try { fs.rmSync(stagingDir, { recursive: true, force: true }); } catch {}
      rollbackFirstInstall();
      fail('verification-failed');
    }

    if (isLoaded) {
      if (isDarwin) {
        const bo = runCmd('launchctl', ['bootout', launchdService], launchdEnv);
        if (![0, 3, 113].includes(bo.status)) {
          try { fs.rmSync(stagingDir, { recursive: true, force: true }); } catch {}
          rollbackFirstInstall();
          fail('step stop', bo.stderr || bo.stdout);
        }
        stoppedAlready = true;
      } else {
        const st = runCmd('systemctl', ['--user', 'stop', unitName], systemdEnv);
        if (st.status !== 0) {
          try { fs.rmSync(stagingDir, { recursive: true, force: true }); } catch {}
          rollbackFirstInstall();
          fail('step stop', st.stderr || st.stdout);
        }
      }
    }

    const oldApp = path.join(helperDir, 'app.old-' + cfg.nonce);
    const hadApp = existsOrLink(appDir);
    try {
      if (hadApp) fs.renameSync(appDir, oldApp);
      fs.renameSync(stagingDir, appDir);
    } catch (err) {
      if (hadApp && existsOrLink(oldApp) && !existsOrLink(appDir)) {
        try { fs.renameSync(oldApp, appDir); } catch {}
      }
      try { fs.rmSync(stagingDir, { recursive: true, force: true }); } catch {}
      fail('step promote', err.message);
    }
    if (hadApp) {
      try { fs.rmSync(oldApp, { recursive: true, force: true }); } catch {}
    }
    finalHashes = stagedHashes;
    finalManifestBuf = bundledManifestBuf;
  }

  if (tmuxPathsFile) {
    try {
      fs.chmodSync(path.dirname(tmuxPathsFile), 0o700);
      writeIfChanged(tmuxPathsFile, Buffer.from(cfg.tmuxPathsJSON, 'utf8'), 0o600);
    } catch (err) {
      fail('step tmux', err.message);
    }
  }
  if (rexSocketFile) {
    try {
      fs.chmodSync(path.dirname(rexSocketFile), 0o700);
      writeIfChanged(rexSocketFile, Buffer.from(cfg.rexSocketJSON, 'utf8'), 0o600);
    } catch (err) {
      fail('step rex', err.message);
    }
  }
  for (const extFile of extensionFiles) {
    try {
      writeIfChanged(extFile, extensionBytes, 0o600);
    } catch (err) {
      fail('step extensions', err.message);
    }
  }

  try { fs.rmSync(readyFile, { force: true }); } catch {}

  let launchdExit = null;
  let launchdOutput = '';
  let launchdReady = false;
  let lingerYes = false;
  let unitLines = null;

  if (isDarwin) {
    if (!stoppedAlready && isLoaded) {
      runCmd('launchctl', ['bootout', launchdService], launchdEnv);
      stoppedAlready = true;
    }
    try {
      writeAtomic(logFile, Buffer.alloc(0), 0o600);
    } catch (err) {
      fail('step log', err.message);
    }
    const xmlEsc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    const plistText = '<?xml version="1.0" encoding="UTF-8"?>\n'
      + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
      + '<plist version="1.0">\n<dict>\n'
      + '\t<key>KeepAlive</key>\n\t<true/>\n'
      + '\t<key>Label</key>\n\t<string>' + xmlEsc(launchAgentLabel) + '</string>\n'
      + '\t<key>LimitLoadToSessionType</key>\n\t<string>Background</string>\n'
      + '\t<key>ProgramArguments</key>\n\t<array>\n'
      + '\t\t<string>' + xmlEsc(nodePath) + '</string>\n'
      + '\t\t<string>' + xmlEsc(path.join(appDir, 'main.js')) + '</string>\n'
      + '\t</array>\n'
      + '\t<key>RunAtLoad</key>\n\t<true/>\n'
      + '\t<key>StandardErrorPath</key>\n\t<string>' + xmlEsc(logFile) + '</string>\n'
      + '\t<key>StandardOutPath</key>\n\t<string>' + xmlEsc(logFile) + '</string>\n'
      + '</dict>\n</plist>\n';
    try {
      writeIfChanged(launchAgentFile, Buffer.from(plistText, 'utf8'), 0o600);
    } catch (err) {
      fail('step plist', err.message);
    }
    let bs = runCmd('launchctl', ['bootstrap', launchdDomain, launchAgentFile], launchdEnv);
    if ((bs.status === 5 || bs.status === 37) && !stoppedAlready) {
      runCmd('launchctl', ['bootout', launchdService], launchdEnv);
      stoppedAlready = true;
    }
    const bootstrapDeadline = Date.now() + 1500;
    while ((bs.status === 5 || bs.status === 37) && Date.now() < bootstrapDeadline) {
      await new Promise((r) => setTimeout(r, 50));
      bs = runCmd('launchctl', ['bootstrap', launchdDomain, launchAgentFile], launchdEnv);
    }
    if (bs.status !== 0) {
      fail('bootstrap ' + bs.status, bs.stderr || bs.stdout);
    }
    let lastPrint = runCmd('launchctl', ['print', launchdService], launchdEnv);
    const deadline = Date.now() + 2500;
    while (true) {
      if (lastPrint.status === 0) {
        let st = '';
        let pid = 0;
        for (const line of (lastPrint.stdout || '').split('\n')) {
          if (line.startsWith('\t') && !line.startsWith('\t\t')) {
            if (line.startsWith('\tstate = ')) st = line.slice(9).trim();
            else if (line.startsWith('\tpid = ')) pid = Number(line.slice(7).trim()) || 0;
          }
        }
        if (st === 'running' && pid > 0) {
          try {
            const rd = JSON.parse(fs.readFileSync(readyFile, 'utf8'));
            if (rd && rd.pid === pid && rd.version === cfg.bundledVersion) {
              process.kill(pid, 0);
              launchdReady = true;
              break;
            }
          } catch {}
        }
      }
      if (Date.now() >= deadline) break;
      await new Promise((r) => setTimeout(r, 25));
      lastPrint = runCmd('launchctl', ['print', launchdService], launchdEnv);
    }
    launchdExit = lastPrint.status === null ? 1 : lastPrint.status;
    launchdOutput = ((lastPrint.stdout || '') + (lastPrint.stderr || '')).replace(/\n$/, '');
  } else {
    const sdArg = (w) => '"' + w.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/%/g, '%%').replace(/\$/g, () => '$$') + '"';
    const unitText = '[Unit]\nDescription=Heeler Host Helper\nStartLimitIntervalSec=10\nStartLimitBurst=5\n\n'
      + '[Service]\nExecStart=' + sdArg(nodePath) + ' ' + sdArg(path.join(appDir, 'main.js')) + '\nRestart=always\nRestartSec=1\n\n'
      + '[Install]\nWantedBy=default.target\n';
    let unitChanged = false;
    try {
      unitChanged = writeIfChanged(unitFile, Buffer.from(unitText, 'utf8'), 0o600);
    } catch (err) {
      fail('step unit', err.message);
    }
    if (unitChanged || !isLoaded) {
      const dr = runCmd('systemctl', ['--user', 'daemon-reload'], systemdEnv);
      if (dr.status !== 0) fail('step reload', dr.stderr || dr.stdout);
    }
    runCmd('systemctl', ['--user', 'reset-failed', unitName], systemdEnv);
    if (!existsOrLink(wantsLink)) {
      const en = runCmd('systemctl', ['--user', 'enable', unitName], systemdEnv);
      if (en.status !== 0) fail('step enable', en.stderr || en.stdout);
    }
    const rs = runCmd('systemctl', ['--user', 'restart', unitName], systemdEnv);
    if (rs.status !== 0) fail('step start', rs.stderr || rs.stdout);

    const lr = runCmd('loginctl', ['show-user', user, '-p', 'Linger'], systemdEnv);
    const lt = (lr.stdout || '').trim();
    if (lt === 'Linger=yes') lingerYes = true;
    else if (lt === 'Linger=no') lingerYes = false;
    else lingerYes = fs.existsSync('/var/lib/systemd/linger/' + user);

    const sr = runCmd('systemctl', ['--user', 'show', unitName, '-p', 'LoadState', '-p', 'ActiveState', '-p', 'Result', '-p', 'NRestarts'], systemdEnv);
    if (sr.status === 0) {
      unitLines = (sr.stdout || '').replace(/\n$/, '').split('\n');
    }
  }

  const out = [];
  out.push('kernel ' + (isDarwin ? 'Darwin' : 'Linux'));
  out.push('user ' + user);
  out.push('home ' + home);
  out.push('data ' + dataHome);
  out.push('config ' + configHome);
  out.push('node ' + nodePath);
  if (isDarwin) {
    out.push('uid ' + uid);
    if (fs.existsSync(launchAgentFile)) out.push('launch-agent-file');
    out.push('launchd-exit ' + launchdExit);
    for (const line of launchdOutput.split('\n')) {
      if (!line.startsWith('\t\t')) out.push('launchd ' + line);
    }
    if (launchdReady) out.push('launchd-ready 1');
  } else {
    out.push('linger ' + (lingerYes ? 'yes' : 'no'));
    if (unitLines) {
      for (const line of unitLines) out.push('unit ' + line);
    } else {
      out.push('unit-unreachable');
    }
  }
  out.push('record ' + recordBuf.toString('hex'));
  out.push('app-present');
  out.push('manifest ' + finalManifestBuf.toString('hex'));
  for (const [rel, sum] of finalHashes) {
    out.push('hash ' + sum + ' ' + rel);
  }
  for (const folder of extensionFolders) {
    const installed = fs.existsSync(path.join(folder, 'heeler-session.js')) ? '1' : '0';
    out.push('ext ' + installed + ' ' + folder);
  }
  process.stdout.write(out.join('\n') + '\n');
})().catch((err) => {
  process.stderr.write(String((err && err.message) || err) + '\n');
  process.exit(1);
});
"""###

    package init(step: Step, nonce: String, command: String) {
        self.step = step
        self.nonce = nonce
        self.command = command
    }
}
