import CryptoKit
import Foundation

/// Offline owner-admin contract. One instance for the original trusted
/// presentation. Never decode or reconstruct this reference from a message.
/// Confine to the decision's serial queue; not a source of authentication.
final class OwnerApproval {
    private let decision: InstallDecision
    private var accepted = false
    let grant: SetupGrant
    let publicKey: Data

    init?(_ decision: InstallDecision, _ key: Data) {
        guard let point = try? P256.Signing.PublicKey(x963Representation: key),
              point.x963Representation == key else {
            decision.cancel()
            return nil
        }
        self.decision = decision
        grant = SetupGrant(scope: decision.service.scope, setupPeer: decision.setupPeer,
                           deskPeer: decision.deskPeer, transaction: decision.transaction)
        publicKey = key
    }

    /// The provisioner's own callback returns the exact presented object
    /// or nil on decline/abort. InstallDecision burns duplicates and expiry.
    func accept(_ confirmed: OwnerApproval?) -> InstallDecision.Retirement? {
        let ticket = decision.respond(approved: confirmed === self)
        accepted = ticket != nil
        return ticket
    }

    /// After retirement, verified bootstrap, echo, worker proof and stage.
    /// Bootstrap independently checks channel, slice, grant and deadline.
    func prepare(_ bootstrap: InstallDecision.Bootstrap, _ worker: AnyObject, verified: Data?,
                 grant: SetupGrant, publicKey: Data) -> InstallDecision.Publication? {
        defer { accepted = false }
        guard accepted, grant.scope.valid, grant == self.grant, publicKey == self.publicKey,
              let publication = bootstrap.prepare(worker, verified: verified,
                                                  grant: grant, publicKey: publicKey) else {
            decision.cancel()
            return nil
        }
        return publication
    }
}
