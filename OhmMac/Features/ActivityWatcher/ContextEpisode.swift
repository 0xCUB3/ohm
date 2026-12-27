import Foundation
import OhmMemory

/// A stretch of a day spent on one thing, put together from the entries the history already has.
///
/// Nothing about it is stored, and no model reads anything. It goes by when things were seen and what their titles and
/// addresses share. Its title and summary name windows, pages, apps and websites, and never quote what was written,
/// copied, received or said, so they can be on screen while the person shares it.
struct ContextEpisode: Identifiable, Equatable, Sendable {
    // MARK: - Types

    /// What two moments have in common when they belong together.
    private enum Topic: Hashable {
        case website(String)
        case address(String)
        case folder(String)
        case app(String)
        case container(String)
    }

    /// Where something was seen: a website, or else an app.
    private struct Place: Hashable {
        let host: String?
        let app: ActivityApp

        var id: String { host ?? app.id }
    }

    /// An entry with what its title and address say, worked out once.
    private struct Reading {
        let entry: ContextEntry
        let place: Place
        let placeName: String
        /// The part of the title that changes from one page or window to the next.
        let subject: String?
        /// The parts it shares with others from the same place: a project, a repository, a channel.
        let containers: [String]
        let topics: [Topic]
        let weight: Double

        var isViewed: Bool { entry.kind == .webPage || entry.kind == .nativeApp }
    }

    /// A time an entry was in use. One the person came back to much later has two.
    private struct Moment {
        let id: String
        let start: Date
        let end: Date
        let reading: Reading
    }

    /// An episode while it is put together.
    private struct Stretch {
        // MARK: - Variables

        private(set) var moments: [Moment]
        private(set) var end: Date
        private(set) var notices: [ContextEntry] = []
        private var topicWeights: [Topic: Double] = [:]
        private var weight = 0.0

        var start: Date { moments[0].start }

        // MARK: - Initializers

        init(_ first: Moment) {
            (moments, end) = ([], first.end)
            add(first)
        }

        // MARK: - Actions - Growing

        /// Whether the first of `next` still belongs here. The ones after it tell a glance at something else from a
        /// move to it.
        func continues(with next: ArraySlice<Moment>) -> Bool {
            guard let moment = next.first else { return false }
            let gap = moment.start.timeIntervalSince(end)
            let span = moment.start.timeIntervalSince(start)
            if gap >= ContextEpisode.quietGap || span >= ContextEpisode.longestSpan { return false }
            if isAbout(moment) { return true }
            if gap >= ContextEpisode.topicGap { return false }
            return span < ContextEpisode.settledSpan
                || next.dropFirst().contains {
                    $0.start.timeIntervalSince(moment.end) < ContextEpisode.quietGap && isAbout($0)
                }
        }

        /// Whether `moment` is on a topic that makes up a good part of this. A glance at something else doesn't.
        private func isAbout(_ moment: Moment) -> Bool {
            moment.reading.topics.contains { (topicWeights[$0] ?? 0) * 3 >= weight }
        }

        mutating func add(_ moment: Moment) {
            let isNew = !moments.contains { $0.reading.entry.id == moment.reading.entry.id }
            moments.append(moment)
            end = max(end, moment.end)
            guard isNew else { return }
            weight += moment.reading.weight
            for topic in moment.reading.topics { topicWeights[topic, default: 0] += moment.reading.weight }
        }

        mutating func attach(_ notice: ContextEntry) { notices.append(notice) }
    }

    // MARK: - Static Variables

    /// Nothing seen for this long ends an episode, and also makes something seen again a second visit.
    private static let quietGap: TimeInterval = 15 * 60
    /// A shorter pause ends one only when something else follows.
    private static let topicGap: TimeInterval = 5 * 60
    /// From here on an episode ends once the person moved on to something else.
    private static let settledSpan: TimeInterval = 10 * 60
    private static let longestSpan: TimeInterval = 45 * 60
    /// How many moments decide whether the person moved on.
    private static let lookahead = 3
    /// How many titles or places a sentence names, and how much of a title.
    private static let namedCount = 2
    private static let longestQuote = 60
    private static let separators: Set<Unicode.Scalar> = ["-", "–", "—", "|", "·"]
    private static let kindWeights: [ContextCaptureKind: Double] = [
        .meetingAudio: 6, .draftInput: 4, .webPage: 2, .nativeApp: 2, .selection: 2, .clipboard: 1, .notification: 0,
    ]

