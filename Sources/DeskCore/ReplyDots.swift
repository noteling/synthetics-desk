/// Session-local change markers, not a server read receipt or count.
struct ReplyDots {
    private var known = Set<String>()
    private var latest = [String: String]()
    private(set) var unread = Set<String>()

    mutating func refresh(_ people: [ChatEmployee]) {
        let ids = Set(people.map(\.id))
        unread.formIntersection(ids)
        latest = latest.filter { ids.contains($0.key) }
        for person in people {
            let id = person.id
            if let marker = person.latest_reply_id {
                if known.contains(id), latest[id] != marker { unread.insert(id) }
            } else {
                unread.remove(id)
            }
            latest[id] = person.latest_reply_id
        }
        known = ids
    }

    mutating func viewed(_ id: String, reply: String, active: Bool, visible: Bool) {
        guard active, visible, latest[id] == reply else { return }
        unread.remove(id)
    }
}
