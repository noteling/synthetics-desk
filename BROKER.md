# Protected Desk A / read-only contract 1 (agreed wire, not enabled)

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
installation, generation (fresh on every policy change), owner, and (home, employee)
pairs with homes and employees each unique. IDs are nonempty printable
ASCII strings (0x20–0x7e), max 256 bytes;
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

## Broker ↔ protected engine consumer (wire v1)

One private inherited AF_UNIX SOCK_STREAM socketpair (child fd 3) to an independently installed immutable
consumer child of the service, never a user endpoint. No descriptor inheritance
by other processes, user environment, mutable code or home DB access. One
child per read, one request at a time. One frame each way: uint32 big-endian byte count (1…1048576)
then strict UTF-8 JSON object, exact keys/types, no duplicates or trailing
data. Each sender must shutdown(write) after the frame; require EOF both
ways and clean child exit before display, all within one continuous 5 s
deadline from before spawn. Close on error or timeout; no automatic retry. No credential crosses.
Example request (all fields strings):

    {"v":"1","op":"history","request":"00000000-0000-4000-8000-000000000001","installation":"mac1","generation":"g1","owner":"o","home":"h","employee":"e"}

Reply echoes every field exactly plus either "status":"denied" alone or
"status":"ok" and "rows": an array of at most 100 objects with exactly
"direction" ("owner" or "employee") and "text" (plain string), oldest first
within the newest contiguous suffix fitting the frame and row limit. Deny
if even the newest row cannot fit. Request is a fresh lowercase canonical UUID per read.
Broker derives scope from its current binding, never caller-provided owner or
path. Consumer independently checks current protected ownership and exact
assignment and serves only an isolated scoped projection; unavailable or
unverifiable source means denied, never an empty success. No trusted effects,
markup, attachments, cursors or implicit read receipts. Projection population, freshness, revocation
and access isolation require separate review; no shared writable authority.

### Service process assumptions

HistoryChild is for a dedicated native service only, not a general child
launcher. Bootstrap must validate a fixed, installer-owned consumer executable
and dependencies under immutable ancestors before use. Only this serial queue
spawns and reaps, SIGCHLD default, standard descriptors open, no concurrent
fork or generic waiters. Child runs as service UID (therefore trusted as part
of the service), no descendants. No command line parameters beyond argv[0];
empty environment, working directory /, null stdio and close-by-default except
explicit file actions. Timeout rejects the reply; synchronous spawn or kernel
cleanup may take longer than the authorization window. No new reads while
cleanup blocks. ConsumerFixture is test-only, never a release consumer.

### InstallPath bootstrap constraint (not yet connected)

For the initial layout choose fixed absolute printable ASCII paths without
aliases. Walk from / using no-follow descriptors. Require root-owned ancestors
without group/other write or special bits, root-owned single-link regular
policy and executable files under the same restrictions, dedicated service
0700 state directory. Reject *any* extended ACL including deny-only ACLs;
do not modify an existing system directory to make it eligible. Installer
must independently check trusted local mounts, ownership enforcement,
dependencies/resources, private file creation, executable identity and the
actual chosen layout. Descriptor checks alone do not freeze content, attest
signing, or cover later path resolution by the loader: no updates, mounts,
namespace or policy changes while running. Stop and reprovision first.

Consumer is a standalone hardened Mach-O, not an interpreter, script or
bundle. Installer must check runtime flag, no entitlements and expected
cdhash per slice. Broker uses PeerPin.consumer() with the protected consumer
pin before launch: checks real/effective UID, path chain, all architectures
against allowed hashes and native signing metadata. Offline tests sign
disposable copies of ConsumerFixture ad hoc; no identity or keychain needed.

### Message pins

