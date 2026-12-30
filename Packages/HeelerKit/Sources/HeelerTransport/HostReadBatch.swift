import Foundation
import HeelerCore
import HeelerSSH
import Synchronization

package actor HostReadBatch {
    private final class Loan: Sendable {
        let batch: HostReadBatch
        let isOpen = Atomic(true)

        init(_ batch: HostReadBatch) { self.batch = batch }
    }

    @TaskLocal private static var loan: Loan?

    static var current: HostReadBatch? {
        guard let loan, loan.isOpen.load(ordering: .acquiring) else { return nil }
        return loan.batch
    }

    package static func lend(
        _ batch: HostReadBatch?, isolation: isolated (any Actor)? = #isolation, to read: () async -> Void
    ) async {
        let loan = batch.map { Loan($0) }
        await $loan.withValue(loan) { await read() }
        loan?.isOpen.store(false, ordering: .releasing)
    }

    private struct Reply: Sendable {
        let status: String
        let data: Data
    }

    private enum State {
        case held
        case idle
        case opening
        case open(any WindowsTerminalExecChannel)
        case closed
    }

    private var state = State.held
    private var owner: ObjectIdentifier?
    private var receiver: Task<Void, Never>?
    private var readiness: [CheckedContinuation<Bool, Never>] = []
    private var waiters: [UInt64: CheckedContinuation<Reply?, Never>] = [:]
    private var partial: [UInt64: Data] = [:]
    private var scripts: [String: Data] = [:]
    private var outgoing = Data()
    private var isWriting = false
    private var lastID: UInt64 = 0
    private var window = 8_192
    private var credit = 0
    private var arrived = 0
    private var isCrowded = false
    private var quickestAnswer = Duration.seconds(60)
    private var askedAt: ContinuousClock.Instant?
    private var heardAt = ContinuousClock.now

    package init(opensAtOnce: Bool = false) {
        guard opensAtOnce else { return }
        state = .idle
        window = 1 << 30
    }

    package func isReady() async -> Bool {
        switch state {
        case .open: true
        case .closed: false
        case .held, .idle, .opening: await withCheckedContinuation { readiness.append($0) }
        }
    }

    package func allowOpening() {
        if case .held = state { state = .idle }
    }

    package func sendFreely() {
        window = 1 << 30
        if case .open = state { askForMore() }
    }

    package func closeUnlessOpen() {
        if case .open = state { return }
        close()
    }

    package func close() {
        if case .open = state { receiver?.cancel() }
        state = .closed
        for waiter in readiness { waiter.resume(returning: false) }
        readiness = []
        for waiter in waiters.values { waiter.resume(returning: nil) }
        waiters = [:]
        partial = [:]
        scripts = [:]
        outgoing = Data()
    }

    func serves(
        _ owner: ObjectIdentifier,
        connect: @escaping @Sendable () async throws -> any WindowsTerminalExecChannel
    ) async -> Bool {
        if case .held = state { return false }
        if case .idle = state {
            state = .opening
            self.owner = owner
            receiver = Task.detached { await self.receive(connect) }
        }
        return await isReady() && self.owner == owner
    }

    func exchange(_ line: Data, socketPath: String) async throws -> Data? {
        let path = Data(socketPath.utf8)
        guard let reply = try await request("a", path + line, ["\(path.count)"]), reply.status == "0",
            let newline = reply.data.firstIndex(of: 0x0A)
        else { return nil }
        return Data(reply.data[...newline])
    }

    func run(_ script: Data, slot: String, seconds: Int64) async throws -> GitExecResult? {
        guard case .open = state else { return nil }
        let previous = scripts[slot] ?? Data()
        let head = zip(previous, script).prefix { $0 == $1 }.count
        let tail = zip(previous.dropFirst(head).reversed(), script.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        scripts[slot] = script
        guard
            let reply = try await request(
                "x", script.dropFirst(head).dropLast(tail), [slot, "\(seconds)", "\(head)", "\(tail)"],
                silence: .seconds(60))
        else { return nil }
        return Int32(reply.status).map { GitExecResult(stdout: reply.data, stderr: Data(), exitStatus: $0) }
    }

    func status(_ path: String) async throws -> RemoteFileStatus?? {
        guard let reply = try await request("s", Data(path.utf8)) else { return nil }
        if reply.status == "m" { return .some(nil) }
        return Self.status(reply.data).map { RemoteFileStatus($0) }
    }

    func read(_ range: RemoteFileRange) async throws -> RemoteFileSlice? {
        guard range.maxBytes > 0,
            let reply = try await request("r", Data(range.path.utf8), ["\(range.offset)", "\(range.maxBytes)"])
        else { return nil }
        if reply.status == "m" { return RemoteFileSlice(data: Data(), length: nil) }
        guard let newline = reply.data.firstIndex(of: 0x0A),
            let size = UInt64(String(decoding: reply.data[..<newline], as: UTF8.self))
        else { return nil }
        let data = Data(reply.data[(newline + 1)...])
        let reachedEnd = data.count < range.maxBytes && (!data.isEmpty || range.offset == 0)
        return RemoteFileSlice(
            data: data, length: reachedEnd || range.skipFileSize ? range.offset + UInt64(data.count) : size)
    }

    func list(_ directory: String, matching query: SSHSFTPEntryQuery) async throws -> RemoteFileListing?? {
        guard let reply = try await request("l", Data(directory.utf8), ["\(query.maximumScanned)"]) else { return nil }
        if reply.status == "m" { return .some(nil) }
        guard reply.status == "0" else { return nil }
        let fields = reply.data.split(separator: 0, omittingEmptySubsequences: false).dropLast()
        var matches: [SSHSFTPEntry] = []
        for index in stride(from: 0, to: fields.count, by: 2) {
            guard index + 1 < fields.count, let name = String(data: fields[index], encoding: .utf8),
                let status = Self.status(fields[index + 1])
            else { return nil }
            let entry = SSHSFTPEntry(name: name, status: status)
            if query.matches(entry) { matches.append(entry) }
        }
        return RemoteFileListing(
            SSHSFTPEntryListing(
                matches: matches, query: query, scanIncomplete: fields.count / 2 >= query.maximumScanned))
    }

    private static func status(_ attributes: Data) -> SSHSFTPFileStatus? {
        let fields = String(decoding: attributes, as: UTF8.self).split(separator: " ").compactMap { Int64($0) }
        guard fields.count == 3 else { return nil }
        let kind: SSHSFTPEntryKind =
            switch fields[0] & 0o170000 {
            case 0o100000: .regular
            case 0o040000: .directory
            case 0o120000: .symlink
            default: .other
            }
        return SSHSFTPFileStatus(
            kind: kind, size: UInt64(fields[1]), modificationTime: UInt32(truncatingIfNeeded: fields[2]))
    }

    private func request(
        _ operation: String, _ payload: Data, _ arguments: [String] = [], silence: Duration = .seconds(10)
    ) async throws -> Reply? {
        guard case .open = state else { return nil }
        lastID += 1
        let id = lastID
        send(id, operation, payload, arguments)
        let sentAt = ContinuousClock.now
        let stall = Task {
            while true {
                let limit = max(sentAt, heardAt) + silence
                if limit <= .now { return close() }
                try await Task.sleep(until: limit, clock: .continuous)
            }
        }
        defer { stall.cancel() }
        let reply = await withTaskCancellationHandler {
            await withCheckedContinuation { waiters[id] = $0 }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        try Task.checkCancellation()
        return reply
    }

    private func cancel(_ id: UInt64) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        partial[id] = nil
        send(id, "c", Data())
        waiter.resume(returning: nil)
    }

    private func send(_ id: UInt64, _ operation: String, _ payload: Data, _ arguments: [String] = []) {
        let header = (["\(id)", operation, "\(payload.count)"] + arguments).joined(separator: " ")
        outgoing.append(contentsOf: Data("\(header)\n".utf8) + payload)
        guard !isWriting, case .open(let channel) = state else { return }
        isWriting = true
        Task.detached { await self.write(to: channel) }
    }

    private func askForMore() {
        let room = window - credit
        guard room > 0, askedAt == nil || room * 8 >= window else { return }
        send(0, "w", Data(), ["\(room)", askedAt == nil ? "1" : "0"])
        credit += room
        askedAt = askedAt ?? .now
    }

    private func adjustWindow() {
        guard let askedAt else { return }
        let wait = ContinuousClock.now - askedAt
        quickestAnswer = min(quickestAnswer, wait)
        let share = quickestAnswer / wait
        if share < 0.8 {
            isCrowded = true
            window = max(Int(Double(window) * max(share, 0.5)), 8_192)
        } else if arrived * 2 > window {
            window = min(window + (isCrowded ? window / 8 : window), 256 << 10)
        }
        arrived = 0
        self.askedAt = nil
    }

    private func write(to channel: any WindowsTerminalExecChannel) async {
        while !outgoing.isEmpty {
            let frames = outgoing
            outgoing = Data()
            do {
                try await channel.write(frames, timeout: .seconds(30))
            } catch {
                close()
            }
        }
        isWriting = false
    }

    private func receive(_ connect: @Sendable () async throws -> any WindowsTerminalExecChannel) async {
        guard let channel = try? await connect() else { return close() }
        var buffer = Data()
        var timeout = Duration.seconds(10)
        while !Task.isCancelled, let chunk = try? await channel.read(maximumBytes: 64 << 10, timeout: timeout) {
            if case .closed = state { break }
            heardAt = .now
            buffer.append(chunk)
            if case .opening = state {
                guard let greeting = buffer.range(of: Data(Self.greeting.utf8)) else { continue }
                buffer.removeSubrange(..<greeting.upperBound)
                timeout = .seconds(3_600)
                state = .open(channel)
                for waiter in readiness { waiter.resume(returning: true) }
                readiness = []
                askForMore()
            }
            guard deliver(&buffer) else { break }
        }
        close()
        try? await Task.detached { try await channel.close(timeout: .seconds(30)) }.value
    }

    private func deliver(_ buffer: inout Data) -> Bool {
        var frames = buffer[...]
        while let newline = frames.firstIndex(of: 0x0A) {
            let header = String(decoding: frames[..<newline], as: UTF8.self).split(separator: " ")
            guard header.count == 3, let id = UInt64(header[0]), let count = Int(header[2]), count >= 0 else {
                return false
            }
            let body = frames[(newline + 1)...]
            guard body.count >= count else { break }
            frames = body.dropFirst(count)
            if header[1] == "w" { adjustWindow() }
            arrived += count
            credit -= count
            askForMore()
            guard waiters[id] != nil else { continue }
            partial[id, default: Data()].append(body.prefix(count))
            guard header[1] != "-" else { continue }
            let data = partial.removeValue(forKey: id) ?? Data()
            waiters.removeValue(forKey: id)?.resume(returning: Reply(status: String(header[1]), data: data))
        }
        buffer = Data(frames)
        return true
    }

    private static let greeting = "HEELER-READS\n"

    static let script = Data(
        #"""
        perl=$(PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin:$PATH; command -v perl) || exit
        exec "$perl" -e '
        use Socket;
        use Fcntl;
        use POSIX ":sys_wait_h";
        $SIG{PIPE} = "IGNORE";
        $SIG{ALRM} = sub { leave() };
        alarm 120;
        fcntl(STDOUT, F_SETFL, O_NONBLOCK | fcntl(STDOUT, F_GETFL, 0));
        my $limit = int(`getconf _NPROCESSORS_ONLN 2>/dev/null` / 2) || 1;
        $limit = 4 if $limit > 4;
        my ($allowance, $in, $out, %jobs, %scripts, @queue) = (0, "", "HEELER-READS\n");
        sub running { scalar grep { $_->{pid} } values %jobs }
        sub missing { $!{ENOENT} || $!{ENOTDIR} ? "m" : "e" }
        sub add { my ($id, %job) = @_; $jobs{$id} = {buffer => "", %job} }
        sub reap {
            my $job = shift;
            if (my $pid = delete $job->{pid}) { kill "KILL", -$pid; waitpid $pid, 0 }
            delete $job->{from};
        }
        sub leave { reap($_) for values %jobs; exit }
        sub start {
            my $job = shift;
            pipe(my $read, my $write) or return $job->{status} = "e";
            defined(my $pid = fork) or return $job->{status} = "e";
            if (!$pid) {
                setpgrp;
                $SIG{PIPE} = "DEFAULT";
                open STDIN, "<", "/dev/null";
                open STDOUT, ">&", $write;
                open STDERR, ">", "/dev/null";
                exec "/bin/sh", "-c", $job->{script};
                POSIX::_exit(127);
            }
            setpgrp $pid, $pid;
            @$job{"from", "pid", "end"} = ($read, $pid, time + $job->{seconds});
        }
        sub take {
            my ($id, $operation, $payload, @arguments) = @_;
            if ($operation eq "x") {
                my ($slot, $seconds, $head, $tail) = @arguments;
                my $last = $scripts{$slot};
                $scripts{$slot} = substr($last, 0, $head) . $payload . ($tail ? substr($last, -$tail) : "");
                add($id, script => "(\n$scripts{$slot}\n) </dev/null", seconds => $seconds);
                push @queue, $id;
            } elsif ($operation eq "w") {
                $allowance += $arguments[0];
                $out .= "$id w 0\n" if $arguments[1];
            } elsif ($operation eq "a") {
                my $address = pack_sockaddr_un(substr($payload, 0, $arguments[0], ""));
                my $socket;
                my $sent = socket($socket, PF_UNIX, SOCK_STREAM, 0) && connect($socket, $address)
                    && syswrite($socket, $payload);
                $sent == length($payload) ? add($id, from => $socket, line => 1) : add($id, status => "e");
            } elsif ($operation eq "s") {
                my @status = stat $payload;
                add($id, @status ? (status => 0, buffer => "@status[2, 7, 9]") : (status => missing()));
            } elsif ($operation eq "r") {
                my ($offset, $limit) = @arguments;
                open(my $file, "<", $payload) or return add($id, status => missing());
                my ($size, $data, $count) = ((stat $file)[7], "", 1);
                sysseek $file, $offset, 0;
                while ($count && length $data < $limit) {
                    $count = sysread $file, $data, $limit - length $data, length $data;
                }
                add($id, defined $count ? (status => 0, buffer => "$size\n$data") : (status => "e"));
            } elsif ($operation eq "l") {
                opendir(my $directory, $payload) or return add($id, status => missing());
                my ($seen, $data) = (0, "");
                while ($seen < $arguments[0] && defined(my $name = readdir $directory)) {
                    my @status = lstat "$payload/$name" or next;
                    $data .= "$name\0@status[2, 7, 9]\0";
                    $seen++;
                }
                add($id, status => 0, buffer => $data);
            } elsif (my $job = delete $jobs{$id}) {
                reap($job);
                @queue = grep { $_ != $id } @queue;
            }
        }
        while (1) {
            while ($in =~ /^\s*(\d+) (\w) (\d+)(.*)\n/ && length $in >= $+[0] + $3) {
                my @frame = ($1, $2, substr($in, $+[0], $3), split " ", $4);
                substr($in, 0, $+[0] + $3) = "";
                take(@frame);
            }
            start($jobs{shift @queue}) while @queue && running() < $limit;
            for my $job (values %jobs) {
                next if defined $job->{status} || !$job->{pid};
                if (time > $job->{end}) {
                    reap($job);
                    @$job{"status", "buffer"} = ("t", "");
                } elsif (!$job->{from} && waitpid $job->{pid}, WNOHANG) {
                    $job->{status} = $? & 127 ? 128 + ($? & 127) : $? >> 8;
                    delete $job->{pid};
                }
            }
            for my $id (sort { length $jobs{$a}{buffer} <=> length $jobs{$b}{buffer} || $a <=> $b } keys %jobs) {
                my $job = $jobs{$id};
                while (length $out <= 32768) {
                    my $piece = substr $job->{buffer}, 0, $allowance < 4096 ? $allowance : 4096, "";
                    $allowance -= length $piece;
                    my $last = defined $job->{status} && !length $job->{buffer};
                    last unless $last || length $piece;
                    $out .= join " ", $id, $last ? $job->{status} : "-", length($piece) . "\n$piece";
                    if ($last) { delete $jobs{$id}; last }
                }
            }
            next if @queue && running() < $limit;
            my ($readable, $writable) = ("", "");
            vec($readable, 0, 1) = 1;
            vec($writable, 1, 1) = 1 if length $out;
            my @sources = grep { $_->{from} && length $_->{buffer} < 1048576 } values %jobs;
            vec($readable, fileno $_->{from}, 1) = 1 for @sources;
            my $exiting = grep { $_->{pid} && !$_->{from} } values %jobs;
            my $waiting = grep { length $_->{buffer} ? $allowance : defined $_->{status} } values %jobs;
            select $readable, $writable, undef,
                $waiting && length $out <= 32768 ? 0 : $exiting ? 0.005 : %jobs ? 1 : undef;
            if (vec $readable, 0, 1) {
                sysread(STDIN, $in, 65536, length $in) or leave();
                alarm 120;
            }
            for my $job (@sources) {
                next unless vec $readable, fileno $job->{from}, 1;
                my $count = sysread $job->{from}, $job->{buffer}, 16384, length $job->{buffer};
                if ($job->{line}) {
                    next if $count && $job->{buffer} !~ /\n/;
                    $job->{status} = $count ? 0 : "e";
                }
                delete $job->{from} if $job->{line} || !$count;
            }
            if (vec $writable, 1, 1) {
                my $count = syswrite STDOUT, $out;
                if (defined $count) { substr($out, 0, $count) = "" }
                elsif (!$!{EAGAIN} && !$!{EINTR}) { leave() }
            }
        }
        '

        """#.utf8)
}
