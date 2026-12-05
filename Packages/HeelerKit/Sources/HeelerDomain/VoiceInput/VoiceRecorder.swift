@preconcurrency import AVFoundation
import Foundation
import OSLog
import Synchronization

/// One finished recording: 16 kHz mono 16-bit WAV, held in memory until its
/// text lands or the user dismisses it. It is never written to a file.
package struct VoiceRecording: Equatable, Sendable {
    package let audio: Data
    package let duration: TimeInterval

    package init(
        audio: Data,
        duration: TimeInterval
    ) {
        self.audio = audio
        self.duration = duration
    }
}

package enum VoiceRecorderError: Error, Equatable, Sendable {
    case microphoneUnavailable
    case recordingFailed

    package var message: String {
        switch self {
        case .microphoneUnavailable:
            String(localized: "The microphone is in use or unavailable.")
        case .recordingFailed:
            String(localized: "The recording could not be saved.")
        }
    }
}

/// Receives the microphone as it is heard, in `VoicePCM.format`, on the
/// audio engine's tap thread.
package typealias VoiceAudioSink = @Sendable (AVAudioPCMBuffer) -> Void

/// The microphone, so `VoiceInputSession` is tested without one. The audio
/// session belongs to the process, so there is one recorder for the app.
@MainActor
package protocol VoiceRecorder: AnyObject {
    /// Asks the first time; afterwards reports the user's choice.
    func requestPermission() async -> Bool
    func prepareDucking() async -> Bool
    /// Ends on its own at `maxDuration`, calling `onEnded`. With
    /// `builtInMicrophone`, records from the device's own microphone whatever
    /// else is connected. `onAudio` hears the recording as it is made.
    func start(maxDuration: TimeInterval, builtInMicrophone: Bool, onAudio: VoiceAudioSink?) async throws
    /// Ends the recording and hands back what it heard.
    func stop() throws -> VoiceRecording
    /// Ends the recording and throws it away.
    func cancel()
    /// How loud the microphone is right now, from 0 for silence to 1; 0
    /// when nothing is recording.
    func level() -> Double
    /// The system ended or paused the recording: the time limit, a call, or
    /// a change of audio hardware. `stop()` still returns what was heard
    /// before it.
    var onEnded: (@MainActor () -> Void)? { get set }
}

extension VoiceRecorder {
    package func prepareDucking() async -> Bool { false }
}

/// The one format Voice Input records: 16 kHz mono 16-bit linear PCM.
/// Speech services take it as WAV without a decoder, it keeps two minutes
/// under 4 MB, and it is the format Apple's dictation model asks for.
package enum VoicePCM {
    package static let sampleRate: Double = 16_000

    package static var format: AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)
    }

    /// The samples of a buffer in `format`, as a streaming service takes
    /// them.
    package static func data(of buffer: AVAudioPCMBuffer) -> Data? {
        guard let channel = buffer.int16ChannelData?[0] else { return nil }
        return Data(bytes: channel, count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
    }

    /// `pcm` behind a WAV header.
    package static func wav(_ pcm: Data) -> Data {
        var data = Data()
        func append(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let bytesPerSecond = UInt32(sampleRate) * 2
        append("RIFF")
        append(UInt32(36 + pcm.count))
        append("WAVE")
        append("fmt ")
        append(UInt32(16))
        append(UInt16(1))  // linear PCM
        append(UInt16(1))  // mono
        append(UInt32(sampleRate))
        append(bytesPerSecond)
        append(UInt16(2))  // bytes per frame
        append(UInt16(16))  // bits per sample
        append("data")
        append(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}

/// Converts buffers to one format, keeping the resampler's state across the
/// buffers of one recording. Used from one thread at a time.
package final class VoicePCMConverter: @unchecked Sendable {
    package let output: AVAudioFormat
    private var converter: AVAudioConverter?

    package init(to output: AVAudioFormat) {
        self.output = output
    }

    package func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == output { return buffer }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: output)
            // The first samples' quality for no timestamp drift.
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
            return nil
        }
        // Hands the buffer over once, so the converter emits exactly its
        // worth of output.
        var isConsumed = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            if isConsumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            isConsumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, converted.frameLength > 0 else { return nil }
        return converted
    }
}

