import CloudKit
import Foundation

/// A person's answer to an agent's question, on its way to the Mac by iCloud when the Mac can't be reached directly.
/// The device signs it with the key it was linked with, so being in the person's iCloud isn't enough to say yes.
struct AgentAnswer: Codable, Sendable {
    let questionID: UUID
    let isAllowed: Bool
    let deviceID: UUID
    var signature = Data()

    var signedWords: Data { Data("\(questionID.uuidString) \(isAllowed) \(deviceID.uuidString)".utf8) }
}

/// Carries runs from the Macs to an iPhone or iPad that is locked or has Ohm closed, through the person's own iCloud,
/// whose servers push each change. Ohm has no server in it, and needs no key.
///
/// Each Mac writes one record in each of two zones over and over. A change among the runs wakes Ohm quietly, to clear
/// what was seen and bring the Live Activity up to date. A change of a bell alerts and says nothing itself: the device
/// reads what it is about from the runs. The words are in encrypted values, which only the person's devices read.
///
/// The records are of a type sync already uses, so the container's production schema needs nothing new.
struct AgentRunCloud: Sendable {
    // MARK: - Types

    private enum Zone: String, CaseIterable {
        case runs = "AgentRuns"
        case bells = "AgentBells"
        case answers = "AgentAnswers"

        var id: CKRecordZone.ID { CKRecordZone.ID(zoneName: rawValue) }
    }

    // MARK: - Static Variables

    private static let recordType = "OhmSpace"
    private static let payload = "payload"

    // MARK: - Variables

    let containerID: String

    private var database: CKDatabase { CKContainer(identifier: containerID).privateCloudDatabase }

    // MARK: - Initializers

    /// Nil in a build that names no container.
    init?(bundle: Bundle = .main) {
        guard let id = bundle.object(forInfoDictionaryKey: "OhmCloudKitContainerIdentifier") as? String else {
            return nil
        }
        containerID = id
    }

    // MARK: - Actions - Runs

    /// Makes Mac `macID`'s runs the ones every device sees, batching any bell updates in the same request.
    func write(_ runs: [AgentRun], of macID: UUID, rings: Set<String>) async throws {
        var records = [try makeRecord(runs, named: macID.uuidString, in: .runs)]
        let routed = Set(runs.flatMap { $0.routedCallIDs ?? [] })
        let activeRings = rings.intersection(routed).sorted()
        if let call = activeRings.last {
            records.append(try makeRecord([call, UUID().uuidString], named: macID.uuidString, in: .bells))
        }
        try await save(records)
    }

    /// Every Mac's runs, as it last wrote them.
    func runs() async throws -> [AgentRun] { try await reports().flatMap(\.runs) }

    /// What each Mac last wrote. One that wrote nothing, or nothing this version can read, isn't among them, which is
    /// not the same as one that says it has no runs.
    func reports() async throws -> [AgentRunReport] {
        do {
            let changes = try await database.recordZoneChanges(inZoneWith: Zone.runs.id, since: nil)
            return changes.modificationResultsByID.values.compactMap { try? $0.get().record }.compactMap { record in
                guard let macID = UUID(uuidString: record.recordID.recordName),
                    let runs = Self.value([AgentRun].self, of: record)
                else { return nil }
                return AgentRunReport(macID: macID, runs: runs, writtenAt: record.modificationDate ?? .distantPast)
            }
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
            return []
        }
    }

    /// Has iCloud push this device every change: runs quietly, and bells with an alert the notice extension words.
    func subscribe() async throws {
        _ = try await database.modifyRecordZones(
            saving: Zone.allCases.map { CKRecordZone(zoneID: $0.id) }, deleting: [])
        let runs = CKRecordZoneSubscription(zoneID: Zone.runs.id, subscriptionID: Zone.runs.rawValue)
        let quiet = CKSubscription.NotificationInfo()
        quiet.shouldSendContentAvailable = true
        runs.notificationInfo = quiet
        let bells = CKRecordZoneSubscription(zoneID: Zone.bells.id, subscriptionID: Zone.bells.rawValue)
        let alert = CKSubscription.NotificationInfo()
        // What shows should the extension not get to the words in time.
        alert.alertBody = String(localized: "An agent has something for you.")
        alert.soundName = "default"
        alert.shouldSendMutableContent = true
        alert.shouldSendContentAvailable = true
        bells.notificationInfo = alert
        _ = try await database.modifySubscriptions(saving: [runs, bells], deleting: [])
    }

    // MARK: - Actions - Answers

    func send(_ answer: AgentAnswer) async throws {
        try await save(answer, named: answer.questionID.uuidString, in: .answers)
    }

    /// The answers that came for `questions`, which are gone once read.
    func takeAnswers(to questions: [UUID]) async throws -> [AgentAnswer] {
        let ids = questions.map { CKRecord.ID(recordName: $0.uuidString, zoneID: Zone.answers.id) }
        let found = try await database.records(for: ids).values.compactMap { try? $0.get() }
        guard !found.isEmpty else { return [] }
        _ = try await database.modifyRecords(saving: [], deleting: found.map(\.recordID))
        return found.compactMap { Self.value(AgentAnswer.self, of: $0) }
    }

    // MARK: - Actions - Records

    private func makeRecord(_ value: some Encodable, named name: String, in zone: Zone) throws -> CKRecord {
        let record = CKRecord(
            recordType: Self.recordType, recordID: CKRecord.ID(recordName: name, zoneID: zone.id))
        record.encryptedValues[Self.payload] = try JSONEncoder().encode(value) as CKRecordValue
        return record
    }

    private func save(_ value: some Encodable, named name: String, in zone: Zone) async throws {
        try await save([try makeRecord(value, named: name, in: zone)])
    }

    /// Writes `records` over whatever is there, creating missing zones once on demand.
    private func save(_ records: [CKRecord]) async throws {
        do {
            try await modify(records)
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
            let zones = Array(Set(records.map(\.recordID.zoneID))).map(CKRecordZone.init(zoneID:))
            _ = try await database.modifyRecordZones(saving: zones, deleting: [])
            try await modify(records)
        }
    }

    private func modify(_ records: [CKRecord]) async throws {
        let saved = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys)
        for result in saved.saveResults.values { _ = try result.get() }
    }

    private static func value<Value: Decodable>(_ type: Value.Type, of record: CKRecord) -> Value? {
        (record.encryptedValues[payload] as? Data).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
