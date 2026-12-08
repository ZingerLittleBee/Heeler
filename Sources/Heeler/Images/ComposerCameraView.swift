import AVFoundation
import ImageIO
import SwiftUI
import UIKit
import HeelerCore

@MainActor
@Observable
final class ComposerCameraRoll {
    static let limit = 10

    struct Shot: Identifiable {
        let id: Int
        let selection: CapturedImageSelection
        let thumbnail: UIImage?
    }

    private(set) var shots: [Shot] = []
    private(set) var pendingCount = 0
    private(set) var failure: String?
    @ObservationIgnored private var captures: [Task<Void, Never>] = []
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private var isDiscarded = false

    var count: Int { shots.count + pendingCount }
    var isFull: Bool { count >= Self.limit }

    func capture(with camera: any ComposerCameraSource, flash: ComposerCameraFlash) {
        guard !isFull, !isDiscarded else { return }
        let id = nextID
        nextID += 1
        pendingCount += 1
        failure = nil
        captures.append(Task {
            defer { pendingCount -= 1 }
            do {
                let data = try await camera.capturePhoto(flash: flash)
                let stored = try await Task.detached(priority: .userInitiated) {
                    try StoredCapture(data: data)
                }.value
                guard !isDiscarded else { return }
                let shot = Shot(
                    id: id, selection: CapturedImageSelection(file: stored.file), thumbnail: stored.thumbnail)
                shots.insert(shot, at: shots.firstIndex { $0.id > id } ?? shots.endIndex)
            } catch {
                guard !isDiscarded else { return }
                failure = String(localized: "Couldn't take the photo. Try again.")
            }
        })
    }

    func settle() async {
        let pending = captures
        captures = []
        for capture in pending {
            await capture.value
        }
    }

    func takeSelections() -> [CapturedImageSelection] {
        let selections = shots.map(\.selection)
        shots = []
        return selections
    }

    func discard() {
        isDiscarded = true
        shots = []
    }
}

private struct StoredCapture: @unchecked Sendable {
    let file: CapturedImageFile
    let thumbnail: UIImage?

    init(data: Data) throws {
        file = try ImagePreparer.storeCapture(data)
        thumbnail = Self.thumbnail(of: data)
    }

    private static func thumbnail(of data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: image)
    }
}

struct ComposerCameraView: View {
    let onDone: ([CapturedImageSelection]) -> Void

    @State private var camera: (any ComposerCameraSource)?
    @State private var roll = ComposerCameraRoll()
    @State private var access = Access.undetermined
    @State private var flash = ComposerCameraFlash.off
    @State private var isConfirmingDiscard = false
    @State private var isFinishing = false
    @State private var focusMark: FocusMark?
    @State private var pinchStart: CGFloat?
    @State private var isBlinking = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private enum Access {
        case undetermined
        case authorized
        case denied
    }

    private struct FocusMark: Equatable {
        let id = UUID()
        let point: CGPoint
    }

    private var isLandscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        stack(vertical: !isLandscape, spacing: 0) {
            topBar
            viewfinder
            bottomBar
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .task { await prepare() }
        .onDisappear { camera?.stop() }
    }

    private func stack<Content: View>(
        vertical: Bool,
        spacing: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let layout = vertical
            ? AnyLayout(VStackLayout(spacing: spacing))
            : AnyLayout(HStackLayout(spacing: spacing))
        return layout(content)
    }

    private var topBar: some View {
        ZStack {
            countLabel(ComposerCameraRoll.limit, isFull: true)
                .hidden()
            stack(vertical: isLandscape, spacing: 12) {
                closeButton
                Spacer(minLength: 0)
                if let camera, camera.hasFlash {
                    flashMenu
                }
                if let camera, camera.canSwitchCamera {
                    switchCameraButton(camera)
                }
            }
            if roll.count > 0 {
                countLabel(roll.count, isFull: roll.isFull)
            }
        }
        .padding(.horizontal, isLandscape ? 4 : 12)
        .padding(.vertical, isLandscape ? 12 : 4)
    }

