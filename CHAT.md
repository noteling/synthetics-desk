# Direct history v1 — Answer Desk contract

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
references to hidden rows. Only then sort and page.
A matching thread ID isn't permission. Merge the human’s own direct messages
across connectors into one timeline per employee. A group message with a
matching provider thread or a peer reply to b must change nothing in any
response. Preserve explicitly linked direct replies across transports.

## Responses

- /api/v1/chat/employees: all enabled employees including empty homes (Ash).
  route: configured or unavailable for delivery to this human. A configured
  route is not proof of delivery. No implicit local route.
- /api/v1/chat/{employee}/timeline: newest first. direction is human
  or employee; channel labels this row's provenance. UTC ISO timestamps.
  parent is a visible same-thread row ID or null. kind: message, question,
  approval or attachment. Show placeholders for media, never raw paths.
  Questions and approvals stay in the inbox flow, never in a message row.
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
returns a then c. Reopening starts a fresh snapshot. Never preserve access after
revocation; reject stale snapshots rather than emitting mixed pages.

Errors: 401 expire session, 403 feature disabled, 404 absent **or** wrong
scope (including foreign handles/cursors), 409 restart expired snapshot,
503 temporarily unavailable. Status drives UI; don't render server diagnostics.
A legacy 404 doesn't imply the inbox is down. On live integration, clear
history on scope loss, disconnect or expiry, discard stale responses, and
test with two sessions. This offline phase only exercises the projection
consumer, not server authorization, refresh races, delivery or writes.

## Paired compose v1

This is the agreed wire contract, not a claim that the server or UI ships it.
Use the same loopback port and session cookie as pairing. Recheck scope and
compose permission on both calls. Employee route describes the reverse
direction only: unavailable does **not** disable compose. Sending a chat
does not answer a tracked question.

1. GET /api/v1/chat/{employee}/send immediately before each attempt.
   200 returns JSON with nonempty nonce and token strings; 403 disabled,
   404 unknown or out of scope. Never post without successful authorization.
2. POST to the same path with Origin equal to the loopback origin,
   Content-Type application/json, and exactly these fields:

       {"nonce":"example","token":"example","thread":null,"text":"Hello","request_id":"d5467782-925c-4fd0-80c4-b8d1d36a7ba9"}

   Desk starts each batch with thread null; never infer a destination from
   the newest visible connector or a provider thread.
   Preserve text exactly: nonblank, 1–8192 UTF-8 bytes, no NUL.
   The UUID belongs to this logical send. Scope idempotency to human,
   employee and UUID: identical thread and text return the original result
   even with fresh auth. Changed payload returns 409.
3. 200 returns e.g. {"thread":"t","id":"m","receipt":"accepted"}.
   Accepted means stored, not read. 400 invalid, 403 disabled or bad token,
   404 absent or out of scope. On either call 401 clears the whole session.

Show pending immediately. On POST network error, 5xx or malformed success
show unconfirmed. Retry only by explicit action, same UUID and payload,
with fresh authorization. A later refusal cannot disprove an earlier write.
Never replay across pairings. Clear retry authority immediately on validated acceptance.
Show pending and queued bubbles inline, scrolling to a new local send. Keep
a display-only accepted preview (text and filename, not file bytes) until
a matching human message ID arrives or chat
is cleared. Do not interpret a missing echo as permission to retry.
Serialize queued sends, using the returned thread for followers in the same
batch. A failure pauses only the messages to the same person; everyone else's
still go out. An identical retry accepted by the server resumes that person's
queue, and so does sending an edited copy, which takes the failed one's place.
Never offer Edit for an unconfirmed message. Delete or history reconciliation
leaves the next send on hold for manual confirmation. Human Desk history rows may include request_id (UUID)
for reconciliation when a receipt was lost. Poll the active employee’s
timeline every two seconds in foreground; refresh only that timeline
immediately after send. Select an employee before their timeline arrives:
show the header, their own draft and either their earlier loaded messages or
a loading state, never another employee’s messages. A repeated selection
doesn’t restart a read that is under way. Keep the last view during transient poll outages, not scope failures.
Merge new rows by ID through the previous newest row, preserving older
pages and their cursor. If four pages cannot bridge a burst, restart from
those fresh pages rather than display a gap. A complete response replaces
the collection. Explicit Refresh starts over.

