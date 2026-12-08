import Foundation

// Minimal dependency-free assertion harness: Command Line Tools ships neither
// XCTest nor swift-testing.
enum TestState {
    nonisolated(unsafe) static var checks = 0
    nonisolated(unsafe) static var failures = 0
}

func expect(_ condition: Bool, _ message: @autoclosure () -> String = "",
            file: StaticString = #file, line: UInt = #line) {
    TestState.checks += 1
    if !condition {
        TestState.failures += 1
        FileHandle.standardError.write(Data("FAIL [\(file):\(line)] \(message())\n".utf8))
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                               file: StaticString = #file, line: UInt = #line) {
    expect(actual == expected,
           "\(message.isEmpty ? "" : message + " — ")got \(actual), expected \(expected)",
           file: file, line: line)
}

func suite(_ name: String, _ body: () throws -> Void) {
    do { try body() } catch {
        TestState.failures += 1
        FileHandle.standardError.write(Data("FAIL [\(name)] threw: \(error)\n".utf8))
    }
}

func asyncSuite(_ name: String, _ body: () async throws -> Void) async {
    do { try await body() } catch {
        TestState.failures += 1
        FileHandle.standardError.write(Data("FAIL [\(name)] threw: \(error)\n".utf8))
    }
}

/// Polls `condition` until true or timeout; for checking async effects.
func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

/// Thread-safe collector for callbacks in async tests.
final class Collector<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [T] = []
    func add(_ item: T) { lock.lock(); _items.append(item); lock.unlock() }
    var items: [T] { lock.lock(); defer { lock.unlock() }; return _items }
}

func finishTests() -> Never {
    let passed = TestState.checks - TestState.failures
    print("\(passed)/\(TestState.checks) checks passed")
    exit(TestState.failures == 0 ? 0 : 1)
}