    private var bottomBar: some View {
        stack(vertical: isLandscape, spacing: 12) {
            thumbnail
            Spacer(minLength: 0)
            doneButton
        }
        .overlay { shutterButton }
        .padding(.horizontal, isLandscape ? 12 : 20)
        .padding(.vertical, isLandscape ? 20 : 16)
    }

    private var viewfinder: some View {
        ZStack {
            Color.black
            switch access {
            case .undetermined:
                ProgressView()
            case .denied:
                deniedView
            case .authorized:
                if let camera {
                    preview(camera)
                    if case .unavailable(let reason) = camera.status {
                        notice(reason.message)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private func preview(_ camera: any ComposerCameraSource) -> some View {
        camera.makePreview()
            .overlay { Color.black.opacity(isBlinking ? 0.85 : 0).allowsHitTesting(false) }
            .onTapGesture(coordinateSpace: .local) { focus(camera, at: $0) }
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let start = pinchStart ?? camera.zoomFactor
                        pinchStart = start
                        camera.zoom(to: start * value.magnification, ramping: false)
                    }
                    .onEnded { _ in pinchStart = nil })
            .overlay { focusIndicator }
            .overlay(alignment: isLandscape ? .trailing : .bottom) { zoomPresets(camera) }
            .overlay(alignment: isLandscape ? .leading : .top) {
                if let failure = roll.failure {
                    notice(failure).padding(12)
                }
            }
    }

    @ViewBuilder
    private var focusIndicator: some View {
        if let focusMark {
            RoundedRectangle(cornerRadius: 4)
                .stroke(.yellow, lineWidth: 1.5)
                .frame(width: 76, height: 76)
                .position(focusMark.point)
                .transition(.scale(scale: 1.4).combined(with: .opacity))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func zoomPresets(_ camera: any ComposerCameraSource) -> some View {
        let zoom = camera.zoom
        if zoom.presets.count > 1 {
            let active = zoom.presets.lastIndex { $0 <= camera.zoomFactor + 0.01 } ?? 0
            stack(vertical: isLandscape, spacing: 2) {
                ForEach(zoom.presets.indices, id: \.self) { @Sendable index in
                    MainActorContent {
                        if let camera = self.camera {
                            zoomPreset(camera, index: index, isActive: index == active)
                        }
                    }
                }
            }
            .padding(3)
            .background(.black.opacity(0.35), in: Capsule())
            .padding(12)
        }
    }

    private func zoomPreset(_ camera: any ComposerCameraSource, index: Int, isActive: Bool) -> some View {
        let zoom = camera.zoom
        let factor = zoom.presets[index]
        let shown = (isActive ? camera.zoomFactor : factor) * zoom.displayMultiplier
        let label = Self.zoomLabel(shown)
        return Button {
            pinchStart = nil
            camera.zoom(to: factor, ramping: true)
        } label: {
            Text(verbatim: label)
                .font(.system(size: isActive ? 13 : 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(isActive ? .yellow : .white)
                .frame(width: isActive ? 38 : 30, height: isActive ? 38 : 30)
                .background(.black.opacity(0.55), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Zoom \(label)", comment: "Camera zoom button, e.g. Zoom 2×"))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private static func zoomLabel(_ value: CGFloat) -> String {
        let rounded = (Double(value) * 10).rounded() / 10
        return rounded.formatted(.number.precision(.fractionLength(0...1))) + "×"
    }

    private var deniedView: some View {
        ContentUnavailableView {
            Label("Camera Access Needed", systemImage: "camera")
        } description: {
            Text("Taking photos for the Composer uses the camera. Allow camera access in Settings.")
        } actions: {
            Button("Open Settings") { openSettings() }
        }
    }

    private func notice(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .multilineTextAlignment(.center)
            .padding(12)
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
            .padding()
    }

    private var closeButton: some View {
        Button {
            if roll.count > 0 {
                isConfirmingDiscard = true
            } else {
                dismiss()
            }
        } label: {
            controlIcon("xmark")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .confirmationDialog(
            Text("Discard \(roll.count) Photos?"),
            isPresented: $isConfirmingDiscard,
            titleVisibility: .visible
        ) {
            Button("Discard", role: .destructive) {
                roll.discard()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Photos taken here are not saved to your photo library.")
        }
    }

    private var flashMenu: some View {
        Menu {
            Picker("Flash", selection: $flash) {
                Label("Auto", systemImage: ComposerCameraFlash.auto.symbol).tag(ComposerCameraFlash.auto)
                Label("On", systemImage: ComposerCameraFlash.on.symbol).tag(ComposerCameraFlash.on)
                Label("Off", systemImage: ComposerCameraFlash.off.symbol).tag(ComposerCameraFlash.off)
            }
        } label: {
            controlIcon(flash.symbol, tint: flash == .off ? .white : .yellow)
        }
        .accessibilityLabel("Flash")
        .accessibilityValue(flash.title)
    }

    private func switchCameraButton(_ camera: any ComposerCameraSource) -> some View {
        Button {
            focusMark = nil
            pinchStart = nil
            Task { await camera.switchCamera() }
        } label: {
            controlIcon("arrow.triangle.2.circlepath")
        }
        .buttonStyle(.plain)
        .disabled(camera.status != .running)
        .accessibilityLabel("Switch Camera")
    }

    private func countLabel(_ count: Int, isFull: Bool) -> some View {
        Text(String(
            localized: "Camera photo count",
            defaultValue: "\(count) of \(ComposerCameraRoll.limit)",
            comment: "Camera: photos taken so far, then the most one batch holds"))
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(isFull ? Color.black : Color.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isFull ? Color.yellow : Color.white.opacity(0.16), in: Capsule())
            .fixedSize()
    }

    private var thumbnail: some View {
        ZStack {
            if let shot = roll.shots.last, let image = shot.thumbnail {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .id(shot.id)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            if roll.pendingCount > 0 {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(width: 52, height: 52)
        .background(Color.white.opacity(roll.count > 0 ? 0.12 : 0))
        .clipShape(.rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(.white.opacity(roll.count > 0 ? 0.7 : 0), lineWidth: 1)
        }
        .animation(.snappy, value: roll.shots.last?.id)
        .accessibilityHidden(true)
    }

    private var shutterButton: some View {
        Button {
            takePhoto()
        } label: {
            ZStack {
                Circle()
                    .stroke(.white, lineWidth: 4)
                    .frame(width: 72, height: 72)
                Circle()
                    .fill(.white)
                    .frame(width: 60, height: 60)
            }
            .contentShape(.circle)
        }
        .buttonStyle(ShutterButtonStyle())
        .disabled(!canShoot)
        .opacity(canShoot ? 1 : 0.35)
        .accessibilityLabel("Take Photo")
    }

    private var doneButton: some View {
        Button {
            finish()
        } label: {
            Text("Done")
                .font(.headline)
                .padding(.horizontal, 6)
                .frame(minHeight: 32)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(.yellow)
        .foregroundStyle(.black)
        .disabled(roll.count == 0 || isFinishing)
    }

    private func controlIcon(_ name: String, tint: Color = .white) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 40, height: 40)
            .background(Color.white.opacity(0.14), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(.circle)
    }

    private var canShoot: Bool {
        camera?.status == .running && !roll.isFull && !isFinishing
    }

    private func prepare() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            access = .authorized
        case .notDetermined:
            access = await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied
        default:
            access = .denied
        }
        guard access == .authorized else { return }
        let camera = self.camera ?? ComposerCamera.make()
        self.camera = camera
        await camera.start()
    }

    private func takePhoto() {
        guard let camera, canShoot else { return }
        roll.capture(with: camera, flash: flash)
        isBlinking = true
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            withAnimation(.easeOut(duration: 0.2)) { isBlinking = false }
        }
    }

    private func focus(_ camera: any ComposerCameraSource, at point: CGPoint) {
        guard camera.status == .running, camera.focus(at: point) else { return }
        let mark = FocusMark(point: point)
        withAnimation(.easeOut(duration: 0.2)) { focusMark = mark }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard focusMark == mark else { return }
            withAnimation(.easeIn(duration: 0.2)) { focusMark = nil }
        }
    }

    private func finish() {
        isFinishing = true
        Task {
            await roll.settle()
            let selections = roll.takeSelections()
            if !selections.isEmpty {
                onDone(selections)
            }
            dismiss()
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

private struct ShutterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}