## Needs you in chat

Poll the paired inbox separately every eight seconds in active Chat, skipping
exclusive operations and answer review. A unique answerable needs_you target
(home, ref.id) appears above its explicitly linked employee’s timeline.
The optional employee_id must match a chat employee ID. Old servers and
unlinked questions still use Admin: chat rows do not supply a home, and
display names aren't identifiers. An omitted pin becomes an unavailable
placeholder, not an answered question.

Review loads the full question and pauses navigation and chat submission
until closed. Yes/No insert editable text, never approve or send. Only a
tracked answer receipt removes the pin and confirms submission. A refused
POST (409) refreshes the inbox and keeps text to copy; an uncertain result
allows identical manual retry. Ordinary messages never
answer questions or approve anything. New employee messages observed on active timeline refresh
get a quiet inline badge until reopening; not a global unread count.
Alert actions are fixture-only in AnswerTests; no OS notifications.

### Answer on the card

Card flags from the inbox: `answer` (this may be answered here), `do` (offer
Done as well) and `approval` (see below; never answered as text). A missing flag means no.
GET /api/v1/chat/{employee}/answer for nonce and token, then POST exactly
`{nonce, token, question, text, done, request_id}` to the same path. With `done`
the text is an optional note. 200 `{question, receipt:"answered"}`: saved, and
the question is closed. 410: already answered or withdrawn, nothing saved.
After a lost connection send the identical request once more: that settles
whether it was saved and can't save it twice. Only then say it is uncertain,
and offer nothing but the same request again. Keep his text when a request
closes elsewhere. A card disappears only when the person's questions were read
("ok") and it isn't among them.

A saved answer is a timeline row with `answered`: `{title, done}`, the request it
answers. Its text is "Done" for a press without a note; the app shows only the line
then. Until that row is read the app shows its own copy, matched by request_id so
an answer never shows twice. The 0.3.0 service sends no such row: the copy
then stays until Desk quits or the connection ends. Turning `owner_questions` off
while Desk is open removes the service's rows but not the app's own copies: those
stay until the connection ends or chat access is refused. An answer given
elsewhere, such as Telegram, isn't shown.

### Approve on the card

An approval that can be decided here has `request`: `{id, action, answer_by}`.
Without it, show that Desk can't give it. GET
/api/v1/approval/{employee}/{question} right before each decision. If its
`request` isn't the card's `request.id`, approve nothing and read the inbox
again. To approve, ask the owner with Touch ID or the Mac password
(LocalAuthentication, `deviceOwnerAuthentication`, a new check each time) and
show `prompt` unchanged. Only a yes from the system sends anything. Decline asks
for nothing. POST exactly `{nonce, token, request, decision}` to the same path.
200 `{receipt, text}`: decided; show `text`. 409 with `message`: nothing was
approved; show it. After a lost connection repeat the identical bytes, as for an
answer. One prompt at a time.

## Activity and formatting

A separate foreground poll reloads as many employee pages as are open,
resting at least two seconds and at least as long as the read took. A slow
or failed one never delays the timeline or clears a status. Missing or null processing means idle. Otherwise the
employee row may include processing: {state: "queued" or "running",
started_at: null or UTC ISO8601, message_id: opaque ChatMessage.id}.
The engine scopes this to the paired human's own direct messages and clears
the signal on reply or run end. Show only activity, not the message ID.
Duration starts at running, not queued. Hide the typing line on a timeline
error.

A sidebar status needs both this list and the inbox, and is as old as the
older of the two, counted from request start. Mark it as old after 60
seconds instead of dropping it. Drop it if the inbox is refused (4xx). When
one employee’s own read fails, keep their last status, marked, for up to 60
seconds, then show it as unavailable. Undelivered messages (health "route")
don’t change the status; unshared questions are a note on it.

The composer sends the unchanged Markdown string. Both sides use the
same display subset: single-level bold, italic, inline and fenced code,
numbered and bullet lists. No HTML interpreter, link actions or image fetches.

