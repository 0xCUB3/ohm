import QuickLook
import UIKit

/// Hands a file to Quick Look, the share sheet or the Files picker, on a
/// device without a Finder.
struct MobileBrowserFilePresenter: BrowserFileDestinationOpener {
    // MARK: - Static Variables

    /// Where a finished download can go from its row, the first being where
    /// the row itself takes it.
    static let downloadDestinations: [BrowserUtilityDownloadDestination] = [.quickLook, .share, .files]

    // MARK: - Actions - Presenting

    /// A device without a Finder previews instead of opening.
    func openFile(_ fileURL: URL) {}

    /// Shows the file in Quick Look, or offers it in the share sheet, where
    /// another app can open it, when Quick Look cannot show it.
    func previewFile(_ fileURL: URL) {
        guard QLPreviewController.canPreview(fileURL as NSURL) else {
            shareFile(fileURL)
            return
        }
        MobileBrowserDialogPresenter.present(MobileBrowserFilePreviewController(fileURL: fileURL))
    }

    /// Opens a PDF directly at 1-based `page` in PDFKit, or uses Quick Look for other files and when no page is given.
    func previewFile(_ fileURL: URL, page: Int?) {
        guard let page, page >= 1, fileURL.pathExtension.lowercased() == "pdf",
            let controller = MobileBrowserPDFPreviewController.wrapped(fileURL: fileURL, page: page)
        else {
            previewFile(fileURL)
            return
        }
        MobileBrowserDialogPresenter.present(controller)
    }

    func shareFile(_ fileURL: URL) {
        MobileBrowserDialogPresenter.present(
            UIActivityViewController(activityItems: [fileURL], applicationActivities: nil))
    }

    func saveFileToFiles(_ fileURL: URL) {
        let controller = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
        controller.shouldShowFileExtensions = true
        MobileBrowserDialogPresenter.present(controller)
    }
}
