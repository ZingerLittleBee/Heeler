import Foundation

package struct GitExecResult: Sendable, Equatable {
    package let stdout: Data
    package let stderr: Data
    package let exitStatus: Int32

    package init(stdout: Data, stderr: Data, exitStatus: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitStatus = exitStatus
    }
}

package struct RemoteFileHeadAndTail: Sendable, Equatable {
    package let status: RemoteFileStatus
    package let head: Data
    package let tail: Data

    package init(status: RemoteFileStatus, head: Data, tail: Data) {
        self.status = status
        self.head = head
        self.tail = tail
    }
}
