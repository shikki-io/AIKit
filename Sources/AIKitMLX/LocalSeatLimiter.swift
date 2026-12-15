import Foundation

/// How many heavy on-device models may generate at once (BR-TL-08).
///
/// Four parallel 24B seats took the machine to 33.8 of 34.8 GB of swap (#2027): a resource limit, not a format one. A
/// request past the cap is REFUSED with a retry hint, never admitted to swap. Both numbers are injected so a bigger
/// machine can raise them.
actor LocalSeatLimiter {
    /// The process-wide default: one heavy model at a time.
    static let shared = LocalSeatLimiter()

    /// A model of at least this size holds a seat while it generates; a smaller one never competes for one.
    static let defaultHeavyBytes: Int64 = 8 * 1_024 * 1_024 * 1_024

    let capacity: Int
    let heavyBytes: Int64
    let retryAfter: Duration
    private var held = 0

    init(capacity: Int = 1, heavyBytes: Int64 = LocalSeatLimiter.defaultHeavyBytes, retryAfter: Duration = .seconds(30)) {
        self.capacity = capacity
        self.heavyBytes = heavyBytes
        self.retryAfter = retryAfter
    }

    /// Takes a seat for `model`, or returns `false` when the model is too small to need one.
    ///
    /// - Throws: ``MLXProviderError/seatBusy(model:capacity:retryAfterSeconds:)`` when every seat is taken.
    func acquire(model: String, sizeBytes: Int64) throws -> Bool {
        guard sizeBytes >= heavyBytes else { return false }
        guard held < capacity else {
            throw MLXProviderError.seatBusy(
                model: model, capacity: capacity, retryAfterSeconds: Int(retryAfter.components.seconds))
        }
        held += 1
        return true
    }

    func release() {
        held = max(0, held - 1)
    }
}
