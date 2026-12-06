@preconcurrency import AVFoundation
import CoreMedia
import SwiftUI
import UIKit

enum ComposerCameraFlash: Hashable, CaseIterable {
    case auto
    case on
    case off

    var mode: AVCaptureDevice.FlashMode {
        switch self {
        case .auto: .auto
        case .on: .on
        case .off: .off
        }
    }

    var symbol: String {
        switch self {
        case .auto: "bolt.badge.automatic.fill"
        case .on: "bolt.fill"
        case .off: "bolt.slash.fill"
        }
    }

    var title: String {
        switch self {
        case .auto: String(localized: "Auto")
        case .on: String(localized: "On")
        case .off: String(localized: "Off")
        }
    }
}

enum ComposerCameraUnavailability: Equatable {
    case sharedScreen
    case inUse
    case systemPressure
    case interrupted
    case failed

    var message: String {
        switch self {
        case .sharedScreen:
            String(localized: "The camera isn't available while Heeler shares the screen with other apps. Use Heeler in full screen to take photos.")
        case .inUse:
            String(localized: "Another app is using the camera.")
        case .systemPressure:
            String(localized: "The camera paused while the device is under heavy load. It resumes once the device recovers.")
        case .interrupted:
            String(localized: "The camera is unavailable right now.")
        case .failed:
            String(localized: "The camera couldn't start.")
        }
    }
}

enum ComposerCameraStatus: Equatable {
    case starting
    case running
    case unavailable(ComposerCameraUnavailability)
}

struct ComposerCameraZoom: Equatable {
    var presets: [CGFloat] = [1]
    var range: ClosedRange<CGFloat> = 1...1
    var displayMultiplier: CGFloat = 1
}

enum ComposerCameraError: Error {
    case unavailable
    case captureFailed
}

@MainActor
protocol ComposerCameraSource: AnyObject {
    var status: ComposerCameraStatus { get }
    var hasFlash: Bool { get }
    var canSwitchCamera: Bool { get }
    var zoom: ComposerCameraZoom { get }
    var zoomFactor: CGFloat { get }
    func start() async
    func stop()
    func switchCamera() async
    func zoom(to factor: CGFloat, ramping: Bool)
    func focus(at point: CGPoint) -> Bool
    func capturePhoto(flash: ComposerCameraFlash) async throws -> Data
    func makePreview() -> AnyView
}

@MainActor
enum ComposerCamera {
    static let isAvailable = ComposerCaptureSession.device(at: .back) != nil
        || ComposerCaptureSession.device(at: .front) != nil

    static func make() -> any ComposerCameraSource {
        DeviceComposerCamera()
    }
}

@MainActor
@Observable
final class DeviceComposerCamera: ComposerCameraSource {
    private(set) var status = ComposerCameraStatus.starting
    private(set) var hasFlash = false
    let canSwitchCamera: Bool
    private(set) var zoom = ComposerCameraZoom()
    private(set) var zoomFactor: CGFloat = 1

    @ObservationIgnored private let capture = ComposerCaptureSession()
    @ObservationIgnored private var position: AVCaptureDevice.Position
    @ObservationIgnored private var device: AVCaptureDevice?
    @ObservationIgnored private weak var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored private var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var rotationObservation: NSKeyValueObservation?
    @ObservationIgnored private var sessionObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var subjectAreaObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var hasFocusPoint = false

    init() {
        let hasBack = ComposerCaptureSession.device(at: .back) != nil
        let hasFront = ComposerCaptureSession.device(at: .front) != nil
        canSwitchCamera = hasBack && hasFront
        position = hasBack ? .back : .front
    }

    func start() async {
        if sessionObservers.isEmpty { observeSession() }
        if device == nil {
            guard let configuration = await capture.configure(position: position) else {
                status = .unavailable(.failed)
                return
            }
            apply(configuration)
        }
        capture.startRunning()
    }