    // MARK: - Variables

    /// Stays the same while the episode goes on, since it comes from what the episode began with.
    let id: String
    let start: Date
    let end: Date
    let title: String
    let summary: String
    /// The most used first.
    let apps: [ActivityApp]
    /// The latest first.
    let entries: [ContextEntry]

    /// What a person can ask about it.
    var question: String {
        let day = start.formatted(date: .abbreviated, time: .omitted)
        let (from, to) = (
            start.formatted(date: .omitted, time: .shortened), end.formatted(date: .omitted, time: .shortened)
        )
        return String(
            localized: "Using my Context Awareness history, what was I working on from \(from) to \(to) on \(day)?")
    }

    // MARK: - Initializers

    private init(_ stretch: Stretch) {
        var seen: Set<ContextEntry.ID> = []
        let readings = stretch.moments.reversed().map(\.reading).filter { seen.insert($0.entry.id).inserted }
        let (start, end) = (stretch.start, stretch.end)
        id = stretch.moments[0].id
        (self.start, self.end) = (start, end)
        title = Self.title(of: readings)
        summary = Self.summary(of: readings, noticeCount: stretch.notices.count)
        apps = Self.ranked(readings) { $0.entry.app }.map(\.key)
        entries = (readings.map(\.entry) + stretch.notices).sorted {
            Self.date(of: $0, from: start, to: end) > Self.date(of: $1, from: start, to: end)
        }
    }

    // MARK: - Actions - Making

