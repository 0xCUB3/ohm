import Dispatch
import Foundation
import Observation

@MainActor
protocol BrowserMediaSessionCommandEndpoint: AnyObject {
    func setMediaSessionMuted(_ muted: Bool, documentIdentifier: String)
}

struct BrowserMediaSessionPageEvent: Equatable, Sendable {
    let documentIdentifier: String
    let sequence: UInt64
    let location: String
    let isInvalidated: Bool
    let hasActiveSession: Bool
    let title: String?
    let artist: String?
    let album: String?
    let artworkData: Data?
    let playbackState: MediaPlaybackState
    let isAudible: Bool
    let isMuted: Bool
    let availableActions: Set<MediaSessionAction>
}

enum BrowserMediaSessionPageEventDecoder {
    static let maximumTextLength = 512
    static let maximumDocumentIdentifierLength = BrowserContentMessage.maximumIdentityBytes
    static let maximumLocationLength = 4_096
    /// Keep original artwork bytes within the bounded native payload; larger assets are rasterized in JS.
    static let maximumArtworkInputBytes = 8 * 1_024 * 1_024
    static let maximumArtworkBytes = 4 * 1_024 * 1_024
    static let maximumArtworkDataURLCharacters = 5_600_128
    static let maximumArtworkSourceCharacters = 11_200_256
    static let maximumOversizeArtworkPixelSize = 2_048
    static let maximumStoredArtworkBytes = 64 * 1_024
    /// Optional platform downsampler hook (e.g., ImageIO thumbnailing to <= 256 px) registered outside Application.
    nonisolated(unsafe) static var artworkDownsampler: (@Sendable (Data) -> Data?)?

    static func decode(_ body: Any) -> BrowserMediaSessionPageEvent? {
        guard let body = body as? [String: Any], (body["version"] as? Int) == 1,
            let documentIdentifier = boundedString(
                body["documentIdentifier"], maximum: maximumDocumentIdentifierLength),
            let sequenceNumber = body["sequence"] as? NSNumber,
            let location = boundedString(body["location"], maximum: maximumLocationLength)
        else { return nil }
        let actions = Set((body["actions"] as? [String] ?? []).compactMap(MediaSessionAction.init(pageName:)))
        let playbackState = MediaPlaybackState(pageName: body["playbackState"] as? String ?? "") ?? .none
        return BrowserMediaSessionPageEvent(
            documentIdentifier: documentIdentifier, sequence: sequenceNumber.uint64Value, location: location,
            isInvalidated: body["invalidated"] as? Bool == true, hasActiveSession: body["active"] as? Bool == true,
            title: boundedString(body["title"], maximum: maximumTextLength),
            artist: boundedString(body["artist"], maximum: maximumTextLength),
            album: boundedString(body["album"], maximum: maximumTextLength),
            artworkData: artworkData(fromDataURL: body["artworkDataURL"] as? String),
            playbackState: playbackState, isAudible: body["audible"] as? Bool == true,
            isMuted: body["muted"] as? Bool == true, availableActions: actions)
    }

    static func artworkData(fromDataURL dataURL: String?) -> Data? {
        guard let dataURL, dataURL.count <= maximumArtworkDataURLCharacters,
            dataURL.hasPrefix("data:image/png;base64,") || dataURL.hasPrefix("data:image/jpeg;base64,")
                || dataURL.hasPrefix("data:image/webp;base64,"),
            let comma = dataURL.firstIndex(of: ","),
            let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
            data.count <= maximumArtworkBytes
        else { return nil }
        return boundedArtwork(data)
    }

    private static func boundedArtwork(_ data: Data) -> Data? {
        if data.count <= maximumStoredArtworkBytes { return data }
        guard let downsampled = artworkDownsampler?(data), downsampled.count <= maximumStoredArtworkBytes else {
            return nil
        }
        return downsampled
    }

    fileprivate static func boundedString(_ value: Any?, maximum: Int) -> String? {
        guard let trimmed = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty, trimmed.count <= maximum
        else { return nil }
        return trimmed
    }
}

struct BrowserMediaSessionID: Hashable, Identifiable, Sendable {
    let tabID: UUID
    let documentIdentifier: String
    var id: String { "\(tabID.uuidString.lowercased()):\(documentIdentifier)" }
}

