/// Pure decision policy. The provider must report missing separately from all
/// other errors and must provide an atomic add, not an update or upsert.
enum LibraryKeyResolution {
    enum Lookup { case valid([UInt8]), missing, unavailable }
    enum Insert { case added, duplicate, failed }

    /// A recovery action can only read an existing valid key, never generate one.
    static func existing(_ result: Lookup) -> [UInt8]? {
        guard case .valid(let key) = result, key.count == 32 else { return nil }
        return key
    }

    static func resolve(lookup: () -> Lookup, mayCreate: () -> Bool,
                        generate: () -> [UInt8]?, insert: ([UInt8]) -> Insert) -> [UInt8]? {
        switch lookup() {
        case .valid(let key): return key.count == 32 ? key : nil
        case .unavailable: return nil
        case .missing:
            guard mayCreate(), let key = generate(), key.count == 32 else { return nil }
            switch insert(key) {
            case .added: return key
            case .failed: return nil
            case .duplicate:
                // Another process won the creation race. Read its key; never
                // replace it or return the unsaved random bytes.
                guard case .valid(let winner) = lookup(), winner.count == 32 else { return nil }
                return winner
            }
        }
    }
}
