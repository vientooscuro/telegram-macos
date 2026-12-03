public enum NoError: Error {}
public final class Disposable {
    private let action: () -> Void
    public init(_ action: @escaping () -> Void = {}) { self.action = action }
    public func dispose() { action() }
}
public final class Signal<T, E: Error> {
    private let subscribe: (@escaping (T) -> Void) -> Disposable
    public init(_ subscribe: @escaping (@escaping (T) -> Void) -> Disposable = { _ in Disposable() }) { self.subscribe = subscribe }
    public func start(next: @escaping (T) -> Void) -> Disposable { subscribe(next) }
}
public final class ValuePromise<T> {
    private var value: T
    private var observers: [Int: (T) -> Void] = [:]
    private var nextId = 0
    public init(_ value: T, ignoreRepeated: Bool) { self.value = value }
    public func get() -> Signal<T, NoError> {
        Signal { observer in
            let id = self.nextId
            self.nextId += 1
            self.observers[id] = observer
            observer(self.value)
            return Disposable { self.observers.removeValue(forKey: id) }
        }
    }
    public func set(_ value: T) {
        self.value = value
        for observer in observers.values { observer(value) }
    }
}
infix operator |> : AdditionPrecedence
public func |> <T, U>(value: T, function: (T) -> U) -> U { function(value) }
public func deliverOnMainQueue<T, E>(_ signal: Signal<T, E>) -> Signal<T, E> { signal }
public func map<T, E, R>(_ transform: @escaping (T) -> R) -> (Signal<T, E>) -> Signal<R, E> {
    { signal in Signal { observer in signal.start { observer(transform($0)) } } }
}
public func distinctUntilChanged<T: Equatable, E>(_ signal: Signal<T, E>) -> Signal<T, E> {
    Signal { observer in
        var previous: T?
        return signal.start { value in
            if previous != value { previous = value; observer(value) }
        }
    }
}
