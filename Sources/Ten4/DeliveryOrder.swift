import Foundation

/// Reserve in release order. Recognition and polish can overlap, only paste waits.
final class DeliveryOrder {
    private var tail: Task<Void, Never>?
    struct Slot {
        let previous: Task<Void, Never>?
        let signal: AsyncStream<Void>.Continuation
        func wait() async { await previous?.value }
        func finish() { signal.finish() }
    }

    func reserve() -> Slot {
        let (stream, signal) = AsyncStream<Void>.makeStream()
        let slot = Slot(previous: tail, signal: signal)
        tail = Task {
            await slot.wait()
            for await _ in stream {}
        }
        return slot
    }
}