/// `AVAudioEngine`'s input tap, converted to `VoicePCM.format`. The recording
/// is kept in memory for upload, and each stretch is handed to `onAudio` as it
/// arrives, so the same capture serves a speech service and the device's own
/// recognition.
///
/// The session mixes with other audio and keeps its output where it is: music
/// on a Bluetooth speaker or headphones keeps playing there, and the device's
/// speaker stays the output rather than the receiver. A Bluetooth microphone
/// records only where it keeps full bandwidth: AirPods with high-quality
/// recording on iOS 26 and later. Any other one would use the call profile,
/// narrowband and heavily filtered, which also takes a speaker off music, so
/// the device's own microphone, or a wired one, records instead.
@MainActor
package final class SystemVoiceRecorder: VoiceRecorder {
    fileprivate nonisolated static let log = Logger(subsystem: "dev.bybee.heeler", category: "VoiceInput")

    package var onEnded: (@MainActor () -> Void)?

    private let controller = VoiceAudioController()
    private var tap: VoiceCaptureTap?
    private var generation = 0
    private var startCancelFlag: VoiceStartCancelFlag?
    private var interruptionObserver: NSObjectProtocol?
    private var isStarting = false
    private var isSessionPrepared = false

    package init() {}

    package func requestPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    package func prepareDucking() async -> Bool {
        if tap != nil || isStarting || isSessionPrepared {
            return isSessionPrepared
        }
        let myGeneration = generation
        let didDuck = await controller.prepareDucking()
        guard generation == myGeneration else {
            if didDuck { controller.stop() }
            return false
        }
        isSessionPrepared = didDuck
        return didDuck
    }

    package func start(maxDuration: TimeInterval, builtInMicrophone: Bool, onAudio: VoiceAudioSink?) async throws {
        if tap != nil || isStarting {
            cancel()
        }
        guard let format = VoicePCM.format else {
            if isSessionPrepared { cancel() }
            throw VoiceRecorderError.microphoneUnavailable
        }
        generation &+= 1
        let myGeneration = generation
        let cancelFlag = VoiceStartCancelFlag()
        startCancelFlag = cancelFlag
        isStarting = true
        defer {
            if generation == myGeneration {
                isStarting = false
                startCancelFlag = nil
            }
        }
        let tap = VoiceCaptureTap(
            format: format, maxFrames: Int(maxDuration * VoicePCM.sampleRate), onAudio: onAudio,
            onLimit: { [weak self] in Task { @MainActor in self?.systemEnded() } })
        do {
            try await controller.start(
                tap: tap,
                builtInMicrophone: builtInMicrophone,
                isCancelled: { cancelFlag.isCancelled },
                onConfigurationChange: { [weak self] in Task { @MainActor in self?.systemEnded() } })
        } catch {
            if generation == myGeneration {
                isSessionPrepared = false
            }
            throw error
        }
        guard generation == myGeneration else {
            controller.stop()
            throw CancellationError()
        }
        self.tap = tap
        self.isSessionPrepared = true
        observeInterruption()
    }

    package func stop() throws -> VoiceRecording {
        guard let tap else { throw VoiceRecorderError.recordingFailed }
        generation &+= 1
        startCancelFlag?.cancel()
        startCancelFlag = nil
        isStarting = false
        isSessionPrepared = false
        removeInterruptionObserver()
        self.tap = nil
        let (pcm, frames) = tap.finish()
        controller.stop()
        return VoiceRecording(audio: VoicePCM.wav(pcm), duration: Double(frames) / VoicePCM.sampleRate)
    }

    package func cancel() {
        generation &+= 1
        startCancelFlag?.cancel()
        startCancelFlag = nil
        let shouldStopController = tap != nil || isStarting || isSessionPrepared
        tap?.stop()
        tap = nil
        isStarting = false
        isSessionPrepared = false
        removeInterruptionObserver()
        if shouldStopController {
            controller.stop()
        }
    }

    package func level() -> Double {
        tap?.level ?? 0
    }

    /// Average power on a 0...1 scale: a quiet room near -50 dB reads as
    /// silence and speech close to the phone, around -10 dB, fills it.
    package nonisolated static func level(decibels: Float) -> Double {
        let quiet: Float = -50
        let loud: Float = -10
        return Double(min(1, max(0, (decibels - quiet) / (loud - quiet))))
    }

    #if os(iOS)
    /// Mixes with other audio, keeps Bluetooth and speaker output, and
    /// without the call profile's fallback never offers a Bluetooth
    /// microphone that cannot record in full bandwidth.
    package nonisolated static func categoryOptions(builtInMicrophone: Bool) -> AVAudioSession.CategoryOptions {
        var options: AVAudioSession.CategoryOptions = [
            .mixWithOthers, .duckOthers, .allowBluetoothA2DP, .defaultToSpeaker,
        ]
        if !builtInMicrophone, #available(iOS 26.0, *) {
            options.insert(.bluetoothHighQualityRecording)
        }
        return options
    }

    /// The input a recording uses, by kind only: a port's name can be the
    /// owner's.
    nonisolated static func logInput(of session: AVAudioSession) {
        guard let input = session.currentRoute.inputs.first else { return }
        var highQuality = false
        if #available(iOS 26.0, *) {
            highQuality = input.bluetoothMicrophoneExtension?.highQualityRecording.isEnabled ?? false
        }
        let output = session.currentRoute.outputs.first?.portType.rawValue ?? "none"
        log.info(
            "Recording from \(input.portType.rawValue, privacy: .public) at \(session.sampleRate, privacy: .public) Hz, high quality \(highQuality, privacy: .public), output \(output, privacy: .public)"
        )
    }
    #endif

    private func systemEnded() {
        guard tap != nil else { return }
        onEnded?()
        if tap != nil {
            cancel()
        }
    }

    private func observeInterruption() {
        removeInterruptionObserver()
        #if os(iOS)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let began =
                (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began
            guard began else { return }
            MainActor.assumeIsolated { self?.systemEnded() }
        }
        #endif
    }

    private func removeInterruptionObserver() {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
    }
}

