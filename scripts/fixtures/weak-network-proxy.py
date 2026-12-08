#!/usr/bin/env python3
#
# Unprivileged TCP impairment proxy for the weak-network suites.
#
# The merge gate runs without sudo, so `pfctl`/`dummynet` and the Network Link
# Conditioner are both unavailable and machine-wide. This proxy degrades one
# TCP path instead: the suites point their Host at the proxy's listen port and
# it forwards to the fixture sshd, delaying, rate limiting, fragmenting, and
# abruptly severing the byte stream on the way.
#
# Byte budgets, bounded propagation delays, and destination write limits are
# explicit. Jitter uses a seeded PRNG per connection; the sequence replays for
# the same receive boundaries. Receive boundaries themselves are OS-dependent,
# so their propagation waits must overlap instead of limiting stream throughput.
#
# A profile change reaches live links at two points. Propagation delay is fixed
# when a chunk arrives, so bytes already in flight keep it. The byte budget and
# segment size apply when bytes leave, so queued bytes, including a write still
# waiting for budget, move to the new rate instead of draining at the old one.
#
# Control protocol, one JSON request line per connection, one JSON response
# line back, then close (the same shape as the herdr API socket):
#
#   {"command": "profile", "profile": {...}}  put a profile in force, live links included
#   {"command": "reset"}                      restore pass-through forwarding
#   {"command": "cut"}                        RST every live proxied connection
#   {"command": "stats"}                      counters since the last reset

from __future__ import annotations

import argparse
from collections import deque
from collections.abc import Callable
from dataclasses import dataclass
import json
import random
import select
import socket
import struct
import sys
import threading
import time

RECEIVE_BYTES = 65536
PENDING_BYTES = 4 * RECEIVE_BYTES
POLL_SECONDS = 0.1
CONTROL_TIMEOUT_SECONDS = 15.0
CONTROL_MAX_REQUEST_BYTES = 65536
CONTROL_SLOW_SECONDS = 0.5


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--listen-port", type=int, required=True)
    parser.add_argument("--control-port", type=int, required=True)
    parser.add_argument("--target-host", default="127.0.0.1")
    parser.add_argument("--target-port", type=int, required=True)
    return parser.parse_args()


class Profile:
    """One impairment recipe, applied to each direction separately."""

    def __init__(self, values: object = None) -> None:
        values = values if isinstance(values, dict) else {}
        # Delivery delay from each chunk's arrival, independent of later
        # arrivals and later profiles. Propagation overlaps across a stream;
        # sleeping before the next receive would add an unintended
        # recv-dependent rate limit.
        self.latency_millis = float(values.get("latencyMillis", 0))
        self.jitter_millis = float(values.get("jitterMillis", 0))
        self.jitter_seed = int(values.get("jitterSeed", 0))
        # Token bucket, refilled continuously; 0 disables the cap. Charged when
        # bytes leave, so a new profile also meters bytes already queued.
        self.bandwidth_bytes_per_second = int(values.get("bandwidthBytesPerSecond", 0))
        # Largest single write onto the destination socket. Small values force
        # the peer through many partial reads and EAGAIN cycles, which is the
        # shape of link that has surfaced readiness bugs before.
        self.segment_bytes = int(values.get("segmentBytes", 0))

    def describe(self) -> dict:
        return {
            "latencyMillis": self.latency_millis,
            "jitterMillis": self.jitter_millis,
            "jitterSeed": self.jitter_seed,
            "bandwidthBytesPerSecond": self.bandwidth_bytes_per_second,
            "segmentBytes": self.segment_bytes,
        }


