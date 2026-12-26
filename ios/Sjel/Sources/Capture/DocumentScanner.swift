import SwiftUI
import VisionKit

/// The system scanner for a document with one or more pages. It straightens the pages.
struct DocumentScanner: UIViewControllerRepresentable {
    let onScan: ([Data]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScanner
        init(_ parent: DocumentScanner) { self.parent = parent }

        nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            // One page at a time in memory.
            let pages = (0..<scan.pageCount).compactMap { index in
                autoreleasepool { scan.imageOfPage(at: index).jpegData(compressionQuality: 0.9) }
            }
            Task { @MainActor in
                parent.onScan(pages)
                parent.dismiss()
            }
        }

        nonisolated func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            Task { @MainActor in parent.dismiss() }
        }

        nonisolated func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            Task { @MainActor in parent.dismiss() }
        }
    }
}
