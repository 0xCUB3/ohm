import PDFKit
import UIKit

/// Native PDFKit preview sheet that opens a PDF directly at a requested 1-based page number,
/// with Share, Save to Files, and a handoff to Quick Look for system Markup.
@MainActor
final class MobileBrowserPDFPreviewController: UIViewController {
    // MARK: - Variables

    private let fileURL: URL
    private let document: PDFDocument
    private let initialPage: Int
    private let pdfView = PDFView()
    private var didJumpToInitialPage = false

    // MARK: - Initializers

    private init(fileURL: URL, document: PDFDocument, page: Int) {
        self.fileURL = fileURL
        self.document = document
        self.initialPage = max(1, min(page, max(1, document.pageCount)))
        super.init(nibName: nil, bundle: nil)
        title = fileURL.lastPathComponent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Actions - Building

    static func wrapped(fileURL: URL, page: Int) -> UINavigationController? {
        guard let document = PDFDocument(url: fileURL) else { return nil }
        let viewer = MobileBrowserPDFPreviewController(fileURL: fileURL, document: document, page: page)
        let navigation = UINavigationController(rootViewController: viewer)
        navigation.modalPresentationStyle = .pageSheet
        return navigation
    }

    // MARK: - Actions - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        pdfView.translatesAutoresizingMaskIntoConstraints = false
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.usePageViewController(false)
        pdfView.document = document
        view.addSubview(pdfView)

        NSLayoutConstraint.activate([
            pdfView.topAnchor.constraint(equalTo: view.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pdfView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })

        let share = UIBarButtonItem(
            image: UIImage(systemName: "square.and.arrow.up"),
            primaryAction: UIAction(title: String(localized: "Share")) { [weak self] _ in
                self?.share()
            })

        let menu = UIMenu(children: [
            UIAction(title: String(localized: "Print…"), image: UIImage(systemName: "printer")) { [weak self] _ in
                self?.printDocument()
            },
            UIAction(title: String(localized: "Save to Files…"), image: UIImage(systemName: "folder")) {
                [weak self] _ in
                self?.saveToFiles()
            },
            UIAction(
                title: String(localized: "Markup in Quick Look"),
                image: UIImage(systemName: "pencil.tip.crop.circle")
            ) { [weak self] _ in
                self?.openInQuickLook()
            },
        ])
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: menu)
        navigationItem.rightBarButtonItems = [more, share]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !didJumpToInitialPage, pdfView.bounds.height > 0,
            let page = document.page(at: initialPage - 1)
        else { return }
        didJumpToInitialPage = true
        pdfView.go(to: page)
    }

    // MARK: - Actions - Destinations

    private func printDocument() {
        let controller = UIPrintInteractionController.shared
        controller.printingItem = fileURL
        guard let item = navigationItem.rightBarButtonItems?.first,
            controller.present(from: item, animated: true, completionHandler: MobileBrowserPage.printFinished)
        else { return MobileBrowserPage.reportPrintFailure() }
    }

    private func share() {
        let controller = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItems?.last
        }
        present(controller, animated: true)
    }

    private func saveToFiles() {
        let controller = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
        controller.shouldShowFileExtensions = true
        present(controller, animated: true)
    }

    private func openInQuickLook() {
        let url = fileURL
        dismiss(animated: true) {
            MobileBrowserFilePresenter().previewFile(url)
        }
    }
}
