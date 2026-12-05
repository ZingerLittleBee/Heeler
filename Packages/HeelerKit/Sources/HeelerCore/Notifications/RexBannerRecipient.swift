import Foundation

package struct RexBannerRecipient: Equatable, Sendable {
    package let instanceID: String
    package let connectionGeneration: UInt64
    package let followID: UUID
    package let pid: Int
    package let kind: String

    package init(instanceID: String, connectionGeneration: UInt64, followID: UUID, pid: Int, kind: String) {
        self.instanceID = instanceID
        self.connectionGeneration = connectionGeneration
        self.followID = followID
        self.pid = pid
        self.kind = kind
    }

    package static func isSupported(on host: Host, kernel: String?) -> Bool {
        host.serverKind == .rex && host.rexSocket?.isWindowsPipe != true &&
            (kernel == HerdrCoreLocator.macOSKernel || kernel == HerdrCoreLocator.linuxKernel)
    }
}
