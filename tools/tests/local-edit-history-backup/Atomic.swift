public final class Atomic<T> {
    private var value: T
    public init(value: T) { self.value = value }
    public func with<R>(_ f: (T) -> R) -> R { f(value) }
}
