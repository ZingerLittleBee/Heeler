import HeelerChatCore
import HeelerDomain
import SwiftUI
import UIKit

struct ChatSwarmShots: View {
    let shots: [ChatSwarmShot]
    let thumbnails: ChatImageThumbnails?
    var height: CGFloat = 172
    let columnWidth: CGFloat
    let open: (ChatSwarmShot, UIImage?) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 8) {
                ForEach(shots.indices, id: \.self) { @Sendable index in
                    MainActorContent {
                        ChatImageThumbnail(
                            path: shots[index].path, caption: shots[index].caption, thumbnails: thumbnails,
                            height: height, maximumWidth: max(columnWidth, 1), fillsWidth: false
                        ) { placeholder in
                            open(shots[index], placeholder)
                        }
                    }
                }
            }
            .padding(.trailing, ChatSwarmMetrics.layerEdge)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(height: height)
        .padding(.trailing, -ChatSwarmMetrics.layerEdge)
    }
}
