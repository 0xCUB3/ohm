import Foundation
import Observation

/// A set whose membership is observed element by element. Reading whether it
/// holds one element observes only that element's slot, so a change notifies
/// only the readers of the elements that joined or left: a window showing
/// another tab redraws the two rows it concerns and no list, and a lookup in
/// an `ObservedList` redraws only when its own record joins or leaves. Every
/// membership is stored before it is announced; see
/// `BrowserStoreFirstObservable`.
@MainActor
final class ObservedSet<Element: Hashable> {
    // MARK: - Variables

    /// The members. Reading them observes nothing.
    private(set) var members: Set<Element> = []
    /// A slot for each element that was read or joined, made the first time
    /// either happens, so a reader hears when an element it read joins later.
    private var slots: [Element: ObservedSlot] = [:]

    // MARK: - Initializers

    init(_ members: Set<Element> = []) {
        self.members = members
    }

    // MARK: - Actions - Reading

    /// Whether the set holds `element`. Reading it observes only whether
    /// `element` joins or leaves, and answers from the stored membership, so
    /// a reader told of one element's change reads every other one's too.
    func contains(_ element: Element) -> Bool {
        slot(element).read()
        return members.contains(element)
    }

    // MARK: - Actions - Changes

    func insert(_ element: Element) {
        update(joining: [element], leaving: [])
    }

    func remove(_ element: Element) {
        update(joining: [], leaving: [element])
    }

    /// Takes a whole new membership, announcing only the elements that joined
    /// or left.
    func replace(with newMembers: Set<Element>) {
        update(joining: newMembers.subtracting(members), leaving: members.subtracting(newMembers))
    }

    /// The `joining` elements join and the `leaving` ones leave; one named in
    /// both ends up a member. Every membership is stored before any is
    /// announced, and only an element whose membership changes is announced.
    func update(joining: some Sequence<Element>, leaving: some Sequence<Element>) {
        let joining = Set(joining)
        var changed: [Element] = []
        for element in leaving where !joining.contains(element) && members.remove(element) != nil {
            changed.append(element)
        }
        for element in joining where members.insert(element).inserted { changed.append(element) }
        for element in changed { slots[element]?.announce() }
    }

    private func slot(_ element: Element) -> ObservedSlot {
        if let slot = slots[element] { return slot }
        let slot = ObservedSlot()
        slots[element] = slot
        return slot
    }
}

/// One thing observed on its own, whose value its owner keeps. It is no
/// generic type, nor inside one: Swift makes a generic type's key path anew at
/// every read, which took an eighth of the time the app spent on its views.
@MainActor
@Observable
final class ObservedSlot {
    private var value: Void { () }

    func read() { access(keyPath: \.value) }

    func announce() { withMutation(keyPath: \.value) {} }
}
