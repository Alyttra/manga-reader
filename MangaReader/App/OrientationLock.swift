import UIKit
import ObjectiveC

/// App-wide portrait lock ("vertical lock"): while on, the app turns upright and stays upright
/// however the iPad is held, independent of the device's own rotation lock.
///
/// iPadOS only honours an app's orientation choices for full-screen (non-resizable) apps, so the
/// app sets UIRequiresFullScreen. On top of that:
/// - every view controller on screen reports portrait as its only supported orientation;
/// - the app delegate reports the same;
/// - each window scene is asked to rotate to portrait, and asked again if it hasn't;
/// - once upright, `prefersInterfaceOrientationLocked` (iPadOS 26+) holds it there.
@MainActor
enum OrientationLock {
    private(set) static var isOn = false
    private static var installed = false
    private static var patchedClasses: Set<ObjectIdentifier> = []

    /// Read from UIKit callbacks, which may come from anywhere, so kept outside actor checks.
    nonisolated(unsafe) fileprivate static var forcePortrait = false
    nonisolated(unsafe) fileprivate static var holdPortrait = false

    static var mask: UIInterfaceOrientationMask { isOn ? .portrait : .all }

    static func set(_ on: Bool) {
        installIfNeeded()
        guard on != isOn else { return }
        isOn = on
        forcePortrait = on
        if !on { holdPortrait = false }
        apply()
    }

    /// Re-applies the lock to whatever is on screen now (app foregrounded, reader opened).
    static func reapply() {
        if isOn { apply() }
    }

    private static func apply(attempt: Int = 0) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                visit(window.rootViewController) { vc in
                    patch(type(of: vc))
                    vc.setNeedsUpdateOfSupportedInterfaceOrientations()
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(isOn ? 700 : 50))
            let upright = scenes.allSatisfy { $0.interfaceOrientation.isPortrait }
            if isOn, !upright, attempt < 3 {
                apply(attempt: attempt + 1)
                return
            }
            holdPortrait = isOn && upright
            for scene in scenes {
                for window in scene.windows { visit(window.rootViewController) { refreshLock($0) } }
            }
        }
    }

    private static func visit(_ vc: UIViewController?, _ body: (UIViewController) -> Void) {
        guard let vc else { return }
        body(vc)
        for child in vc.children { visit(child, body) }
        visit(vc.presentedViewController, body)
    }

    private static let updateLockSelector = NSSelectorFromString("setNeedsUpdateOfPrefersInterfaceOrientationLocked")

    private static func refreshLock(_ vc: UIViewController) {
        if vc.responds(to: updateLockSelector) { vc.perform(updateLockSelector) }
    }

    private static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        patch(UIViewController.self)
    }

    /// SwiftUI owns its view controllers, so their orientation answers are patched per class:
    /// portrait while the lock is on, otherwise whatever the class would have said.
    private static func patch(_ cls: AnyClass) {
        let key = ObjectIdentifier(cls)
        guard !patchedClasses.contains(key) else { return }
        patchedClasses.insert(key)

        let maskSel = #selector(getter: UIViewController.supportedInterfaceOrientations)
        if let method = class_getInstanceMethod(cls, maskSel) {
            let original = unsafeBitCast(method_getImplementation(method), to: MaskGetter.self)
            let imp = imp_implementationWithBlock(maskReplacement(original: original, selector: maskSel))
            if !class_addMethod(cls, maskSel, imp, method_getTypeEncoding(method)) {
                method_setImplementation(method, imp)
            }
        }

        let lockSel = NSSelectorFromString("prefersInterfaceOrientationLocked")
        if let method = class_getInstanceMethod(cls, lockSel) {
            let original = unsafeBitCast(method_getImplementation(method), to: BoolGetter.self)
            let imp = imp_implementationWithBlock(lockReplacement(original: original, selector: lockSel))
            if !class_addMethod(cls, lockSel, imp, method_getTypeEncoding(method)) {
                method_setImplementation(method, imp)
            }
        }
    }

    private typealias MaskGetter = @convention(c) (AnyObject, Selector) -> UInt
    private typealias BoolGetter = @convention(c) (AnyObject, Selector) -> Bool

    /// Built outside the main actor so UIKit can call them from anywhere without an isolation check.
    nonisolated private static func maskReplacement(original: MaskGetter, selector: Selector) -> AnyObject {
        let block: @convention(block) (AnyObject) -> UInt = { obj in
            if OrientationLock.forcePortrait { return UIInterfaceOrientationMask.portrait.rawValue }
            return original(obj, selector)
        }
        return block as AnyObject
    }

    nonisolated private static func lockReplacement(original: BoolGetter, selector: Selector) -> AnyObject {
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
