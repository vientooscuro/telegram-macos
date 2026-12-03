public enum NoError: Error {}
public final class Signal<T, E: Error> { public init() {} }
public final class ValuePromise<T> {
    public init(_ value: T, ignoreRepeated: Bool) {}
    public func get() -> Signal<T, NoError> { Signal() }
    public func set(_ value: T) {}
}