PeerPin.verifiedHash returns the exact validated slice's cdhash, not the
first allowed hash. Match that against the transaction and binding. Require
canonical executable paths (e.g. /private/var, not /var); do not resolve
aliases provided by a client. SecCodeCreateWithXPCMessage uses the message
audit token; xpc_connection_get_euid is a connection-time check. Thus
provision only immutable peers that never transfer endpoints, exec other
images, or change credentials. The anonymousPeer regression exercises both
request and synchronous reply dictionaries in one hardened disposable process.
It does not test separate UIDs, a Mach service, launchd or installation.

### Desk connection lifecycle (offline core)

Allocate one BrokerConnection per accepted Desk connection, retaining the
current shared BrokerEpoch even before the first message. On logout-all revoke
the epoch, cancel existing transports and admit only new connections into a
new epoch. Serialize these operations with reads and reply submission. On
transport failure, invalid input or interruption invalidate the connection;
never replace its state on the same transport. Each operation supplies a
closure checking the original incoming message against the installed Desk pin.
Use independent protected policy, BindingStore.load and a checked consumer;
no requester-supplied paths or identity. Scope validation precedes Swift
string comparison (even non-ASCII input may compare equal to ASCII). A failed
check closes the session, including a failure after the consumer returns.
This core doesn't itself receive messages, rotate epochs or install policy.

### Desk request/reply dictionaries

Use one outstanding request at a time on a single connection. Every request
and success reply carries "op" (XPC uint64). No other keys except as listed:

| op | request | success reply |
| --- | --- | --- |
| 1 | — | key, wrapped, challenge |
| 2 | value (DER proof) | — |
| 3 | value (employee ID) | rows |
| 4 | — | — |

All fields except op and rows are XPC data, including IDs and row strings.
Rows is an XPC array of dictionaries each containing direction and text in
UTF-8 (length-delimited; preserve embedded NUL and empty text). Op 1 returns
the stored public key, wrapped blob and exact bytes to sign. Op 2 opens only
the issuing connection; op 3 reads history; op 4 requires an open session
and revokes the entire epoch. Errors close the connection without a payload.
Missing logout acknowledgement is inconclusive, never evidence of revocation.
Neither codec authenticates the transport. Do not interpret a reply before
verifying the broker's message pin; never send a proof on a new connection.

### Serial listener

BrokerListener owns the Desk epoch and peer table. Give start a fresh,
inactive listener exactly once and retain the listener throughout service.
A listener error retires all peers. A failed operation cancels that connection
without submitting even a partially populated reply. On successful logout
cancel siblings immediately, cancel the sender after its reply barrier and
use a fresh epoch for newly accepted peers. Serialization is at dispatch
time, not at client send time: this does not retract replies already
submitted, purge a client's display, or prevent fresh proofs. A blocked
consumer delays other operations including logout. The anonymous endpoint
test injects identity checks and a disposable software signer; it does not
demonstrate launchd connectivity, installation or actual biometric proof.

### Read service composition (offline)

BrokerService takes immutable installed scope, Desk and consumer pins and
the state directory. It requires distinct UIDs, paths and disjoint cdhash
sets for Desk and consumer. The consumer runs as the service, not the
owner. Before constructing the listener, check the Desk path, existing
binding, and consumer. Reopen protected state for each binding lookup and
validate the consumer before every spawn. This composition cannot enroll;
absent binding fails closed. Role validation is fixture-tested separately
from the filesystem and code validation. No launchd registration or installed
end-to-end service is exercised by those tests.

### Broker read policy v1

BrokerPolicy.load expects one fixed installer path, not a client parameter.
Root-owned file, max 65536 bytes, exact Swift JSONEncoder sortedKeys +
withoutEscapingSlashes UTF-8 (no newline). See installedPolicy for canonical
fixture. Top-level fields: consumer, desk, scope, state (absolute private
directory path), version (integer 1). Each pin has executable (absolute
path), hashes (distinct base64-encoded 20-byte cdhashes), uid (integer).
Scope has generation, installation, owner and pairs (ordered array of
employee/home objects, same order for enrollment). Do not generate from
user input, a binding, or consumer responses. Provision the opposite service
pin independently for clients. Policy loading alone does not authorize setup.

### DeskReadBroker executable (not installed)

