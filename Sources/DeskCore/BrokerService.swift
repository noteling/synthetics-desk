import Foundation

/// Read-only service composition. Inputs come from independent immutable
/// installation policy, never from an XPC message or the enrollment record.
/// Stop this process before changing any of the provisioned inputs.
struct BrokerService {
    let scope: BrokerScope
    let desk, consumer: PeerPin
    let state: String

    func valid(real: uid_t, effective: uid_t) -> Bool {
        scope.valid && real == consumer.uid && effective == consumer.uid &&
            desk.uid != consumer.uid && desk.executable != consumer.executable &&
            Set(desk.hashes).isDisjoint(with: consumer.hashes) &&
            desk.configured && consumer.configured
    }

    private func binding() -> DeskBinding? {
        guard let fd = InstallPath.acquire(state, .state, service: consumer.uid) else { return nil }
        defer { close(fd) }
        return BindingStore(directory: fd, authorizePublication: { _, _ in false }, current: { nil }).load()
    }

    func listener() -> BrokerListener? {
        guard valid(real: getuid(), effective: geteuid()),
              let fd = InstallPath.acquire(desk.executable, .binary, service: consumer.uid)
        else { return nil }
        close(fd)
        guard let b = binding(), b.scope == scope, desk.hashes.contains(b.peer),
              consumer.consumer() != nil else { return nil }
        return BrokerListener(arm: desk.arm, verify: desk.verifiedHash,
                              policy: { scope }, load: binding,
                              exchange: { request, deadline in
                                  consumer.consumer()?.exchange(request, deadline)
                              })
    }
}
