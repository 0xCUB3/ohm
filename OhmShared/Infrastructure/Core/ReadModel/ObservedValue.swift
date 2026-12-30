/// A separate slot for each value. Reference storage lets a synchronous
/// observer read the new value while the setter is still announcing it.
@MainActor
@propertyWrapper
final class ObservedValue<Value: Equatable> {
    // MARK: - Variables

    private let slot = ObservedSlot()
    private var value: Value

    var wrappedValue: Value {
        get {
            slot.read()
            return value
        }
        set {
            guard value != newValue else { return }
            value = newValue
            slot.announce()
        }
    }

    // MARK: - Initializers

    init(wrappedValue: Value) {
        value = wrappedValue
    }
}
