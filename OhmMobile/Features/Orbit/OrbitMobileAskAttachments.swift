import AVFoundation
import ImageIO
import ObjectiveC
import OhmCore
import OhmDeviceLink
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Imports, validates, stages, and tracks loading placeholders for pictures attached to mobile Ask drafts.
@MainActor
@Observable
final class OrbitMobileAskAttachmentImporter {
    // MARK: - Types

    struct LoadingItem: Identifiable, Equatable {
        let id = UUID()
        let draftKey: UUID?
    }

    private struct ProviderBox: @unchecked Sendable {
        let value: NSItemProvider
    }

    private struct StagedResult: Sendable {
        let url: URL?
        let failedName: String?
        let isNotPicture: Bool
    }

    // MARK: - Static Variables

    private static var associationKey: UInt8 = 0
    nonisolated private static let passthroughTypes: [(type: UTType, ext: String)] = [
        (.heic, "heic"), (.heif, "heif"), (.jpeg, "jpg"), (.png, "png"), (.gif, "gif"), (.webP, "webp"),
    ]

    nonisolated static var attachmentsDirectory: URL {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return support.appending(path: "Ohm/Ask/Attachments", directoryHint: .isDirectory)
    }

    static func state(for model: MobileBrowserRootModel) -> OrbitMobileAskAttachmentImporter {
        if let existing = objc_getAssociatedObject(model, &associationKey) as? OrbitMobileAskAttachmentImporter {
            return existing
        }
        let created = OrbitMobileAskAttachmentImporter()
        objc_setAssociatedObject(model, &associationKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    // MARK: - Variables

    private(set) var loadingItems: [LoadingItem] = []
    @ObservationIgnored private var activePickerDelegate: AnyObject?

    // MARK: - Actions - State

    func loading(for draftKey: UUID?) -> [LoadingItem] {
        loadingItems.filter { $0.draftKey == draftKey }
    }

    func isLoading(for draftKey: UUID?) -> Bool {
        loadingItems.contains { $0.draftKey == draftKey }
    }

    /// Removes a staged attachment file from disk when the user removes it from a draft.
    /// Files outside Ohm's staged attachments folder are left untouched.
    static func discardStagedFile(at path: String) {
        let root = attachmentsDirectory.standardizedFileURL.path(percentEncoded: false)
        let target = URL(filePath: path).standardizedFileURL
        let folder = target.deletingLastPathComponent()
        let folderParent = folder.deletingLastPathComponent().path(percentEncoded: false)
        guard folderParent == root || target.path(percentEncoded: false).hasPrefix(root + "/") else { return }
        try? FileManager.default.removeItem(at: folderParent == root ? folder : target)
    }

    // MARK: - Actions - Pickers

    func pickPhotos(in model: MobileBrowserRootModel) {
        guard canAcceptAttachments(in: model) else { return }
        guard let presenter = Self.topViewController() else { return }
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selection = .ordered
        config.preferredAssetRepresentationMode = .current
        // 0 lets the person select more than the limit so we can show a clear notice instead of capping silently.
        config.selectionLimit = 0
        let picker = PHPickerViewController(configuration: config)
        let delegate = PhotoPickerDelegate { [weak self, weak model] results in
            self?.activePickerDelegate = nil
            guard let self, let model, !results.isEmpty else { return }
            self.importProviders(results.map(\.itemProvider), in: model)
        }
        activePickerDelegate = delegate
        picker.delegate = delegate
        presenter.present(picker, animated: true)
    }

    func takePhoto(in model: MobileBrowserRootModel) {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
        guard canAcceptAttachments(in: model) else { return }
        let draftKey = model.askDraftKey
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            presentCamera(in: model, draftKey: draftKey)
        case .notDetermined:
            Task { @MainActor [weak self, weak model] in
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard let self, let model else { return }
                if granted {
                    self.presentCamera(in: model, draftKey: draftKey)
                } else {
                    model.pages.notices.show(.failure(String(localized: "Camera access is turned off in Settings.")))
                }
            }
        case .denied, .restricted:
            model.pages.notices.show(.failure(String(localized: "Camera access is turned off in Settings.")))
        @unknown default:
            model.pages.notices.show(.failure(String(localized: "Camera access is turned off in Settings.")))
        }
    }

    private func presentCamera(in model: MobileBrowserRootModel, draftKey: UUID?) {
        guard UIImagePickerController.isSourceTypeAvailable(.camera), let presenter = Self.topViewController() else {
            return
        }
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.mediaTypes = [UTType.image.identifier]
        camera.allowsEditing = false
        let delegate = CameraPickerDelegate { [weak self, weak model] image in
            self?.activePickerDelegate = nil
            guard let self, let model, let image else { return }
            self.importImage(image, suggestedName: "Photo", draftKey: draftKey, in: model)
        }
        activePickerDelegate = delegate
        camera.delegate = delegate
        presenter.present(camera, animated: true)
    }

    func pasteFromClipboard(in model: MobileBrowserRootModel) {
        guard canAcceptAttachments(in: model) else { return }
        let board = UIPasteboard.general
        let providers = board.itemProviders
        let imageProviders = providers.filter(Self.isImageProvider)
        if !imageProviders.isEmpty {
            importProviders(imageProviders, in: model)
            return
        }
        if let images = board.images, !images.isEmpty {
            importImages(images, suggestedName: "Pasted Image", in: model)
            return
        }
        model.pages.notices.show(.failure(String(localized: "No picture on the clipboard.")))
    }

    // MARK: - Actions - Importing

    /// Returns whether the composer should treat these providers as attachment imports rather than text.
    static func shouldImportAsAttachments(_ providers: [NSItemProvider], forPaste: Bool) -> Bool {
        guard !providers.isEmpty else { return false }
        let hasImage = providers.contains(where: isImageProvider)
        let hasFileURL = providers.contains { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        let hasNonImageFile = providers.contains { isNonImageFileProvider($0) }
        if forPaste {
            // A copied image with no plain/rich text representation imports as an image.
            let allImagesOrFiles = providers.allSatisfy { isImageProvider($0) || isNonImageFileProvider($0) }
            if allImagesOrFiles { return true }
            let hasText = providers.contains(where: isTextOrLinkProvider)
            return hasImage && !hasText
        }
        return hasImage || hasFileURL || hasNonImageFile
    }

    func importProviders(_ providers: [NSItemProvider], in model: MobileBrowserRootModel) {
        guard !providers.isEmpty else { return }
        guard canAcceptAttachments(in: model) else { return }
        guard let ask = model.askStore else { return }
        let draftKey = model.askDraftKey
        let existing = ask.attachments(for: draftKey)
        let mac = model.askMac

        if providers.contains(where: { !Self.isImageProvider($0) }) {
            model.pages.notices.show(.failure(Self.onlyPicturesMessage(macName: mac?.name)))
            return
        }
        let inFlight = loading(for: draftKey).count
        if existing.count + inFlight + providers.count > RemoteChatAttachment.maxCount {
            model.pages.notices.show(.failure(Self.tooManyPicturesMessage(macName: mac?.name)))
            return
        }

        let placeholders = providers.map { _ in LoadingItem(draftKey: draftKey) }
        loadingItems.append(contentsOf: placeholders)
        let boxes = providers.map(ProviderBox.init)

        Task { @MainActor [weak self, weak model] in
            var results: [StagedResult] = []
            results.reserveCapacity(boxes.count)
            for box in boxes {
                let staged = await Self.stageProvider(box)
                results.append(staged)
            }
            guard let self else { return }
            let finishedIDs = Set(placeholders.map(\.id))
            self.loadingItems.removeAll { finishedIDs.contains($0.id) }
            guard let model, let ask = model.askStore else {
                for url in results.compactMap(\.url) { Self.discardStagedFile(at: url.path) }
                return
            }
            self.applyStagedResults(results, draftKey: draftKey, in: model, ask: ask)
        }
    }

    private func importImage(
        _ image: UIImage, suggestedName: String, draftKey: UUID?, in model: MobileBrowserRootModel
    ) {
        importImages([image], suggestedName: suggestedName, draftKey: draftKey, in: model)
    }

    private func importImages(
        _ images: [UIImage], suggestedName: String, draftKey: UUID? = nil, in model: MobileBrowserRootModel
    ) {
        guard !images.isEmpty, canAcceptAttachments(in: model), let ask = model.askStore else { return }
        let targetKey = draftKey ?? model.askDraftKey
        let existing = ask.attachments(for: targetKey)
        let inFlight = loading(for: targetKey).count
        if existing.count + inFlight + images.count > RemoteChatAttachment.maxCount {
            model.pages.notices.show(.failure(Self.tooManyPicturesMessage(macName: model.askMac?.name)))
            return
        }
        let placeholders = images.map { _ in LoadingItem(draftKey: targetKey) }
        loadingItems.append(contentsOf: placeholders)
        Task { @MainActor [weak self, weak model] in
            var results: [StagedResult] = []
            for image in images {
                results.append(await Self.stageUIImage(image, suggestedName: suggestedName))
            }
            guard let self else { return }
            let finishedIDs = Set(placeholders.map(\.id))
            self.loadingItems.removeAll { finishedIDs.contains($0.id) }
            guard let model, let ask = model.askStore else {
                for url in results.compactMap(\.url) { Self.discardStagedFile(at: url.path) }
                return
            }
            self.applyStagedResults(results, draftKey: targetKey, in: model, ask: ask)
        }
    }

    private func applyStagedResults(
        _ results: [StagedResult], draftKey: UUID?, in model: MobileBrowserRootModel, ask: AskSessionStore
    ) {
        let macName = model.askMac?.name
        if results.contains(where: \.isNotPicture) {
            for url in results.compactMap(\.url) { Self.discardStagedFile(at: url.path) }
            model.pages.notices.show(.failure(Self.onlyPicturesMessage(macName: macName)))
            return
        }
        let urls = results.compactMap(\.url)
        let failed = results.compactMap(\.failedName)
        guard !urls.isEmpty else {
            let message =
                failed.first.map { String(localized: "Couldn’t read “\($0)”.") }
                ?? String(localized: "Couldn’t attach that picture.")
            model.pages.notices.show(.failure(message))
            return
        }
        let current = ask.attachments(for: draftKey)
        let added = urls.map { BrowserAskAttachment(fileURL: $0) }
        let combined = current + added
        if let refusal = model.refusal(of: combined) {
            for url in urls { Self.discardStagedFile(at: url.path) }
            model.pages.notices.show(.failure(refusal))
            return
        }
        ask.setAttachments(combined, for: draftKey)
        if let firstFailed = failed.first {
            model.pages.notices.show(.failure(String(localized: "Couldn’t read “\(firstFailed)”.")))
        }
    }

    private func canAcceptAttachments(in model: MobileBrowserRootModel) -> Bool {
        if model.askMac == nil {
            model.pages.notices.show(
                .failure(
                    String(
                        localized:
                            "On-device Apple Intelligence doesn’t support file or image attachments. Pair a Mac to attach files."
                    )))
            return false
        }
        return true
    }

    // MARK: - Actions - Refusal Copy

    static func onlyPicturesMessage(macName: String?) -> String {
        let name = macName ?? String(localized: "your Mac")
        return String(localized: "Only pictures can go along to \(name).")
    }

    static func tooManyPicturesMessage(macName: String?) -> String {
        let name = macName ?? String(localized: "your Mac")
        return String(localized: "Up to \(RemoteChatAttachment.maxCount) pictures can go along to \(name).")
    }

    // MARK: - Actions - Type Detection & Staging

    nonisolated private static func isImageProvider(_ provider: NSItemProvider) -> Bool {
        if provider.canLoadObject(ofClass: UIImage.self) { return true }
        return provider.registeredTypeIdentifiers.contains { id in
            guard let type = UTType(id) else { return false }
            return type.conforms(to: .image)
        }
    }

    nonisolated private static func isTextOrLinkProvider(_ provider: NSItemProvider) -> Bool {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let hasFileURL = types.contains { $0.conforms(to: .fileURL) }
        return types.contains { type in
            [.plainText, .utf8PlainText, .utf16PlainText, .rtf, .rtfd, .flatRTFD, .webArchive].contains {
                type.conforms(to: $0)
            } || (type.conforms(to: .url) && !hasFileURL)
        }
    }

    nonisolated private static func isNonImageFileProvider(_ provider: NSItemProvider) -> Bool {
        guard !isImageProvider(provider) else { return false }
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let hasFileURL = types.contains { $0.conforms(to: .fileURL) }
        if hasFileURL { return true }
        if isTextOrLinkProvider(provider) { return false }
        return types.contains { $0.conforms(to: .data) && !$0.conforms(to: .url) }
    }

    nonisolated private static func preferredImageType(of provider: NSItemProvider) -> (type: UTType, ext: String)? {
        for identifier in provider.registeredTypeIdentifiers {
            guard let registered = UTType(identifier) else { continue }
            if let match = passthroughTypes.first(where: { registered.conforms(to: $0.type) }) {
                return match
            }
        }
        return nil
    }

    @concurrent
    nonisolated private static func stageProvider(_ box: ProviderBox) async -> StagedResult {
        let provider = box.value
        let suggested = provider.suggestedName ?? "Picture"
        if let match = preferredImageType(of: provider) {
            if let url = await loadAndStageFile(
                from: box, typeIdentifier: match.type.identifier, suggestedName: suggested,
                fallbackExtension: match.ext)
            {
                return validateStaged(url: url, name: suggested)
            }
        }
        if let imageType = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .image) == true
        }),
            let ext = UTType(imageType)?.preferredFilenameExtension
        {
            if let url = await loadAndStageFile(
                from: box, typeIdentifier: imageType, suggestedName: suggested, fallbackExtension: ext)
            {
                return validateStaged(url: url, name: suggested)
            }
        }
        if provider.canLoadObject(ofClass: UIImage.self), let image = await loadUIImage(from: box) {
            return await stageUIImage(image, suggestedName: suggested)
        }
        return StagedResult(url: nil, failedName: suggested, isNotPicture: false)
    }

    nonisolated private static func loadAndStageFile(
        from box: ProviderBox, typeIdentifier: String, suggestedName: String, fallbackExtension: String
    ) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = box.value.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let ext = url.pathExtension.isEmpty ? fallbackExtension : url.pathExtension.lowercased()
                let destination = makeDestinationURL(suggestedName: suggestedName, ext: ext)
                do {
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    nonisolated private static func loadUIImage(from box: ProviderBox) async -> UIImage? {
        await withCheckedContinuation { continuation in
            _ = box.value.loadObject(ofClass: UIImage.self) { object, _ in
                continuation.resume(returning: object as? UIImage)
            }
        }
    }

    @concurrent
    nonisolated private static func stageUIImage(_ image: UIImage, suggestedName: String) async -> StagedResult {
        // Normalize orientation into a compact JPEG so uploads stay fast and upright.
        guard let data = image.jpegData(compressionQuality: 0.9) else {
            return StagedResult(url: nil, failedName: suggestedName, isNotPicture: false)
        }
        let destination = makeDestinationURL(suggestedName: suggestedName, ext: "jpg")
        do {
            try data.write(to: destination, options: .atomic)
            return validateStaged(url: destination, name: suggestedName)
        } catch {
            try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
            return StagedResult(url: nil, failedName: suggestedName, isNotPicture: false)
        }
    }

    nonisolated private static func validateStaged(url: URL, name: String) -> StagedResult {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Double,
            let height = properties[kCGImagePropertyPixelHeight] as? Double,
            width > 0, height > 0
        else {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            return StagedResult(url: nil, failedName: name, isNotPicture: false)
        }
        // Convert non-PNG/JPEG/GIF/HEIC/WebP raster formats only when needed; RemoteChatAttachment converts on send.
        if !ChatFileLink.isImagePath(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            return StagedResult(url: nil, failedName: name, isNotPicture: true)
        }
        return StagedResult(url: url, failedName: nil, isNotPicture: false)
    }

    nonisolated private static func makeDestinationURL(suggestedName: String, ext: String) -> URL {
        let fm = FileManager.default
        let folder = attachmentsDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let baseRaw = (suggestedName as NSString).deletingPathExtension
        let cleaned = String(baseRaw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = cleaned.isEmpty ? "Picture" : String(cleaned.prefix(48))
        let safeExt = ext.isEmpty ? "jpg" : ext.lowercased()
        return folder.appending(path: "\(safeBase).\(safeExt)")
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow =
            scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

// MARK: - Picker Delegates

private final class PhotoPickerDelegate: NSObject, PHPickerViewControllerDelegate {
    private var onFinish: (([PHPickerResult]) -> Void)?

    init(onFinish: @escaping ([PHPickerResult]) -> Void) { self.onFinish = onFinish }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        let callback = onFinish
        onFinish = nil
        callback?(results)
    }
}

private final class CameraPickerDelegate: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private var onFinish: ((UIImage?) -> Void)?

    init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }

    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage
        picker.dismiss(animated: true)
        let callback = onFinish
        onFinish = nil
        callback?(image)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
        let callback = onFinish
        onFinish = nil
        callback?(nil)
    }
}

