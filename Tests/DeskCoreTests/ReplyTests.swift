import Foundation
import Testing
@testable import DeskCore

struct ReplyTests {
    private let question = Question(question_id: "opaque", body: "When?", nonce: "n", token: "t")
    private let original = Data(#"{"nonce":"n", "answer":"yes","token":"t"}"#.utf8)

    @Test func answerBoundsAfterTrimming() throws {
        #expect(throws: Question.Validation.invalidLength) { try question.submission(answer: "  \n") }
        let limit = String(repeating: "é", count: 4096)
        let data = try question.submission(answer: " \(limit) ")
        #expect(!data.isEmpty)
        #expect(throws: Question.Validation.invalidLength) { try question.submission(answer: limit + "a") }
        #expect(throws: Question.Validation.requestTooLarge) {
            try question.submission(answer: String(repeating: "\u{1}", count: 8192))
        }
    }

    @Test func recovery() {
        for (status, expected): (Int, Reply) in [
            (400, .invalid), (401, .pairAgain), (403, .forbidden),
            (404, .refresh), (409, .unconfirmed(original))
        ] {
            #expect(Reply(status: status, body: Data(), submitted: original) == expected)
        }
        let approval = Data(#"{"error":"approval_required"}"#.utf8)
        #expect(Reply(status: 409, body: approval, submitted: original) == .approvalRequired)
    }

    @Test func uncertainKeepsOriginalBytes() {
        for status in [nil, 503, 500, 302, 200] {
            for body in ["", "{}", #"{"status":"accepted","event_id":""}"#,
                         #"{"status":"processed","event_id":"id"}"#] {
                #expect(Reply(status: status, body: Data(body.utf8), submitted: original)
                        == .unconfirmed(original))
            }
        }
    }
}

extension ReplyTests {
    @Test func changedTextIsNotAClosedQuestion() {
        let changed = Data(#"{"error":"conflict"}"#.utf8)
        let closed = Data(#"{"error":"not_open"}"#.utf8)
        let reply = Reply(status: 409, body: changed, submitted: original)
        #expect(reply != Reply(status: 409, body: closed, submitted: original))
        #expect(reply != .approvalRequired)
        #expect(Reply(status: 409, body: closed, submitted: original) == .refresh)
    }
}