class TokenBucket:
    """Continuously refilled byte budget; the whole cap when disabled."""

    def __init__(self, bytes_per_second: int) -> None:
        self.bytes_per_second = bytes_per_second
        self.available = float(bytes_per_second)
        self.updated_at = time.monotonic()

    def consume(self, count: int, stopped: threading.Event | None = None,
                superseded: Callable[[], bool] | None = None) -> bool:
        """Takes `count` bytes of budget, waiting for the refill if needed.

        Returns False without taking any budget once `stopped` is set, or when
        `superseded` reports, at least once per poll interval of waiting, that
        the caller should plan the write again under a newer profile.
        """
        if self.bytes_per_second <= 0:
            return True
        # The ceiling must admit the request itself. Clamping at one second's
        # worth alone would make `available >= count` unreachable whenever a
        # segment is larger than the per-second budget, and the loop would then
        # sleep forever — wedging a pump thread, which no test deadline can
        # interrupt. Today's profiles never ask for it; a future one might.
        ceiling = max(float(self.bytes_per_second), float(count))
        while True:
            if stopped is not None and stopped.is_set():
                return False
            now = time.monotonic()
            self.available = min(
                ceiling,
                self.available + (now - self.updated_at) * self.bytes_per_second,
            )
            self.updated_at = now
            if self.available >= count:
                self.available -= count
                return True
            if superseded is not None and superseded():
                return False
            wait = (count - self.available) / self.bytes_per_second
            if superseded is not None:
                wait = min(wait, POLL_SECONDS)
            if stopped is None:
                time.sleep(wait)
            elif stopped.wait(wait):
                return False


@dataclass
class PendingChunk:
    ready_at: float
    data: bytes
    offset: int = 0


@dataclass
class ControlClient:
    accepted_at: float
    request: bytearray
    response: bytes | None = None
    sent: int = 0
    command: str = ""


