# Protected Desk A / read-only contract 1 (proposal, not enabled)

Separate protected distribution. No HTTP, cookies, persistent sessions, legacy
fallback, writes, answers, actions, imports from homes or delivery side effects.
Even history is unverified text. Screen control of an open Desk remains a risk.

## Installer → service

Trusted local setup provisions a dedicated non-login UID, system LaunchDaemon,
immutable hardened releases/resources and launch configuration under protected
ancestors. Provision opposite executable path, effective UID and exact allowed
cdhashes by architecture independently for Desk, setup and native service.
Require the OS peer code requirement before XPC activation and inspect live
message identity on both sides before disclosure. No PID lookup, debug builds,
employee-controlled configuration or Python interpreter as service identity.

Installer independently provisions broker and protected consumer with matching
installation, generation (fresh on every policy change), owner, and unique
(home, employee) pairs. IDs are nonempty opaque ASCII strings, max 256 bytes;
home is a stable ID, never a path. Explicit owner if ambiguous. Stop all old
writers, quarantine/drain pending effects, revoke legacy access, retire previous
pins and invalidate sessions before cutover. No hot policy editing. Missing,
invalid, stale or ambiguous inputs keep protected installs disconnected.

## Desk ↔ broker (native only)

Serialize transitions. Bind one random single-use challenge to the live
connection, verified peer, operation, installation, generation, exact assignment
and transaction; expire at 60 s continuous elapsed including sleep. Enrollment
only within a protected, admin-authorized setup transaction already bound to
that setup connection; verify proof against the exact submitted key and commit
that key and its wrapped blob together once, never grant a read on enrollment.
Open only for pinned Desk using the stored binding and a fresh proof (TOUCH.md).
Burn pending state on attempt. Authorize only that connection for <12 h from
verification. Revalidate scope and peer on every operation and before returning
data. Error, interruption, logout-all, restart or expiry ends authority; no
reconnection by handle. Never log proof material, identifiers or content.

## Broker ↔ protected engine consumer (proposed boundary for Linden)

One private inherited socketpair to an independently installed immutable
consumer child of the service, never a user endpoint. No descriptor inheritance
by other processes, user environment, mutable code or home DB access. One
request at a time. One frame each way: uint32 big-endian byte count (1…1048576)
then strict UTF-8 JSON object, exact keys/types, no duplicates or trailing
data. Close on error or 5 s elapsed; no automatic retry. No credential crosses.
Example request (all fields strings):

    {"v":"1","op":"history","request":"00000000-0000-4000-8000-000000000001","installation":"mac1","generation":"g1","owner":"o","home":"h","employee":"e"}

Reply echoes every field exactly plus either "status":"denied" alone or
"status":"ok" and "rows": an array of at most 100 objects with exactly
"direction" ("owner" or "employee") and "text" (plain string), oldest first
within latest page. Request is a fresh lowercase canonical UUID per read.
Broker derives scope from its current binding, never caller-provided owner or
path. Consumer independently checks current protected ownership and exact
assignment and serves only an isolated scoped projection; unavailable or
unverifiable source means denied, never an empty success. No trusted effects,
markup, attachments, cursors or implicit read receipts. Projection population
and access isolation require separate review; no shared writable authority.
