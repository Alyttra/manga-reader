import UIKit

/// The app is portrait-only on every device: manga and manhwa are always read upright.
/// Info.plist lists only portrait and the app runs full screen, which is what makes iPadOS honour it.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        .portrait
    }
}
