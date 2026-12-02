import CLibSSH2
import Testing

@testable import HeelerSSH

@Test("an SFTP status is read only when the server answered with one")
func sftpStatusIsReadOnlyWhenTheServerAnsweredWithOne() {
    #expect(
        SessionDriver.serverSFTPStatus(
            code: LIBSSH2_ERROR_SFTP_PROTOCOL, lastError: { UInt64(LIBSSH2_FX_PERMISSION_DENIED) })
            == UInt64(LIBSSH2_FX_PERMISSION_DENIED))
    #expect(
        SessionDriver.serverSFTPStatus(
            code: LIBSSH2_ERROR_SFTP_PROTOCOL, lastError: { UInt64(LIBSSH2_FX_NO_SUCH_FILE) })
            == UInt64(LIBSSH2_FX_NO_SUCH_FILE))
}

@Test("a failure before any SFTP status arrived has no status, not status 0")
func failureBeforeAnySFTPStatusArrivedHasNoStatus() {
    // libssh2 still reports SSH_FX_OK from `libssh2_sftp_last_error` here.
    for code in [
        LIBSSH2_ERROR_CHANNEL_CLOSED,
        LIBSSH2_ERROR_CHANNEL_EOF_SENT,
        LIBSSH2_ERROR_CHANNEL_FAILURE,
        LIBSSH2_ERROR_BAD_USE,
    ] {
        #expect(SessionDriver.serverSFTPStatus(code: code, lastError: { 0 }) == nil)
    }
}
