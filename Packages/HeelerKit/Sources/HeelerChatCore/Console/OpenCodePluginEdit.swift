import Foundation
import HeelerCore

/// The one edit that lets Chat follow an OpenCode Agent it can't otherwise bind
/// (ADR 0033): Heeler's OpenCode plugin copied into a folder of its own under
/// OpenCode's config directory, and that folder added to OpenCode's plugin list.
package enum OpenCodePluginEdit {
    package static let id = "opencode.plugin"
    package static let offerTitle = String(localized: "Let Chat Follow OpenCode…")
    package static let harness = "OpenCode"
    package static let folderName = "heeler-opencode"
    /// Relative to the file that lists it, as OpenCode resolves it in both forms.
    package static let entryValue = "./\(folderName)"
    /// Where the plugin sits in the Helper's tree.
    package static let bundleFolder = "extensions/opencode"
    package static let fileNames = ["package.json", "index.js", "tui.js"]

    /// The list and the file are the release's own: under the wrong key the entry
    /// does nothing, and looks as if it did.
    package static func manualInstruction(fileName: String, form: ConfigForm) -> String {
        String(localized: "Add \"\(entryValue)\" to \(form.listKey) in \(fileName), with a copy of Heeler's plugin in a folder of that name beside the file.")
    }

    /// A top-level list flattens over the one inside this section, so the entry has
    /// to go inside it (herdr compatibility, OpenCode 1.19.5).
    package static func manualInstruction(fileName: String, form: ConfigForm, inside section: String) -> String {
        String(localized: "Add \"\(entryValue)\" to \(form.listKey) inside \(section) in \(fileName), not at the top of the file, where a list would replace the one inside \(section), with a copy of Heeler's plugin in a folder of that name beside the file.")
    }

    /// For an Agent whose release Heeler can't read.
    package static var manualInstructionForEitherRelease: String {
        let (tui, cli) = (ConfigForm.tuiConfig, ConfigForm.cliConfig)
        return String(localized: "Add \"\(entryValue)\" to \(tui.listKey) in \(tui.fileNames[0]) on OpenCode 1.x, or to \(cli.listKey) in \(cli.fileNames[0]) on 2.x, with a copy of Heeler's plugin in a folder of that name beside the file.")
    }

    /// Where a release of OpenCode lists its TUI plugins (herdr compatibility,
    /// OpenCode 1.19.5, 2.0.32 and 2.2.5, from source).
    package struct ConfigForm: Equatable, Sendable {
        /// The files it reads, the one to create first.
        package let fileNames: [String]
        package let listKey: String
        package let schema: String
        /// Set beside the list, it would take the list's meaning from it.
        package let refusingKeys: Set<String>

        package static let tuiConfig = ConfigForm(
            fileNames: ["tui.json", "tui.jsonc"], listKey: "plugin", schema: "https://opencode.ai/tui.json",
            refusingKeys: ["tui"])
        package static let cliConfig = ConfigForm(
            fileNames: ["cli.json"], listKey: "plugins", schema: "https://opencode.ai/v2/cli.json",
            refusingKeys: [])

        /// Nil for a version this can't read, or a major release nobody has looked
        /// at: a list in the wrong file does nothing, and looks as if it did.
        package static func of(version: String?) -> ConfigForm? {
            switch OpenCodePluginEdit.openCodeRelease(version: version)?.major {
            case 1: .tuiConfig
            case 2: .cliConfig
            default: nil
            }
        }

        package init(
            fileNames: [String],
            listKey: String,
            schema: String,
            refusingKeys: Set<String>
        ) {
            self.fileNames = fileNames
            self.listKey = listKey
            self.schema = schema
            self.refusingKeys = refusingKeys
        }
    }

    /// The program to ask for the release an Agent runs: what it ran, when that
    /// names OpenCode, or else `opencode` as its own PATH finds it.
    package static func program(running argv: [String]) -> String {
        guard let first = argv.first, (first as NSString).lastPathComponent.hasPrefix("opencode") else {
            return SupportedAgentKind.opencode.executable
        }
        return first
    }

    /// `$XDG_CONFIG_HOME/opencode`, by default `~/.config/opencode`, on Linux, a Mac
    /// and native Windows. Nil when the Agent's `XDG_CONFIG_HOME` names no absolute path.
    package static func configDirectory(xdgConfigHome: String?, home: String) -> String? {
        if let xdgConfigHome, !xdgConfigHome.isEmpty {
            guard xdgConfigHome.hasPrefix("/") else { return nil }
            return RemoteFilePath.join(trimmingTrailingSlashes(xdgConfigHome), "opencode")
        }
        return RemoteFilePath.join(trimmingTrailingSlashes(home), ".config", "opencode")
    }

    private static func trimmingTrailingSlashes(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Whether a running OpenCode 2.x may write this file by itself: it makes a
    /// `cli.json` out of `tui.json`, plugin list included, whenever it finds no
    /// `cli.json`, and not only at its start (herdr compatibility, OpenCode 2.2.2).
    /// An undo that takes such a file away comes last, once no `tui.json` of
    /// Heeler's names the folder any more.
    package static func isMigratedInto(_ path: String) -> Bool {
        ConfigForm.cliConfig.fileNames.contains((path as NSString).lastPathComponent)
    }

    /// Every file of either release beside the folder, with the entry its list
    /// would name the folder by, for the folder's last undo to take out of a file
    /// OpenCode wrote it into meanwhile.
    package static func listings(of folderPath: String) -> [HarnessConfigListing] {
        let directory = (folderPath as NSString).deletingLastPathComponent
        return [ConfigForm.tuiConfig, ConfigForm.cliConfig].flatMap { form in
            form.fileNames.map {
                HarnessConfigListing(
                    path: RemoteFilePath.join(directory, $0),
                    entry: HarnessConfigListEntry(key: form.listKey, value: entryValue))
            }
        }
    }

    /// A file of the form that exists, the first when none does: OpenCode reads
    /// them all, and its plugin list adds up across them.
    package static func fileName(in directory: String, form: ConfigForm, over files: any HarnessConfigFileAccess) async throws -> String {
        for name in form.fileNames {
            let slice = try await files.readHostFileRange(
                RemoteFileRange(path: RemoteFilePath.join(directory, name), offset: 0, maxBytes: 1))
            if slice.length != nil { return name }
        }
        return form.fileNames[0]
    }

    /// The plugin's own files out of the Helper's bundle, which its manifest covers.
    package static func pluginFiles(from bundle: HostHelperBundle) throws -> [HarnessConfigFolder.File] {
        try fileNames.map { name in
            let path = "\(bundleFolder)/\(name)"
            guard let contents = bundle.files[path] else { throw HostHelperBundle.LoadError.unreadable(path) }
            return HarnessConfigFolder.File(name: name, contents: contents)
        }
    }

    package static func edit(
        configDirectory: String, fileName: String, form: ConfigForm, files: [HarnessConfigFolder.File]
    ) -> HarnessConfigEdit {
        let folderPath = RemoteFilePath.join(configDirectory, folderName)
        return HarnessConfigEdit(
            id: id, harness: harness, path: RemoteFilePath.join(configDirectory, fileName),
            transform: transform(form: form, folderPath: folderPath, fileName: fileName),
            folder: HarnessConfigFolder(path: folderPath, files: files),
            listEntry: HarnessConfigListEntry(key: form.listKey, value: entryValue),
            manualInstruction: manualInstruction(fileName: fileName, form: form))
    }

    private static let unreadableReason =
        String(localized: "Heeler can't read this file with certainty, so it won't change it.")
    private static let notAListReason =
        String(localized: "This file sets OpenCode's plugin list in a form Heeler won't change.")

    package static func transform(
        form: ConfigForm, folderPath: String, fileName: String
    ) -> @Sendable (Data?) -> HarnessConfigEdit.Transform {
        { file in
            // OpenCode reads an empty file as no configuration at all.
            guard let file, !file.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) else {
                return .change(to: Data(newFile(form: form).utf8))
            }
            let entry = HarnessConfigListEntry(key: form.listKey, value: entryValue)
            switch HarnessConfigJSONCList.adding(
                entry, sameAs: [folderPath, "file://\(folderPath)"], refusingKeys: form.refusingKeys, to: file)
            {
            case .changed(let after): return .change(to: after)
            case .alreadyThere: return .alreadyApplied
            case .unreadable: return .refused(reason: unreadableReason)
            case .notAList: return .refused(reason: notAListReason)
            case .keyInTheWay(let section):
                return .refused(
                    reason: notAListReason,
                    manualInstruction: manualInstruction(fileName: fileName, form: form, inside: section))
            }
        }
    }

    private static func newFile(form: ConfigForm) -> String {
        """
        {
          "$schema": "\(form.schema)",
          "\(form.listKey)": ["\(entryValue)"]
        }

        """
    }
}

package extension OpenCodePluginEdit {
    static func openCodeRelease(version: String?) -> (major: Int, minor: Int)? {
        guard let version else { return nil }
        for word in version.split(whereSeparator: \.isWhitespace) {
            let number = word.drop { $0 == "v" || $0 == "V" }
            let parts = number.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2, let major = Int(parts[0]),
                let minor = Int(parts[1].prefix(while: \.isNumber))
            else { continue }
            return (major, minor)
        }
        return nil
    }
}