class Connection:
    """One proxied TCP pair, impaired by whichever profile is in force."""

    def __init__(self, index: int, client: socket.socket, upstream: socket.socket,
                 proxy: Proxy) -> None:
        self.index = index
        self.client = client
        self.upstream = upstream
        self.proxy = proxy
        self.lock = threading.Lock()
        self.is_cut = False
        self.stopped = threading.Event()
        # These two fixture-owned endpoints are shared only by this pair of
        # pumps. Nonblocking mode keeps every write cancellable on Darwin too,
        # where MSG_DONTWAIT alone does not prevent send-buffer waits.
        self.client.setblocking(False)
        self.upstream.setblocking(False)

    def serve(self) -> None:
        threads = [
            threading.Thread(
                target=self._pump,
                args=(self.client, self.upstream, "toServer"),
                daemon=True,
            ),
            threading.Thread(
                target=self._pump,
                args=(self.upstream, self.client, "toClient"),
                daemon=True,
            ),
        ]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.close()
        self.proxy.forget(self)

    def cut(self) -> bool:
        """Severs both halves abruptly, so the peer sees RST rather than EOF.

        Returns whether this call was the one that severed the connection, so a
        second `cut` command over the same live set cannot count it twice.
        """
        with self.lock:
            if self.is_cut:
                return False
            self.is_cut = True
            self.stopped.set()
            # Keep reset preparation atomic with serve's normal cleanup: once
            # stopped is visible, both pumps may immediately return and join.
            linger = struct.pack("ii", 1, 0)
            for endpoint in (self.client, self.upstream):
                try:
                    endpoint.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, linger)
                except OSError:
                    pass
                try:
                    endpoint.close()
                except OSError:
                    pass
        return True

    def close(self) -> None:
        with self.lock:
            self.stopped.set()
            for endpoint in (self.client, self.upstream):
                # A close in one thread need not wake another thread's blocking
                # socket operation. Fatal errors must end both pumps before
                # serve can join them and remove this connection from the live set.
                try:
                    endpoint.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                try:
                    endpoint.close()
                except OSError:
                    pass

    def _pump(self, source: socket.socket, destination: socket.socket,
              direction: str) -> None:
        # The profile is re-read rather than snapshotted at accept, so a test
        # can degrade or restore a link that is already carrying an SSH
        # session. Each received chunk fixes its propagation delay; each
        # segment write reads the budget and segment size, so the change is
        # observable at a well-defined point instead of part-way through a
        # write, and restoring a link also releases bytes already queued.
        bucket = TokenBucket(0)
        jitter = None
        pending: deque[PendingChunk] = deque()
        pending_bytes = 0
        ended = False
        started = time.monotonic()
        cpu_started = time.thread_time()
        metrics = {
            "connection": self.index,
            "direction": direction,
            "receivedChunks": 0,
            "receivedBytes": 0,
            "smallestChunk": 0,
            "largestChunk": 0,
            "peakPendingBytes": 0,
            "scheduledLatencySeconds": 0.0,
            "latencyWaitSeconds": 0.0,
            "tokenWaitSeconds": 0.0,
            "sendWaitSeconds": 0.0,
            "deliveredBytes": 0,
            "exitReason": "stopped",
            "socketErrorCode": None,
        }

        try:
            while not self.stopped.is_set():
                if ended and not pending:
                    try:
                        destination.shutdown(socket.SHUT_WR)
                    except OSError as error:
                        metrics["exitReason"] = "shutdownError"
                        metrics["socketErrorCode"] = error.errno
                        self.close()
                        return
                    metrics["exitReason"] = "eof"
                    return

                now = time.monotonic()
                wait = min(POLL_SECONDS, max(0, pending[0].ready_at - now)) if pending else POLL_SECONDS
                readers = [source] if not ended and pending_bytes < PENDING_BYTES else []
                waiting_for_latency = bool(pending) and pending[0].ready_at > now
                waited_at = time.monotonic()
                try:
                    ready, _, _ = select.select(readers, [], [], wait)
                except (OSError, ValueError) as error:
                    metrics["exitReason"] = "selectError"
                    metrics["socketErrorCode"] = getattr(error, "errno", None)
                    self.close()
                    return
                if waiting_for_latency:
                    metrics["latencyWaitSeconds"] += time.monotonic() - waited_at

                if ready:
                    try:
                        chunk = source.recv(min(RECEIVE_BYTES, PENDING_BYTES - pending_bytes))
                    except BlockingIOError:
                        # Readiness can change before recv; try the selector
                        # again without treating a transient EAGAIN as EOF.
                        continue
                    except OSError as error:
                        metrics["exitReason"] = "receiveError"
                        metrics["socketErrorCode"] = error.errno
                        self.close()
                        return
                    if not chunk:
                        ended = True
                    else:
                        received_at = time.monotonic()
                        profile = self.proxy.current_profile()
                        if jitter is None:
                            jitter = random.Random(profile.jitter_seed + self.index)
                        delay = profile.latency_millis
                        if profile.jitter_millis > 0:
                            delay += jitter.uniform(0, profile.jitter_millis)
                        pending.append(PendingChunk(received_at + delay / 1000, chunk))
                        pending_bytes += len(chunk)
                        metrics["receivedChunks"] += 1
                        metrics["receivedBytes"] += len(chunk)
                        metrics["smallestChunk"] = min(metrics["smallestChunk"] or len(chunk), len(chunk))
                        metrics["largestChunk"] = max(metrics["largestChunk"], len(chunk))
                        metrics["peakPendingBytes"] = max(metrics["peakPendingBytes"], pending_bytes)
                        metrics["scheduledLatencySeconds"] += delay / 1000

                if not pending or pending[0].ready_at > time.monotonic():
                    continue
                delivery = pending[0]
                chunk, offset = delivery.data, delivery.offset
                profile = self.proxy.current_profile()
                if bucket.bytes_per_second != profile.bandwidth_bytes_per_second:
                    bucket = TokenBucket(profile.bandwidth_bytes_per_second)
                span = profile.segment_bytes if profile.segment_bytes > 0 else len(chunk)
                segment = chunk[offset : offset + span]
                token_started = time.monotonic()
                consumed = bucket.consume(
                    len(segment), self.stopped,
                    lambda profile=profile: self.proxy.current_profile() is not profile)
                metrics["tokenWaitSeconds"] += time.monotonic() - token_started
                if not consumed:
                    if self.stopped.is_set():
                        return
                    # A new profile arrived while this segment waited for
                    # budget; plan the same bytes again under it.
                    continue
                send_started = time.monotonic()
                try:
                    sent = 0
                    while sent < len(segment):
                        if self.stopped.is_set():
                            return
                        # Nonblocking sends let cut interrupt a peer that
                        # stopped reading without issuing a graceful shutdown
                        # before the reset. Reserve tokens once per segment,
                        # then account only for bytes each short write sent.
                        try:
                            count = destination.send(segment[sent:])
                        except BlockingIOError:
                            select.select([], [destination], [], POLL_SECONDS)
                            continue
                        if count == 0:
                            metrics["exitReason"] = "sendZero"
                            self.close()
                            return
                        sent += count
                        metrics["deliveredBytes"] += count
                        self.proxy.count(direction, count)
                        pending_bytes -= count
                        delivery.offset += count
                except (OSError, ValueError) as error:
                    metrics["exitReason"] = "sendError"
                    metrics["socketErrorCode"] = getattr(error, "errno", None)
                    self.close()
                    return
                finally:
                    metrics["sendWaitSeconds"] += time.monotonic() - send_started
                if delivery.offset == len(chunk):
                    pending.popleft()
        finally:
            metrics["wallSeconds"] = time.monotonic() - started
            metrics["cpuSeconds"] = time.thread_time() - cpu_started
            metrics["cut"] = self.is_cut
            print("[weak-proxy] " + json.dumps(metrics, separators=(",", ":")), flush=True)