System launchd MachServices key **com.synthetics.desk.read.v1**. Supply
argv[0] only. Fixed policy **/Library/Synthetics/Desk/broker.json**.
Use the dedicated service UID and the process assumptions above. A client
must target the system namespace (XPC_CONNECTION_MACH_SERVICE_PRIVILEGED),
arm the broker requirement before activation and verify every original
reply. No alternate address or command-line override. This executable has
no setup endpoint. The bootstrap fixture injects the startup callback;
it does not open a Mach service or exercise launchd. Do not install or
launch it as part of the existing Desk build.

### Client challenge gate (offline)

Before calling TouchSigner.open, verify the original reply's broker pin
and require Challenge.matches with the independently provisioned scope
and actual local Desk slice. Check domain, nonce width, exact Desk/key
and ordered length-prefixed scope bytes. Only the broker knows whether
a nonce is pending; the client cannot prove freshness from these bytes.
TouchSigner checks restored public key against the supplied key. Do
not sign enrollment challenges on this connection. This gate alone does
not verify the peer, implement transport or enable a UI.

### Setup retirement (offline; installer still required)

The installer must irrevocably spend the specific admin authorization
before releasing one connection-bound SetupGrant. Use a fresh random
32-byte transaction per decision. Never restore grants after restart,
reissue on timeout or allow another connection to claim the transaction.
After successful staging and close, BindingStore asks once for permission
to publish that exact grant and public key. Order cancellation and approval
on the installer queue. Cancellation first prevents approval; approval first
is irreversible but does not guarantee publication. The worker still checks
its live grant and deadline before exclusive rename. Missing reply or receipt
means unknown: fence the worker and reconcile protected state, never retry.

The synchronous callback is for offline decisions only. The suspended
path uses BrokerEnroll.stage instead of finish. On the serial worker queue,
retain one Pending and request approval for exactly its grant and publicKey
over the original verified installer channel. Never hold a lock or block
invalidation waiting for approval. Supply a denying synchronous callback.
Pending holds a duplicated directory descriptor, the original challenge
deadline, and the store (so avoid a cycle via its current callback).
Discard on denial, ambiguity or teardown; invalidate worker authorization
independently. Neither a challenge nor a setup echo authorizes publication.

Only on a matched affirmative reply, consume Pending via resume once.
It checks directory and current grant before entering a trusted local gate.
The gate must serialize worker liveness and original transaction deadline
with publication against invalidation: refuse without invoking its closure,
or invoke once under lock and return its result. Inside, recheck original
challenge expiry and exclusively rename; do not reacquire the worker lock
via current. No IPC in the gate. The worker gate, peer verification and
reply matching must be integrated separately before use. The read-only
broker explicitly denies publication.

BindingStore adds a second barrier in the protected directory. After
validation and before staging, create an exclusive spent marker named
by transaction digest, sync file and directory, and retain it even on
failure. A newly constructed store cannot publish using that transaction
again. Recheck authorization after staging. Require no extended ACL on
the directory, staged file and opened binding. This assumes a single
serialized service writer, no rollback or marker deletion, and local
filesystem support. It is not proof of power-loss durability or a
substitute for installer retirement. No installer handoff is wired yet.

### Read client transport (offline)

ClientChannel.connect requires an independently installed broker pin.
System namespace only. Verify every original reply and keep the same
broker slice. Terminate on any unsolicited event, overlap, malformed
reply, cancellation or timeout. No retry. A reply cannot establish
continued authorization: the session must observe ended, clear display
and discard late work, including during signing. Deadlines reject late
results but do not preempt synchronous Security calls. The anonymous
endpoint tests inject verification, not a live system service. This
transport does not select policy, enforce operation order, sign or
connect from the running app.

### Read session (offline)

ReadClient.connect takes the independently authorized local scope, actual
Desk slice hash and installed broker pin. It is internal, not wired to
launch. The caller still needs trusted policy loading, local code identity,
lifecycle stops and a reviewed read-only display. Never copy rows to a
persistent model. Clear on close and before each operation. A missing page
is not an empty history. No overlap, automatic reconnect or fallback.

