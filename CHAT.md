# Direct history v1 — proposed Answer Desk contract

[chat-v1.json](Sources/DeskCore/chat-v1.json) is the executable example. Each key
starting with / is a paired GET target. Return its **body** as JSON and its
**status** as the HTTP status, not the wrapper. The error-* keys are example
responses, not endpoints. No chat service or credentials needed for the sample.

## Scope before pagination

Answer Desk hosts the adapter; the app never reads homes or runs channel tools.
Opt in per home and bind the session to one human. Recheck identity, enabled
employee and history permission on every request. A paired inbox alone isn't
permission. Use existing local session security, no redirects, no-store, no
message bodies or credentials in logs. Treat names and text as plain data.

Project **each** row first: authenticated direct human → employee or employee
→ that human alone, across connectors. Omit shared/group, peer, mismatched,
unverified and ambiguous records. Omit private metadata, paths, secrets and
references to hidden rows. Only then group, derive titles, count, sort or page.
A matching thread ID isn't permission. In the fixture, imagine Slack and email
both supply thread 7: distinct opaque handles even for the same employee.
A group message on Slack 7 and a peer reply to b must change nothing in any
response. Preserve explicitly linked direct replies across transports. Give
each unthreaded root its own handle.

## Responses

- /api/v1/chat/employees: all enabled employees including empty homes (Ash).
  route: configured or unavailable for delivery to this human. A configured
  route is not proof of delivery. No implicit local route.
- /api/v1/chat/{employee}/threads: latest visible activity first. channel labels
  the originating connector. Use a safe fallback title for untitled threads.
- /api/v1/chat/{employee}/threads/{thread}: newest first. direction is human
  or employee; channel labels this row's provenance. UTC ISO timestamps.
  parent is a visible same-thread row ID or null. kind: message, question,
  approval or attachment. Show placeholders for media, never raw paths.
  Questions stay in the inbox flow; approvals stay on the web.
  receipt: accepted (stored, not processed), pending, delivered (confirmed by
  route, not necessarily read), failed or unavailable. With no route, report
  unavailable, never delivered. Reading does not claim, ack or mark read.
  Durable sole-route delivery needs separate explicit opt-in and engine work.

All return path (without query), cursor (echo requested older or null), older
(next token or null), rows (0–100; empty only at end). Stable unique IDs
within each collection. IDs and cursors use 1–256 ASCII letters, digits, _
or -. Treat them as opaque. Append ?older={token} for the next page. Bind
tokens to scope, collection and snapshot; no cursor loops or repeated rows.
Tie-break deterministically. If a new message arrives after b, h1 still
returns a. Reopening starts a fresh snapshot. Never preserve access after
revocation; reject stale snapshots rather than emitting mixed pages.

Errors: 401 expire session, 403 feature disabled, 404 absent **or** wrong
scope (including foreign handles/cursors), 409 restart expired snapshot,
503 temporarily unavailable. Status drives UI; don't render server diagnostics.
A legacy 404 doesn't imply the inbox is down. On live integration, clear
history on scope loss, disconnect or expiry, discard stale responses, and
test with two sessions. This offline phase only exercises the projection
consumer, not server authorization, refresh races, delivery or writes.
