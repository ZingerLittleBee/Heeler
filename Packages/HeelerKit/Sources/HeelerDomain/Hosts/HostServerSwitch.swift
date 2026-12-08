import Foundation
import HeelerCore

/// Turns a Host's Servers on and off (ADR 0047): the catalog's part, and the
/// host key trust beside it, which lives outside the catalog and which every
/// record of a Host shares.
@MainActor
package struct HostServerSwitch {
    package let catalog: HostStore
    package let knownHosts: any KnownHostsStore
    /// A herdr-core Server was found on a native Windows machine, which its
    /// first connection may never reach to say.
    package var noteWindowsCore: @MainActor (Host.ID) -> Void = { _ in }
    /// A record's Console may try again, if it had stopped on a failure.
    package var retryFailedHost: @MainActor (Host.ID) -> Void = { _ in }

    package init(catalog: HostStore, dependencies: HostOnboardingDependencies) {
        self.catalog = catalog
        knownHosts = dependencies.knownHosts
        noteWindowsCore = dependencies.noteWindowsCore
        retryFailedHost = dependencies.retryFailedHost
    }

    /// Turns `server` on for the Host that `member` is a record of, with what
    /// `scan` read of it where a look just found it. A record added for it has
    /// the Host's trusted keys before it exists, so the Console's first
    /// connection to it never meets an unknown key.
    @discardableResult
    package func turnOn(
        _ server: HostServerKey, onHostOf member: Host.ID, scan: HostServerScan? = nil
    ) async throws -> Host {
        guard let machine = catalog.machine(containing: member) else { throw HostStoreError.unknownHost }
        let recordID = UUID()
        let addsRecord = machine.needsRecord(for: server)
        if addsRecord {
            await knownHosts.copyTrust(from: machine.representative.id, to: recordID)
        }
        do {
            let record = try catalog.turnOn(
                server, onHostOf: member, tmuxPaths: scan?.tmuxPaths(for: server),
                rexSocket: scan?.rexSocket(for: server), newRecordID: recordID)
            if server.kind == .herdrCore, scan?.isNativeWindows == true { noteWindowsCore(record.id) }
            return record
        } catch {
            if addsRecord { await knownHosts.forgetHost(recordID) }
            throw error
        }
    }

    /// Gives the Host's records that trust no key yet the keys `record` trusts,
    /// after a look just reached the Host through it. A record with a key of
    /// its own keeps it: only the user replaces a trusted key.
    package func shareTrust(of record: Host.ID) async {
        guard let machine = catalog.machine(containing: record) else { return }
        for member in machine.members where member.id != record {
            let key = HostKeyTrust.hostKey(member.id)
            if await knownHosts.fingerprints(host: key.host, port: key.port).isEmpty {
                await knownHosts.copyTrust(from: record, to: member.id)
            }
        }
    }

    /// A Pairing Code was scanned for the Host that `member` is a record of
    /// (ADR 0057): the ceremony enrolled this device there again, and a look
    /// just met the keys `record` trusts, which the code pinned. Every record
    /// of the Host trusts those and no other from then on, whatever algorithm
    /// a key it trusted before was of: scanning the code is the user replacing
    /// it. A Console that had stopped on the old key, or on a Device Key the
    /// Host no longer held, then tries again.
    package func pairAgain(hostOf member: Host.ID, trusting record: Host.ID) async {
        guard let machine = catalog.machine(containing: member) else { return }
        let key = HostKeyTrust.hostKey(record)
        let pinned = await knownHosts.fingerprints(host: key.host, port: key.port)
        guard !pinned.isEmpty else { return }
        for member in machine.members {
            await knownHosts.replaceTrust(ofHost: member.id, with: pinned)
            retryFailedHost(member.id)
        }
    }

    /// Why a Server could not be turned on, for the user to read.
    package func refusal(_ error: any Error, turningOn server: HostServerKey) -> String {
        switch error {
        case HostStoreError.sessionNameRefused(let reason):
            return reason
        case HostStoreError.catalogUnreadable where server.kind == .tmux && catalog.tmuxCatalogLoadError != nil:
            return String(localized: "The saved Tmux Hosts could not be read, so no Tmux Host can be added.")
        case HostStoreError.catalogUnreadable where server.kind == .herdrCore && catalog.coreCatalogLoadError != nil:
            return String(
                localized: "The saved Herdr Core Hosts could not be read, so no Herdr Core Host can be added.")
        case HostStoreError.catalogUnreadable where server.kind == .rex && catalog.rexCatalogLoadError != nil:
            return String(localized: "The saved Rex Hosts could not be read, so no Rex Host can be added.")
        default:
            return String(localized: "The Server could not be turned on. (\(String(describing: error)))")
        }
    }
}
