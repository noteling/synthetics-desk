/// Session-local change markers, not a server read receipt or count.
struct ReplyDots {
    private var known = Set<String>()
    private var latest = [String: String]()
    private(set) var unread = Set<String>()
    // Read before the slower people list mentioned them.
    private var seen = [String: Set<String>]()

    mutating func refresh(_ people: [ChatEmployee]) {
        let ids = Set(people.map(\.id))
        unread.formIntersection(ids)
        latest = latest.filter { ids.contains($0.key) }
        seen = seen.filter { ids.contains($0.key) }
        var missing = Set<String>()
        for person in people {
            let id = person.id
            // Nothing was read, so nothing changed. Someone never read before has no baseline yet.
            if person.unreachable {
                if !known.contains(id) { missing.insert(id) }
                continue
            }
            if let marker = person.latest_reply_id {
                if seen[id]?.contains(marker) == true {
                    unread.remove(id)
                } else if known.contains(id), latest[id] != marker {
                    unread.insert(id)
                }
            } else {
                unread.remove(id)
            }
            latest[id] = person.latest_reply_id
        }
        known = ids.subtracting(missing)
    }

    func hasSeen(_ id: String, reply: String) -> Bool { seen[id]?.contains(reply) == true }

    /// `earlier` are the replies above this one: a late list may still name one of them.
    mutating func viewed(_ id: String, reply: String, earlier: [String] = [], active: Bool, visible: Bool) {
        guard active, visible else { return }
        seen[id, default: []].formUnion(earlier + [reply])
        if let marker = latest[id], hasSeen(id, reply: marker) { unread.remove(id) }
    }
}