One opening attempt: match challenge before signing, recheck after every
await, allow at most 60 continuous seconds through local signing and start
the 12-hour local display cap before sending proof. Broker independently
enforces its deadlines. Local stop does not dismiss an in-progress system
prompt. Late proof and history are discarded. A verified logout receipt
acknowledges the operation, not continued session validity. Remote revocation
cannot recall submitted data. Local clearing runs on the main actor on
observed termination or expiry; not instant during suspension, nor evidence
that the broker detects an idle policy change.

### DeskHistoryConsumer (offline, denied only)

Build separately with `swift build -c release --product DeskHistoryConsumer`.
The child shares only HistoryTransport (frame handling and JSON string scanner)
with the broker. It reads one request on fd 3, requires EOF, rejects malformed
input without a reply and returns an exact denial for valid requests. Its local
watchdog does not extend the broker deadline. No assignment loader, protected
writer or projection is connected; no history can be served. No broker launch
configuration, signing or installation is supplied by this build. Never install
a development build or substitute ConsumerFixture for a pinned executable.

### Worker-side setup binding (offline state only)

WorkerBind is per retired transaction, not a listener. Bootstrap the original
continuous deadline, private installer connection, expected slice hashes,
scope and transaction from independently trusted state. Check PeerPin on
each original dictionary before returning its hash. Never use a connection
description, PID, copied message or client-supplied hash as identity.

* propose returns a fresh nonce only to the provisional setup connection.
  Setup echoes it on its original authenticated installer channel.
* Only the installer can confirm over the private worker channel. Deliver
  the resulting enrollment challenge only to the retained setup connection.
* stage accepts the proof once on that same connection. Use a store with
  synchronous authorization disabled and current wired to the worker via
  weak capture. Keep the pinned directory open through all cleanup, including
  outstanding IO after invalidation. Send the returned grant and public key
  only on the original installer channel. This is NOT approval.
* Only on final affirmative installer response, call approve with its exact
  grant and public key. Never block a receive/invalidation queue waiting
  for authorization. Invalidate on either disconnect, cancellation, denial,
  malformed traffic or timeout. Invalidation before the publication lock
  wins; once publication wins, cancellation cannot roll it back. Reconcile
  uncertain publication via protected state; don't retry.

Offline scratch stores only. No endpoint, IPC adapter, real peer checks,
installer authority or activation. Plan for a separately provisioned non-root
installer with exact PeerPin; provisioning and cross-account communication
remain unverified. Do not relax the general pin.

### Independent consumer assignment (offline codec)

The trusted installer encodes the originally approved scope separately
as HistoryAssignment, not by extracting it from a broker file or request.
Canonical sorted JSON as above (65536 bytes max): only scope and integer
version 1. The pair array order matters. For readback, validate broker
policy first and call approved.verifies(consumer:broker:) with raw consumer
bytes and that validated service scope. A match only establishes scope
agreement, not authorization, file provenance, freshness or pin validity.
No path loader, installer, or activation here; the child still denies.

### Installer policy preparation (offline)

InstallPolicy takes the independently approved BrokerService (including
absolute paths, UIDs and release hashes). It builds both canonical files
and checks the broker decode under the intended service UID. Keep this
pair from the original approval for byte-for-byte readback of both files;
never regenerate it from installed state. Reject literal collisions between
the state and executable paths. This does not check filesystem aliases,
install paths, signatures, ownership, generation freshness or authorization.
No file writes, worker launch, enrollment or activation.

### Installer prompt lifetime (offline)

InstallDecision belongs to the installer, not the broker or setup client.
Construct once on the installer queue after independently validating the
release, generation, setup and Desk slices and pinning the setup connection.
Display the exact immutable service scope from this instance. Route only the
fresh local prompt callback to respond; invalidate on disconnect, changed
pins or cancellation. Keep the original continuous deadline. A transaction
is a record identifier, never authority.

