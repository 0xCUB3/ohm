import Foundation

/// Answers a page's cosmetic bridge: what each of its documents hides beyond
/// what the page's engine blocks, as the core decides for the page's Space and
/// the site the page shows. The bridge posts as a document starts and as its
/// elements appear; the answer goes back to the document that asked. It also
/// runs the bridge's element picker in the top document for the page's picker
/// bar, and keeps what the person blocks with it as a rule of their own
/// filters.
@MainActor
final class BrowserCosmeticFilterSession {
    // MARK: - Types

    typealias Evaluate =
        @MainActor (_ body: String, _ arguments: [String: Any], _ frame: BrowserContentFrame) async throws -> Any?

    /// One message from the bridge, read straight from the dictionary WebKit
    /// hands over: a batch carries thousands of names, which a round trip
    /// through JSON would copy twice on the main thread.
    private struct WireMessage {
        // MARK: - Variables

        let url: String
        let first: Bool
        let retry: Bool
        let picker: BrowserElementPicker.Report?
        let block: String?
        let unblock: String?
        let classes: [String]
        let ids: [String]
        let resources: [PageResource]

        /// Whether the message asks about nothing a later batch could hide.
        var isEmptyBatch: Bool { !first && classes.isEmpty && ids.isEmpty && resources.isEmpty }

        // MARK: - Initializers

        /// The message, or nil when a field holds a value of the wrong type,
        /// as JSON decoding would reject it.
        init?(_ body: Any) {
            guard let body = body as? [String: Any], let url = body["url"] as? String,
                let first = Self.optional(body["first"], Self.bool),
                let retry = Self.optional(body["retry"], Self.bool),
                let picker = Self.optional(body["picker"], Self.report),
                let block = Self.optional(body["block"], Self.string),
                let unblock = Self.optional(body["unblock"], Self.string),
                let classes = Self.optional(body["classes"], Self.strings),
                let ids = Self.optional(body["ids"], Self.strings),
                let resources = Self.optional(body["resources"], Self.resources)
            else { return nil }
            self.url = url
            self.first = first ?? false
            self.retry = retry ?? false
            self.picker = picker
            self.block = block
            self.unblock = unblock
            self.classes = classes ?? []
            self.ids = ids ?? []
            self.resources = resources ?? []
        }

        // MARK: - Actions - Decoding

        /// A field that may be absent or null, read as nil, or else must be
        /// what `read` reads; nil when it is not.
        private static func optional<T>(_ value: Any?, _ read: (Any) -> T?) -> T?? {
            guard let value, !(value is NSNull) else { return .some(nil) }
            return read(value).map(Optional.some)
        }

        /// A JSON boolean alone: WebKit hands numbers over as `NSNumber` too,
        /// which `as? Bool` would read as one.
        private static func bool(_ value: Any) -> Bool? {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }

        private static func string(_ value: Any) -> String? { value as? String }

        private static func strings(_ value: Any) -> [String]? { value as? [String] }

        private static func report(_ value: Any) -> BrowserElementPicker.Report? {
            guard let report = value as? [String: Any],
                let active = optional(report["active"], bool),
                let hidden = optional(report["hidden"], { $0 as? Int }),
                let canRedo = optional(report["canRedo"], bool)
            else { return nil }
            return BrowserElementPicker.Report(active: active, hidden: hidden, canRedo: canRedo)
        }

        /// The resources of a kind Ohm knows that name a URL.
        private static func resources(_ value: Any) -> [PageResource]? {
            guard let entries = value as? [Any] else { return nil }
            var resources: [PageResource] = []
            for entry in entries {
                guard let entry = entry as? [String: Any],
                    let kind = optional(entry["kind"], string),
                    let url = optional(entry["url"], string)
                else { return nil }
                if let kind = PageResourceKind.named(kind), let url {
                    resources.append(PageResource(kind: kind, url: url))
                }
            }
            return resources
        }
    }

