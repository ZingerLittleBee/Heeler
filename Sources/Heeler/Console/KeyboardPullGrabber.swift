import HeelerDomain
import SwiftUI
import UIKit

struct KeyboardPullGrabber: View {
    let isKeyboardPresented: Bool
    var isAlwaysVisible = false
    let hideKeyboard: () -> Void
    var pullUp: (() -> Void)?

    @State private var pull: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(pull > 0 ? HierarchicalShapeStyle.secondary : .tertiary)
            .frame(width: 80, height: 5)
            .offset(y: AgentComposerKeyboardPull.grabberOffset(translation: pull))
            .padding(.top, 5 + AgentComposerKeyboardPull.touchOverhang)
            .frame(
                width: AgentComposerKeyboardPull.touchWidth,
                height: AgentComposerKeyboardPull.touchHeight,
                alignment: .top
            )
            .contentShape(Rectangle())
            .offset(y: -AgentComposerKeyboardPull.touchOverhang)
            .opacity(isVisible ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isVisible)
            .allowsHitTesting(isKeyboardPresented)
            .onChange(of: isKeyboardPresented) { _, presented in
                if !presented { pull = 0 }
            }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in
                        pull = value.translation.height
                        guard AgentComposerKeyboardPull.reachesHidingDistance(translation: value.translation.height)
                        else { return }
                        hideFromPull()
                    }
                    .onEnded { value in
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.4)) {
                            pull = 0
                        }
                        if AgentComposerKeyboardPull.isFlickUp(
                            translation: value.translation.height,
                            predictedTranslation: value.predictedEndTranslation.height)
                        {
                            pullUp?()
                            return
                        }
                        guard
                            AgentComposerKeyboardPull.isFlickDown(
                                translation: value.translation.height,
                                predictedTranslation: value.predictedEndTranslation.height)
                        else { return }
                        hideFromPull()
                    }
            )
            .accessibilityHidden(true)
    }

    private var isVisible: Bool { isKeyboardPresented || isAlwaysVisible }

    private func hideFromPull() {
        guard isKeyboardPresented else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        hideKeyboard()
    }
}