A positive prompt starts retirement, not enrollment. Persist the transaction
exclusively in protected installer state and sync off queue. Return only
to that same ticket on the original queue; pass nil on error or uncertainty.
RetirementRecord.persist takes a copied transaction and a borrowed, independently
pinned installer directory FD (trusted installer UID, private 0700, ACL-free).
It exclusively creates an empty marker named by transaction digest, syncs the
file and directory, and returns an in-memory receipt for that transaction only.
A failed sync leaves the marker in place. Use the default sync in integration;
the override is for fault injection. Do not read markers as authority.
Only one successful finish may hand off immediately to the
worker bootstrap phase on that queue. Transfer cancellation tracking and
the original deadline with that transition. Never reconstruct from disk.
Scratch-tested only. Still requires trusted installer launch and path acquisition,
power-loss durability and rollback review, and reconciliation of possible
publication (below). No real prompt, worker bootstrap, IPC or activation.

### Installer side of worker binding (offline)

Retain the original pinned setup connection object in InstallDecision.
On successful retirement, bind the returned Bootstrap to one independently
provisioned private worker channel. Arm its separate worker pin before
activation. Call bindWorker only with that original connection and the
actual slice verified on its incoming hello. Never select the first caller;
a matching executable alone cannot prove the instance. Send the returned
immutable fields only to that worker in the same turn, including the
unchanged deadline (not a fresh timeout). Keep the object installer-local,
on the same serial queue. Tie both connections and cancellation to that
same decision until teardown. On invalidation, timeout or malformed input,
cancel the decision, close the private channel and fence the worker.
No blocking work or reentrant callbacks on this queue.

Pass the original setup connection and the hash independently verified on
its incoming message to echo. Forward the result immediately and once on
that transaction's private pinned worker channel. The worker must check
the nonce against its own provisional setup connection. A nil result burns
the attempt. confirmed means only that the installer accepted the echo and
has not observed cancellation or expiry; it establishes neither worker
acceptance nor final permission to publish. No IPC, launch, installer
identity provisioning or activation here.

### Installer publication intent (offline)

After echo, reverify the original incoming worker request, then call
Bootstrap.prepare with the original channel, actual slice, exact grant and
canonical public key. Independent worker proof and staging checks remain
mandatory. Never send wrapped key material to the installer.

Pass only Publication.intent to IO. Use persist in the same pinned installer
directory as retirement (default sync only). Keep the original descriptor
open throughout and do not close or replace a borrowed descriptor during
IO. Each write checks directory permissions and ACLs; intent also checks
device and inode against retirement before creating the file. This catches
a misdirected borrow, not a bad initial pin or namespace replacement.
Directory identity stays in memory only. The exclusive intent file is
versioned JSON of the transaction, scope, setup/Desk/worker slices and public
key. Never remove partial files or reconstruct receipts. A successful sync
of file and directory precedes any positive reply; it does not prove crash
durability. Return the in-memory receipt or nil to Publication.finish on
the original serial queue. Keep cancellation handling active during IO.
Submit an affirmative result immediately on its returned channel without
suspension or reentry. Any failure requires fencing; independently invalidate
the worker, since installer cancellation cannot recall a submitted reply.

Intent means publication is possible, not that it happened. Even a lost
reply or a reported failure may leave a binding. Fence and drain the worker
and reconcile protected state before any further action. No retry, replay,
automatic activation, recovery reader or cross-UID transport here.

### Enrollment peer boundary (offline)

Use EnrollmentPins with six independent protected pins. Setup runs as the
Desk user, worker as the broker and consumer user, installer as a third
non-root user. Each executable and every allowed slice is role-specific.
Validation compares literal printable paths; provisioning must separately
verify protected files, reject filesystem aliases and attest every slice.
The broker policy alone cannot supply these roles.

