import Foundation
import Observation

/// An ordered list of read-model objects, one per record identity. A change
/// updates the object that holds a record in place, so only the observers of
/// the fields that changed hear of it. The list itself announces two things
/// apart: each record's membership, when that record joins or leaves, and its
/// order, which `models` reads and which a membership change also changes. A
/// lookup observes only its own record's membership, so a tab that opens or
/// closes never redraws a view that looked up another. Each is stored before
/// it is announced, so a view that renders during the announcement reads the
/// new list; see `BrowserStoreFirstObservable`.
@MainActor
final class ObservedList<Model: ObservedModel & Identifiable>
where Model.ID == UUID, Model.Value: Identifiable, Model.Value.ID == UUID {
    // MARK: - Variables

    /// The objects, in order. Reading them observes the list's order and
    /// membership.
    var models: [Model] {
        arrangement.read()
        return modelsStorage
    }
    private var modelsStorage: [Model] = []
    /// The objects by identity, observed by no one.
    private var byID: [UUID: Model] = [:]
    /// The list's order and membership as one, for those who read `models`.
    private let arrangement = ObservedSlot()
    /// Which records the list holds, each observed on its own.
    private var membership: [UUID: ObservedSlot] = [:]

    /// The records, in order. Reading them observes every field of every object.
    var values: [Model.Value] { models.map(\.value) }

    // MARK: - Initializers

    init(_ values: [Model.Value]) {
        byID.reserveCapacity(values.count)
        modelsStorage.reserveCapacity(values.count)
        for value in values {
            if let held = byID[value.id] {
                held.update(value)
                modelsStorage.append(held)
            } else {
                let model = Model(value)
                byID[value.id] = model
                modelsStorage.append(model)
            }
        }
    }

    // MARK: - Actions - Reading

    /// The object that holds the record with this identity, or nil when the
    /// list holds none. Reading it observes only whether that record joins or
    /// leaves: neither the list's order nor any other record's membership.
    func model(_ id: UUID) -> Model? {
        if let slot = membership[id] {
            slot.read()
        } else {
            let slot = ObservedSlot()
            membership[id] = slot
            slot.read()
        }
        return byID[id]
    }

    func contains(_ id: UUID) -> Bool {
        model(id) != nil
    }

    /// Batch bookkeeping must not create observation slots for absent records
    /// in every Space it checks, particularly just after a tab has closed.
    func holdsWithoutObservation(_ id: UUID) -> Bool {
        byID[id] != nil
    }

    // MARK: - Actions - Changes

    /// Applies one change the way the core's list changes read: the `removed`
    /// records are gone, each `updated` record replaces the one with its
    /// identity where it stands or goes after the others when it is new, and
    /// `order`, when present, names every record in its new order. The list
    /// stores its new order and membership before it announces either.
    func apply(updated: [Model.Value], removed: [UUID], order: [UUID]?) {
        // Finish updates that can notify field readers before altering membership.
        // A metadata-only change never copies the index or the ordered list.
        let gone = Set(removed)
        var additions: [Model.Value] = []
        for value in updated {
            if let model = byID[value.id], !gone.contains(value.id) {
                model.update(value)
            } else {
                additions.append(value)
            }
        }
        if additions.isEmpty, removed.isEmpty, order == nil { return }

        var changed = Set<UUID>()
        for id in removed where byID.removeValue(forKey: id) != nil { changed.insert(id) }
        if !changed.isEmpty {
            if changed.count == 1, modelsStorage.last?.id == changed.first {
                modelsStorage.removeLast()
            } else {
                modelsStorage.removeAll { gone.contains($0.id) }
            }
        }
        for value in additions {
            if let model = byID[value.id] {
                model.update(value)
                continue
            }
            let model = Model(value)
            byID[value.id] = model
            modelsStorage.append(model)
            changed.insert(value.id)
        }
        let reordered = order.map { !modelsStorage.lazy.map(\.id).elementsEqual($0) } ?? false
        if reordered, let order {
            let kept = Set(order)
            for model in modelsStorage where !kept.contains(model.id) {
                byID[model.id] = nil
                changed.insert(model.id)
            }
            modelsStorage = order.compactMap { byID[$0] }
        }
        for id in changed { membership.removeValue(forKey: id)?.announce() }
        if !changed.isEmpty || reordered { arrangement.announce() }
    }

    /// Takes a whole new list, keeping the object of every record it still holds.
    func replace(with values: [Model.Value]) {
        apply(updated: values, removed: [], order: values.map(\.id))
    }
}
