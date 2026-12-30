import Foundation
import HeelerCore
import HeelerExtensionCore

package actor RexHiddenChannel: WindowsTerminalExecChannel {
    private static let writeCharacters = 48 * 1024

    private let control: RexControlLink
    private let address: RexPaneAddress
    private let link: RexDataLink
    private let start: Data
    private var scanner: RexStreamScanner
    private var hasStarted = false
    private var encoded = Data()
    private var decoded = Data()
    private var isClosed = false

    private init(control: RexControlLink, address: RexPaneAddress, link: RexDataLink, start: Data) {
        self.control = control
        self.address = address
        self.link = link
        self.start = start
        scanner = RexStreamScanner(nonce: link.nonce)
    }

    package static func open(
        running script: Data, on control: RexControlLink,
        openDataChannel: @escaping @Sendable () async throws -> any HeelerSSHAPIChannel
    ) async throws -> RexHiddenChannel {
        let listed = try await control.call("session.list").result(JSONValue.self)
        guard let sessionID = RexInventoryWire.sessions(listed)?.first?.id else {
            throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
        }
        _ = try await control.call("session.attach", payload: JSONValue.object(["session_id": .string(sessionID)]))
        let program = RexLookup.Program(
            command: ["/bin/sh", "-c", wrapper, "heeler", String(decoding: script, as: UTF8.self)],
            usesAccountShell: false)
        let made = try await control.call(
            RexLookup.newBlockMethod, payload: RexLookup.newBlockPayload(in: sessionID, program)
        ).result(JSONValue.self)
        guard let blockID = made["block_id"]?.stringValue else {
            throw TransportError.rexAnswerUnreadable(
                String(localized: "Rex made the terminal, but its answer did not name it."))
        }
        let address = RexPaneAddress(sessionID: sessionID, blockID: blockID)
        do {
            let link = try await RexDataLink.open(
                session: sessionID, block: blockID,
                route: RexDataRoute(control: { control }, openChannel: openDataChannel),
                prepared: nil, parallelUpgrade: true)
            let marker = "HEELER-\(UUID().uuidString)"
            let channel = RexHiddenChannel(
                control: control, address: address, link: link, start: Data("\n\(marker)\n".utf8))
            do {
                try await channel.type("\(marker)\n")
            } catch {
                await link.disconnect()
                throw error
            }
            return channel
        } catch {
            await Task { await closeBlock(address, on: control) }.value
            throw error
        }
    }

    package func write(_ data: Data, timeout _: Duration) async throws {
        var text = Substring(data.base64EncodedString() + "\n")
        while !text.isEmpty {
            try await type(String(text.prefix(Self.writeCharacters)))
            text = text.dropFirst(Self.writeCharacters)
        }
    }

    package func read(maximumBytes: Int, timeout: Duration) async throws -> Data? {
        let deadline = ContinuousClock.now + timeout
        while decoded.isEmpty {
            guard !isClosed else { return nil }
            let link = link
            let bytes: Data
            do {
                bytes = try await AsyncDeadline.run(for: ContinuousClock.now.duration(to: deadline)) {
                    try await link.receive()
                }
            } catch RexDataLinkError.ended {
                return nil
            }
            guard try take(scanner.scan(bytes)) else { return nil }
        }
        let bytes = decoded.prefix(maximumBytes)
        decoded = Data(decoded.dropFirst(bytes.count))
        return Data(bytes)
    }

    package func exitStatus(timeout _: Duration) async throws -> Int32 {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat"))
    }

    package func close(timeout _: Duration) async throws {
        guard !isClosed else { return }
        isClosed = true
        await link.disconnect()
        await Self.closeBlock(address, on: control)
    }

    private func take(_ items: [RexStreamScanner.Item]) throws -> Bool {
        for item in items {
            switch item {
            case .program(let bytes): encoded.append(bytes)
            case .message(.childExited): return !decoded.isEmpty
            case .message: continue
            }
        }
        if !hasStarted {
            guard let marker = encoded.range(of: start) else { return true }
            encoded = Data(encoded[marker.upperBound...])
            hasStarted = true
        }
        while let newline = encoded.firstIndex(of: 0x0A) {
            guard let bytes = Data(base64Encoded: encoded[..<newline]) else {
                throw TransportError.malformedResponse(String(localized: "The Host's answer could not be read."))
            }
            decoded.append(bytes)
            encoded = Data(encoded[(newline + 1)...])
        }
        return true
    }

    private func type(_ text: String) async throws {
        _ = try await control.call(
            RexInventoryWire.terminalMethod("write"),
            payload: RexLookup.blockPayload(address, arguments: ["data": .string(text)]))
    }

    private static func closeBlock(_ address: RexPaneAddress, on control: RexControlLink) async {
        _ = try? await control.call(
            RexLookup.closeBlockMethod, payload: RexLookup.blockPayload(address), deadline: .seconds(2))
    }

    private static let wrapper = #"""
        stty raw -echo 2>/dev/null
        printf '\033[?1049h\033[?7l'
        IFS= read -r start
        PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin:$PATH
        perl=$(command -v perl) || exit
        "$perl" -e '
        $SIG{ALRM} = sub { exit };
        alarm 90;
        while (sysread STDIN, $in, 65536, length $in) {
            alarm 90;
            while ($in =~ s/^([^\n]*)\n//) {
                (my $text = $1) =~ tr{A-Za-z0-9+/}{}cd;
                $text =~ tr{A-Za-z0-9+/}{ -_};
                my $lines = "";
                $lines .= chr(32 + int(length($1) * 3 / 4)) . "$1\n" while $text =~ /(.{1,60})/gs;
                $| = 1;
                print unpack "u", $lines;
            }
        }
        ' | /bin/sh -c "$1" | "$perl" -e '
        $| = 1;
        print "\n$ARGV[0]\n";
        while (my $count = sysread STDIN, my $bytes, 49152) {
            my $text = pack "u", $bytes;
            $text =~ s/^.//mg;
            $text =~ s/\n//g;
            $text =~ tr{` -_}{AA-Za-z0-9+/};
            my $padding = (3 - $count % 3) % 3;
            substr($text, -$padding) = "=" x $padding if $padding;
            print "$text\n";
        }
        ' "$start"
        """#
}
