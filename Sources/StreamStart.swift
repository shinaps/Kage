import Foundation

// A disconnected capture queue can leave startCapture's completion pending.
// A structured task group would still wait for that operation on exit. Give
// only this attempt a deadline and let late completions finish harmlessly.
enum StreamStart {
    struct TimedOut: Error {}

    @MainActor
    static func wait(timeout: Duration = .seconds(1),
                     start: (@escaping @Sendable (Error?) -> Void) -> Void) async throws {
        try Task.checkCancellation()
        let (events, result) = AsyncThrowingStream<Void, Error>.makeStream()
        let deadline = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            result.finish(throwing: TimedOut())
        }
        defer { deadline.cancel() }
        start { error in result.finish(throwing: error) }
        for try await _ in events {}
        try Task.checkCancellation()
    }
}
