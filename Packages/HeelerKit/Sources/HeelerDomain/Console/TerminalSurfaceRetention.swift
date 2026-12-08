import Foundation
import HeelerCore

@MainActor
package protocol RetainedTerminalSurface: AnyObject {
    func detachForRetention(keepingKeyboard: Bool)
}

@MainActor
package final class TerminalSurfaceRetention {
    private var feed: TerminalByteFeed?
    private var surface: (any RetainedTerminalSurface)?

    package init() {}

    package func surface<Surface: RetainedTerminalSurface>(
        for feed: TerminalByteFeed,
        make: () -> Surface
    ) -> Surface {
        if self.feed === feed, let surface = self.surface as? Surface { return surface }
        clear()
        let surface = make()
        self.feed = feed
        self.surface = surface
        return surface
    }

    package func clear(keepingKeyboard: Bool = false) {
        detachCallbacks(keepingKeyboard: keepingKeyboard)
        surface = nil
        feed = nil
    }

    package func detachCallbacks(keepingKeyboard: Bool = false) {
        surface?.detachForRetention(keepingKeyboard: keepingKeyboard)
    }
}
