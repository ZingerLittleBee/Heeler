#!/usr/bin/env python3
"""Source-contract guards only; Swift lifecycle behavior is verified by native tests."""

from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parent.parent


def read(path: str) -> str:
    return (ROOT / path).read_text()


def block(source: str, name: str) -> str:
    match = re.search(r"\bfunc " + re.escape(name) + r"\b", source)
    assert match is not None, name
    cursor = source.index("(", match.end())
    paren_depth = 1
    for index in range(cursor + 1, len(source)):
        paren_depth += (source[index] == "(") - (source[index] == ")")
        if paren_depth == 0:
            cursor = index + 1
            break
    else:
        raise AssertionError(f"unterminated parameter list {name}")
    start = source.index("{", cursor)
    depth = 1
    for index in range(start + 1, len(source)):
        depth += (source[index] == "{") - (source[index] == "}")
        if depth == 0:
            return source[start + 1:index]
    raise AssertionError(f"unterminated function {name}")


class LifecycleContracts(unittest.TestCase):

    def test_timeout_hook_precedes_both_owned_send_drain_paths_and_is_one_shot(self):
        source = read("Packages/HeelerSSH/Sources/HeelerSSH/SessionDriver.swift")
        method = block(source, "exchangeResponseLine")
        for match in re.finditer(r"await drainOwnedSends\(requestOffset:", method):
            prefix = method[:match.start()]
            self.assertRegex(prefix, r"#if DEBUG\s+try await runStreamLocalTimeoutHookForTestingIfNeeded\(error\)\s+#endif\s+$")
        self.assertEqual(method.count("runStreamLocalTimeoutHookForTestingIfNeeded(error)"), 2)
        hook = block(source, "runStreamLocalTimeoutHookForTestingIfNeeded")
        self.assertIn("failure == .timedOut || failure == .cancelled", hook)
        self.assertLess(hook.index("nextStreamLocalTimeoutHookForTesting = nil"),
                        hook.index("try await hook()"))
        exchange = block(source, "exchangeStreamLocal")
        self.assertIn("nextStreamLocalTimeoutHookForTesting = nil", exchange)
        self.assertIn("deadline: ContinuousClock.now.advanced(by: Self.nonExecCleanupBudget)", exchange)
        self.assertIn("catch {\n                        invalidateResources()", exchange)

    def test_one_shot_exchange_resumes_its_own_reads_before_foreign_admission(self):
        driver = read("Packages/HeelerSSH/Sources/HeelerSSH/SessionDriver.swift")
        source = block(driver, "exchange")
        self.assertIn("if !resumingRead, inputOffset < input.count", source)
        self.assertIn("else if !resumingRead, !sentEOF", source)
        self.assertIn("if transportSendOwner != stderrOwner", source)
        self.assertIn("if transportSendOwner != stdoutOwner", source)
        self.assertIn("readAvailableNoting(", source)
        self.assertLess(
            source.index("stderrRead = try readAvailableNoting("),
            source.index("if resumingRead, transportSendOwner != stdoutOwner"))
        self.assertIn("if !ownsSend, libssh2_channel_eof", source)
        read_noting = block(driver, "readAvailableNoting")
        self.assertIn("clearOnEAGAINWithoutOutbound: true", read_noting)
        for helper in ("notePacketProducingResult", "notePacketProducingResultLazy"):
            body = block(driver, helper)
            self.assertIn("stateMachine.recordPacketResult(", body)
            self.assertIn("hasOutbound: sessionReportsOutbound(session)", body)
            self.assertIn("clearOnEAGAINWithoutOutbound: clearOnEAGAINWithoutOutbound", body)
        state_machine = read("Packages/HeelerSSH/Sources/HeelerSSH/SessionDriverStateMachine.swift")
        record_packet = block(state_machine, "recordPacketResult")
        self.assertIn("if code == LIBSSH2_ERROR_EAGAIN", record_packet)
        self.assertIn("if hasOutbound", record_packet)
        self.assertIn("if clearOnEAGAINWithoutOutbound, transportSendOwner == owner", record_packet)
        self.assertLess(
            record_packet.index("if hasOutbound"),
            record_packet.index("if clearOnEAGAINWithoutOutbound, transportSendOwner == owner"))
        self.assertLess(
            record_packet.index("if clearOnEAGAINWithoutOutbound, transportSendOwner == owner"),
            record_packet.index("clearTransportSendOwner()"))
        self.assertIn("drainUpdate: .clear", record_packet)

    def test_streams_are_registered_before_consumer_tasks(self):
        source = block(read("Packages/HeelerKit/Sources/HeelerDomain/LiveActivities/HostLiveActivityCoordinator.swift"), "beginSession")
        self.assertLess(source.index("controller.pushTokenUpdates"), source.index("Task {"))
        self.assertLess(source.index("controller.stateUpdates"), source.index("Task {"))
        self.assertNotIn("guard let self", source)
        self.assertEqual(source.count("guard !Task.isCancelled"), 2)

    def test_writer_is_owned_and_cannot_pump_after_cancellation(self):
        source = block(read("Packages/HeelerKit/Sources/HeelerDomain/LiveActivities/HostLiveActivityCoordinator.swift"), "pump")
        self.assertIn("writerTasks[hostID] = Task", source)
        self.assertLess(source.index("guard !Task.isCancelled"), source.index("self.pump(hostID)"))

    def test_stop_cancels_and_joins_owned_work(self):
        source = block(read("Packages/HeelerKit/Sources/HeelerDomain/LiveActivities/HostLiveActivityCoordinator.swift"), "stop")
        for owner in ("settleTasks", "writerTasks", "sessions"):
            self.assertIn(owner + ".values", source)
            self.assertIn(owner + ".removeAll()", source)
        self.assertLess(source.index("task.cancel()"), source.index("await task.value"))


if __name__ == "__main__":
    unittest.main()
