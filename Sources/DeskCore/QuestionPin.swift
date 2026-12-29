public struct QuestionPin: Identifiable {
    public struct ID: Hashable {
        let home, question: String

        init(_ row: Item) {
            home = row.home
            question = row.ref.id
        }
    }

    public let id: ID
    public let employee: String
    // No fresh binding: keep the placeholder, not the previous content.
    public fileprivate(set) var item: Item?
}

struct PinBoard {
    private(set) var rows = [QuestionPin]()
    private var accepted = Set<QuestionPin.ID>()

    mutating func accept(_ key: QuestionPin.ID) {
        accepted.insert(key)
        rows.removeAll { $0.id == key }
    }

    // Only the server knows the home -> authorized chat ID relationship.
    private func linkedEmployee(_ row: Item) -> String? {
        guard let employee = row.employee_id, valid(employee) else { return nil }
        return employee
    }

    mutating func update(_ inbox: Inbox?) {
        for index in rows.indices { rows[index].item = nil }
        guard let inbox else { return }
        // A person read in full who no longer lists it: answered or withdrawn, not unavailable.
        let read = Set(inbox.team?.members?.filter { $0.questions_state == "ok" }.map(\.employee_id) ?? [])
        let listed = Set((inbox.needs_you + inbox.you_could).map(QuestionPin.ID.init))
        rows.removeAll { read.contains($0.employee) && !listed.contains($0.id) }
        let targets = Dictionary(grouping: inbox.needs_you + inbox.you_could, by: QuestionPin.ID.init)
        var indices = Dictionary(uniqueKeysWithValues: rows.indices.map { (rows[$0].id, $0) })
        for row in inbox.needs_you {
            let key = QuestionPin.ID(row)
            guard row.validQuestionTarget, targets[key]?.count == 1, !accepted.contains(key),
                  let employee = linkedEmployee(row) else { continue }
            let pin = QuestionPin(id: key, employee: employee, item: row)
            if let index = indices[key] {
                rows[index] = pin
            } else {
                indices[key] = rows.count
                rows.append(pin)
            }
        }
    }
}
