import Foundation
import Testing

import HeelerCore

@Suite("pane.report_metadata wire")
struct PaneReportMetadataWireTests {
    @Test func paramsEncodeWithHerdrsNames() throws {
        let data = try JSONEncoder().encode(
            PaneReportMetadataParams(
                paneID: "w1:p1", source: "heeler", tokens: ["launch_preset": "Work account"]))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(object["pane_id"] as? String == "w1:p1")
        #expect(object["source"] as? String == "heeler")
        #expect(object["tokens"] as? [String: String] == ["launch_preset": "Work account"])
        #expect(object.count == 3)
    }
}