// MARK: - Composer Add Button

/// The `+` menu beside the prompt field: Photos, Camera where available, and Paste Image when the clipboard has one.
struct OrbitMobileAskAddButton: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel

    @Environment(\.scenePhase) private var scenePhase
    @State private var hasClipboardImage = UIPasteboard.general.hasImages

    private var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    // MARK: - Body

    var body: some View {
        let importer = OrbitMobileAskAttachmentImporter.state(for: model)
        Menu {
            Group {
                Button("Photos", systemImage: "photo.on.rectangle") {
                    importer.pickPhotos(in: model)
                }
                if hasCamera {
                    Button("Camera", systemImage: "camera") {
                        importer.takePhoto(in: model)
                    }
                }
                if hasClipboardImage {
                    Button("Paste Image", systemImage: "doc.on.clipboard") {
                        importer.pasteFromClipboard(in: model)
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(.circle.inset(by: -7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Add Picture"))
        .onAppear { hasClipboardImage = UIPasteboard.general.hasImages }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { hasClipboardImage = UIPasteboard.general.hasImages }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
            hasClipboardImage = UIPasteboard.general.hasImages
        }
    }
}

// MARK: - Draft Picture Strip

/// Horizontal row of removable picture thumbnails above the prompt field, matching T3 and Messages.
struct OrbitMobileDraftImageStrip: View {
    // MARK: - Static Variables

    static let tileSize: CGFloat = 72
    static let cornerRadius: CGFloat = 16
    private static let removeSize: CGFloat = 22

    // MARK: - Variables

    let pictures: [BrowserAskAttachment]
    let loading: [OrbitMobileAskAttachmentImporter.LoadingItem]
    var edgeInset: CGFloat = 0
    let onRemove: (BrowserAskAttachment) -> Void

    @State private var selectedPreview: PreviewSelection?

    // MARK: - Types

    private struct PreviewSelection: Identifiable {
        let id = UUID()
        let items: [BrowserAskAttachment]
        let initialID: UUID
    }

    // MARK: - Body

    var body: some View {
        if !pictures.isEmpty || !loading.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(pictures) { picture in
                        pictureTile(picture)
                    }
                    ForEach(loading) { _ in
                        loadingTile
                    }
                }
            }
            .contentMargins(.horizontal, edgeInset, for: .scrollContent)
            .scrollClipDisabled()
            .fullScreenCover(item: $selectedPreview) { selection in
                OrbitMobilePictureViewer(pictures: selection.items, initialID: selection.initialID)
            }
        }
    }

    // MARK: - Actions - Subviews

    private func pictureTile(_ picture: BrowserAskAttachment) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return ZStack(alignment: .topTrailing) {
            Button {
                let existing = pictures.filter { FileManager.default.fileExists(atPath: $0.path) }
                guard existing.contains(where: { $0.id == picture.id }) else { return }
                selectedPreview = PreviewSelection(items: existing, initialID: picture.id)
            } label: {
                OrbitMobileDraftThumbnail(path: picture.path, size: Self.tileSize, cornerRadius: Self.cornerRadius)
                    .overlay { shape.strokeBorder(.separator, lineWidth: 0.5).allowsHitTesting(false) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: picture.filename))
            .accessibilityHint(Text("View picture"))

            Button {
                onRemove(picture)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: Self.removeSize, height: Self.removeSize)
                    .background(Color.black.opacity(0.68), in: .circle)
                    .overlay { Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5) }
                    .frame(width: Self.removeSize + 12, height: Self.removeSize + 12)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .offset(x: 11, y: -11)
            .accessibilityLabel(Text("Remove \(picture.filename)"))
        }
        .frame(width: Self.tileSize, height: Self.tileSize)
    }

    private var loadingTile: some View {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
            .fill(.fill.tertiary)
            .frame(width: Self.tileSize, height: Self.tileSize)
            .overlay { ProgressView().controlSize(.small) }
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Loading picture"))
    }
}

