import Foundation
import Synchronization
import Testing

@testable import HeelerCore

struct ApprovalMailboxTests {
    let id = String(repeating: "0f", count: 32)

    func withHome(_ body: (URL, URL) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("approvals \(UUID())")
        let folder = home.appendingPathComponent(ApprovalMailbox.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try body(home, folder)
    }

    func run(_ script: Data, home: URL) throws -> String {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(script)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test func listsOnlyOrdinaryRequestFiles() throws {
        try withHome { home, folder in
            let other = String(repeating: "ab", count: 32)
            try Data("{ \"a\": 1 }\n".utf8).write(to: folder.appendingPathComponent("\(id).request"))
            try Data("x".utf8).write(to: folder.appendingPathComponent("notes.request"))
            try Data(count: ApprovalRequest.longestFile + 1).write(
                to: folder.appendingPathComponent("\(String(repeating: "cd", count: 32)).request"))
            try FileManager.default.createSymbolicLink(
                at: folder.appendingPathComponent("\(other).request"),
                withDestinationURL: folder.appendingPathComponent("notes.request"))
            let found = ApprovalMailbox.entries(stdout: try run(ApprovalMailbox.listScript(), home: home))
            #expect(found == [.init(id: id, file: Data("{ \"a\": 1 }\n".utf8))])
        }
    }

    @Test func aHostThatSignalsSaysSo() throws {
        try withHome { home, folder in
            #expect(!ApprovalMailbox.signals(stdout: try run(ApprovalMailbox.listScript(), home: home)))
            try Data().write(to: folder.appendingPathComponent("signals"))
            let output = try run(ApprovalMailbox.listScript(), home: home)
            #expect(ApprovalMailbox.signals(stdout: output) && ApprovalMailbox.entries(stdout: output).isEmpty)
        }
    }

    @Test func noFolderMeansNoRequests() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID())")
        #expect(ApprovalMailbox.entries(stdout: try run(ApprovalMailbox.listScript(), home: home)).isEmpty)
    }

    @Test func answersArriveWholeAndPrivate() throws {
        try withHome { home, folder in
            try Data("{}".utf8).write(to: folder.appendingPathComponent("\(id).request"))
            let answer = Data(#"{"answer":"it's $HOME `x`"}"#.utf8)
            let script = try #require(ApprovalMailbox.answerScript(id: id, answer: answer))
            let file = folder.appendingPathComponent("\(id).answer")
            let taken = Mutex<(Data, Int?)?>(nil)
            let tool = Thread {
                while !FileManager.default.fileExists(atPath: file.path) { usleep(20_000) }
                let mode = try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
                taken.withLock { $0 = ((try? Data(contentsOf: file)) ?? Data(), mode) }
                try? FileManager.default.removeItem(at: file)
            }
            tool.start()
            #expect(ApprovalMailbox.outcome(stdout: try run(script, home: home)) == .delivered)
            #expect(taken.withLock { $0?.0 } == answer)
            #expect(taken.withLock { $0?.1 } == 0o600)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["\(id).request"])
        }
    }

    @Test func anAnswerThatNobodyTakesIsNotSuccess() throws {
        try withHome { home, folder in
            try Data("{}".utf8).write(to: folder.appendingPathComponent("\(id).request"))
            let script = try #require(ApprovalMailbox.answerScript(id: id, answer: ApprovalMailbox.denial))
            #expect(ApprovalMailbox.outcome(stdout: try run(script, home: home)) == .unread)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["\(id).request"])
        }
    }

    @Test func oldFilesNeverHideANewRequest() throws {
        try withHome { home, folder in
            for number in 0..<30 {
                let name = String(format: "%064x", number)
                let file = folder.appendingPathComponent("\(name).request")
                try Data("old".utf8).write(to: file)
                try FileManager.default.setAttributes(
                    [.modificationDate: Date(timeIntervalSinceNow: number < 15 ? -3600 : -60)], ofItemAtPath: file.path)
            }
            try Data("new".utf8).write(to: folder.appendingPathComponent("\(String(repeating: "ff", count: 32)).request"))
            let found = ApprovalMailbox.entries(stdout: try run(ApprovalMailbox.listScript(), home: home))
            #expect(found.count == ApprovalMailbox.mostRequests)
            #expect(found.first?.file == Data("new".utf8))
            #expect(found.dropFirst().allSatisfy { Int($0.id, radix: 16).map { $0 >= 15 } == true })
        }
    }

    @Test func anAnswerToAFinishedRequestLeavesNothing() throws {
        try withHome { home, folder in
            let script = try #require(ApprovalMailbox.answerScript(id: id, answer: ApprovalMailbox.denial))
            #expect(ApprovalMailbox.outcome(stdout: try run(script, home: home)) == .gone)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
    }

    @Test(arguments: ["", "x", "../\(String(repeating: "a", count: 61))", "$(id)"])
    func oddNamesNeverReachAScript(name: String) {
        #expect(ApprovalMailbox.answerScript(id: name, answer: ApprovalMailbox.denial) == nil)
    }

    @Test func silenceIsNotSuccess() {
        #expect(ApprovalMailbox.outcome(stdout: "") == .unknown)
        #expect(ApprovalMailbox.entries(stdout: "HEELER_APPROVAL x eA==\nnoise").isEmpty)
    }
}
