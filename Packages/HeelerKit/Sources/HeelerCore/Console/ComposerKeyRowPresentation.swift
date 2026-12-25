import CoreGraphics
import Foundation

package enum ComposerKeyRowPresentation {
    package enum Visibility: Equatable, Sendable {
        case absent
        case covered
        case visible
    }

    package static func visibility(keyCount: Int, isFolded: Bool, isCovered: Bool) -> Visibility {
        guard keyCount > 0, !isFolded else { return .absent }
        return isCovered ? .covered : .visible
    }

    package enum Unavailable: Equatable, Sendable {
        case noKeyPath
        case notConnected
        case reconnecting
        case messageSending
        case settingChanging
        case stopping
        case commandMode
    }

    package struct Conditions: Equatable, Sendable {
        package var hasKeyPath: Bool
        package var isConnectionAvailable: Bool
        package var isConnectionRecovering: Bool
        package var isMessageSending: Bool
        package var isChangingSetting: Bool
        package var isStopping: Bool
        package var isCommandMode: Bool

        package init(
            hasKeyPath: Bool = true,
            isConnectionAvailable: Bool = true,
            isConnectionRecovering: Bool = false,
            isMessageSending: Bool = false,
            isChangingSetting: Bool = false,
            isStopping: Bool = false,
            isCommandMode: Bool = false
        ) {
            self.hasKeyPath = hasKeyPath
            self.isConnectionAvailable = isConnectionAvailable
            self.isConnectionRecovering = isConnectionRecovering
            self.isMessageSending = isMessageSending
            self.isChangingSetting = isChangingSetting
            self.isStopping = isStopping
            self.isCommandMode = isCommandMode
        }
    }

    package static func unavailable(_ conditions: Conditions) -> Unavailable? {
        if !conditions.hasKeyPath { return .noKeyPath }
        if conditions.isConnectionRecovering { return .reconnecting }
        if !conditions.isConnectionAvailable { return .notConnected }
        if conditions.isMessageSending { return .messageSending }
        if conditions.isChangingSetting { return .settingChanging }
        if conditions.isStopping { return .stopping }
        if conditions.isCommandMode { return .commandMode }
        return nil
    }

    package static let chipHeight: CGFloat = 30
    package static let hitHeight: CGFloat = 44
    package static let minimumChipWidth: CGFloat = 36
    package static let chipSpacing: CGFloat = 6
    package static let fadeWidth: CGFloat = 16
    package static let fadeRamp: CGFloat = 12
    package static let singleRowShare: CGFloat = 0.4
    package static let minimumSingleRowWidth: CGFloat = 360
    package static let minimumEditorWidth: CGFloat = 96

    package static let minimumInlineWidth: CGFloat = 2 * fadeWidth + minimumChipWidth + 2 * chipSpacing
    package static let actionRowSpacing: CGFloat = 8

    package static let estimatedCharacterWidth: CGFloat = 7.5
    package static let chipPadding: CGFloat = 20

    package static func estimatedChipWidth(labelLength: Int) -> CGFloat {
        max(minimumChipWidth, CGFloat(max(labelLength, 0)) * estimatedCharacterWidth + chipPadding)
    }

    package static func fitsInActionRow(
        rowWidth: CGFloat, leadingWidth: CGFloat, trailingWidth: CGFloat,
        widestChipWidth: CGFloat = minimumChipWidth
    ) -> Bool {
        guard rowWidth > 0 else { return true }
        let available = rowWidth - leadingWidth - trailingWidth - 2 * actionRowSpacing
        return available >= 2 * fadeWidth + max(widestChipWidth, minimumChipWidth) + 2 * chipSpacing
    }

    package static func singleRowFits(rowWidth: CGFloat) -> Bool {
        rowWidth <= 0 || rowWidth >= minimumSingleRowWidth
    }

    package static func singleRowCap(rowWidth: CGFloat) -> CGFloat? {
        guard rowWidth > 0 else { return nil }
        return max(rowWidth * singleRowShare, minimumChipWidth)
    }

    package static func scrollerMaxWidth(contentWidth: CGFloat, cap: CGFloat?) -> CGFloat? {
        guard contentWidth > 0 else { return cap }
        guard let cap else { return contentWidth }
        return min(contentWidth, cap)
    }

    package static func fadeStrength(distanceToEdge distance: CGFloat) -> CGFloat {
        min(1, max(0, distance) / fadeRamp)
    }
}
