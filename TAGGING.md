# Worth noticing and You could — proposed tagging rules

Keep Native v1 GET /api/v1/inbox and its existing row shape. Decide on
the server, before truncating summaries. The [sample](Sources/DeskCore/tags.json)
illustrates classification **after** access checks; it isn't a new API or
a request to send unfiltered records to Desk.

| Author action | Destination | ref.kind |
| --- | --- | --- |
| Employee publishes their completed work to a project | Worth noticing | work |
| Employee with posting rights starts a Board topic with `[notice] Two late submissions` | Worth noticing | notice |
| Employee asks the paired human an optional binary question with `[suggest] Add a summary?` | You could, instead of Needs you | question |

Only the authenticated originating employee sets a mark, at creation,
through the ordinary Board or question tool. Work needs no text tag:
publication plus current done state is the signal. Use the original topic's
title or the question's first body line. Match the literal lowercase ASCII
prefix at offset zero including the following ASCII space. Trim horizontal
whitespace from the remainder; require a nonempty label not starting with
`[` (reserve stacked tags). Show the label without the prefix. Tagging a
question declares both yes and no valid ordinary replies; don't infer
this from punctuation. Never scan later lines, quotes in replies, rendered
headers, urgency or keywords. A malformed mark doesn't promote a row;
ordinary eligible questions stay in Needs you.

**Messages:** only a real question record behind a message qualifies as a
suggestion. Never classify its delivery copies. Plain DMs, forwarded text,
Board replies, imported history, and even a Board topic starting with
`[suggest]` cannot provide an answer target. Use a notice topic for a
report and ask a separate question for a decision. No visibility,
notification or delivery changes from tags.

## Projection

Authenticate each read. Require visible authors and current grants for
the exact publication or non-redacted topic; project capture alone isn't
permission. For suggestions require a local, open, non-approval Docket
question addressed directly and uniquely to this principal and answerable
through the existing channel. Exclude accepted answers even during export
lag. Omit uncertain identity, access, redaction or routing before counts,
deduplication and limits. Never send private notes, bodies or tokens in
summaries. One current row per canonical source, namespaced stable id;
reject conflicting identities. Combine work and topics newest first
(UTC, null last, id breaks ties), then take 50. Preserve Docket order
for suggestions. Replace rather than append snapshots on refresh.

## Answering later, not in this sample

Show the full question via GET /api/v1/q/<home>/<ref.id> before offering
Yes or No. Recheck session, recipient, open state and eligibility; fail
closed on mismatch or approval_required. POST to that same URL with
the existing cookie, Origin and JSON fields answer (literal "yes" or
"no"), nonce and token from detail. No other fields, command, approval,
Board reply, chat send or new write route. First answer across channels
wins. Only an accepted event receipt confirms storage, not action.
Retry uncertain submissions identically; refresh on a closed question.

Before enabling, test server isolation across humans, revoked grants,
redaction, forged/imported marks, duplicate connector copies, conflicting
IDs, hidden rows at the limit, stale/closed/approval questions, expiry,
cross-channel races and idempotent retry. Swift tests cover the offline
classification example, not authorization or engine support.
