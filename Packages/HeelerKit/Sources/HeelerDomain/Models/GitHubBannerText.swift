import Foundation
import HeelerCore

package struct GitHubBannerText: Equatable {
    package enum Kind: Equatable {
        case offline
        case rateLimited(retryAt: Date?)
        case failed
    }

    package let kind: Kind
    package let title: String
    package let message: String

    private init(kind: Kind, title: String, message: String) {
        self.kind = kind
        self.title = title
        self.message = message
    }

    package init?(detailFailure failure: GitHubReadFailure?, isOffline: Bool, host: GitHubHost, readAt: Date?) {
        self.init(failure: failure, isOffline: isOffline, host: host, readAt: readAt)
    }

    private init?(failure: GitHubReadFailure?, isOffline: Bool, host: GitHubHost, readAt: Date?) {
        let read = readAt.map { GitHubReadTime($0).showing } ?? ""
        if isOffline {
            self.init(kind: .offline, title: String(localized: "\(host.name) is offline"), message: read)
            return
        }
        switch failure {
        case .rateLimited(let retryAt):
            self.init(
                kind: .rateLimited(retryAt: retryAt), title: String(localized: "GitHub's rate limit was reached"),
                message: read)
        case .timedOut, .failed, .notInstalled, .notSignedIn, .unsupported:
            self.init(
                kind: .failed, title: String(localized: "Could not read GitHub"),
                message: failure.map(Self.message(for:)) ?? "")
        case .offline, nil:
            return nil
        }
    }

    package static func message(for failure: GitHubReadFailure) -> String {
        switch failure {
        case .failed(let words): words
        case .timedOut: String(localized: "gh did not answer in time.")
        case .rateLimited: String(localized: "GitHub's rate limit was reached.")
        case .offline: String(localized: "The Host is not connected.")
        case .notInstalled: String(localized: "gh is not installed on the Host.")
        case .notSignedIn: String(localized: "gh is not signed in on the Host.")
        case .unsupported: String(localized: "This Host cannot run gh for Heeler.")
        }
    }
}


package struct GitHubReadTime {
    package enum Day {
        case today
        case yesterday
        case earlier(String)
    }

    package let day: Day
    package let time: String

    package init(_ date: Date, now: Date = Date(), calendar: Calendar = .current) {
        time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) {
            day = .today
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            day = .yesterday
        } else {
            day = .earlier(date.formatted(.dateTime.month(.abbreviated).day()))
        }
    }

    package var read: String {
        switch day {
        case .today: String(localized: "Read at \(time)")
        case .yesterday:
            String(
                localized: "Read yesterday at \(time)",
                comment: "Under a GitHub title, alone or after a Host's status: when the list or item shown was read.")
        case .earlier(let date):
            String(
                localized: "Read on \(date) at \(time)",
                comment: "Under a GitHub title, alone or after a Host's status: when the list or item shown was read.")
        }
    }

    package var showing: String {
        switch day {
        case .today: String(localized: "Showing what was read at \(time).")
        case .yesterday: String(localized: "Showing what was read yesterday at \(time).")
        case .earlier(let date): String(localized: "Showing what was read on \(date) at \(time).")
        }
    }

    package var offline: String {
        switch day {
        case .today: String(localized: "Offline, read at \(time)")
        case .yesterday: String(localized: "Offline, read yesterday")
        case .earlier(let date): String(localized: "Offline, read on \(date)")
        }
    }
}
