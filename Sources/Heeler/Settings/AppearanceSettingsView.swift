import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

/// Settings › Appearance: the theme, which terminals, Chat and the app all
/// wear, then the terminal's and Chat's own font and text size, each surface
/// in its section. Pushed from the settings root, which owns the
/// NavigationStack.
struct AppearanceSettingsView: View {
    let terminal: TerminalSettings
    let appearance: AppAppearanceSettings

    var body: some View {
        Form {
            ThemeSection(terminal: terminal, appearance: appearance)
            TerminalAppearanceSection(terminal: terminal)
            ChatAppearanceSection()
            if UIDevice.current.userInterfaceIdiom == .pad {
                IPadAppearanceSection()
            }
        }
        .readableColumnPage()
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Which appearance is in force, and the theme each appearance wears, each
/// slot opening a picker with its own live preview.
private struct ThemeSection: View {
    let terminal: TerminalSettings
    let appearance: AppAppearanceSettings

    var body: some View {
        Section {
            modePicker
            themePickerLink(for: .light)
            themePickerLink(for: .dark)
        } header: {
            Text("Theme")
        }
    }

    /// A menu picker, not a pushed screen: three options do not earn a
    /// navigation level.
    private var modePicker: some View {
        Picker(
            selection: Binding(
                get: { appearance.selection },
                set: { appearance.select($0) })
        ) {
            ForEach(AppAppearanceOption.allCases) { @Sendable option in
                Text(option.title).tag(option)
            }
        } label: {
            Text("Mode")
        }
    }

    private func themePickerLink(for scheme: ColorScheme) -> some View {
        NavigationLink {
            TerminalThemePickerView(terminal: terminal, scheme: scheme)
        } label: {
            HStack(spacing: 12) {
                TerminalThemeSwatchCard(
                    option: terminal.themes.selection(for: scheme),
                    scheme: scheme, compact: true
                )
                .frame(width: 54, height: 38)
                .accessibilityHidden(true)
                Text(scheme == .dark ? String(localized: "Dark Mode") : String(localized: "Light Mode"))
                Spacer(minLength: 12)
                Text(terminal.themes.selection(for: scheme).title)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityValue(terminal.themes.selection(for: scheme).title)
    }
}

/// The terminal's font and text size.
private struct TerminalAppearanceSection: View {
    let terminal: TerminalSettings

    var body: some View {
        Section {
            Picker(
                "Font",
                selection: Binding(
                    get: { terminal.fonts.selection },
                    set: { terminal.fonts.select($0) })
            ) {
                ForEach(terminal.fonts.availableOptions) { @Sendable option in
                    Text(option.title).tag(option)
                }
            }
            Stepper(
                value: Binding(
                    get: { terminal.zoom.fontSize },
                    set: { terminal.zoom.setFontSize($0) }),
                in: TerminalZoomSettings.range,
                step: 1
            ) {
                LabeledContent("Text Size") {
                    Text("\(Int(terminal.zoom.fontSize)) pt")
                        .monospacedDigit()
                }
            }
            .accessibilityValue("\(Int(terminal.zoom.fontSize)) points")
        } header: {
            Text("Terminal")
        } footer: {
            Text("Pinching a terminal to zoom changes its text size too, and it sticks.")
        }
    }
}


/// The conversation's font and text size with a sample in them, and Fold
/// Finished Turns, which is how a turn reads once it ends.
private struct ChatAppearanceSection: View {
    @AppStorage(ChatTextSettings.sizeOffsetKey) private var textSizeOffset = ChatTextSettings.defaultSizeOffset
    @AppStorage(ChatTextSettings.fontKey) private var font = ChatFontOption.system
    @AppStorage(ChatFoldSettings.defaultsKey) private var foldsFinishedTurns = true
    @AppStorage(AfterAnswerMode.defaultsKey) private var afterAnswer = AfterAnswerMode.stay
    @AppStorage(AfterAnswerFinished.defaultsKey) private var goesToFinished = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Section {
            Picker("After I answer", selection: $afterAnswer) {
                ForEach(AfterAnswerMode.allCases, id: \.self) { @Sendable mode in
                    Text(mode.title).tag(mode)
                }
            }
            .accessibilityIdentifier("settings.chat.afterAnswer")
            Toggle("Go to finished Agents too", isOn: $goesToFinished)
                .disabled(afterAnswer == .stay)
                .accessibilityIdentifier("settings.chat.afterAnswerFinished")
            Picker("Font", selection: $font) {
                ForEach(ChatFontOption.allCases) { @Sendable option in
                    Text(option.title).tag(option)
                }
            }
            .accessibilityIdentifier("settings.chat.font")
            Stepper(value: $textSizeOffset, in: ChatTextSettings.sizeOffsetRange) {
                LabeledContent("Text Size") {
                    Text("\(bodyPoints) pt")
                        .monospacedDigit()
                }
            }
            .accessibilityValue("\(bodyPoints) points")
            .accessibilityIdentifier("settings.chat.textSize")
            Text("Agents reply here as they would in Chat.")
                .dynamicTypeSize(textSize)
                .fontDesign(font.design)
                .padding(.vertical, 4)
                .accessibilityIdentifier("settings.chat.textSample")
            Toggle("Fold Finished Turns", isOn: $foldsFinishedTurns)
                .accessibilityIdentifier("settings.chat.foldFinishedTurns")
        } header: {
            Text("Chat")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    String(localized: "Code stays monospaced, and the text size follows the system's from there. A finished turn's steps fold behind one line above its answer; a turn stays open while it runs or while its background work does."))
                Text(
                    String(localized: "After I answer: Stay on this screen keeps you where you are. Go to the next Agent that needs you opens the next Blocked or Error Agent once you answer, and stays when none is left. A card with several questions waits for Submit Answers on its last step."))
                Text(
                    String(localized: "Go to finished Agents too: also opens an Agent that is Done. It applies only when After I answer is Go."))
            }
        }
    }

    private var textSize: DynamicTypeSize {
        ChatTextSettings.size(system: dynamicTypeSize, offset: textSizeOffset)
    }

    private var bodyPoints: Int {
        Int(ChatTextSettings.bodyPointSize(at: textSize).rounded())
    }
}

private struct IPadAppearanceSection: View {
    @AppStorage(ConsoleIPadLayoutMode.defaultsKey) private var layout = ConsoleIPadLayoutMode.sidebar

    var body: some View {
        Section {
            Picker("Layout", selection: $layout) {
                ForEach(ConsoleIPadLayoutMode.allCases) { @Sendable option in
                    Text(option.title).tag(option)
                }
            }
            .accessibilityIdentifier("settings.ipad.layout")
        } header: {
            Text("iPad")
        } footer: {
            Text("Sidebar keeps the list beside your Agent or Terminal. Full Screen shows Agents and Terminals in a wide multi-column grid and opens each one full screen.")
        }
    }
}
