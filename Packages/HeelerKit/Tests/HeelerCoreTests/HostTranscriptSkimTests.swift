import Foundation
import Testing

@testable import HeelerCore

@Suite("Host transcript skim")
struct HostTranscriptSkimTests {
    private static let records = (0..<6).map {
        #"{"type":"assistant","uuid":"u\#($0)","message":{"role":"assistant","content":[{"type":"text","text":"line \#($0)"}]}}"#
    }

    private static func page(_ request: HostTranscriptSkim.Request) throws -> HostTranscriptSkim.Page {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-s"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: HostTranscriptSkim.script(request))
        try input.fileHandleForWriting.close()
        let stdout = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return try HostTranscriptSkim.parse(stdout: stdout, request: request)
    }

    private static func transcript() throws -> (directory: URL, file: URL, data: Data) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("session.jsonl")
        let data = Data((records.joined(separator: "\n") + "\n").utf8)
        try data.write(to: file)
        return (directory, file, data)
    }

    private static func request(path: String, lookup: HostTranscriptSkim.Lookup) -> HostTranscriptSkim.Request {
        HostTranscriptSkim.Request(
            path: path, start: 0, end: 0, profile: .claude, isTail: true, anchorLength: 8, headLength: 16,
            lookup: lookup)
    }

    @Test func aLookupReadsTheTailOfTheFirstPathThatHoldsAFile() throws {
        let (directory, file, data) = try Self.transcript()
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = Self.request(
            path: directory.appendingPathComponent("absent.jsonl").path,
            lookup: HostTranscriptSkim.Lookup(
                alternatives: [directory.path, file.path], region: 1 << 20, probe: #"[{,]"uuid":""#,
                probeLimit: 4_096))

        guard case .lines(let window) = try Self.page(request) else {
            Issue.record("expected the file's lines")
            return
        }

        #expect(window.found?.index == 2)
        #expect(window.found?.size == UInt64(data.count))
        #expect(window.found?.probe == Data((Self.records[0] + "\n").utf8))
        #expect(window.lines.map(\.data) == Self.records.map { Data($0.utf8) })
        #expect(window.end == UInt64(data.count))
        #expect(window.head == data.prefix(16))
        #expect(window.anchor == data.suffix(8))
    }

    @Test func aLookupReadsNoLinesWhileTheFileKeepsItsKnownSize() throws {
        let (directory, file, data) = try Self.transcript()
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = Self.request(
            path: file.path,
            lookup: HostTranscriptSkim.Lookup(
                alternatives: [], region: 1 << 20, probe: "", probeLimit: 0, knownSize: UInt64(data.count)))

        guard case .lines(let unchanged) = try Self.page(request) else {
            Issue.record("expected the unchanged file's ends")
            return
        }

        #expect(unchanged.lines.isEmpty)
        #expect(unchanged.found?.size == UInt64(data.count))
        #expect(unchanged.end == UInt64(data.count))
        #expect(unchanged.head == data.prefix(16))
        #expect(unchanged.anchor == data.suffix(8))

        let added = #"{"type":"assistant","uuid":"u6","message":{"role":"assistant","content":[{"type":"text","text":"line 6"}]}}"#
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((added + "\n").utf8))
        try handle.close()

        guard case .lines(let grown) = try Self.page(request) else {
            Issue.record("expected the grown file's lines")
            return
        }

        #expect(grown.found?.size == UInt64(data.count + added.utf8.count + 1))
        #expect(grown.lines.map(\.data) == (Self.records + [added]).map { Data($0.utf8) })
    }
}