    /// Hashable identity for deduplicating `PageResource` entries in a batch.
    private struct ResourceKey: Hashable {
        // MARK: - Variables

        let kind: Int
        let url: String

        // MARK: - Initializers

        init(_ resource: PageResource) {
            kind = resource.kind.tag
            url = resource.url
        }
    }

    /// Engine document names survive bridging. WebKit names no document, but
    /// each generation has just one main frame. Unnamed subframes must stay
    /// distinct even when they load the same URL and share an origin.
    private struct FrameKey: Hashable {
        // MARK: - Types

        enum Identity: Hashable {
            case document(String)
            case main
            case subframe(ObjectIdentifier)
        }

        // MARK: - Variables

        let identity: Identity
        let isMainFrame: Bool
        let securityProtocol: String
        let host: String
        let port: Int
        let siteURL: String

        // MARK: - Initializers

        init(_ frame: BrowserContentFrame, siteURL: String) {
            identity =
                frame.document.flatMap { $0.isEmpty ? nil : Identity.document($0) }
                ?? (frame.isMainFrame ? .main : .subframe(ObjectIdentifier(frame.handle)))
            isMainFrame = frame.isMainFrame
            securityProtocol = frame.securityProtocol
            host = frame.host
            port = frame.port
            self.siteURL = siteURL
        }
    }

    /// Pending non-first mutation batch accumulated while a frame query runs.
    private struct PendingBatch {
        // MARK: - Variables

        let frame: BrowserContentFrame
        let siteURL: String
        var documentURL: String
        var classes: [String] = []
        var seenClasses: Set<String> = []
        var ids: [String] = []
        var seenIDs: Set<String> = []
        var resources: [PageResource] = []
        var seenResources: Set<ResourceKey> = []

        var isEmpty: Bool { classes.isEmpty && ids.isEmpty && resources.isEmpty }

        // MARK: - Mutators

        mutating func merge(_ message: WireMessage) {
            documentURL = message.url
            for name in message.classes where seenClasses.insert(name).inserted {
                classes.append(name)
            }
            for id in message.ids where seenIDs.insert(id).inserted {
                ids.append(id)
            }
            for resource in message.resources where seenResources.insert(ResourceKey(resource)).inserted {
                resources.append(resource)
            }
        }
    }

    // MARK: - Variables

    private let core: OhmKernel
    private let spaceID: UUID
    private let siteURL: @MainActor () -> URL?
    private let evaluate: Evaluate
    /// The page's element picker, which the bridge's reports update.
    private let picker: BrowserElementPicker
    /// The top document that last posted, where the picker runs.
    private var mainFrame: BrowserContentFrame?
    /// The documents of the page that asked since its top document started,
    /// which ask again when the core has a new filter.
    private var documents: [BrowserContentFrame] = []
    /// Whether the session follows the core's filter.
    private var followsFilter = false
    /// Incremented when a new top document replaces the previous one so stale
    /// off-main query results never inject CSS into the new document.
    private var documentGeneration: UInt64 = 0
    /// Frames with a non-first `DocumentCosmetics` query currently in flight.
    private var inFlightFrames: Set<FrameKey> = []
    /// Coalesced non-first batches waiting behind an in-flight frame query.
    private var pendingBatches: [FrameKey: PendingBatch] = [:]

    /// Whether Ohm blocks at all, so a rule the picker writes would apply.
    var blocksContent: Bool { core.state.filterLists.isOn }

    // MARK: - Initializers

    init(
        core: OhmKernel,
        spaceID: UUID,
        picker: BrowserElementPicker,
        siteURL: @escaping @MainActor () -> URL?,
        evaluate: @escaping Evaluate
    ) {
        self.core = core
        self.spaceID = spaceID
        self.picker = picker
        self.siteURL = siteURL
        self.evaluate = evaluate
        picker.send = { [weak self] command, selector in self?.perform(command, on: selector) }
    }

    // MARK: - Actions - Messages