struct BrowserMediaSessionSnapshot: Equatable, Identifiable, Sendable {
    let id: BrowserMediaSessionID
    let owner: BrowserTabRuntimeAssignment
    let ownerTitle: String?
    let title: String?
    let artist: String?
    let album: String?
    let artworkData: Data?
    let playbackState: MediaPlaybackState
    let isAudible: Bool
    let isMuted: Bool
    let availableActions: Set<MediaSessionAction>
    let orderingOrdinal: UInt64
}

@Observable
@MainActor
final class BrowserMediaSessionStore {
    // MARK: - Static Variables

    private static let maximumOwnerSlots = 256
    private static let maximumHeardTabIDs = 256
    private static let liveStores = NSHashTable<BrowserMediaSessionStore>.weakObjects()
    private static var pressureSource: (any DispatchSourceMemoryPressure)?

    // MARK: - Types

    private final class WeakEndpoint {
        weak var value: (any BrowserMediaSessionCommandEndpoint)?
        init(_ value: any BrowserMediaSessionCommandEndpoint) { self.value = value }
    }

    // MARK: - Variables

    /// Published sessions in the core's display order.
    private(set) var sessions: [BrowserMediaSessionSnapshot] = []

    @ObservationIgnored private var snapshotsByID: [BrowserMediaSessionID: BrowserMediaSessionSnapshot] = [:]
    @ObservationIgnored private var endpointsByID: [BrowserMediaSessionID: WeakEndpoint] = [:]
    @ObservationIgnored private var ownersByID: [BrowserMediaSessionID: BrowserTabRuntimeAssignment] = [:]
    @ObservationIgnored private var lastSequenceByID: [BrowserMediaSessionID: UInt64] = [:]
    @ObservationIgnored private var sequenceOrder: [BrowserMediaSessionID] = []
    @ObservationIgnored private var retiredIDs: Set<BrowserMediaSessionID> = []
    @ObservationIgnored private var ordinalByID: [BrowserMediaSessionID: UInt64] = [:]
    @ObservationIgnored private var nextOrdinal: UInt64 = 1
    @ObservationIgnored private var dismissedIDs: Set<BrowserMediaSessionID> = []
    /// Per-tab observation slots so media updates on one tab only redraw that tab's row.
    @ObservationIgnored private var ownerSlots: [BrowserTabRuntimeAssignment: ObservedSlot] = [:]
    @ObservationIgnored private var publishedOwners: Set<BrowserTabRuntimeAssignment> = []
    /// Whether a tab plays muted until the person hears it, such as one an agent opened.
    @ObservationIgnored var silences: ((UUID) -> Bool)?
    @ObservationIgnored private var heardTabIDs: Set<UUID> = []

    // MARK: - Initializers

    init() {
        Self.liveStores.add(self)
        Self.startPressureMonitorIfNeeded()
    }

