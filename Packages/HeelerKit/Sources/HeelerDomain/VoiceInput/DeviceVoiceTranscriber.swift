@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

/// Why the device's own recognition could not start.
package enum DeviceVoiceTranscriberError: Error, Equatable, Sendable {
    /// Before iOS 26, or no dictation model for this device.
    case unavailable
    case languageUnsupported
    /// The language's model is not on the device yet.
    case modelNotInstalled
    case downloadFailed
    case failed

    package var failure: VoiceInputFailure {
        switch self {
        case .unavailable:
            VoiceInputFailure(
                message: String(localized: "This device can't transcribe speech on its own."),
                detail: String(localized: "Choose a speech service in Voice Input settings."),
                symbol: "iphone.slash", opensVoiceInputSettings: true)
        case .languageUnsupported:
            VoiceInputFailure(
                message: String(localized: "This device can't transcribe the chosen language."),
                detail: String(localized: "Choose another language or a speech service in Voice Input settings."),
                symbol: "globe", opensVoiceInputSettings: true)
        case .modelNotInstalled:
            VoiceInputFailure(
                message: String(localized: "This language's speech model is needed."),
                detail: String(localized: "Download it once to transcribe on this device, without a network."),
                symbol: "arrow.down.circle", downloadsModel: true)
        case .downloadFailed:
            VoiceInputFailure(
                message: String(localized: "The speech model could not be downloaded."),
                detail: String(localized: "Check the network and try again."),
                symbol: "arrow.down.circle", downloadsModel: true)
        case .failed:
            .couldNotStart
        }
    }
}

/// Whether a language's on-device model is ready.
package enum VoiceInputModelStatus: Equatable, Sendable {
    case unsupported
    case notInstalled
    case installed
}

/// `DictationTranscriber`, the model behind the keyboard's dictation, with
/// its short-dictation preset: punctuation, and words that are revised as
/// more is heard. One language per recording; English words inside Chinese
/// speech come through, and Keywords bias it toward the user's terms.
@available(iOS 26.0, macOS 26.0, *)
@MainActor
package final class DeviceVoiceTranscriber: VoiceStreamRecognizer {
    private let language: String
    private let keywords: [String]
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var results: Task<String, any Error>?

    /// `language` is a BCP 47 identifier; the nearest supported locale's
    /// model listens.
    package init(language: String, keywords: [String]) {
        self.language = language
        self.keywords = keywords
    }

    private struct PreparedAnalyzer: @unchecked Sendable {
        let module: DictationTranscriber
        let analyzer: SpeechAnalyzer
        let input: AsyncStream<AnalyzerInput>.Continuation
        let format: AVAudioFormat
    }

    /// Loads the language's model, which must be installed already.
    package func start(onText: @escaping @MainActor (VoiceHeard) -> Void) async throws -> VoiceAudioSink {
        let prepared = try await Self.prepareAnalyzer(language: language, keywords: keywords)
        if Task.isCancelled {
            prepared.input.finish()
            Task { await prepared.analyzer.cancelAndFinishNow() }
            throw CancellationError()
        }
        self.analyzer = prepared.analyzer
        self.input = prepared.input
        let module = prepared.module
        let input = prepared.input
        results = Task { @MainActor in
            var heard = VoiceHeard()
            for try await result in module.results {
                let text = String(result.text.characters)
                if result.isFinal {
                    heard.settled += text
                    heard.revising = ""
                } else {
                    heard.revising = text
                }
                onText(heard)
            }
            return heard.text
        }
        let converter = VoicePCMConverter(to: prepared.format)
        return { buffer in
            guard let converted = converter.convert(buffer) else { return }
            input.yield(AnalyzerInput(buffer: converted))
        }
    }

    nonisolated private static func prepareAnalyzer(
        language: String, keywords: [String]
    ) async throws -> PreparedAnalyzer {
        let module = try await Self.module(for: language)
        guard await AssetInventory.status(forModules: [module]) == .installed else {
            throw DeviceVoiceTranscriberError.modelNotInstalled
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw DeviceVoiceTranscriberError.failed
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        if !keywords.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = keywords
            try await analyzer.setContext(context)
        }
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)
        return PreparedAnalyzer(module: module, analyzer: analyzer, input: input, format: format)
    }

    package func finish() async throws -> String {
        input?.finish()
        input = nil
        guard let analyzer, let results else { return "" }
        defer {
            results.cancel()
            if self.results == results {
                self.results = nil
                self.analyzer = nil
            }
        }
        return try await withTaskCancellationHandler {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await results.value
        } onCancel: {
            results.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    package func cancel() {
        input?.finish()
        input = nil
        results?.cancel()
        results = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
    }

    /// The languages this device can transcribe, as BCP 47 identifiers.
    package static func supportedLanguages() async -> [String] {
        await DictationTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
    }

    /// The supported language nearest `identifier`, as listed by
    /// `supportedLanguages()`.
    package static func supportedLanguage(equivalentTo identifier: String) async -> String? {
        await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier))?
            .identifier(.bcp47)
    }

    package static func modelStatus(for identifier: String) async -> VoiceInputModelStatus {
        guard let module = try? await module(for: identifier) else { return .unsupported }
        switch await AssetInventory.status(forModules: [module]) {
        case .installed: return .installed
        case .supported, .downloading: return .notInstalled
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    /// Downloads `identifier`'s model, reporting progress from 0 to 1.
    package static func downloadModel(
        for identifier: String, progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let module = try await module(for: identifier)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else {
            return
        }
        let reporter = Task { @MainActor in
            while !Task.isCancelled {
                progress(request.progress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { reporter.cancel() }
        try await request.downloadAndInstall()
    }

    /// The transcriber for the supported locale nearest `identifier`.
    nonisolated private static func module(for identifier: String) async throws -> DictationTranscriber {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier))
        else { throw DeviceVoiceTranscriberError.languageUnsupported }
        return DictationTranscriber(locale: locale, preset: .progressiveShortDictation)
    }
}
