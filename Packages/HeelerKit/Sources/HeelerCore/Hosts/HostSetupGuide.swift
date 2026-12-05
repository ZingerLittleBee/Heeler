import Foundation

package enum HostSetupGuide {
    package static let url = URL(string: "https://github.com/ZingerLittleBee/Heeler#installation")
    package static let herdrInstallURL = URL(string: "https://herdr.dev/docs/install/")
    package static let windowsGuideURL = URL(
        string: "https://github.com/ZingerLittleBee/Heeler/blob/main/docs/guides/windows-setup.md")
    package static let pluginRepository = "ZingerLittleBee/Heeler"
    package static let pluginBranch = "plugin"
    package static let pluginInstallArguments = [
        "plugin", "install", pluginRepository, "--ref", pluginBranch, "--yes",
    ]
    package static let pluginInstallCommand = (["herdr"] + pluginInstallArguments).joined(separator: " ")
    package static let pairCommand = "herdr plugin action invoke heeler.pair"
    package static let machinePairCommand = "npx -y heeler-pair@latest"
}
