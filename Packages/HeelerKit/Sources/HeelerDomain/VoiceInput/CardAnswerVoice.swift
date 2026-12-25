import Foundation
import Observation

@MainActor
@Observable
package final class CardAnswerVoice {
    package let voice: ComposerVoiceInput
    @ObservationIgnored private var read: @MainActor () -> String = { "" }
    @ObservationIgnored private var write: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored private var deliver: (@MainActor () -> Void)?

    package init(voice: ComposerVoiceInput = ComposerVoiceInput()) {
        self.voice = voice
        voice.onTranscript = { [weak self] in self?.land() }
    }

    package func bind(
        read: @escaping @MainActor () -> String,
        write: @escaping @MainActor (String) -> Void,
        send: (@MainActor () -> Void)?
    ) {
        self.read = read
        self.write = write
        deliver = send
    }

    package func sendVoice(using session: VoiceInputSession) {
        session.stop(voice, sending: true)
    }

    package func cardDidLeave() {
        voice.cancel()
    }

    private func land() {
        guard let landed = voice.takeDraftText() else { return }
        if !landed.text.isEmpty {
            let current = read()
            write(current + VoiceInputSpacing.fitted(landed.text, after: current.last, before: nil))
        }
        if landed.sends {
            deliver?()
        }
    }
}
