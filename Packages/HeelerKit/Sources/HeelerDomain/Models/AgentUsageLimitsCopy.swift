import Foundation
import os
import HeelerCore

package enum AgentUsageLimitsCopy {
    package static func windowName(
        _ window: AgentUsageReport.Program.UsageLimits.Window, program: String
    ) -> String {
        if let group = group(of: window) {
            return String(localized: "\(group) · \(nameInGroup(window, program: program))")
        }
        if let label = window.label, !label.isEmpty { return label }
        if program == "claude" {
            switch window.id {
            case "sevenDayOpus": return String(localized: "Weekly · Opus")
            case "sevenDaySonnet": return String(localized: "Weekly · Sonnet")
            default: break
            }
        }
        return durationName(window.durationMinutes)
    }

    package static func group(of window: AgentUsageReport.Program.UsageLimits.Window) -> String? {
        guard let group = window.group, !group.isEmpty else { return nil }
        return group
    }

    package static func nameInGroup(
        _ window: AgentUsageReport.Program.UsageLimits.Window, program: String
    ) -> String {
        guard let group = group(of: window) else { return windowName(window, program: program) }
        if let minutes = window.durationMinutes, minutes > 0 { return durationName(minutes) }
        let prefix = "\(group) · "
        if let label = window.label, label.hasPrefix(prefix), label.count > prefix.count {
            return String(label.dropFirst(prefix.count))
        }
        return durationName(nil)
    }

    private static func durationName(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return String(localized: "Usage window") }
        if minutes == 10_080 { return String(localized: "Weekly") }
        if minutes == 1_440 { return String(localized: "Daily") }
        if minutes.isMultiple(of: 1_440) { return String(localized: "\(minutes / 1_440)-day") }
        if minutes.isMultiple(of: 60) { return String(localized: "\(minutes / 60)-hour") }
        return String(localized: "\(minutes)-minute")
    }

    package static func planName(_ plan: String) -> String {
        plan.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    package static func unavailableMessage(
        _ limits: AgentUsageReport.Program.UsageLimits, program: String
    ) -> String {
        let programName = AgentUsageReport.Program.displayName(for: program)
        if limits.state == "disabled" { return String(localized: "Usage Limits are off.") }
        switch limits.reason {
        case "programMissing": return String(localized: "\(programName) is not installed or cannot run on this Host.")
        case "programTooOld": return String(localized: "Update \(programName) on this Host to read Usage Limits.")
        case "notSignedIn": return String(localized: "Sign in to \(programName) on this Host to read Usage Limits.")
        case "noPlanLimits": return String(localized: "This sign-in has no plan Usage Limits.")
        case "singleSignIn":
            return String(localized: "\(programName) signs in once per Host; Usage Limits are shown on the Default Account.")
        case "keychainUnavailable":
            return String(localized: "\(programName) could not use this Mac’s keychain. Start Herdr from a terminal on the Mac, then refresh.")
        case AgentUsageReport.Program.UsageLimits.keychainNeedsUserLogin:
            return String(localized: "\(programName)’s Usage Limits need your own login on this Mac. The Host Helper and SSH cannot reach its login keychain.")
        default: return String(localized: "Usage Limits could not be read. Try refreshing.")
        }
    }

    private enum CachedDate: Sendable {
        case valid(Date)
        case invalid
    }

    private static let isoFractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoPlainStyle = Date.ISO8601FormatStyle()
    private static let dateCache = OSAllocatedUnfairLock<[String: CachedDate]>(initialState: [:])

    package static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        if let cached = dateCache.withLock({ $0[value] }) {
            switch cached {
            case .valid(let date): return date
            case .invalid: return nil
            }
        }
        let parsed =
            (try? Date(value, strategy: isoFractionalStyle))
            ?? (try? Date(value, strategy: isoPlainStyle))
        let entry: CachedDate = parsed.map(CachedDate.valid) ?? .invalid
        dateCache.withLock { cache in
            if cache.count >= 512 { cache.removeAll(keepingCapacity: true) }
            cache[value] = entry
        }
        return parsed
    }
}