private final class VoiceStartCancelFlag: Sendable {
    private let state = Mutex(false)

    var isCancelled: Bool {
        state.withLock { $0 }
    }

    func cancel() {
        state.withLock { $0 = true }
    }
}

private final class VoiceAudioController: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.bybee.heeler.voice-audio", qos: .userInitiated)
    private var activeEngine: AVAudioEngine?
    private var configurationObserver: NSObjectProtocol?
    private var isSessionActive = false

    func prepareDucking() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                #if os(iOS)
                if self.activeEngine != nil || self.isSessionActive {
                    continuation.resume(returning: self.isSessionActive)
                    return
                }
                let session = AVAudioSession.sharedInstance()
                guard session.isOtherAudioPlaying else {
                    continuation.resume(returning: false)
                    return
                }
                do {
                    try session.setCategory(.playback, mode: .default, options: [.mixWithOthers, .duckOthers])
                    try session.setActive(true)
                    self.isSessionActive = true
                    continuation.resume(returning: true)
                } catch {
                    self.deactivateSessionLocked()
                    continuation.resume(returning: false)
                }
                #else
                continuation.resume(returning: false)
                #endif
            }
        }
    }

    func start(
        tap: VoiceCaptureTap,
        builtInMicrophone: Bool,
        isCancelled: @escaping @Sendable () -> Bool,
        onConfigurationChange: @escaping @Sendable () -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                if self.activeEngine != nil {
                    self.stopLocked()
                }
                guard !isCancelled() else {
                    if self.isSessionActive { self.deactivateSessionLocked() }
                    continuation.resume(throwing: CancellationError())
                    return
                }
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                do {
                    try session.setCategory(
                        .playAndRecord, mode: .default,
                        options: SystemVoiceRecorder.categoryOptions(builtInMicrophone: builtInMicrophone))
                    if builtInMicrophone || session.preferredInput != nil {
                        try? session.setPreferredInput(
                            builtInMicrophone
                                ? session.availableInputs?.first { $0.portType == .builtInMic } : nil)
                    }
                    try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                    try session.setActive(true)
                    self.isSessionActive = true
                } catch {
                    self.deactivateSessionLocked()
                    continuation.resume(throwing: VoiceRecorderError.microphoneUnavailable)
                    return
                }
                SystemVoiceRecorder.logInput(of: session)
                guard !isCancelled() else {
                    self.deactivateSessionLocked()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                #else
                _ = builtInMicrophone
                #endif
                let engine = AVAudioEngine()
                let inputNode = engine.inputNode
                let inputFormat = inputNode.outputFormat(forBus: 0)
                guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                    self.deactivateSessionLocked()
                    continuation.resume(throwing: VoiceRecorderError.microphoneUnavailable)
                    return
                }
                inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { @Sendable buffer, _ in
                    tap.receive(buffer)
                }
                engine.prepare()
                do {
                    try engine.start()
                } catch {
                    inputNode.removeTap(onBus: 0)
                    self.deactivateSessionLocked()
                    continuation.resume(throwing: VoiceRecorderError.microphoneUnavailable)
                    return
                }
                self.configurationObserver = NotificationCenter.default.addObserver(
                    forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
                ) { _ in
                    onConfigurationChange()
                }
                self.activeEngine = engine
                continuation.resume(returning: ())
            }
        }
    }

    func stop() {
        queue.async {
            self.stopLocked()
        }
    }

    private func stopLocked() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        let hadEngine = activeEngine != nil
        if let engine = activeEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            activeEngine = nil
        }
        if hadEngine || isSessionActive {
            deactivateSessionLocked()
        }
    }

    private func deactivateSessionLocked() {
        isSessionActive = false
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            SystemVoiceRecorder.log.error("Failed to deactivate audio session: \(error.localizedDescription, privacy: .public)")
        }
        try? session.setCategory(.ambient, mode: .default, options: [])
        #endif
    }
}