class Proxy:
    def __init__(self, listen_port: int, control_port: int, target_host: str,
                 target_port: int) -> None:
        self.listen_port = listen_port
        self.control_port = control_port
        self.target = (target_host, target_port)
        self.lock = threading.Lock()
        self.profile = Profile()
        self.connections: list[Connection] = []
        self.accepted = 0
        self.cuts = 0
        self.bytes_to_server = 0
        self.bytes_to_client = 0

    def start(self) -> None:
        threading.Thread(target=self._serve_control, daemon=True).start()
        self._serve_data()

    def current_profile(self) -> Profile:
        with self.lock:
            return self.profile

    def forget(self, connection: Connection) -> None:
        with self.lock:
            if connection in self.connections:
                self.connections.remove(connection)

    def count(self, direction: str, byte_count: int) -> None:
        with self.lock:
            if direction == "toServer":
                self.bytes_to_server += byte_count
            else:
                self.bytes_to_client += byte_count

    def _serve_data(self) -> None:
        listener = socket.socket()
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", self.listen_port))
        listener.listen(64)
        while True:
            client, _ = listener.accept()
            try:
                client.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            except OSError:
                client.close()
                continue
            upstream = None
            try:
                upstream = socket.create_connection(self.target, timeout=5)
                upstream.settimeout(None)
                upstream.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            except OSError:
                if upstream is not None:
                    upstream.close()
                client.close()
                continue
            with self.lock:
                self.accepted += 1
                index = self.accepted
                connection = Connection(index, client, upstream, self)
                self.connections.append(connection)
            threading.Thread(target=connection.serve, daemon=True).start()

    def _serve_control(self) -> None:
        listener = socket.socket()
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", self.control_port))
        listener.listen(64)
        listener.setblocking(False)
        clients: dict[socket.socket, ControlClient] = {}
        while True:
            readers = [listener] + [s for s, c in clients.items() if c.response is None]
            writers = [s for s, c in clients.items() if c.response is not None]
            wait = 1.0 if clients else None
            try:
                readable, writable, _ = select.select(readers, writers, [], wait)
            except (OSError, ValueError):
                for connection in list(clients):
                    if connection.fileno() < 0:
                        self._close_control_client(clients, connection, "invalidFd")
                continue

            if listener in readable:
                while True:
                    try:
                        connection, _ = listener.accept()
                    except BlockingIOError:
                        break
                    except OSError:
                        break
                    try:
                        connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                        connection.setblocking(False)
                    except OSError:
                        connection.close()
                        continue
                    clients[connection] = ControlClient(
                        accepted_at=time.monotonic(),
                        request=bytearray(),
                    )

            for connection in readable:
                if connection is listener or connection not in clients:
                    continue
                self._read_control_client(clients, connection)

            for connection in writable:
                if connection not in clients:
                    continue
                self._flush_control_client(clients, connection)

            if clients:
                now = time.monotonic()
                for connection, client in list(clients.items()):
                    if now - client.accepted_at >= CONTROL_TIMEOUT_SECONDS:
                        self._close_control_client(clients, connection, "timeout")

    def _read_control_client(
        self, clients: dict[socket.socket, ControlClient], connection: socket.socket
    ) -> None:
        client = clients[connection]
        try:
            chunk = connection.recv(4096)
        except BlockingIOError:
            return
        except OSError as error:
            self._close_control_client(clients, connection, f"recvError:{error.errno}")
            return
        if not chunk:
            reason = "eofBeforeNewline" if client.request else None
            self._close_control_client(clients, connection, reason)
            return
        client.request.extend(chunk)
        if b"\n" not in client.request:
            if len(client.request) > CONTROL_MAX_REQUEST_BYTES:
                client.response = json.dumps(
                    {"error": "malformed request"}, separators=(",", ":")
                ).encode() + b"\n"
                self._flush_control_client(clients, connection)
            return
        raw_line, _ = client.request.split(b"\n", 1)
        try:
            envelope = json.loads(raw_line)
        except ValueError:
            response = {"error": "malformed request"}
        else:
            if isinstance(envelope, dict) and isinstance(envelope.get("command"), str):
                client.command = envelope["command"]
            response = self._handle(envelope)
        client.response = json.dumps(response, separators=(",", ":")).encode() + b"\n"
        self._flush_control_client(clients, connection)

    def _flush_control_client(
        self, clients: dict[socket.socket, ControlClient], connection: socket.socket
    ) -> None:
        client = clients[connection]
        if client.response is None:
            return
        while client.sent < len(client.response):
            try:
                count = connection.send(client.response[client.sent:])
            except BlockingIOError:
                return
            except OSError as error:
                self._close_control_client(clients, connection, f"sendError:{error.errno}")
                return
            if count == 0:
                self._close_control_client(clients, connection, "sendZero")
                return
            client.sent += count
        self._close_control_client(clients, connection)

    def _close_control_client(
        self,
        clients: dict[socket.socket, ControlClient],
        connection: socket.socket,
        reason: str | None = None,
    ) -> None:
        client = clients.pop(connection, None)
        try:
            connection.close()
        except OSError:
            pass
        if client is None:
            return
        elapsed = time.monotonic() - client.accepted_at
        if reason is not None or elapsed >= CONTROL_SLOW_SECONDS:
            report = {
                "command": client.command or None,
                "elapsedSeconds": elapsed,
                "requestBytes": len(client.request),
                "sentBytes": client.sent,
                "reason": reason or "slow",
            }
            print(
                "[weak-proxy-control] " + json.dumps(report, separators=(",", ":")),
                file=sys.stderr,
                flush=True,
            )

    def _handle(self, envelope: object) -> dict:
        if not isinstance(envelope, dict):
            return {"error": "malformed request"}
        command = envelope.get("command")
        if command == "profile":
            profile = Profile(envelope.get("profile"))
            with self.lock:
                self.profile = profile
            return {"ok": True, "profile": profile.describe()}
        if command == "reset":
            with self.lock:
                self.profile = Profile()
                self.bytes_to_server = 0
                self.bytes_to_client = 0
                self.cuts = 0
            return {"ok": True}
        if command == "cut":
            with self.lock:
                live = list(self.connections)
            severed = sum(1 for connection in live if connection.cut())
            with self.lock:
                self.cuts += severed
            return {"ok": True, "cutConnections": severed}
        if command == "stats":
            with self.lock:
                return {
                    "ok": True,
                    "acceptedConnections": self.accepted,
                    "liveConnections": len(self.connections),
                    "cutConnections": self.cuts,
                    "bytesToServer": self.bytes_to_server,
                    "bytesToClient": self.bytes_to_client,
                }
        return {"error": "unknown command"}


def main() -> None:
    arguments = parse_arguments()
    Proxy(
        arguments.listen_port,
        arguments.control_port,
        arguments.target_host,
        arguments.target_port,
    ).start()


if __name__ == "__main__":
    main()
