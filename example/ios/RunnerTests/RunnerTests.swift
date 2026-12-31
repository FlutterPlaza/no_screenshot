import Flutter
import UIKit
import XCTest
@testable import no_screenshot

@MainActor
final class HostWindowTests: XCTestCase {
    private let root = CALayer()
    private var host: UIWindow?
    private lazy var plugin = IOSNoScreenshotPlugin { [weak self] in self?.host }

    override func setUp() async throws {
        let defaults = UserDefaults.standard
        for key in ["preventScreenShot", "independentPrevention", "imageOverlayMode",
                    "blurOverlayMode", "blurRadius", "colorOverlayMode", "colorValue"] {
            let previous = defaults.object(forKey: key)
            defaults.removeObject(forKey: key)
            addTeardownBlock { defaults.set(previous, forKey: key) }
        }
    }

    private func makeWindow() -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        root.addSublayer(window.layer)
        return window
    }

    @discardableResult
    private func call(_ method: String) -> Bool? {
        var result: Bool?
        plugin.handle(FlutterMethodCall(methodName: method, arguments: nil)) { result = $0 as? Bool }
        return result
    }

    private func reportedProtection() throws -> Bool? {
        let data = Data(plugin.lastSharedPreferencesState.utf8)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["is_screenshot_on"] as? Bool
    }

    private func runLoopTurn() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }

    // An early request is saved and reported as requested; the secure layer engages once the host attaches.
    func testPendingClaimEngagesAfterAttachment() throws {
        XCTAssertEqual(call("screenshotOff"), false)
        XCTAssertEqual(try reportedProtection(), true)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "independentPrevention"))
        let window = makeWindow()
        host = window
        runLoopTurn()
        XCTAssertFalse(window.layer.superlayer === root)
        XCTAssertEqual(try reportedProtection(), true)
        call("screenshotOn")
        XCTAssertTrue(window.layer.superlayer === root)
        XCTAssertEqual(try reportedProtection(), false)
    }

    // Cancelling before attachment leaves the future host window unprotected.
    func testCancelledRequestDoesNotProtectLateHost() throws {
        call("screenshotOff")
        call("screenshotOn")
        let window = makeWindow()
        host = window
        runLoopTurn()
        XCTAssertTrue(window.layer.superlayer === root)
        XCTAssertEqual(try reportedProtection(), false)
    }

    // Recording detection follows host changes without a capture notification until listening stops.
    func testRecordingFollowsHostWithoutCaptureNotification() {
        let first = makeWindow()
        let screen = UIScreen.main
        plugin = IOSNoScreenshotPlugin(screenForWindow: { $0 === first ? screen : nil }) {
            [weak self] in self?.host
        }
        call("startScreenRecordingListening")
        XCTAssertNil(plugin.recordingScreen)
        host = first
        runLoopTurn()
        XCTAssertTrue(plugin.recordingScreen === screen)
        host = makeWindow()
        runLoopTurn()
        XCTAssertNil(plugin.recordingScreen)
        call("stopScreenRecordingListening")
        host = first
        runLoopTurn()
        XCTAssertNil(plugin.recordingScreen)
    }

    // Protection moves with Flutter, and disabling it restores the original window stacking order.
    func testMoveRestoresOldWindowAndProtectsNewHost() {
        let first = makeWindow()
        let second = makeWindow()
        host = first
        XCTAssertEqual(call("screenshotOff"), true)
        XCTAssertTrue(second.layer.superlayer === root)
        host = second
        runLoopTurn()
        XCTAssertTrue(first.layer.superlayer === root)
        XCTAssertFalse(second.layer.superlayer === root)
        call("screenshotOn")
        XCTAssertEqual(root.sublayers, [first.layer, second.layer])
    }

    // If Flutter detaches before the app resigns active, the secure layer stays in place.
    func testDetachedHostKeepsSecureLayerOnResign() {
        let window = makeWindow()
        host = window
        call("screenshotWithColor")
        let container = window.layer.superlayer
        XCTAssertFalse(container === root)
        host = nil
        runLoopTurn()
        plugin.handleWillResignActive()
        XCTAssertTrue(window.layer.superlayer === container)
        call("overlayOff")
        XCTAssertTrue(window.layer.superlayer === root)
    }

    // The observer leaves the app-switcher overlay visible until activation restores the secure layer.
    func testObserverLeavesAppSwitcherOverlayVisibleUntilActivation() {
        let window = makeWindow()
        host = window
        call("screenshotWithColor")
        plugin.handleWillResignActive()
        runLoopTurn()
        XCTAssertTrue(window.layer.superlayer === root)
        XCTAssertFalse(window.subviews.isEmpty)
        plugin.handleDidBecomeActive()
        XCTAssertFalse(window.layer.superlayer === root)
        XCTAssertTrue(window.subviews.isEmpty)
        call("overlayOff")
    }

    // The reported state follows the request, so an app-switcher overlay replacing the secure layer does not flip it.
    func testOverlayKeepsReportingProtectionWhileInactive() throws {
        host = makeWindow()
        call("screenshotWithColor")
        XCTAssertEqual(try reportedProtection(), true)
        plugin.handleWillResignActive()
        XCTAssertEqual(try reportedProtection(), true)
        plugin.handleDidBecomeActive()
        XCTAssertEqual(try reportedProtection(), true)
        call("overlayOff")
        XCTAssertEqual(try reportedProtection(), false)
    }
}