    func stop() {
        capture.stopRunning()
        for observer in sessionObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        sessionObservers = []
        if let subjectAreaObserver {
            NotificationCenter.default.removeObserver(subjectAreaObserver)
        }
        subjectAreaObserver = nil
        rotationObservation?.invalidate()
        rotationObservation = nil
        rotation = nil
    }

    func switchCamera() async {
        guard canSwitchCamera else { return }
        let next: AVCaptureDevice.Position = position == .back ? .front : .back
        guard let configuration = await capture.configure(position: next) else { return }
        position = next
        apply(configuration)
    }

    func zoom(to factor: CGFloat, ramping: Bool) {
        let clamped = min(max(factor, zoom.range.lowerBound), zoom.range.upperBound)
        zoomFactor = clamped
        capture.zoom(to: clamped, ramping: ramping)
    }

    func focus(at point: CGPoint) -> Bool {
        guard let previewLayer else { return false }
        let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: point)
        guard (0...1).contains(devicePoint.x), (0...1).contains(devicePoint.y) else { return false }
        hasFocusPoint = true
        capture.focus(atDevicePoint: devicePoint)
        return true
    }

    func capturePhoto(flash: ComposerCameraFlash) async throws -> Data {
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
        return try await capture.capturePhoto(flash: hasFlash ? flash.mode : .off, rotationAngle: angle)
    }

    func makePreview() -> AnyView {
        AnyView(ComposerCameraPreview(session: capture.session) { [weak self] layer in
            self?.attach(layer)
        })
    }

    private func attach(_ layer: AVCaptureVideoPreviewLayer) {
        guard previewLayer !== layer else { return }
        previewLayer = layer
        updateRotation()
    }

    private func apply(_ configuration: ComposerCaptureConfiguration) {
        device = configuration.device
        hasFlash = configuration.hasFlash
        zoom = configuration.zoom
        zoomFactor = configuration.zoomFactor
        hasFocusPoint = false
        observeSubjectArea(of: configuration.device)
        updateRotation()
    }

    private func updateRotation() {
        rotationObservation?.invalidate()
        rotationObservation = nil
        rotation = nil
        guard let device, let previewLayer else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotation = coordinator
        Self.rotate(previewLayer, to: coordinator.videoRotationAngleForHorizonLevelPreview)
        rotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview, options: .new
        ) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            MainActor.assumeIsolated {
                self?.rotatePreview(to: angle)
            }
        }
    }

    private func rotatePreview(to angle: CGFloat) {
        guard let previewLayer else { return }
        Self.rotate(previewLayer, to: angle)
    }

    private static func rotate(_ layer: AVCaptureVideoPreviewLayer, to angle: CGFloat) {
        guard let connection = layer.connection, connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    private func observeSession() {
        let center = NotificationCenter.default
        let session = capture.session
        sessionObservers = [
            center.addObserver(
                forName: AVCaptureSession.didStartRunningNotification, object: session, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.didStartRunning() }
            },
            center.addObserver(
                forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main
            ) { [weak self] notification in
                let reason = (notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int)
                    .flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
                MainActor.assumeIsolated { self?.wasInterrupted(reason) }
            },
            center.addObserver(
                forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.interruptionEnded() }
            },
            center.addObserver(
                forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main
            ) { [weak self] notification in
                let code = (notification.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code
                MainActor.assumeIsolated { self?.runtimeError(code) }
            },
        ]
    }

    private func observeSubjectArea(of device: AVCaptureDevice) {
        if let subjectAreaObserver {
            NotificationCenter.default.removeObserver(subjectAreaObserver)
        }
        subjectAreaObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.subjectAreaDidChangeNotification, object: device, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.subjectAreaDidChange() }
        }
    }

    private func didStartRunning() {
        guard status != .unavailable(.failed) else { return }
        status = .running
    }

    private func wasInterrupted(_ reason: AVCaptureSession.InterruptionReason?) {
        switch reason {
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            status = .unavailable(.sharedScreen)
        case .videoDeviceInUseByAnotherClient:
            status = .unavailable(.inUse)
        case .videoDeviceNotAvailableDueToSystemPressure:
            status = .unavailable(.systemPressure)
        case .videoDeviceNotAvailableInBackground:
            break
        default:
            status = .unavailable(.interrupted)
        }
    }

    private func interruptionEnded() {
        status = .running
    }

    private func runtimeError(_ code: AVError.Code?) {
        if code == .mediaServicesWereReset {
            capture.startRunning()
        } else {
            status = .unavailable(.failed)
        }
    }

    private func subjectAreaDidChange() {
        guard hasFocusPoint else { return }
        hasFocusPoint = false
        capture.resetFocus()
    }
}

