# Touch ID pairing: signing boundary only

DeskCore's internal TouchSigner is not connected to launch, setup or HTTP.
This branch makes no change to legacy pairing. Tests inject software fixtures;
they do **not** establish hardware availability, prompt count, key persistence
or ad-hoc build compatibility. Do not run device checks unattended.

## Contract for the protected client

* Only trusted setup may enroll. Only verified Desk may open. Require mutual
  installed build and UID checks, independent installation and assignment
  pins, and a private service channel before using this component. Run one
  operation at a time off the UI thread; discard late results after cancellation,
  disconnect or generation change. Never expose a general signing endpoint.
* The service supplies canonical, domain-separated bytes binding the operation
  (enroll vs open), installation, generation, assignment (owner and homes),
  authorized transaction, peer and unpredictable one-use nonce. The signer
  treats these as opaque nonempty bytes. The service must enforce expiry,
  exact binding and atomic consumption, including across reconnects.
* Enrollment returns an uncompressed X9.63 P-256 public key, device-wrapped
  representation and DER ECDSA/SHA-256 signature over the challenge. Verify
  against that exact public key and commit the binding to that transaction,
  not the next client. Keep the blob in service-private storage. No logging,
  user defaults or shared credentials. A signature alone attests neither
  hardware nor owner identity.
* Each open restores with a new context, checks the independently enrolled
  public key before signing and returns only a fresh proof. The service
  verifies against its own pin. No reuse while unlocked, password fallback,
  automatic retry, stored session or downgrade to legacy on protected installs.
  Errors leave the client disconnected. Finger changes require trusted setup.
* Before rollout: owner-only device validation (including cancel, replacement
  and relaunch), protected scoped reads first, then separately reviewed
  trusted writes and recovery. A local history row is not authority.
