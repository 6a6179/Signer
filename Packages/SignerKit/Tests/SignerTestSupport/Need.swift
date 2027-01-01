/// What a test cannot go on without. The testing library has the same, but only for test targets.
public struct Missing: Error {}

public func need<T>(_ value: T?) throws -> T {
    guard let value else { throw Missing() }
    return value
}
