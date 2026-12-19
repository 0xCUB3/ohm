import Foundation
import Observation

/// One piece of information that can be placed onto a row of an Ask sidebar thread card.
enum AskSidebarRowItem: String, Codable, Hashable, CaseIterable, Sendable, Identifiable {
    case title
    case workspace
    case host
    case provider
    case statusTime
    case spacer

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: String(localized: "Title")
        case .workspace: String(localized: "Folder / Site")
        case .host: String(localized: "Mac")
        case .provider: String(localized: "Agent")
        case .statusTime: String(localized: "Status & Time")
        case .spacer: String(localized: "Spacer")
        }
    }

    var symbol: String {
        switch self {
        case .title: "text.alignleft"
        case .workspace: "folder"
        case .host: "desktopcomputer"
        case .provider: "cpu"
        case .statusTime: "clock"
        case .spacer: "arrow.left.and.right"
        }
    }

    /// Whether the item can be hidden in the `Hidden` tray.
    var canHide: Bool { self != .title }

    /// Whether the item supports switching between wide (icon + label) and compact (icon-only) form.
    var supportsCompact: Bool { self == .workspace || self == .host }
}

/// One placed item inside a sidebar thread row slot.
struct AskSidebarRowToken: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let item: AskSidebarRowItem
    var compact: Bool

    init(id: String? = nil, item: AskSidebarRowItem, compact: Bool = false) {
        self.id = id ?? item.rawValue
        self.item = item
        self.compact = item.supportsCompact ? compact : false
    }
}

/// Which row of a sidebar thread card a token lives on (or `hidden` to omit it).
enum AskSidebarRowSlot: String, CaseIterable, Identifiable, Sendable {
    case top
    case middle
    case bottom
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .top: String(localized: "Top")
        case .middle: String(localized: "Middle")
        case .bottom: String(localized: "Bottom")
        case .hidden: String(localized: "Hidden")
        }
    }

    var isVisibleLine: Bool { self != .hidden }
    static let visibleLines: [AskSidebarRowSlot] = [.top, .middle, .bottom]
}

/// Curated presets for quick one-click selection in Settings.
enum AskSidebarRowPreset: String, CaseIterable, Identifiable, Sendable {
    case standard
    case compact
    case minimal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: String(localized: "Default")
        case .compact: String(localized: "Compact")
        case .minimal: String(localized: "Minimal")
        }
    }

    var layout: AskSidebarRowLayout {
        switch self {
        case .standard:
            AskSidebarRowLayout(
                top: [
                    AskSidebarRowToken(item: .workspace),
                    AskSidebarRowToken(id: "spacer-top", item: .spacer),
                    AskSidebarRowToken(item: .statusTime),
                ],
                middle: [
                    AskSidebarRowToken(item: .title)
                ],
                bottom: [
                    AskSidebarRowToken(item: .host),
                    AskSidebarRowToken(id: "spacer-bottom", item: .spacer),
                    AskSidebarRowToken(item: .provider),
                ],
                hidden: [],
                uniformHeight: false,
                titleWraps: false,
                workingShelfEnabled: true
            )
        case .compact:
            AskSidebarRowLayout(
                top: [
                    AskSidebarRowToken(item: .title)
                ],
                middle: [],
                bottom: [
                    AskSidebarRowToken(item: .workspace),
                    AskSidebarRowToken(item: .statusTime),
                    AskSidebarRowToken(id: "spacer-bottom", item: .spacer),
                    AskSidebarRowToken(item: .host, compact: true),
                    AskSidebarRowToken(item: .provider),
                ],
                hidden: [],
                uniformHeight: false,
                titleWraps: false,
                workingShelfEnabled: true
            )
        case .minimal:
            AskSidebarRowLayout(
                top: [
                    AskSidebarRowToken(item: .title),
                    AskSidebarRowToken(id: "spacer-top", item: .spacer),
                    AskSidebarRowToken(item: .statusTime),
                ],
                middle: [],
                bottom: [],
                hidden: [
                    AskSidebarRowToken(item: .workspace),
                    AskSidebarRowToken(item: .host),
                    AskSidebarRowToken(item: .provider),
                ],
                uniformHeight: false,
                titleWraps: false,
                workingShelfEnabled: true
            )
        }
    }
}

/// Customizable layout for Ask sidebar thread cards, inspired by T3 Code's
/// `sidebarRowLayout` with a native SwiftUI representation.
struct AskSidebarRowLayout: Codable, Equatable, Sendable {
    var top: [AskSidebarRowToken]
    var middle: [AskSidebarRowToken]
    var bottom: [AskSidebarRowToken]
    var hidden: [AskSidebarRowToken]
    /// When false, empty lines fold away cleanly; when true, every card keeps uniform row height.
    var uniformHeight: Bool
    /// When true, titles wrap up to two lines instead of truncating on a single line.
    var titleWraps: Bool
    /// Separates actively working threads (not waiting on input) into a collapsible Working shelf.
    var workingShelfEnabled: Bool

    static let `default` = AskSidebarRowPreset.standard.layout

    subscript(slot: AskSidebarRowSlot) -> [AskSidebarRowToken] {
        get {
            switch slot {
            case .top: top
            case .middle: middle
            case .bottom: bottom
            case .hidden: hidden
            }
        }
        set {
            switch slot {
            case .top: top = newValue
            case .middle: middle = newValue
            case .bottom: bottom = newValue
            case .hidden: hidden = newValue
            }
        }
    }

