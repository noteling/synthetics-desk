# Blockers read contract (proposal for review)

Reuse Answer Desk Native v1 GET /api/v1/inbox, not another endpoint or a
Lookout scrape. [Fixture](Sources/DeskCore/blockers-v1.json) is the relevant
slice of one successful response, not an additional request. The detail view
is sample only. Existing paired summary and transport are unchanged.

* Authorize the session on each read. Project only waiting, non-routine work
  the paired principal may see. For the current local owner this means their
  authorized Lookout work scope; pairing alone must not grant a future
  non-owner access to all homes. For narrower scopes require an explicit
  readable publication and visible author; omit uncertain rows before any
  counts or grouping. Never send descriptions, notes, evidence, question
  content, worker health, or private dependency details.
* Follow docs/lookout.md Team waiting work, not Problems (operational
  failures) or just the first six Goals. One row per work, unique opaque
  id across homes, work ref, visible employee, home, title and optional
  project. Membership implies waiting. Only include visible waiting_for
  text (omit unsafe references), wake_at and distinct permitted recipients
  from linked open questions in on_whom. No guesses from free text. An
  empty array means no visible recipient, not proof nobody was asked.
* as_of is snapshot time. timestamp is not a wait start. Current since
  is null; only populate with an authoritative start of this continuous
  wait if tracked later. Times are UTC. A scheduled wake may coexist with
  a question; it is neither a due date nor proof the wait ended. Preserve
  wire order. Missing or lagging exports can make this list incomplete.
* No new actions. On future integration reuse the current inbox lifecycle,
  clear filters on replacement, never combine snapshots or sessions.
  Before enabling, server tests must cover denied/expired sessions,
  hidden rows and linked recipients (including revoked grants), omitted
  private fields, closed questions, routines, and stale projections.
  Offline Swift tests exercise presentation and shape, not authorization.
