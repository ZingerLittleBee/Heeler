import Foundation
import HeelerCore

struct AgySwarmPostIndex: Sendable {
    struct Entry: Sendable {
        var source: AgySwarmEvidence.Post
        var opening: AgySwarmOpening
        var preview: String
        var mentions: Set<String>
        var mentionsAll: Bool

        init(_ post: AgySwarmEvidence.Post, names: AgySwarmNames) {
            source = post
            opening = Self.opening(of: post, names: names)
            preview = AgySwarmText.preview(opening.report ?? opening.body)
            mentions = Self.mentions(in: post, opening: opening, names: names)
            mentionsAll = opening.addressesAll || post.tokens.mentionTokens.contains("all")
        }

        mutating func rename(_ names: AgySwarmNames) {
            let next = Self.opening(of: source, names: names)
            if next.body == opening.body {
                let kept = opening.body
                opening = next
                opening.body = kept
            } else {
                opening = next
                preview = AgySwarmText.preview(next.report ?? next.body)
            }
            mentions = Self.mentions(in: source, opening: opening, names: names)
        }

        private static func opening(of post: AgySwarmEvidence.Post, names: AgySwarmNames) -> AgySwarmOpening {
            var opening = AgySwarmOpening(post.text, names: names, in: post.seq)
            if !post.isBrief, !names.isAgent(post.author) { opening.findReport(names: names, in: post.seq) }
            return opening
        }

        private static func mentions(
            in post: AgySwarmEvidence.Post, opening: AgySwarmOpening, names: AgySwarmNames
        ) -> Set<String> {
            var found = Set(opening.names)
            for token in post.tokens.mentionTokens { found.formUnion(names.resolved(token, in: post.seq)) }
            return found
        }
    }

    private(set) var names = AgySwarmNames()
    private(set) var entries: [Entry] = []
    private var positions: [Int: Int] = [:]
    private var briefTitles: [Int: String] = [:]
    private var awaitedNames: [Int: [String]] = [:]
    private var conclusions: [String: String] = [:]

    subscript(seq: Int) -> Entry? { positions[seq].map { entries[$0] } }

    mutating func update(_ posts: [AgySwarmEvidence.Post], members: [AgySwarmEvidence.Member]) {
        let next = AgySwarmNames(members, posts: posts)
        let isRenamed = next != names
        names = next
        if isRenamed {
            briefTitles = [:]
            awaitedNames = [:]
        }
        let isOrdered = zip(posts, posts.dropFirst()).allSatisfy { $0.seq < $1.seq }
        let posts = isOrdered ? posts : posts.sorted { $0.seq < $1.seq }
        var fresh: [Entry] = []
        fresh.reserveCapacity(posts.count)
        var places: [Int: Int] = [:]
        places.reserveCapacity(posts.count)
        for post in posts where places[post.seq] == nil {
            places[post.seq] = fresh.count
            if let place = positions[post.seq], entries[place].source == post {
                var entry = entries[place]
                if isRenamed { entry.rename(next) }
                fresh.append(entry)
            } else {
                briefTitles[post.seq] = nil
                awaitedNames[post.seq] = nil
                fresh.append(Entry(post, names: next))
            }
        }
        entries = fresh
        positions = places
    }

    mutating func title(ofBrief seq: Int, member: String) -> String {
        if let title = briefTitles[seq] { return title }
        guard let entry = self[seq] else { return member }
        let title = AgySwarmText.title(ofBrief: entry.opening.body, member: member)
        briefTitles[seq] = title
        return title
    }

    mutating func awaited(in seq: Int) -> [String] {
        if let found = awaitedNames[seq] { return found }
        guard let entry = self[seq] else { return [] }
        let found = AgySwarmText.awaited(in: entry.opening.body, names: names)
        awaitedNames[seq] = found
        return found
    }

    mutating func conclusion(of text: String) -> String? {
        if let conclusion = conclusions[text] { return conclusion.isEmpty ? nil : conclusion }
        let conclusion = AgySwarmText.conclusion(text)
        if conclusions.count > 64 { conclusions = [:] }
        conclusions[text] = conclusion ?? ""
        return conclusion
    }
}