    private static func startPressureMonitorIfNeeded() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let source = Self.pressureSource,
                    source.data.contains(.warning) || source.data.contains(.critical)
                else { return }
                for store in liveStores.allObjects { store.relieveMemoryPressure() }
            }
        }
        pressureSource = source
        source.resume()
    }

    // MARK: - Actions - Eviction

    /// Drops retained artwork bytes and prunes inactive per-tab tracking under memory pressure.
    func relieveMemoryPressure() {
        var changed = false
        for (id, snapshot) in snapshotsByID where snapshot.artworkData != nil {
            snapshotsByID[id] = BrowserMediaSessionSnapshot(
                id: snapshot.id, owner: snapshot.owner, ownerTitle: snapshot.ownerTitle,
                title: snapshot.title, artist: snapshot.artist, album: snapshot.album, artworkData: nil,
                playbackState: snapshot.playbackState, isAudible: snapshot.isAudible, isMuted: snapshot.isMuted,
                availableActions: snapshot.availableActions, orderingOrdinal: snapshot.orderingOrdinal)
            changed = true
        }
        pruneInactiveTracking()
        if changed { publishIfChanged() }
    }

    /// Removes closed tabs from per-tab observation slots and audible-permission tracking.
    func reconcile(liveTabIDs: Set<UUID>) {
        ownerSlots = ownerSlots.filter { liveTabIDs.contains($0.key.tabID) }
        heardTabIDs.formIntersection(liveTabIDs)
    }

    private func pruneInactiveTracking() {
        let activeOwners = publishedOwners.union(ownersByID.values)
        ownerSlots = ownerSlots.filter { activeOwners.contains($0.key) }
        let activeTabIDs = Set(activeOwners.map(\.tabID))
        if heardTabIDs.count > Self.maximumHeardTabIDs {
            heardTabIDs.formIntersection(activeTabIDs)
        }
    }

    /// Applies one page report under the core's `media.session_event` rule; rejected reports change nothing.
    func receive(
        _ event: BrowserMediaSessionPageEvent, owner: BrowserTabRuntimeAssignment,
        fallbackTitle: String?, endpoint: any BrowserMediaSessionCommandEndpoint
    ) {
        let id = BrowserMediaSessionID(tabID: owner.tabID, documentIdentifier: event.documentIdentifier)
        guard let decision = decision(for: event, id: id) else { return }
        recordSequence(event.sequence, for: id, evictingOldest: decision.evictOldest)
        endpointsByID[id] = WeakEndpoint(endpoint)
        ownersByID[id] = owner
        let report = BrowserMediaSessionReport(
            id: id, event: event, owner: owner, fallbackTitle: fallbackTitle, decision: decision)
        decision.disposition.settle(report, on: self)
    }

    private func decision(
        for event: BrowserMediaSessionPageEvent, id: BrowserMediaSessionID
    ) -> MediaSessionEventDecision? {
        let question = MediaSessionReport(
            event: MediaSessionEvent(
                sequence: event.sequence, isInvalidated: event.isInvalidated, hasActiveSession: event.hasActiveSession,
                playback: event.playbackState, isMuted: event.isMuted, actions: Array(event.availableActions)),
            identity: MediaSessionIdentity(
                isRetired: retiredIDs.contains(id), lastSequence: lastSequenceByID[id], ordinal: ordinalByID[id],
                isDismissed: dismissedIDs.contains(id), previousPlayback: snapshotsByID[id]?.playbackState),
            retainedIdentities: lastSequenceByID.count, nextOrdinal: nextOrdinal)
        guard let decision = try? OhmKernel.answer(question), decision.accepted, decision.evictOldest >= 0 else {
            return nil
        }
        return decision
    }

    func invalidate(owner: BrowserTabRuntimeAssignment, endpoint: any BrowserMediaSessionCommandEndpoint) {
        invalidate(endpoint: endpoint, owner: owner)
    }

    func invalidate(endpoint: any BrowserMediaSessionCommandEndpoint) { invalidate(endpoint: endpoint, owner: nil) }

    private func invalidate(endpoint: any BrowserMediaSessionCommandEndpoint, owner: BrowserTabRuntimeAssignment?) {
        let endpointID = ObjectIdentifier(endpoint)
        let matching = endpointsByID.compactMap { id, weakEndpoint -> BrowserMediaSessionID? in
            if let owner, ownersByID[id] != owner { return nil }
            guard let existing = weakEndpoint.value, ObjectIdentifier(existing) == endpointID else { return nil }
            return id
        }
        if let owner, !publishedOwners.contains(owner), !ownersByID.values.contains(owner) {
            ownerSlots[owner] = nil
        }
        if heardTabIDs.count > Self.maximumHeardTabIDs { pruneInactiveTracking() }
        guard !matching.isEmpty else { return }
        for id in matching { retire(id) }
        publishIfChanged()
    }

    /// Whether the tab's page has a published media session, without registering observation.
    func hasSession(for owner: BrowserTabRuntimeAssignment) -> Bool {
        snapshotsByID.values.contains { $0.owner == owner }
    }

    /// The tab's published session, observing only that tab's slot.
    func session(of owner: BrowserTabRuntimeAssignment) -> BrowserMediaSessionSnapshot? {
        slot(for: owner).read()
        return snapshotsByID.values.first { $0.owner == owner }
    }

    private func slot(for owner: BrowserTabRuntimeAssignment) -> ObservedSlot {
        if let existing = ownerSlots[owner] { return existing }
        if ownerSlots.count >= Self.maximumOwnerSlots { pruneInactiveTracking() }
        let created = ObservedSlot()
        ownerSlots[owner] = created
        return created
    }

    func setMuted(_ muted: Bool, of owner: BrowserTabRuntimeAssignment) {
        if let session = session(of: owner) { setMuted(muted, session) }
    }

    /// Muting targets page media elements directly, so it applies to any session with observed playback.
    private func setMuted(_ muted: Bool, _ snapshot: BrowserMediaSessionSnapshot) {
        guard snapshot.playbackState != .none, let endpoint = endpointsByID[snapshot.id]?.value else { return }
        endpoint.setMediaSessionMuted(muted, documentIdentifier: snapshot.id.documentIdentifier)
    }

    private func retire(_ id: BrowserMediaSessionID) {
        clearTracking(id)
        retiredIDs.insert(id)
    }

    private func clearTracking(_ id: BrowserMediaSessionID) {
        (snapshotsByID[id], endpointsByID[id], ownersByID[id], ordinalByID[id]) = (nil, nil, nil, nil)
        dismissedIDs.remove(id)
    }

    private func recordSequence(_ sequence: UInt64, for id: BrowserMediaSessionID, evictingOldest requested: Int) {
        if lastSequenceByID[id] == nil { sequenceOrder.append(id) }
        lastSequenceByID[id] = sequence
        let overflow = min(requested, max(sequenceOrder.count - 1, 0))
        guard overflow > 0 else { return }
        for expiredID in sequenceOrder.prefix(overflow) {
            lastSequenceByID[expiredID] = nil
            retiredIDs.remove(expiredID)
            if snapshotsByID[expiredID] == nil { clearTracking(expiredID) }
        }
        sequenceOrder.removeFirst(overflow)
    }

    /// Publishes sessions in the core's `media.arbitrate` order, falling back to existing order plus arrivals.
    private func publishIfChanged() {
        let current = Array(snapshotsByID.values)
        let next =
            MediaSessionOrder.arbitration(of: current)?.order
            ?? {
                let placed = sessions.compactMap { snapshotsByID[$0.id] }
                let placedIDs = Set(placed.map(\.id))
                let arrivals = current.filter { !placedIDs.contains($0.id) }
                    .sorted { $0.orderingOrdinal < $1.orderingOrdinal }
                return placed + arrivals
            }()
        if next != sessions {
            let oldByOwner = Dictionary(sessions.map { ($0.owner, $0) }, uniquingKeysWith: { first, _ in first })
            let newByOwner = Dictionary(next.map { ($0.owner, $0) }, uniquingKeysWith: { first, _ in first })
            let allOwners = publishedOwners.union(newByOwner.keys)
            sessions = next
            publishedOwners = Set(newByOwner.keys)
            for owner in allOwners where oldByOwner[owner] != newByOwner[owner] { ownerSlots[owner]?.announce() }
        }
        for session in next where session.playbackState != .none && !session.isMuted {
            let tabID = session.owner.tabID
            if !heardTabIDs.contains(tabID), silences?(tabID) == true { setMuted(true, session) }
        }
    }

    /// Lets tab `tabID` play with sound, now that the person has it.
    func hear(_ tabID: UUID) {
        if heardTabIDs.count >= Self.maximumHeardTabIDs { pruneInactiveTracking() }
        guard silences?(tabID) == true, heardTabIDs.insert(tabID).inserted else { return }
        for session in sessions where session.owner.tabID == tabID { setMuted(false, session) }
    }
}

