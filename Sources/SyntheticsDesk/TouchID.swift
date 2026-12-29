import DeskCore
import LocalAuthentication

/// Asks for Touch ID, or the Mac password when there is no finger to read. Each approval asks anew.
enum TouchID {
    @MainActor static func check(_ reason: String) async -> OwnerCheck {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                ? .confirmed : .cancelled
        } catch {
            return outcome(error)
        }
    }

    static func outcome(_ error: any Error) -> OwnerCheck {
        switch (error as? LAError)?.code {
        case .userCancel, .appCancel, .systemCancel, .authenticationFailed: .cancelled
        default: .unavailable
        }
    }
}
