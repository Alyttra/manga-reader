import UIKit
import ObjectiveC

/// App-wide portrait lock ("vertical lock"), independent of the device's own rotation lock.
///
/// iPadOS treats orientation as a request, so this uses every lever it has:
/// - the app delegate reports portrait as the only supported orientation while locked;
/// - each window scene is asked to rotate to portrait;
/// - on iPadOS 26 and later, view controllers report `prefersInterfaceOrientationLocked`
///   so the system holds the scene in place once it is upright.
/// Everything here runs on the main actor.
@MainActor
enum OrientationLock {
    private(set) static var isOn = false
    private static var installed = false
    /// What the iPadOS 26 lock preference answers. Only true once the scene is upright, so the
    /// system never freezes it sideways. Read from UIKit callbacks, so kept outside actor checks.
    nonisolated(unsafe) private static var holdPortrait = false

    static var mask: UIInterfaceOrientationMask { isOn ? .portrait : .all }

    static func set(_ on: Bool) {
        installIfNeeded()
        guard on != isOn else { return }
        isOn = on
        apply()
    }

    /// Called when the app comes back to the foreground, in case the system rotated it while away.
    static func reapply() {
        if isOn { apply() }
    }

    private static func apply() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows { refresh(window.rootViewController) }
            let request = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
            scene.requestGeometryUpdate(request) { _ in }
        }
        if !isOn { holdPortrait = false }
        // Lock only after the rotation to portrait has had time to finish, so the lock holds portrait.
        Task { @MainActor in
            if isOn { try? await Task.sleep(for: .milliseconds(600)) }
            let upright = scenes.allSatisfy { $0.interfaceOrientation.isPortrait }
            holdPortrait = isOn && upright
            for scene in scenes {
                for window in scene.windows { refreshLock(window.rootViewController) }
            }
        }
    }

    private static func refresh(_ vc: UIViewController?) {
        guard let vc else { return }
        vc.setNeedsUpdateOfSupportedInterfaceOrientations()
        vc.children.forEach(refresh)
        refresh(vc.presentedViewController)
    }

    private static let updateLockSelector = NSSelectorFromString("setNeedsUpdateOfPrefersInterfaceOrientationLocked")

    private static func refreshLock(_ vc: UIViewController?) {
        guard let vc else { return }
        if vc.responds(to: updateLockSelector) { vc.perform(updateLockSelector) }
        vc.children.forEach(refreshLock)
        refreshLock(vc.presentedViewController)
    }

    /// SwiftUI owns its hosting controllers, so the iPadOS 26 lock preference is answered for every
    /// view controller: true while the lock is on, otherwise whatever UIKit would have said.
    private static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        let selector = NSSelectorFromString("prefersInterfaceOrientationLocked")
        guard let method = class_getInstanceMethod(UIViewController.self, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: LockGetter.self)
        let replacement = lockReplacement(original: original, selector: selector)
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    private typealias LockGetter = @convention(c) (AnyObject, Selector) -> Bool

    /// Built outside the main actor so UIKit can call it from anywhere without an isolation check.
    nonisolated private static func lockReplacement(original: LockGetter, selector: Selector) -> AnyObject {
        let block: @convention(block) (AnyObject) -> Bool = { obj in
            if OrientationLock.holdPortrait { return true }
            return original(obj, selector)
        }
        return block as AnyObject
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}
