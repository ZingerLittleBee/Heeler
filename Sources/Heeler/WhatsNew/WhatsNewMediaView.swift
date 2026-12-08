import AVFoundation
import SwiftUI
import UIKit
import HeelerCore

struct WhatsNewMediaView: View {
    static let aspectRatio: CGFloat = 4 / 3

    let media: WhatsNewMedia
    let isActive: Bool
    var cornerRadius: CGFloat = 18

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isPaused = false

    var body: some View {
        Group {
            if let videoURL, isActive, !reduceMotion {
                Button {
                    isPaused.toggle()
                } label: {
                    artwork(playing: scenePhase == .active ? videoURL : nil)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    isPaused
                        ? String(localized: "Play Video", comment: "What's New: resumes a paused feature video")
                        : String(localized: "Pause Video", comment: "What's New: pauses a looping feature video"))
            } else {
                artwork(playing: nil)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: isActive) { _, active in
            if !active { isPaused = false }
        }
    }

    private var videoURL: URL? {
        guard case .video(let name) = media else { return nil }
        return Bundle.main.url(forResource: name, withExtension: "mp4")
    }

    private var posterImage: UIImage? {
        Bundle.main.url(forResource: media.posterName, withExtension: "webp")
            .flatMap { UIImage(contentsOfFile: $0.path) }
            ?? UIImage(named: media.posterName)
    }

    private func artwork(playing url: URL?) -> some View {
        Color(.secondarySystemBackground)
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
            .overlay {
                if let poster = posterImage {
                    Image(uiImage: poster)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "sparkles")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .overlay {
                if let url {
                    WhatsNewLoopingVideo(url: url, isPaused: isPaused)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if url != nil, isPaused {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.55), in: Circle())
                        .padding(10)
                        .transition(.opacity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(.easeOut(duration: 0.2), value: isPaused)
    }
}

private struct WhatsNewLoopingVideo: UIViewRepresentable {
    let url: URL
    let isPaused: Bool

    func makeUIView(context: Context) -> WhatsNewPlayerView {
        WhatsNewPlayerView(url: url)
    }

    func updateUIView(_ view: WhatsNewPlayerView, context: Context) {
        view.setPaused(isPaused)
    }

    static func dismantleUIView(_ view: WhatsNewPlayerView, coordinator: ()) {
        view.stop()
    }
}

private final class WhatsNewPlayerView: UIView {
    private let player = AVQueuePlayer()
    private let playerLayer = AVPlayerLayer()
    private let looper: AVPlayerLooper

    init(url: URL) {
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func setPaused(_ paused: Bool) {
        if paused {
            player.pause()
        } else if player.timeControlStatus == .paused {
            player.play()
        }
    }

    func stop() {
        player.pause()
        looper.disableLooping()
        player.removeAllItems()
    }
}
