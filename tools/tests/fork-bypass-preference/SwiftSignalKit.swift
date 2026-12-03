public enum NoError: Error {}
public final class Signal<T, E: Error> {
    private let observe: (@escaping (T) -> Void) -> Void
    public init(_ observe: @escaping (@escaping (T) -> Void) -> Void) { self.observe = observe }
    public func start(next: @escaping (T) -> Void) { observe(next) }
}
public final class ValuePromise<T: Equatable> {
    private var value: T
    private let ignoreRepeated: Bool
    private var observers: [(T) -> Void] = []
    public init(_ value: T, ignoreRepeated: Bool) { self.value = value; self.ignoreRepeated = ignoreRepeated }
    public func get() -> Signal<T, NoError> {
        Signal { observer in self.observers.append(observer); observer(self.value) }
    }
    public func set(_ value: T) {
        guard !ignoreRepeated || value != self.value else { return }
        self.value = value
        observers.forEach { $0(value) }
    }
}