struct ComposerCaptureConfiguration: @unchecked Sendable {
    let device: AVCaptureDevice
    let hasFlash: Bool
    let zoom: ComposerCameraZoom
    let zoomFactor: CGFloat
}

final class ComposerCaptureSession: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.bybee.heeler.composer-camera")
    private let photoOutput = AVCapturePhotoOutput()
    private var input: AVCaptureDeviceInput?
    private var captures: [Int64: ComposerPhotoCapture] = [:]

    private static let maximumLongEdge: Int32 = 4_096
    private static let maximumDisplayZoom: CGFloat = 10
    private static let zoomRampRate: Float = 6

    static func device(at position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] =
            position == .front
            ? [.builtInWideAngleCamera]
            : [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        for type in types {
            if let device = AVCaptureDevice.default(type, for: .video, position: position) {
                return device
            }
        }
        return nil
    }

    func configure(position: AVCaptureDevice.Position) async -> ComposerCaptureConfiguration? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.configureOnQueue(position: position))
            }
        }
    }

    func startRunning() {
        queue.async {
            guard self.input != nil, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    func stopRunning() {
        queue.async {
            guard self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    func zoom(to factor: CGFloat, ramping: Bool) {
        queue.async {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            let clamped = min(max(factor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            if ramping {
                device.ramp(toVideoZoomFactor: clamped, withRate: Self.zoomRampRate)
            } else {
                device.cancelVideoZoomRamp()
                device.videoZoomFactor = clamped
            }
        }
    }

    func focus(atDevicePoint point: CGPoint) {
        queue.async {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = point
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.autoExpose) {
                device.exposurePointOfInterest = point
                device.exposureMode = .autoExpose
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
        }
    }

    func resetFocus() {
        queue.async {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            Self.focusContinuously(device)
        }
    }

    func capturePhoto(flash: AVCaptureDevice.FlashMode, rotationAngle: CGFloat) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.session.isRunning, !self.session.isInterrupted,
                    let connection = self.photoOutput.connection(with: .video),
                    connection.isEnabled, connection.isActive
                else {
                    continuation.resume(throwing: ComposerCameraError.unavailable)
                    return
                }
                if connection.isVideoRotationAngleSupported(rotationAngle) {
                    connection.videoRotationAngle = rotationAngle
                }
                let settings =
                    self.photoOutput.availablePhotoCodecTypes.contains(.hevc)
                    ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                    : AVCapturePhotoSettings()
                if self.photoOutput.supportedFlashModes.contains(flash) {
                    settings.flashMode = flash
                }
                settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
                settings.photoQualityPrioritization = .balanced
                let id = settings.uniqueID
                let capture = ComposerPhotoCapture { result in
                    self.queue.async { self.captures[id] = nil }
                    continuation.resume(with: result)
                }
                self.captures[id] = capture
                self.photoOutput.capturePhoto(with: settings, delegate: capture)
            }
        }
    }

    private func configureOnQueue(position: AVCaptureDevice.Position) -> ComposerCaptureConfiguration? {
        guard let device = Self.device(at: position),
            let newInput = try? AVCaptureDeviceInput(device: device)
        else { return nil }
        session.beginConfiguration()
        if session.sessionPreset != .photo, session.canSetSessionPreset(.photo) {
            session.sessionPreset = .photo
        }
        if session.isMultitaskingCameraAccessSupported, !session.isMultitaskingCameraAccessEnabled {
            session.isMultitaskingCameraAccessEnabled = true
        }
        let previous = input
        if let previous {
            session.removeInput(previous)
        }
        guard session.canAddInput(newInput) else {
            if let previous, session.canAddInput(previous) {
                session.addInput(previous)
            }
            session.commitConfiguration()
            return nil
        }
        session.addInput(newInput)
        input = newInput
        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .balanced
        }
        session.commitConfiguration()
        if let dimensions = Self.photoDimensions(device.activeFormat.supportedMaxPhotoDimensions) {
            photoOutput.maxPhotoDimensions = dimensions
        }
        let zoom = Self.zoom(of: device)
        let initialZoom =
            zoom.presets.first { $0 * zoom.displayMultiplier >= 0.99 } ?? zoom.range.lowerBound
        if (try? device.lockForConfiguration()) != nil {
            Self.focusContinuously(device)
            device.videoZoomFactor = min(max(initialZoom, zoom.range.lowerBound), zoom.range.upperBound)
            device.unlockForConfiguration()
        }
        return ComposerCaptureConfiguration(
            device: device,
            hasFlash: photoOutput.supportedFlashModes.contains(.on),
            zoom: zoom,
            zoomFactor: initialZoom)
    }

    private static func focusContinuously(_ device: AVCaptureDevice) {
        let center = CGPoint(x: 0.5, y: 0.5)
        if device.isFocusPointOfInterestSupported {
            device.focusPointOfInterest = center
        }
        if device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusMode = .continuousAutoFocus
        }
        if device.isExposurePointOfInterestSupported {
            device.exposurePointOfInterest = center
        }
        if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }
        device.isSubjectAreaChangeMonitoringEnabled = false
    }

    private static func photoDimensions(_ supported: [CMVideoDimensions]) -> CMVideoDimensions? {
        func pixels(_ dimensions: CMVideoDimensions) -> Int {
            Int(dimensions.width) * Int(dimensions.height)
        }
        let fitting = supported.filter { max($0.width, $0.height) <= maximumLongEdge }
        if let largest = fitting.max(by: { pixels($0) < pixels($1) }) {
            return largest
        }
        return supported.min { pixels($0) < pixels($1) }
    }

    private static func zoom(of device: AVCaptureDevice) -> ComposerCameraZoom {
        let multiplier = device.displayVideoZoomFactorMultiplier > 0 ? device.displayVideoZoomFactorMultiplier : 1
        let lower = device.minAvailableVideoZoomFactor
        let upper = max(lower, min(device.maxAvailableVideoZoomFactor, maximumDisplayZoom / multiplier))
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        let presets = ([lower] + switchOvers).filter { $0 >= lower && $0 <= upper }
        return ComposerCameraZoom(presets: presets, range: lower...upper, displayMultiplier: multiplier)
    }
}

final class ComposerPhotoCapture: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let completion: @Sendable (Result<Data, any Error>) -> Void
    private var data: Data?
    private var error: (any Error)?

    init(completion: @escaping @Sendable (Result<Data, any Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: (any Error)?
    ) {
        if let error {
            self.error = error
        } else {
            data = photo.fileDataRepresentation()
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: (any Error)?
    ) {
        if let data, !data.isEmpty {
            completion(.success(data))
        } else {
            completion(.failure(error ?? self.error ?? ComposerCameraError.captureFailed))
        }
    }
}

struct ComposerCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onLayer: @MainActor (AVCaptureVideoPreviewLayer) -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        if let layer = view.previewLayer {
            layer.session = session
            layer.videoGravity = .resizeAspect
            onLayer(layer)
        }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer? {
            layer as? AVCaptureVideoPreviewLayer
        }
    }
}