    /// Answers one message from the bridge in `frame`'s document.
    func receive(_ body: Any, from frame: BrowserContentFrame) {
        guard let message = WireMessage(body), let site = siteURL() else { return }
        guard site.webScheme != nil else {
            // An http/https iframe under a non-web top page gets no rules; tell
            // it once so its bridge stops retrying.
            if message.first, !frame.isMainFrame {
                let evaluate = evaluate
                Task {
                    _ = try? await evaluate(
                        BrowserCosmeticFilterContentBridge.applyBody, ["answer": ["blocks": false]], frame)
                }
            }
            return
        }
        if message.first, !message.retry {
            if frame.isMainFrame {
                documents = []
                documentGeneration &+= 1
                inFlightFrames.removeAll()
                pendingBatches.removeAll()
            }
            documents.append(frame)
            if !followsFilter { followFilter() }
        }
        if frame.isMainFrame {
            mainFrame = frame
            // A new top document has no picker running, whereas a cold-start
            // retry comes from the same document and keeps any active picker.
            if message.first, !message.retry { picker.end() }
            if let report = message.picker { return picker.apply(report) }
            if let selector = message.block {
                guard picker.isActive else { return }
                if (try? core.send(BlockElement(pageURL: site.absoluteString, selector: selector))) == nil {
                    picker.refuse(selector)
                }
                return
            }
            if let selector = message.unblock {
                guard picker.isActive else { return }
                _ = try? core.send(UnblockElement(pageURL: site.absoluteString, selector: selector))
                return
            }
        }
        // A later batch that names nothing has nothing new to hide.
        guard !message.isEmptyBatch else { return }
        let siteString = site.absoluteString
        let generation = documentGeneration
        if message.first {
            let query = DocumentCosmetics(
                spaceID: spaceID, siteURL: siteString, documentURL: message.url,
                first: true, classes: message.classes, ids: message.ids, resources: message.resources)
            dispatchQuery(query, for: frame, siteURL: siteString, generation: generation)
            return
        }
        let frameKey = FrameKey(frame, siteURL: siteString)
        var batch =
            pendingBatches.removeValue(forKey: frameKey)
            ?? PendingBatch(frame: frame, siteURL: siteString, documentURL: message.url)
        batch.merge(message)
        guard !batch.isEmpty else { return }
        if inFlightFrames.contains(frameKey) {
            pendingBatches[frameKey] = batch
            return
        }
        flushBatch(batch, for: frameKey, generation: generation)
    }

    private func flushBatch(_ batch: PendingBatch, for frameKey: FrameKey, generation: UInt64) {
        inFlightFrames.insert(frameKey)
        let query = DocumentCosmetics(
            spaceID: spaceID, siteURL: batch.siteURL, documentURL: batch.documentURL,
            first: false, classes: batch.classes, ids: batch.ids, resources: batch.resources)
        dispatchQuery(query, for: batch.frame, siteURL: batch.siteURL, generation: generation, frameKey: frameKey)
    }

    /// Runs `DocumentCosmetics` off `@MainActor` (the core answers outside its
    /// lock) and verifies generation and site URL before injecting CSS back on
    /// `@MainActor`.
    private func dispatchQuery(
        _ query: DocumentCosmetics,
        for frame: BrowserContentFrame,
        siteURL expectedSite: String,
        generation: UInt64,
        frameKey: FrameKey? = nil
    ) {
        let core = core
        Task { [weak self] in
            let answer = await Task.detached(priority: .userInitiated) {
                try? core.query(query)
            }.value
            // A later generation may already be using the same main-frame key.
            guard let self, documentGeneration == generation else { return }
            let stillCurrent = siteURL()?.absoluteString == expectedSite
            if let frameKey {
                inFlightFrames.remove(frameKey)
                if !stillCurrent {
                    pendingBatches.removeValue(forKey: frameKey)
                    return
                }
                if let next = pendingBatches.removeValue(forKey: frameKey), !next.isEmpty {
                    flushBatch(next, for: frameKey, generation: generation)
                }
            } else if !stillCurrent {
                return
            }
            guard let answer, let reply = Self.reply(to: answer, first: query.first) else { return }
            _ = try? await evaluate(BrowserCosmeticFilterContentBridge.applyBody, ["answer": reply], frame)
        }
    }

