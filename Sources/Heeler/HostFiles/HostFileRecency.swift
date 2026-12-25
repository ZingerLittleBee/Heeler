import SwiftUI
import HeelerCore

struct HostFileRecency: View {
    var lead = ""
    let modified: Date?
    let now: Date

    var body: some View {
        if let modified {
            let time = HostFileFormat.modified(modified, now: now)
            if HostFileFormat.isRecent(modified, now: now) {
                HStack(spacing: 4) {
                    if !lead.isEmpty {
                        Text(verbatim: lead + " ·")
                            .accessibilityLabel(Text(verbatim: lead))
                    }
                    Circle()
                        .fill(.green)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(verbatim: time)
                        .foregroundStyle(.green)
                        .accessibilityLabel("Changed \(time)")
                }
            } else {
                Text(verbatim: lead.isEmpty ? time : lead + " · " + time)
            }
        } else if !lead.isEmpty {
            Text(verbatim: lead)
        }
    }
}
