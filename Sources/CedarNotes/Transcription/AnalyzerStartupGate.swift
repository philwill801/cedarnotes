/// Caller serializes all access. During startup, preserve chunk order while
/// the pending queue drains; a late audio end is delivered after that queue.
struct AnalyzerStartupGate<Buffer> {
    enum AppendAction: Equatable { case buffered, forward, discard }
    enum NextBatch { case buffers([Buffer]), ready, finish, inactive }
    private enum Phase { case preparing, draining, ready, ended, stopped }

    private let capacity: Int
    private var phase: Phase = .preparing
    private var pending: [Buffer] = []
    private var inputEnded = false
    var isStopped: Bool { phase == .stopped }

    init(capacity: Int = 500) { self.capacity = max(1, capacity) }

    mutating func append(_ buffer: Buffer) -> AppendAction {
        guard !inputEnded else { return .discard }
        switch phase {
        case .preparing, .draining:
            pending.append(buffer)
            if pending.count > capacity { pending.removeFirst(pending.count - capacity) }
            return .buffered
        case .ready: return .forward
        case .ended, .stopped: return .discard
        }
    }

    mutating func activate() -> Bool {
        guard phase == .preparing else { return false }
        phase = .draining
        return true
    }

    mutating func nextBatch() -> NextBatch {
        guard phase == .draining else { return .inactive }
        if !pending.isEmpty {
            let batch = pending
            pending.removeAll()
            return .buffers(batch)
        }
        phase = inputEnded ? .ended : .ready
        return inputEnded ? .finish : .ready
    }

    /// True when an already-ready engine should finish now; a preparing or
    /// draining engine will signal finish from nextBatch instead.
    mutating func end() -> Bool {
        guard !inputEnded && phase != .stopped else { return false }
        inputEnded = true
        guard phase == .ready else { return false }
        phase = .ended
        return true
    }

    mutating func stop() {
        phase = .stopped
        pending.removeAll()
    }
}
