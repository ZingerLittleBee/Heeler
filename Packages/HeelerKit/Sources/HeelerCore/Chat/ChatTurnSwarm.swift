import Foundation

package struct ChatTurnSwarm: Hashable, Codable, Sendable {
    package struct Post: Hashable, Codable, Sendable {
        package var seq: Int
        package var names: [String]
        package var isClosing: Bool

        package init(seq: Int, names: [String] = [], isClosing: Bool = false) {
            self.seq = seq
            self.names = names
            self.isClosing = isClosing
        }
    }

    package struct Finished: Hashable, Codable, Sendable {
        package var round: Int
        package var text: String
        package var followsReply: Bool

        package init(round: Int, text: String, followsReply: Bool = false) {
            self.round = round
            self.text = text
            self.followsReply = followsReply
        }
    }

    package struct Shown: Hashable, Codable, Sendable {
        package var startedTasks = 0
        package var startedRound: Int?
        package var finished: Finished?
        package var passedTo: [String] = []
        package var passedRound: Int?

        package init(
            startedTasks: Int = 0, startedRound: Int? = nil, finished: Finished? = nil, passedTo: [String] = [],
            passedRound: Int? = nil
        ) {
            self.startedTasks = startedTasks
            self.startedRound = startedRound
            self.finished = finished
            self.passedTo = passedTo
            self.passedRound = passedRound
        }
    }

    package var isPrompt: Bool
    package var isWake: Bool
    package var isParked: Bool
    package var heading: String?
    package var added: [String]
    package var posts: [Post]
    package var shown: Shown

    package init(
        isPrompt: Bool = false, isWake: Bool = false, isParked: Bool = false, heading: String? = nil,
        added: [String] = [], posts: [Post] = [], shown: Shown = Shown()
    ) {
        self.isPrompt = isPrompt
        self.isWake = isWake
        self.isParked = isParked
        self.heading = heading
        self.added = added
        self.posts = posts
        self.shown = shown
    }

    package var startedTasks: Int { max(shown.startedTasks, added.count) }

    package func showing(_ shown: Shown) -> ChatTurnSwarm {
        var shown = shown
        shown.startedTasks = max(shown.startedTasks, added.count)
        return ChatTurnSwarm(isPrompt: isPrompt, isWake: isWake, isParked: isParked, shown: shown)
    }

    package func joining(_ next: ChatTurnSwarm) -> ChatTurnSwarm {
        ChatTurnSwarm(
            isPrompt: isPrompt, isWake: isWake, isParked: next.isParked,
            shown: Shown(
                startedTasks: startedTasks + next.startedTasks,
                startedRound: next.shown.startedRound ?? shown.startedRound,
                finished: next.shown.finished ?? shown.finished, passedTo: shown.passedTo + next.shown.passedTo,
                passedRound: next.shown.passedRound ?? shown.passedRound))
    }

    package static func promptHeading(in prompt: String) -> String? {
        let line = prompt.drop(while: \.isWhitespace).prefix(120).prefix { !$0.isNewline }
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "\u{FF1A}" }) else { return nil }
        let heading = line[..<colon].trimmingCharacters(in: .whitespaces)
        return heading.isEmpty || heading.contains("/") ? nil : heading
    }

    package static func addressed(_ prompt: String, among names: [String]) -> (name: String, message: String)? {
        let swarm = ChatTurnSwarm(isPrompt: true, heading: promptHeading(in: prompt))
        guard let name = swarm.recipient(among: names),
            let colon = prompt.firstIndex(where: { $0 == ":" || $0 == "\u{FF1A}" })
        else { return nil }
        let message = prompt[prompt.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? nil : (name, message)
    }

    package func recipient(among names: [String]) -> String? {
        guard let heading, let name = addressee(among: names), let range = heading.range(of: name) else { return nil }
        let frame = String(heading[..<range.lowerBound] + heading[range.upperBound...])
        return Self.headingFrames.contains(frame.trimmingCharacters(in: .whitespaces)) ? name : nil
    }

    package func addressee(among names: [String]) -> String? {
        guard let heading else { return nil }
        return names
            .filter { name in
                guard !name.isEmpty, let range = heading.range(of: name) else { return false }
                let outside = [heading[..<range.lowerBound].last, heading[range.upperBound...].first]
                return !outside.compactMap(\.self).contains(where: Self.continuesName)
                    && heading.count - name.count <= Self.longestHeadingFrame
            }
            .max { $0.count < $1.count }
    }

    private static let longestHeadingFrame = 4
    private static let headingFrames: Set<String> = ["To", "给", "給", "へ"]

    private static func continuesName(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
    }
}
