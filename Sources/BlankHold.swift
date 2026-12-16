import Foundation

/// Missing capture metadata carries no area measurement. Allow two 50 ms samples
/// to reacquire a page during a Space transition before clearing the shade.
/// Repeated blanks must not hold a dark desktop under a full shade forever.
@MainActor
final class BlankHold {
    static let duration = Duration.milliseconds(100)
    private var deadline: Task<Void, Never>?

    func begin(onExpiry: @escaping @MainActor () -> Void) {
        guard deadline == nil else { return }
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: Self.duration) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.deadline = nil
            onExpiry()
        }
    }

    func cancel() {
        deadline?.cancel()
        deadline = nil
    }
}
