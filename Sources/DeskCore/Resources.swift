import Foundation

extension Bundle {
    // SwiftPM's generated accessor falls back to the original build directory.
    // A distributed app must use its own Contents/Resources instead.
    static var deskResources: Bundle {
        main.bundleURL.pathExtension == "app" ? main : .module
    }
}