/// What the input tap hears, on the engine's tap thread: converted, kept up
/// to the recording's limit, measured for the level bar, and handed on.
private final class VoiceCaptureTap: Sendable {
    private struct Recorded {
        var pcm = Data()
        var frames = 0
        var level = 0.0
        var isFull = false
    }

    private let converter: VoicePCMConverter
    private let maxFrames: Int
    private let onAudio: VoiceAudioSink?
    private let onLimit: @Sendable () -> Void
    private let recorded = Mutex(Recorded())

    init(
        format: AVAudioFormat, maxFrames: Int, onAudio: VoiceAudioSink?,
        onLimit: @escaping @Sendable () -> Void
    ) {
        converter = VoicePCMConverter(to: format)
        self.maxFrames = maxFrames
        self.onAudio = onAudio
        self.onLimit = onLimit
    }

    var level: Double { recorded.withLock { $0.level } }

    func finish() -> (pcm: Data, frames: Int) {
        recorded.withLock {
            $0.isFull = true
            return ($0.pcm, $0.frames)
        }
    }

    func stop() {
        recorded.withLock {
            $0.isFull = true
        }
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        guard let converted = converter.convert(buffer), let channel = converted.int16ChannelData?[0]
        else { return }
        let count = Int(converted.frameLength)
        let level = Self.level(of: channel, count: count)
        let (taken, reachedLimit) = recorded.withLock { recorded -> (Int, Bool) in
            guard !recorded.isFull else { return (0, false) }
            let taken = min(count, maxFrames - recorded.frames)
            recorded.pcm.append(Data(bytes: channel, count: taken * 2))
            recorded.frames += taken
            recorded.level = level
            recorded.isFull = recorded.frames >= maxFrames
            return (taken, recorded.isFull)
        }
        guard taken > 0 else { return }
        if taken < count { converted.frameLength = AVAudioFrameCount(taken) }
        onAudio?(converted)
        if reachedLimit { onLimit() }
    }

    private static func level(of samples: UnsafePointer<Int16>, count: Int) -> Double {
        guard count > 0 else { return 0 }
        var sum = 0.0
        for index in 0..<count {
            let sample = Double(samples[index]) / 32_768
            sum += sample * sample
        }
        let rms = (sum / Double(count)).squareRoot()
        return SystemVoiceRecorder.level(decibels: rms > 0 ? Float(20 * log10(rms)) : -160)
    }
}