/// Decodes a small oriented thumbnail off the main thread and caches it with a bounded cost limit.
private struct OrbitMobileDraftThumbnail: View {
    // MARK: - Static Variables

    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 6 << 20
        return cache
    }()

    // MARK: - Variables

    let path: String
    let size: CGFloat
    let cornerRadius: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    private var cacheKey: String { "\(path)|\(Int((size * displayScale).rounded(.up)))" }

    // MARK: - Body

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let shown = image ?? Self.cache.object(forKey: cacheKey as NSString)
        Group {
            if let shown {
                Image(uiImage: shown)
                    .resizable()
                    .scaledToFill()
            } else {
                shape.fill(.fill.tertiary)
                    .overlay { ProgressView().controlSize(.small) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .task(id: cacheKey) {
            guard image == nil, Self.cache.object(forKey: cacheKey as NSString) == nil else { return }
            let pixels = max(144, Int((size * max(2, displayScale)).rounded(.up)))
            let key = cacheKey
            let loaded = await Self.decodeThumbnail(at: path, maxPixels: pixels, key: key)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }

    // MARK: - Actions

    @concurrent
    nonisolated private static func decodeThumbnail(at path: String, maxPixels: Int, key: String) async -> UIImage? {
        if let cached = cache.object(forKey: key as NSString) { return cached }
        let url = URL(filePath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let thumbnail = UIImage(cgImage: cgImage)
        cache.setObject(thumbnail, forKey: key as NSString, cost: cgImage.bytesPerRow * cgImage.height)
        return thumbnail
    }
}

// MARK: - Full-Screen Picture Viewer

/// Native zoomable full-screen viewer for draft pictures, modeled on Messages and T3.
struct OrbitMobilePictureViewer: View {
    // MARK: - Variables

    let pictures: [BrowserAskAttachment]
    let initialID: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var currentID: UUID

    private var currentIndex: Int {
        pictures.firstIndex(where: { $0.id == currentID }) ?? 0
    }
    private var currentPicture: BrowserAskAttachment? {
        pictures.indices.contains(currentIndex) ? pictures[currentIndex] : nil
    }

    // MARK: - Initializers

    init(pictures: [BrowserAskAttachment], initialID: UUID) {
        self.pictures = pictures
        self.initialID = initialID
        _currentID = State(initialValue: initialID)
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $currentID) {
                ForEach(pictures) { picture in
                    OrbitMobileZoomablePicture(path: picture.path, name: picture.filename)
                        .tag(picture.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            VStack {
                HStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel(Text("Close"))

                    Spacer()

                    if pictures.count > 1 {
                        Text("\(currentIndex + 1) of \(pictures.count)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .glassEffect(.regular, in: .capsule)
                            .accessibilityLabel(Text("Picture \(currentIndex + 1) of \(pictures.count)"))
                    }

                    Spacer()

                    if let currentPicture {
                        ShareLink(item: URL(filePath: currentPicture.path)) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel(Text("Share"))
                    } else {
                        Color.clear.frame(width: 40, height: 40)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                Spacer()
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Decodes an oriented full-resolution preview (bounded to 2,400 px) inside a zoomable scroll view.
private struct OrbitMobileZoomablePicture: View {
    // MARK: - Variables

    let path: String
    let name: String
    @State private var image: UIImage?

    // MARK: - Body

    var body: some View {
        Group {
            if let image {
                ZoomableImageView(image: image, accessibilityLabel: name)
            } else {
                ProgressView()
                    .tint(.white)
                    .accessibilityLabel(Text("Loading picture"))
            }
        }
        .task(id: path) {
            let loaded = await Self.decodeFullImage(at: path)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }

    @concurrent
    nonisolated private static func decodeFullImage(at path: String) async -> UIImage? {
        let url = URL(filePath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2_400,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

private struct ZoomableImageView: UIViewRepresentable {
    // MARK: - Variables

    let image: UIImage
    let accessibilityLabel: String

    // MARK: - Actions

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .clear

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = accessibilityLabel
        imageView.accessibilityTraits = .image
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        imageView.addGestureRecognizer(doubleTap)
        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scroll
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
        context.coordinator.imageView?.accessibilityLabel = accessibilityLabel
    }

    // MARK: - Types

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let size = CGSize(width: scrollView.bounds.width / 2.2, height: scrollView.bounds.height / 2.2)
                let rect = CGRect(
                    x: point.x - size.width / 2, y: point.y - size.height / 2,
                    width: size.width, height: size.height)
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}
