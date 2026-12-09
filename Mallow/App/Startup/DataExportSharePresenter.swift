#if !os(macOS)
import SwiftUI
import UIKit

struct DataExportSharePresenter: UIViewControllerRepresentable {
    let url: URL?
    let onCompletion: (Bool, Error?) -> Void

    func makeUIViewController(context: Context) -> ShareController { ShareController() }

    func updateUIViewController(_ controller: ShareController, context: Context) {
        guard let url, controller.onCompletion == nil else { return }
        controller.onCompletion = onCompletion
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.completionWithItemsHandler = { [weak controller] _, completed, _, error in
            controller?.finish(completed: completed, error: error)
        }
        activity.popoverPresentationController?.sourceView = controller.view
        activity.popoverPresentationController?.sourceRect = controller.view.bounds
        activity.popoverPresentationController?.permittedArrowDirections = []
        controller.present(activity, animated: true)
        activity.presentationController?.delegate = controller
    }

    final class ShareController: UIViewController, UIAdaptivePresentationControllerDelegate {
        var onCompletion: ((Bool, Error?) -> Void)?

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finish(completed: false)
        }

        func finish(completed: Bool, error: Error? = nil) {
            let completion = onCompletion
            onCompletion = nil
            completion?(completed, error)
        }
    }
}
#endif
