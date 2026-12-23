import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

package actor ScriptedProcessTable {
    package struct Process: Sendable {
        package var pid: Int
        package var parent: Int = 1
        package var name: String
        package var start: String
        package var environment: [String: String]
        package var argv: [String] = []
        package var openFiles: [String] = []

        package init(
            pid: Int,
            parent: Int = 1,
            name: String,
            start: String,
            environment: [String: String],
            argv: [String] = [],
            openFiles: [String] = []
        ) {
            self.pid = pid
            self.parent = parent
            self.name = name
            self.start = start
            self.environment = environment
            self.argv = argv
            self.openFiles = openFiles
        }
    }

    private var processes: [Int: Process] = [:]
    private var failure: TransportError?
    private var answersEmpty = false
    package private(set) var requests: [HostProcessReader.Request] = []
    private var gate: ScriptedTransportCallGate?

    package init() {}

    package func add(_ process: Process) {
        processes[process.pid] = process
    }

    package func remove(_ pid: Int) {
        processes[pid] = nil
    }

    package func setFailure(_ failure: TransportError?) {
        self.failure = failure
    }

    package func setAnswersEmpty(_ answersEmpty: Bool) {
        self.answersEmpty = answersEmpty
    }

    package func hold(using gate: ScriptedTransportCallGate?) {
        self.gate = gate
    }

    package func read(_ request: HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts] {
        requests.append(request)
        if let gate { await gate.waitUntilOpen() }
        if let failure { throw failure }
        if answersEmpty { return [:] }
        var facts: [String: HostProcessReader.Facts] = [:]
        for pid in request.pids {
            facts[pid] = self.facts(for: pid, request)
        }
        if let root = request.descendantsOf, let rootPid = Int(root), processes[rootPid] != nil {
            var found: [String] = []
            var queue = [rootPid]
            while let next = queue.popLast() {
                let children = processes.values.filter { $0.parent == next }.map(\.pid).sorted()
                found += children.map(String.init)
                queue += children
            }
            for pid in found { facts[pid] = self.facts(for: pid, request) }
            facts[root]?.descendants = .value(found)
        }
        return facts
    }

    private func facts(for pid: String, _ request: HostProcessReader.Request) -> HostProcessReader.Facts {
        var fact = HostProcessReader.Facts()
        guard let number = Int(pid), let process = processes[number] else {
            for name in request.valuesOf { fact.variables[name] = .unavailable }
            return fact
        }
        fact.parent = String(process.parent)
        fact.name = process.name
        if request.readsStart { fact.start = .value(process.start) }
        for name in request.valuesOf {
            fact.variables[name] = process.environment[name].map(HostProcessReader.Variable.value) ?? .unset
        }
        if !request.namesOf.isEmpty {
            fact.nonEmptyNames = .value(
                Set(request.namesOf.filter { process.environment[$0]?.isEmpty == false }))
        }
        if request.readsOpenFiles { fact.openFiles = .value(process.openFiles) }
        if request.readsArguments {
            fact.arguments = .value(Set(request.argumentsAmong).intersection(process.argv))
            if request.preservesArgumentOrder, !process.argv.isEmpty {
                fact.argumentVector = .value(process.argv.map { argument in
                    if request.argumentsAmong.contains(argument) { return argument }
                    if argument.hasPrefix("-"), let equals = argument.firstIndex(of: "="),
                        request.argumentsAmong.contains(String(argument[..<equals]))
                    {
                        return String(argument[...equals])
                    }
                    return argument.hasPrefix("-") ? "-" : ""
                })
            }
        }
        return fact
    }
}
