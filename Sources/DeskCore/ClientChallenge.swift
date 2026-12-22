import CryptoKit
import Foundation

extension BrokerConnection.Challenge {
    /// Only after checking the original broker reply pin, before asking for
    /// a touch. Scope and local Desk slice come from independent installation
    /// state. The broker supplies, stores and consumes the opaque nonce.
    func matches(scope: BrokerScope, desk: Data) -> Bool {
        let domain = Data("SyntheticsDesk.Open.v1\0".utf8)
        guard scope.valid, desk.count == 20, !wrapped.isEmpty,
              (try? P256.Signing.PublicKey(x963Representation: publicKey)) != nil,
              bytes.starts(with: domain) else { return false }
        var suffix = desk + publicKey
        scope.appendFields(to: &suffix)
        return bytes.dropFirst(domain.count + 32).elementsEqual(suffix)
    }
}