extension BrowserMediaSessionStore: BrowserMediaSessionDispositionPerformer {
    func retireSession(_ report: BrowserMediaSessionReport) {
        retire(report.id)
        publishIfChanged()
    }

    func clearSession(_ report: BrowserMediaSessionReport) {
        snapshotsByID[report.id] = nil
        publishIfChanged()
    }

    func publishSession(_ report: BrowserMediaSessionReport) {
        let id = report.id
        let event = report.event
        let decision = report.decision
        if decision.supersedesTabSiblings {
            for supersededID in ownersByID.keys where supersededID.tabID == report.owner.tabID && supersededID != id {
                retire(supersededID)
            }
        }
        guard let ordinal = decision.ordinal else { return }
        ordinalByID[id] = ordinal
        nextOrdinal = decision.nextOrdinal
        if decision.clearsDismissal { dismissedIDs.remove(id) }
        let ownerTitle = BrowserMediaSessionPageEventDecoder.boundedString(
            report.fallbackTitle, maximum: BrowserMediaSessionPageEventDecoder.maximumTextLength)
        let artwork = event.playbackState == .playing ? event.artworkData : nil
        snapshotsByID[id] = BrowserMediaSessionSnapshot(
            id: id, owner: report.owner, ownerTitle: ownerTitle,
            title: event.title, artist: event.artist, album: event.album, artworkData: artwork,
            playbackState: event.playbackState, isAudible: event.isAudible, isMuted: event.isMuted,
            availableActions: event.availableActions, orderingOrdinal: ordinal)
        publishIfChanged()
    }
}
