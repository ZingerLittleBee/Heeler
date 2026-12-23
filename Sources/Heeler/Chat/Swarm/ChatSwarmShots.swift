import SwiftUI
import UIKit
import HeelerDomain

struct ChatSwarmShots: View {
    let paths: [String]
    let thumbnails: ChatImageThumbnails?
    var height: CGFloat = 172
    let columnWidth: CGFloat
    let open: (String, UIImage?) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 8) {
                ForEach(paths.indices, id: \.self) { @Sendable index in
                    MainActorContent {
                        ChatImageThumbnail(
                            path: paths[index], thumbnails: thumbnails, height: height,
                            maximumWidth: max(columnWidth, 1), fillsWidth: false
                        ) { placeholder in
                            open(paths[index], placeholder)
                        }
                    }
                }
            }
            .padding(.trailing, ChatSwarmMetrics.edge)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(height: height)
        .padding(.trailing, -ChatSwarmMetrics.edge)
    }
}