### Owner typing (all-employee batch)

On a composer edit, Desk sends only a boolean, never draft text. Start
immediately, refresh on edits at most every two seconds, stop on clear,
submit, selection change or three seconds without edits. Hints are serial,
best effort and independent of the send queue. Stale starts are discarded.
Paired GET /api/v1/chat/employees/{id}/typing supplies a fresh nonce and
token per signal. POST the same path with Origin, Cookie, X-Desk-Nonce,
X-Desk-Token and application/json `{"typing":true}` or `{"typing":false}`
for 204. No retry; a 401 ends the pairing. Reply timing is server policy.

### Client delivery, not human read

Only employee message rows with explicit `display_ack:true` qualify. When
the message body intersects the active chat viewport, Desk gets a fresh
nonce and token from paired GET /api/v1/chat/{employee}/display. POST
to the same path with Cookie, Origin and JSON `{nonce,token,id}`. Only a
200 with matching id and receipt "delivered" confirms delivery. A 401
ends pairing; on 404 request a timeline refresh. No retry loop or resend.
A later display can try an unconfirmed receipt again. Polls, notifications
and local unread indicators alone never acknowledge delivery.

### Attach a file (paired DM only; requires attachment-capable engine)

Use the paperclip, drop one file on the composer, paste a file or PNG/JPEG,
or use the camera for a region screenshot. Capture requires Screen Recording;
cancel to keep the current draft. The private capture directory is removed
after capture, cancellation or validation failure. Check the preview before
sending. One attachment per message; another replaces it. An invalid selection
clears the attachment with an explanation. Add an optional caption in the
normal message field. Choose a nonempty regular file of any type up to
10 MiB with a short, plain filename. No upload on selection.

Desk checks PNG/JPEG, UTF-8 TXT/MD/CSV and PDF before declaring those
types, by the service's own rules: one frame per picture, a PDF version
like 1.7, no marks that change the reading direction in text. Other files,
including files that fail these local format checks, use application/octet-stream. They show a name and size, never an inline
preview. Generic files require a server supporting that MIME. A server
refusal is final for that send; Desk never retries under a different type.

Send queues an in-memory snapshot. GET /api/v1/chat/{employee}/attachments
for nonce and token, then POST raw bytes with X-Desk-Nonce, X-Desk-Token,
X-Desk-Upload-ID (UUID), X-Desk-Name (unpadded base64url), Origin and
content type/length. Check returned name, size, MIME, SHA-256 and handle
before including attachment_handle in /send. Explicit retry alone can
repeat staging with the same upload ID; after successful staging it reuses
the handle and original send request ID. Dismissing a failed attachment
discards the snapshot; keep your original.

Timeline rows may carry attachments: [metadata] (one item; same fields as
the upload response, but a separate read handle). Desk fetches committed
bytes from GET /api/v1/chat/{employee}/attachments/{handle} with the
current session. Only PNG/JPEG previews load automatically. Save As…
fetches again, checks current row and pairing, size, MIME, SHA-256 and
local file validation before asking for a destination. Generic downloads
stay opaque regardless of name or contents. Saving replaces the destination
with a private, non-executable file. Nothing auto-opens.
Missing or invalid media must not hide the message. A send with unknown
outcome can match the same employee's request_id while paired, including
an empty caption. Pairing loss discards the queue; check history after
reconnecting before resending anything. No automatic replay.

On a sent file, choose Remove… and confirm. Removal affects only the chat copy.
Copies in the employee’s workspace and files saved with Save As… remain.
Removal can’t undo what the employee already read or sent to the model.
Desk gets a fresh nonce and token from
GET /api/v1/chat/{employee}/remove and POSTs them with the timeline
handle (not an upload handle) as JSON to the same path. Only a 200
"removed" receipt replaces the file locally with “file removed” under
the caption, retaining the row ID. Desk then refreshes the chat. If
confirmation fails, reopen the conversation to check before trying again.

When an upload is refused, Desk explains the file size, type, or chat
storage limit without showing arbitrary server text. For an unknown
413 response it suggests both a smaller file and freeing space.
