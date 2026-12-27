import SwiftUI
import UIKit

struct ChatPanelImage: Identifiable {
    let id = UUID()
    let path: String
    let caption: String?
    let placeholder: UIImage?
}

struct ChatPanelImagePreview: UIViewControllerRepresentable {
    let image: ChatPanelImage
    let loadImage: ChatImagePreviewController.Loader
    let onDone: @MainActor () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(
            rootViewController: ChatImagePreviewController(
                path: image.path, caption: image.caption, placeholder: image.placeholder, onDone: onDone,
                loadImage: loadImage))
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}
