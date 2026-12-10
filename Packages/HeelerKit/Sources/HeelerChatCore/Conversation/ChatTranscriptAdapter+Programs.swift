import Foundation
import HeelerCore

package extension ChatTranscriptAdapter {
    /// How Chat reads each program's own transcript; nil for a program it
    /// cannot read yet, which keeps Chat unavailable for it.
    static func standard(for program: ChatProgram) -> ChatTranscriptAdapter? {
        switch program {
        case .claude:
            // The session's own file: sidechain and team records belong to
            // the subagents that wrote them.
            ChatTranscriptAdapter(
                revision: ClaudeTranscriptReducer.revision,
                limits: TranscriptFollower.Limits(automaticOlderSearch: 4 << 20, skim: .claude),
                makeReducer: { ClaudeTranscriptReducer(role: .main, transcriptPath: $0.path) },
                echoKey: { ClaudeTranscriptReducer.echoKey($0) },
                pastedImageEcho: { ClaudeImagePaste.recordedText($0) },
                pastedImagePaths: { ClaudeImagePaste.parse($0)?.imagePaths ?? [] },
                extractsTranscriptArtifacts: true)
        case .codex:
            // Line 1's `session_meta` names the rollout's dialect, so a tail
            // window that starts past it still needs it.
            ChatTranscriptAdapter(
                revision: CodexRolloutReducer.revision,
                limits: TranscriptFollower.Limits(automaticOlderSearch: 4 << 20, skim: .codex),
                wantsFirstLine: true,
                makeReducer: { seed in
                    let fileName = seed.path.split(separator: "/").last.map(String.init) ?? seed.path
                    var reducer = CodexRolloutReducer(
                        rolloutID: CodexRolloutFileName(fileName: fileName)?.rolloutID ?? fileName)
                    if let firstLine = seed.firstLine { reducer.setSessionMeta(firstLine) }
                    return reducer
                },
                echoKey: { codexEchoKey($0) },
                extractsTranscriptArtifacts: true)
        case .pi, .omp:
            // Oh My Pi rewrites its title slot in place and its whole file
            // atomically, header included, keeping every entry's id.
            ChatTranscriptAdapter(
                revision: PiTranscriptReducer.revision,
                wantsFirstLine: true,
                joinsCachedHistory: false,
                makeReducer: { seed in
                    var reducer = PiTranscriptReducer(program: program)
                    if let firstLine = seed.firstLine { reducer.append([firstLine]) }
                    return reducer
                },
                identity: { PiTranscriptLocator.sessionID(inHead: $0) },
                echoesByEntry: true)
        case .devin:
            ChatTranscriptAdapter(revision: DevinTranscriptReducer.revision, joinsCachedHistory: false, makeReducer: { _ in DevinTranscriptReducer() },
                                  echoesByEntry: true, makeRecordSource: { DevinRecordSource(session: $0, root: $1) },
                                  migrateCache: DevinTranscriptReducer.migrateCache)
        case .droid:
            ChatTranscriptAdapter(
                revision: 1, wantsFirstLine: true, joinsCachedHistory: false,
                makeReducer: { DroidTranscriptReducer(firstLine: $0.firstLine) },
                identity: DroidTranscriptLocator.sessionID(inHead:), echoesByEntry: true)
        case .grok:
            .grok
        case .agy:
            .agy
        case .opencode:
            // Read by query from OpenCode's session store (ADR 0025).
            openCode
        case .amp:
            ChatTranscriptAdapter(
                revision: AmpTranscriptReducer.revision, joinsCachedHistory: false,
                makeReducer: { _ in AmpTranscriptReducer() },
                echoesByEntry: true, makeRecordSource: { id, _ in AmpRecordSource(thread: id) },
                migrateCache: AmpTranscriptReducer.migrateCache)
        }
    }

    /// OpenCode's conversations, read by query from its session store (ADR
    /// 0025). A committed `/undo` deletes rows at or above its boundary, so
    /// a saved prefix may hold rows the store no longer has: older pages,
    /// cheap point queries, are read instead of joining the cache. Rows keep
    /// their ids when OpenCode rewrites them.
    static let openCode = ChatTranscriptAdapter(
        revision: OpenCodeTranscriptReducer.revision,
        joinsCachedHistory: false,
        makeReducer: { _ in OpenCodeTranscriptReducer() },
        echoesByEntry: true,
        makeRecordSource: { id, _ in OpenCodeSessionID(id).map { OpenCodeRecordSource(session: $0) } })
}