    /// The episodes of `day`, the latest first. The same entries always make the same ones.
    nonisolated static func make(from entries: [ContextEntry], day: DateInterval) -> [ContextEpisode] {
        let moments = readings(of: entries.filter { $0.kind != .notification })
            .flatMap { moments(of: $0, in: day) }
            .sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }
        var stretches: [Stretch] = []
        for (index, moment) in moments.enumerated() {
            if stretches.last?.continues(with: moments[index...].prefix(lookahead)) == true {
                stretches[stretches.count - 1].add(moment)
            } else {
                stretches.append(Stretch(moment))
            }
        }
        // A notification comes by itself, so it belongs to what the person did then and is never a reason for more.
        for notice in entries where notice.kind == .notification {
            let covering = stretches.lastIndex { $0.start <= notice.lastSeenAt && notice.lastSeenAt <= $0.end }
            if let covering { stretches[covering].attach(notice) }
        }
        return stretches.reversed().map(ContextEpisode.init)
    }

    @concurrent
    nonisolated static func makeInBackground(
        from entries: [ContextEntry], day: DateInterval
    ) async -> [ContextEpisode] {
        make(from: entries, day: day)
    }

    private static func moments(of reading: Reading, in day: DateInterval) -> [Moment] {
        let entry = reading.entry
        let (first, last) = (entry.capturedAt, entry.lastSeenAt)
        let key =
            switch entry.id {
            case .revision(let id): "revision-\(id)"
            case .legacy(let id): "legacy-\(id)"
            }
        func contains(_ date: Date) -> Bool { day.start <= date && date < day.end }
        func latest(from start: Date) -> Moment {
            Moment(id: key + "-latest", start: start, end: last, reading: reading)
        }
        guard contains(first), first <= last else { return contains(last) ? [latest(from: last)] : [] }
        guard contains(last) else { return [Moment(id: key, start: first, end: first, reading: reading)] }
        let span = last.timeIntervalSince(first)
        // A meeting or a long read was on all the while, and isn't something the person came back to.
        if span < quietGap || entry.dwellSeconds * 2 >= span {
            return [Moment(id: key, start: first, end: last, reading: reading)]
        }
        return [Moment(id: key, start: first, end: first, reading: reading), latest(from: last)]
    }

    /// When `entry` was seen in this episode. One seen again later says when that was itself.
    func date(of entry: ContextEntry) -> Date { Self.date(of: entry, from: start, to: end) }

    private static func date(of entry: ContextEntry, from start: Date, to end: Date) -> Date {
        entry.lastSeenAt <= end ? entry.lastSeenAt : max(start, entry.capturedAt)
    }

    // MARK: - Actions - Reading Titles

    private static func readings(of entries: [ContextEntry]) -> [Reading] {
        var titles: Set<String> = []
        var titleCounts: [String: [String: Int]] = [:]
        var siteNames: [String: String] = [:]
        var browsers: Set<String> = []
        let parsed = entries.map { entry in
            let place = Place(host: ActivitySubject(entry).host, app: entry.app)
            if place.host != nil { browsers.insert(entry.app.id) }
            var parts: [String] = []
            for segment in segments(of: entry.title) {
                if let host = place.host, names(segment, host: host) {
                    siteNames[host] = siteNames[host].map { min($0, segment) } ?? segment
                } else if entry.app == .current || !isSame(segment, entry.app.name) {
                    parts.append(segment)
                }
            }
            if titles.insert("\(place.id)\n\(parts.joined(separator: "\n"))").inserted {
                for part in Set(parts) { titleCounts[place.id, default: [:]][part, default: 0] += 1 }
            }
            return (entry: entry, place: place, parts: parts)
        }
        return parsed.map { entry, place, parts in
            let containers = parts.filter { titleCounts[place.id]?[$0] ?? 0 > 1 }
            var topics = containers.map { Topic.container($0.lowercased()) }
            if let host = place.host {
                topics.append(.website(host))
            } else if let url = entry.url {
                topics.append(.address(url))
            } else if !browsers.contains(entry.app.id) {
                topics.append(.app(entry.app.id))
            }
            if let slash = entry.documentPath?.lastIndex(of: "/"), let path = entry.documentPath {
                topics.append(.folder(String(path[..<slash])))
            }
            let weight =
                (kindWeights[entry.kind] ?? 0) + min(max(0, entry.dwellSeconds), 300) / 60
                + log2(Double(max(1, entry.seenCount)))
            return Reading(
                entry: entry, place: place, placeName: place.host.map { siteNames[$0] ?? $0 } ?? entry.app.name,
                subject: parts.first { !containers.contains($0) }, containers: containers, topics: topics,
                weight: weight)
        }
    }

    /// The parts of `title` between its separators, without counts of unread items.
    private static func segments(of title: String) -> [String] {
        let scalars = title.unicodeScalars
        var parts: [String] = []
        var start = scalars.startIndex
        func add(upTo end: String.Index) {
            let part = withoutCount(scalars[start..<end])
            if !part.isEmpty { parts.append(part) }
        }
        for mark in scalars.indices where separators.contains(scalars[mark]) && mark > start {
            let next = scalars.index(after: mark)
            guard scalars[scalars.index(before: mark)].properties.isWhitespace,
                next < scalars.endIndex, scalars[next].properties.isWhitespace
            else { continue }
            add(upTo: mark)
            start = next
        }
        add(upTo: scalars.endIndex)
        return parts
    }

    /// `part` trimmed, and without a number in parentheses before or after it.
    private static func withoutCount(_ part: Substring.UnicodeScalarView) -> String {
        func isCount(_ inside: Substring) -> Bool {
            !inside.isEmpty && inside.allSatisfy { $0.isNumber || $0 == "+" }
        }
        var text = Substring(part).trimmingCharacters(in: .whitespaces)[...]
        if text.first == "(", let close = text.firstIndex(of: ")"), isCount(text[..<close].dropFirst()) {
            text = text[text.index(after: close)...]
        }
        if text.last == ")", let open = text.lastIndex(of: "("), isCount(text[open...].dropFirst().dropLast()) {
            text = text[..<open]
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func isSame(_ first: String, _ second: String) -> Bool {
        first.compare(second, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// Whether `segment` only says which website this is, as “GitHub” does on github.com.
    private static func names(_ segment: String, host: String) -> Bool {
        let labels = host.split(separator: ".")
        let words = segment.lowercased().split(separator: " ")
        return labels.contains(Substring(words.joined())) || words.allSatisfy(labels.contains)
    }

    // MARK: - Actions - Wording

    /// What `key` finds in `readings`, the heaviest first.
    private static func ranked<Key: Hashable>(
        _ readings: [Reading], by key: (Reading) -> Key?
    ) -> [(key: Key, weight: Double)] {
        var weights: [Key: (weight: Double, order: Int)] = [:]
        for (order, reading) in readings.enumerated() {
            if let key = key(reading) { weights[key, default: (0, order)].weight += reading.weight }
        }
        return weights.sorted { ($1.value.weight, $0.value.order) < ($0.value.weight, $1.value.order) }
            .map { ($0.key, $0.value.weight) }
    }

    private static func title(of readings: [Reading]) -> String {
        if let meeting = readings.first(where: { $0.entry.kind == .meetingAudio }) {
            return meeting.entry.app == .microphone
                ? String(localized: "Meeting") : String(localized: "Meeting in \(meeting.placeName)")
        }
        let weight = readings.reduce(0) { $0 + $1.weight }
        if let subject = ranked(readings, by: \.subject).first, subject.weight * 2 >= weight { return subject.key }
        let containers = Set(readings.flatMap(\.containers)).map { container in
            let shared = readings.filter { $0.containers.contains(container) }
            return (
                name: container, weight: shared.reduce(0) { $0 + $1.weight },
                subjects: Set(shared.compactMap(\.subject)).count
            )
        }
        let main = containers.filter { $0.subjects > 1 && $0.weight * 5 >= weight * 2 }
            .max { ($0.weight, $0.subjects, $1.name) < ($1.weight, $1.subjects, $0.name) }
        if let main { return main.name }
        let drafts = readings.filter { $0.entry.kind == .draftInput }
        if drafts.reduce(0, { $0 + $1.weight }) * 2 >= weight, let place = ranked(drafts, by: \.placeName).first {
            return String(localized: "Writing in \(place.key)")
        }
        return ranked(readings, by: \.placeName).prefix(namedCount).map(\.key).formatted(.list(type: .and))
    }

    /// What was looked at most, and what else was done, in words the entries bear out. A meeting comes first.
    private static func summary(of readings: [Reading], noticeCount: Int) -> String {
        let viewed = readings.filter(\.isViewed)
        let main = ranked(viewed, by: \.place).first?.key
        func places(_ kind: ContextCaptureKind) -> String? { names(of: readings.filter { $0.entry.kind == kind }) }
        let copies = readings.count { $0.entry.kind == .clipboard }
        let hasMeeting = readings.contains { $0.entry.kind == .meetingAudio }
        let others = [
            hasMeeting ? String(localized: "recorded a meeting") : nil,
            places(.draftInput).map { String(localized: "drafted in \($0)") },
            places(.selection).map { String(localized: "selected text in \($0)") },
            copies == 0
                ? nil : copies == 1 ? String(localized: "copied 1 item") : String(localized: "copied \(copies) items"),
            names(of: viewed.filter { $0.place != main }).map { String(localized: "viewed \($0)") },
            noticeCount == 0
                ? nil
                : noticeCount == 1
                    ? String(localized: "received 1 notification")
                    : String(localized: "received \(noticeCount) notifications"),
        ].compactMap(\.self).formatted(.list(type: .and))
        let rest = others.isEmpty ? nil : others.prefix(1).localizedUppercase + others.dropFirst() + "."
        let look = main.map { place in sentence(on: place, viewed.filter { $0.place == place }) }
        return (hasMeeting ? [rest, look] : [look, rest]).compactMap(\.self).joined(separator: " ")
    }

    private static func names(of readings: [Reading]) -> String? {
        let names = ranked(readings, by: \.placeName).prefix(namedCount).map(\.key)
        return names.isEmpty ? nil : names.formatted(.list(type: .and))
    }

    private static func sentence(on place: Place, _ readings: [Reading]) -> String {
        let subjects = ranked(readings, by: \.subject).map(\.key)
        guard !subjects.isEmpty else { return String(localized: "Viewed \(place.host ?? place.app.name).") }
        let quoted = subjects.prefix(namedCount).map { subject in
            let short = subject.count > longestQuote ? subject.prefix(longestQuote - 1) + "…" : subject
            return String(localized: "“\(short)”")
        }.formatted(.list(type: .and))
        let seen =
            place.host.map { String(localized: "Viewed \(quoted) on \($0)") }
            ?? String(localized: "Viewed \(quoted) in \(place.app.name)")
        let more = subjects.count - namedCount
        if more <= 0 { return seen + "." }
        guard place.host != nil else { return String(localized: "\(seen), plus \(more) more.") }
        return more == 1
            ? String(localized: "\(seen), plus 1 other page.")
            : String(localized: "\(seen), plus \(more) other pages.")
    }
}