On a single serial queue, retain a separate EnrollmentPeer per preselected
connection before activation. Use the worker pin for installer → worker
connections, installer pin for the reverse and setup pin for setup clients.
On each original incoming dictionary use verifiedHash, never cached claims.
Only an authenticated fieldless ready message on the transaction's private
worker channel can advance bindWorker. Verify again for prepare, and use
the reciprocal checks for bootstrap, confirm, approve, propose and stage.
A nil initializer or verification failure burns the attempt. Invalidate on
teardown; the transport must cancel, fence and reconcile as above. No
listener or channel creation here: even a valid peer is not evidence of
the intended worker instance. Private cross-UID provisioning, live message
identity and trusted approval still require independent proof.

### Owner-admin approval (offline contract; supersedes prompt ownership above)

Only the trusted owner-run admin provisioner presents and accepts the one
setup decision, as part of the **same** post-UAT Touch ID step that creates
the dedicated service account. No earlier or later approval, no prompt by
a service, no Desk assertion and no per-worker confirmation. No new TCC or
entitlement prompt; stop on unexpected permission requirements. Proposed
single view (brackets stand for actual values):

> **Set up Touch ID for Synthetics Desk on this Mac?**
>
> Create a private background account that cannot sign in. Link this
> copy of Desk to [owner]. Each time you open Desk, use Touch ID to read
> message history for these employees only:
>
> [employee] — workspace [home]  (one row for every approved pair)
>
> This does not let Desk send messages or answer questions.
> This setup is only for [installation], version [generation],
> setup number [transaction], Touch ID key [key fingerprint].
> Cancel leaves protected access off.
>
> **Set up with Touch ID** / **Cancel**

Render from the protected immutable snapshot, not Desk labels. Show all
values as inert, quoted, escaped text with whitespace unambiguous, no
elision or hidden rows. Include full transaction hex and SHA-256 hex of
the canonical public key, plus full setup and Desk release slice hashes
under release details in that same view. Never log the view. Compare exact
bytes, not displayed fingerprints. An enrollment touch proves possession;
it is not another scope decision. Enrollment never opens a read session.

Offline fixture collapses two authorities onto one serial queue:

1. Pin the original setup connection, validated release and policy. Freeze
   one InstallDecision (fresh transaction, continuous deadline) and one
   OwnerApproval with the independently authenticated setup public key.
   Render its exact grant and key. On the original decision queue call
   accept once with that same presentation reference only from its own
   affirmative admin callback, nil otherwise. Never select a callback by
   transaction ID, recreate a presentation or accept an inbound Boolean.
2. Journal and sync provisioning and retirement before any bootstrap.
   Keep the original deadline and cancellations through worker staging.
   Route the verified original worker request through that presentation's
   prepare, not directly to Bootstrap.prepare. Require the exact grant and
   key, then follow publication intent above. No new approval on restart,
   timeout, worker replacement or receipt loss.
3. Decline, abort, disconnect or any failure: cancel, disable entry points,
   fence and drain all jobs, invalidate both channels and discard staging.
   Reconcile possible publication against protected state before cleanup;
   revoke the generation even if rename won. No usable half-binding.
   Preserve spent markers and evidence in admin custody. Reverse only
   verified journaled creations (pins, jobs, files, service-owned references
   and data, then newly created account and private group after UUID, ID
   and exclusive ownership checks). Never restore old authority. Ambiguous
   state stays disabled; no deletion, ID reuse, retry or activation.

**Not a deployable path.** The installer still has lower-level fixture APIs.
Before integration enforce this gate inside InstallDecision itself, including
checking the approved key in Bootstrap.prepare; remove bypass paths.
The real service cannot mint a transaction before its account exists:
require a reviewed protected reservation and exact one-use handoff retaining
connection, transaction and deadline, not a second decision. TouchSigner
currently creates a key *after* challenge; require authenticated precommit
of that same key before confirmation without an extra prompt or persistent
orphan. Stop if either ordering cannot be proven. No trust transport,
account lifecycle, prompt count, private instance, journal durability,
rollback or hardware behavior is established by this fixture.
