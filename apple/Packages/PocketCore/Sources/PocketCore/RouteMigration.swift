import Foundation

/// Retiring a route refuses new calls while already submitted requests keep
/// their original response channel. The owner closes it only after they finish.
public final class TransportActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var retiring = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    public init() {}
    public func begin() throws {
        lock.lock(); defer { lock.unlock() }
        guard !retiring else { throw PocketError.staleConnection }
        count += 1
    }
    public func end() {
        lock.lock()
        count -= 1
        guard count == 0, !waiters.isEmpty else { lock.unlock(); return }
        let finished = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in finished { waiter.resume() }
    }
    /// Once the new route is in use, cancellation must still let old receipts arrive.
    public func drain() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            retiring = true
            if count == 0 {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
    public func retire() { lock.lock(); retiring = true; lock.unlock() }
    public var idle: Bool { lock.lock(); defer { lock.unlock() }; return count == 0 }
}

public enum DirectRoutePolicy {
    public static func eligible(enabled: Bool, online: Bool, route: String?, policy: String, capabilities: Set<String>) -> Bool {
        enabled && online && policy != "lan" && capabilities.contains("p2p.v1") && ["relay", "cloudflare"].contains(route ?? "")
    }
}