    /// Has every document ask again once the core has a new filter, so a page
    /// open as a list arrives hides what it names without loading again.
    private func followFilter() {
        followsFilter = true
        withObservationTracking {
            _ = core.state.cosmeticFilterRevision
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                followFilter()
                for document in documents {
                    _ = try? await evaluate(BrowserCosmeticFilterContentBridge.refreshBody, [:], document)
                }
            }
        }
    }

    /// What goes back to the bridge for `answer` to a `first` ask or a later
    /// one, or nil for no answer: while the filter still compiles, the first
    /// ask hears nothing (its own retry goes again) and a later ask hears
    /// `pending` so the bridge retries its batch; a blocking document's later
    /// ask with nothing new to hide hears nothing.
    static func reply(to answer: CosmeticFilters, first: Bool) -> [String: Any]? {
        if answer.pending {
            guard !first else { return nil }
            return [
                "blocks": answer.blocks, "pending": true,
                "style": "", "procedural": [String](), "collapse": [String](),
            ]
        }
        if answer.blocks, answer.style.isEmpty, answer.procedural.isEmpty, answer.collapse.isEmpty, !first {
            return nil
        }
        return [
            "blocks": answer.blocks, "style": answer.style,
            "procedural": answer.procedural, "collapse": answer.collapse,
        ]
    }

    // MARK: - Actions - Picker

    /// Starts the element picker in the page's top document, from what the
    /// person last right-clicked when `fromContextMenu`. Answers whether it
    /// started, which it cannot before the document's bridge first posts.
    func pickElement(fromContextMenu: Bool) async -> Bool {
        guard let mainFrame else { return false }
        let options = BrowserCosmeticFilterContentBridge.pickerOptions(fromContextMenu: fromContextMenu)
        let started = try? await evaluate(BrowserCosmeticFilterContentBridge.pickBody, ["options": options], mainFrame)
        return started as? Bool ?? false
    }

    // MARK: - Actions - Hidden elements

    /// What each of `selectors` hides in the page's top document, by selector;
    /// one the document does not hold is absent.
    func describe(_ selectors: [String]) async -> [String: BrowserHiddenElement] {
        guard let mainFrame, !selectors.isEmpty,
            let answer = try? await evaluate(
                BrowserCosmeticFilterContentBridge.describeBody, ["selectors": selectors], mainFrame) as? String,
            let found = try? JSONDecoder().decode([BrowserHiddenElement?].self, from: Data(answer.utf8)),
            found.count == selectors.count
        else { return [:] }
        return Dictionary(zip(selectors, found).compactMap { pair in pair.1.map { (pair.0, $0) } }) { first, _ in first
        }
    }

    /// Shows what `selectors` hide in the page's top document again. Answers
    /// whether all of it shows, which a style the document loaded with can
    /// prevent until the page loads again.
    func reveal(_ selectors: [String]) async -> Bool {
        guard let mainFrame else { return false }
        let shown = try? await evaluate(
            BrowserCosmeticFilterContentBridge.revealBody, ["selectors": selectors], mainFrame)
        return shown as? Bool ?? false
    }

    // MARK: - Actions - Commands

    /// Gives the running picker the bar's `command`.
    private func perform(_ command: BrowserElementPicker.Command, on selector: String?) {
        guard let mainFrame else { return }
        let evaluate = evaluate
        Task {
            _ = try? await evaluate(
                BrowserCosmeticFilterContentBridge.pickerCommandBody,
                ["command": command.rawValue, "selector": selector ?? ""],
                mainFrame)
        }
    }
}
