import Foundation
import HeelerCore
import HeelerChatCore

/// Whether an Agent's detail offers Chat (ADR 0024). Chat reads what the
/// Agent program records of its conversation, so it needs a program with a
/// transcript adapter (`ChatTranscriptAdapter.standard(for:)`) and a Host
/// known to be POSIX: transcript files are found through POSIX home paths, a
/// store is read by a POSIX shell script (ADR 0025). Of native Windows Hosts only
/// a herdr-core one opens Chat, for the programs `HostCapabilities` lists
/// (ADR 0034). A platform not learned yet hides the entry rather than
/// offering a Chat whose first read would fail. A program with no adapter yet
/// is neither offered nor prefetched, so its `ChatProgram` case can land
/// before its adapter.
package enum AgentChatAvailability {
    package static let nativeWindowsFilePrograms: Set<ChatProgram> = [
        .claude, .codex, .grok, .pi, .omp, .agy, .droid,
    ]

    package static func hasStandardAdapter(_ program: ChatProgram) -> Bool {
        ChatTranscriptAdapter.standard(for: program) != nil
    }

    package static func program(
        for agent: Agent, platform: HostPlatform?, readsChatOnNativeWindows: Bool = false,
        hasAdapter: (ChatProgram) -> Bool = AgentChatAvailability.hasStandardAdapter
    ) -> ChatProgram? {
        guard let program = ChatProgram(rawValue: agent.kind),
            reads(program, platform: platform, readsChatOnNativeWindows: readsChatOnNativeWindows, hasAdapter: hasAdapter)
        else { return nil }
        return program
    }

    package static func reads(
        _ program: ChatProgram, platform: HostPlatform?, readsChatOnNativeWindows: Bool = false,
        hasAdapter: (ChatProgram) -> Bool = AgentChatAvailability.hasStandardAdapter
    ) -> Bool {
        guard hasAdapter(program) else { return false }
        switch platform {
        case .posix: return true
        case .nativeWindows: return readsChatOnNativeWindows && nativeWindowsFilePrograms.contains(program)
        case nil: return false
        }
    }

    /// Whether the Agent's program has a Chat adapter at all, before the
    /// Host's platform is known. Decides whether asking for it is worth it.
    package static func mayOfferChat(
        for agent: Agent, hasAdapter: (ChatProgram) -> Bool = AgentChatAvailability.hasStandardAdapter
    ) -> Bool {
        guard let program = ChatProgram(rawValue: agent.kind) else { return false }
        return hasAdapter(program)
    }
}
