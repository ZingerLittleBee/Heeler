import Foundation
import HeelerCore
import HeelerExtensionCore

package struct RexPrivateSSHD: Sendable, Equatable {
    package let username: String
    package let socketPath: String
    package let hostKey: Data

    package static func start(
        authorizing publicKey: String, in sessionID: String, on control: RexControlLink
    ) async throws -> RexPrivateSSHD {
        let marker = "HEELER-\(UUID().uuidString)"
        let program = RexLookup.Program.posix(script, arguments: [publicKey, marker])
        let made = try await control.call(
            RexLookup.newBlockMethod, payload: RexLookup.newBlockPayload(in: sessionID, program)
        ).result(JSONValue.self)
        guard let blockID = made["block_id"]?.stringValue else {
            throw TransportError.rexAnswerUnreadable(
                String(localized: "Rex made the terminal, but its answer did not name it."))
        }
        let address = RexPaneAddress(sessionID: sessionID, blockID: blockID)
        let answer: Result<[String], any Error>
        do {
            answer = .success(try await lines(printedAfter: marker, by: address, on: control))
        } catch {
            answer = .failure(error)
        }
        Task {
            _ = try? await control.call(RexLookup.closeBlockMethod, payload: RexLookup.blockPayload(address))
        }
        let lines = try answer.get()
        if lines == ["missing"] { throw TransportError.rexEndpointFailed(.sshServerMissing) }
        guard lines.count == 3, let hostKey = Data(base64Encoded: lines[2]) else {
            throw TransportError.rexEndpointFailed(.sshServerFailed)
        }
        return RexPrivateSSHD(username: lines[0], socketPath: lines[1], hostKey: hostKey)
    }

    private static func lines(
        printedAfter marker: String, by address: RexPaneAddress, on control: RexControlLink
    ) async throws -> [String] {
        let text = try await RexLookup.text(of: address, on: control, through: "\(marker).end")
        let lines = text.split(separator: "\n")
        guard let start = lines.firstIndex(of: Substring(marker)),
            let end = lines.firstIndex(of: Substring("\(marker).end")), start < end
        else { return [] }
        return lines[(start + 1)..<end].map(String.init)
    }

    static let script = #"""
        umask 077
        PATH=$PATH:/usr/sbin:/usr/local/sbin:/sbin:/usr/bin:/bin
        mark=$2
        say() { printf '%s\n' "$mark" "$@" "$mark.end"; exit; }
        sshd=$(command -v sshd) && keygen=$(command -v ssh-keygen) && perl=$(command -v perl) || say missing
        base=${TMPDIR:-/tmp}
        [ ${#base} -gt 70 ] && base=/tmp
        dir=$(mktemp -d "$base/heeler.XXXXXXXX") || say failed
        fail() { rm -rf "$dir"; say failed; }
        printf '%s\n' "$1" > "$dir/keys"
        "$keygen" -q -t ed25519 -N '' -C heeler -f "$dir/host" </dev/null || fail
        pam=no
        if [ "$(id -u)" = 0 ]; then
          mkdir -p -m 755 /run/sshd 2>/dev/null
          pam=yes
        fi
        "$perl" -e '
        use Socket; use POSIX ();
        my ($dir, @sshd) = @ARGV;
        socket my $door, PF_UNIX, SOCK_STREAM, 0 or exit 1;
        bind $door, sockaddr_un("$dir/door") or exit 1;
        listen $door, 1 or exit 1;
        exit if fork;
        POSIX::setsid();
        open STDIN, "<", "/dev/null"; open STDOUT, ">", "/dev/null"; open STDERR, ">", "/dev/null";
        $SIG{HUP} = "IGNORE";
        my $clean = sub { unlink glob("$dir/*"); rmdir $dir };
        $SIG{ALRM} = sub { $clean->(); exit };
        alarm 30;
        accept my $caller, $door or do { $clean->(); exit };
        alarm 0;
        close $door; unlink "$dir/door";
        my $child = fork // exit;
        if (!$child) {
            $SIG{HUP} = "DEFAULT";
            open STDIN, "<&", $caller; open STDOUT, ">&", $caller; close $caller;
            exec @sshd; POSIX::_exit(127);
        }
        close $caller; waitpid $child, 0; $clean->();
        ' "$dir" "$sshd" -i -f /dev/null -h "$dir/host" -o "AuthorizedKeysFile=$dir/keys" \
          -o StrictModes=no -o AuthenticationMethods=publickey -o "Subsystem=sftp internal-sftp" \
          -o UsePAM=$pam -o MaxSessions=64 -o ClientAliveInterval=30 -o ClientAliveCountMax=4 || fail
        say "$(id -un)" "$dir/door" "$(cut -d' ' -f2 "$dir/host.pub")"
        """#
}