    /// Which built-in preset matches the row arrangement (ignoring `workingShelfEnabled`), or nil if customized.
    var matchingPreset: AskSidebarRowPreset? {
        AskSidebarRowPreset.allCases.first { preset in
            let p = preset.layout
            return top.map(\.item) == p.top.map(\.item)
                && top.map(\.compact) == p.top.map(\.compact)
                && middle.map(\.item) == p.middle.map(\.item)
                && middle.map(\.compact) == p.middle.map(\.compact)
                && bottom.map(\.item) == p.bottom.map(\.item)
                && bottom.map(\.compact) == p.bottom.map(\.compact)
                && uniformHeight == p.uniformHeight
                && titleWraps == p.titleWraps
        }
    }

    var isDefault: Bool {
        normalized() == Self.default.normalized()
    }

    /// Ensures `.title` is never hidden, every non-spacer item appears exactly once,
    /// and spacers never sit in `hidden` or pile up adjacently.
    func normalized() -> AskSidebarRowLayout {
        var copy = self
        var seen: Set<AskSidebarRowItem> = []
        var spacerIndex = 0

        func clean(_ tokens: [AskSidebarRowToken], allowSpacers: Bool, allowTitle: Bool) -> [AskSidebarRowToken] {
            var result: [AskSidebarRowToken] = []
            for raw in tokens {
                if raw.item == .spacer {
                    guard allowSpacers else { continue }
                    if result.last?.item == .spacer { continue }
                    spacerIndex += 1
                    result.append(AskSidebarRowToken(id: "spacer-\(spacerIndex)", item: .spacer))
                } else {
                    if raw.item == .title && !allowTitle { continue }
                    guard !seen.contains(raw.item) else { continue }
                    seen.insert(raw.item)
                    result.append(AskSidebarRowToken(id: raw.item.rawValue, item: raw.item, compact: raw.compact))
                }
            }
            return result
        }

        copy.top = clean(copy.top, allowSpacers: true, allowTitle: true)
        copy.middle = clean(copy.middle, allowSpacers: true, allowTitle: true)
        copy.bottom = clean(copy.bottom, allowSpacers: true, allowTitle: true)
        copy.hidden = clean(copy.hidden, allowSpacers: false, allowTitle: false)

        for item in AskSidebarRowItem.allCases where item != .spacer && !seen.contains(item) {
            if item == .title {
                copy.middle.insert(AskSidebarRowToken(item: .title), at: 0)
            } else {
                copy.hidden.append(AskSidebarRowToken(item: item))
            }
        }
        return copy
    }

    /// Moves token `tokenID` to `destination` at `index` (or appended when nil).
    func moving(tokenID: String, to destination: AskSidebarRowSlot, at index: Int? = nil) -> AskSidebarRowLayout {
        var copy = self
        var found: AskSidebarRowToken?
        for slot in AskSidebarRowSlot.allCases {
            if let existingIndex = copy[slot].firstIndex(where: { $0.id == tokenID }) {
                found = copy[slot].remove(at: existingIndex)
                break
            }
        }
        guard let token = found else { return self }
        if destination == .hidden && !token.item.canHide {
            return self
        }
        if destination == .hidden && token.item == .spacer {
            return copy.normalized()
        }
        var target = copy[destination]
        let clamped = min(max(0, index ?? target.count), target.count)
        target.insert(token, at: clamped)
        copy[destination] = target
        return copy.normalized()
    }

    /// Nudges `tokenID` left (`delta = -1`) or right (`delta = +1`) within its current slot.
    func nudging(tokenID: String, by delta: Int) -> AskSidebarRowLayout {
        var copy = self
        for slot in AskSidebarRowSlot.visibleLines {
            guard let index = copy[slot].firstIndex(where: { $0.id == tokenID }) else { continue }
            let next = index + delta
            guard copy[slot].indices.contains(next) else { return self }
            let token = copy[slot].remove(at: index)
            copy[slot].insert(token, at: next)
            return copy.normalized()
        }
        return self
    }

    func togglingCompact(tokenID: String) -> AskSidebarRowLayout {
        var copy = self
        for slot in AskSidebarRowSlot.allCases {
            if let index = copy[slot].firstIndex(where: { $0.id == tokenID }),
                copy[slot][index].item.supportsCompact
            {
                copy[slot][index].compact.toggle()
                return copy.normalized()
            }
        }
        return self
    }

    func addingSpacer(to slot: AskSidebarRowSlot) -> AskSidebarRowLayout {
        guard slot.isVisibleLine else { return self }
        var copy = self
        let id = "spacer-\(UUID().uuidString.prefix(6))"
        let insertIndex = max(0, copy[slot].count - 1)
        copy[slot].insert(AskSidebarRowToken(id: id, item: .spacer), at: insertIndex)
        return copy.normalized()
    }

    func removingSpacer(tokenID: String) -> AskSidebarRowLayout {
        var copy = self
        for slot in AskSidebarRowSlot.visibleLines {
            copy[slot].removeAll { $0.id == tokenID && $0.item == .spacer }
        }
        return copy.normalized()
    }

    func applying(preset: AskSidebarRowPreset) -> AskSidebarRowLayout {
        var next = preset.layout
        next.workingShelfEnabled = workingShelfEnabled
        return next.normalized()
    }
}

/// Shared observable store so Settings edits update every open Ask sidebar live.
@Observable
@MainActor
final class AskSidebarRowLayoutStore {
    static let shared = AskSidebarRowLayoutStore()
    private static let defaultsKey = "ohm.ask.sidebarRowLayout.v1"

    var layout: AskSidebarRowLayout {
        didSet {
            let normalized = layout.normalized()
            if normalized != layout {
                layout = normalized
                return
            }
            save(normalized)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
            let decoded = try? JSONDecoder().decode(AskSidebarRowLayout.self, from: data)
        {
            layout = decoded.normalized()
        } else {
            layout = .default
        }
    }

    func reset() {
        layout = .default
    }

    @ObservationIgnored private let defaults: UserDefaults

    private func save(_ value: AskSidebarRowLayout) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
