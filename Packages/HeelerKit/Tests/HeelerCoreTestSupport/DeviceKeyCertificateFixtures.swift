import CryptoKit
import Foundation

import HeelerCore

package func makeCertificateLine(
    publicKeyRaw: Data,
    serial: UInt64 = 1,
    certType: UInt32 = 1,
    keyID: String = "test-cert",
    principals: [String] = ["dev"],
    validAfter: UInt64 = 0,
    validBefore: UInt64 = UInt64.max
) -> String {
    let blob = makeCertificateBlob(
        publicKeyRaw: publicKeyRaw,
        serial: serial,
        certType: certType,
        keyID: keyID,
        principals: principals,
        validAfter: validAfter,
        validBefore: validBefore)
    return "\(DeviceKeyCertificate.algorithm) \(blob.base64EncodedString())"
}

package func makeCertificateBlob(
    publicKeyRaw: Data,
    serial: UInt64 = 1,
    certType: UInt32 = 1,
    keyID: String = "test-cert",
    principals: [String] = ["dev"],
    validAfter: UInt64 = 0,
    validBefore: UInt64 = UInt64.max,
    criticalOptions: Data = Data()
) -> Data {
    var out = Data()
    appendSSHString(&out, Data(DeviceKeyCertificate.algorithm.utf8))
    appendSSHString(&out, Data(repeating: 0x11, count: 32))  // nonce
    appendSSHString(&out, publicKeyRaw)
    appendUInt64(&out, serial)
    appendUInt32(&out, certType)
    appendSSHString(&out, Data(keyID.utf8))
    var principalsBlob = Data()
    for principal in principals {
        appendSSHString(&principalsBlob, Data(principal.utf8))
    }
    appendSSHString(&out, principalsBlob)
    appendUInt64(&out, validAfter)
    appendUInt64(&out, validBefore)
    appendSSHString(&out, criticalOptions)  // critical options
    appendSSHString(&out, Data())  // extensions
    appendSSHString(&out, Data())  // reserved
    appendSSHString(&out, Data(repeating: 0x22, count: 16))  // signature key
    appendSSHString(&out, Data(repeating: 0x33, count: 64))  // signature
    return out
}

private func appendUInt32(_ data: inout Data, _ value: UInt32) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

private func appendUInt64(_ data: inout Data, _ value: UInt64) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

private func appendSSHString(_ data: inout Data, _ payload: Data) {
    appendUInt32(&data, UInt32(payload.count))
    data.append(payload)
}
