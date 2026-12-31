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

@MainActor
final class SecureRegionViewTests: XCTestCase {
    private var window: UIWindow!

    override func setUp() {
        super.setUp()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            window.windowScene = scene
        }
        window.backgroundColor = .green
        window.isHidden = false
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        super.tearDown()
    }

    /// `count` premultiplied RGBA pixels of opaque red.
    private func redPixels(_ count: Int) -> Data {
        Data((0..<count).flatMap { _ in [UInt8(255), 0, 0, 255] })
    }

    /// The RGBA color of `image` at a point, in points from the top left.
    private func color(of image: UIImage, at point: CGPoint) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        UIGraphicsPushContext(context)
        // Core Graphics contexts start bottom-up; flip to match UIKit.
        context.translateBy(x: 0, y: 1)
        context.scaleBy(x: 1, y: -1)
        image.draw(at: CGPoint(x: -point.x, y: -point.y))
        UIGraphicsPopContext()
        return pixel
    }

    /// What the window draws when asked to render its own layers: everything
    /// that is on screen, secure or not.
    private func onScreen() -> UIImage {
        UIGraphicsImageRenderer(bounds: window.bounds).image { context in
            window.layer.render(in: context.cgContext)
        }
    }

    /// What a snapshot of the window contains: secure layers are left out.
    private func captured() -> UIImage {
        UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    func testImageIsShownButLeftOutOfSnapshots() {
        let view = SecureRegionView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.addSubview(view)
        // An unprotected neighbour, to prove the rest of the window is captured.
        let neighbour = UIView(frame: CGRect(x: 100, y: 0, width: 100, height: 100))
        neighbour.backgroundColor = .blue
        window.addSubview(neighbour)

        XCTAssertTrue(view.show(pixels: redPixels(100 * 100), width: 100, height: 100, pixelRatio: 1))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

        XCTAssertTrue(view.isProtected)
        XCTAssertEqual(color(of: onScreen(), at: CGPoint(x: 50, y: 50)), [255, 0, 0, 255])
        let capture = captured()
        XCTAssertEqual(color(of: capture, at: CGPoint(x: 50, y: 50)), [0, 255, 0, 255])
        XCTAssertEqual(color(of: capture, at: CGPoint(x: 150, y: 50)), [0, 0, 255, 255])
    }

    func testImageKeepsItsNaturalSize() {
        let view = SecureRegionView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.addSubview(view)

        XCTAssertTrue(view.show(pixels: redPixels(60 * 40), width: 60, height: 40, pixelRatio: 2))

        XCTAssertEqual(view.imageLayer.frame, CGRect(x: 0, y: 0, width: 30, height: 20))
    }

    func testMalformedUpdatesChangeNothing() {
        let view = SecureRegionView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

        XCTAssertFalse(view.show(pixels: redPixels(9), width: 10, height: 10, pixelRatio: 1))
        XCTAssertFalse(view.show(pixels: redPixels(100), width: 0, height: 10, pixelRatio: 1))
        XCTAssertFalse(view.show(pixels: redPixels(100), width: 10, height: 10, pixelRatio: 0))

        XCTAssertNil(view.imageLayer.contents)
    }

    func testOversizedUpdatesChangeNothing() {
        let view = SecureRegionView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

        // Too long on one side, and short enough on both with too many
        // pixels. Each comes with all the bytes it asks for, so nothing but
        // its size is wrong with it.
        XCTAssertFalse(view.show(pixels: redPixels(16_385), width: 16_385, height: 1, pixelRatio: 1))
        XCTAssertFalse(view.show(pixels: redPixels(16_385), width: 1, height: 16_385, pixelRatio: 1))
        XCTAssertFalse(view.show(
            pixels: Data(count: 4_096 * 4_097 * 4), width: 4_096, height: 4_097, pixelRatio: 1
        ))
        XCTAssertNil(view.imageLayer.contents)

        // As long as a side can be.
        XCTAssertTrue(view.show(pixels: redPixels(16_384), width: 16_384, height: 1, pixelRatio: 1))
        XCTAssertTrue(view.show(pixels: redPixels(16_384), width: 1, height: 16_384, pixelRatio: 1))
    }

    func testImageGoesInTheCanvasOfTheSecureField() throws {
        let view = SecureRegionView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

        let canvas = try XCTUnwrap(view.imageLayer.superlayer)
        XCTAssertTrue(SecureRegionView.isSecureCanvas(canvas))
        XCTAssertTrue(view.secureField.layer.sublayers?.contains(canvas) ?? false)
        XCTAssertTrue(view.isProtected)
        XCTAssertTrue(view.canShowImage)
    }

    func testNothingElseIsTakenForACanvas() {
        // Layers a text field may well have next to its canvas, now or in a
        // later version of iOS.
        XCTAssertFalse(SecureRegionView.isSecureCanvas(CALayer()))
        XCTAssertFalse(SecureRegionView.isSecureCanvas(UIView().layer))
        XCTAssertFalse(SecureRegionView.isSecureCanvas(UILabel().layer))
        XCTAssertFalse(SecureRegionView.isSecureCanvas(UITextField().layer))
    }

    func testNothingIsShownWithoutACanvas() {
        // A version of iOS whose secure fields are built differently.
        let view = SecureRegionView(
            frame: CGRect(x: 0, y: 0, width: 100, height: 100), isCanvas: { _ in false }
        )
        window.addSubview(view)

        view.show(pixels: redPixels(100 * 100), width: 100, height: 100, pixelRatio: 1)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

        // Shown without a canvas, the image would be in every capture.
        XCTAssertFalse(view.isProtected)
        XCTAssertFalse(view.canShowImage)
        XCTAssertNil(view.imageLayer.superlayer)
        XCTAssertEqual(color(of: onScreen(), at: CGPoint(x: 50, y: 50)), [0, 255, 0, 255])
    }

    func testUpdateCallSaysSoWhenThereIsNoCanvas() {
        let messenger = RecordingMessenger()
        let platformView = SecureRegionPlatformView(
            secureView: SecureRegionView(frame: .zero, isCanvas: { _ in false }),
            viewId: 11,
            messenger: messenger
        )
        let codec = FlutterStandardMethodCodec.sharedInstance()

        let reply = messenger.send(codec.encode(FlutterMethodCall(
            methodName: "update",
            arguments: [
                "width": 4, "height": 2, "pixelRatio": 2.0,
                "pixels": FlutterStandardTypedData(bytes: redPixels(8)),
            ]
        )), on: "com.flutterplaza.no_screenshot/secure_region/11")

        // Dart reports it, where an empty region would have said nothing.
        XCTAssertEqual((codec.decodeEnvelope(reply!) as? FlutterError)?.code, "no_secure_canvas")
        XCTAssertNil(platformView.secureView.imageLayer.contents)
    }

    func testTouchesPassThrough() {
        let view = SecureRegionView(frame: window.bounds)
        window.addSubview(view)

        XCTAssertNil(view.hitTest(CGPoint(x: 50, y: 50), with: nil))
    }

    func testUpdateCallShowsThePixelsDartSends() {
        let messenger = RecordingMessenger()
        let platformView = SecureRegionPlatformView(frame: .zero, viewId: 7, messenger: messenger)
        let codec = FlutterStandardMethodCodec.sharedInstance()

        let reply = messenger.send(codec.encode(FlutterMethodCall(
            methodName: "update",
            arguments: [
                "width": 4, "height": 2, "pixelRatio": 2.0,
                "pixels": FlutterStandardTypedData(bytes: redPixels(8)),
            ]
        )), on: "com.flutterplaza.no_screenshot/secure_region/7")

        XCTAssertNil(codec.decodeEnvelope(reply!) as? FlutterError)
        XCTAssertNotNil(platformView.secureView.imageLayer.contents)
        XCTAssertEqual(platformView.secureView.imageLayer.frame.size, CGSize(width: 2, height: 1))
    }

    func testUpdateCallRejectsIncompleteArguments() {
        let messenger = RecordingMessenger()
        let platformView = SecureRegionPlatformView(frame: .zero, viewId: 8, messenger: messenger)
        let codec = FlutterStandardMethodCodec.sharedInstance()

        let reply = messenger.send(codec.encode(FlutterMethodCall(
            methodName: "update",
            arguments: ["width": 4, "height": 2]
        )), on: "com.flutterplaza.no_screenshot/secure_region/8")

        XCTAssertEqual((codec.decodeEnvelope(reply!) as? FlutterError)?.code, "invalid_arguments")
        XCTAssertNil(platformView.secureView.imageLayer.contents)
    }

    func testClearStopsShowingTheImage() {
        let view = SecureRegionView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.addSubview(view)
        XCTAssertTrue(view.show(pixels: redPixels(100 * 100), width: 100, height: 100, pixelRatio: 1))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(color(of: onScreen(), at: CGPoint(x: 50, y: 50)), [255, 0, 0, 255])

        view.clear()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

        // What is behind the view shows through again.
        XCTAssertNil(view.imageLayer.contents)
        XCTAssertEqual(color(of: onScreen(), at: CGPoint(x: 50, y: 50)), [0, 255, 0, 255])
    }

    func testClearCallEmptiesTheView() {
        let messenger = RecordingMessenger()
        let platformView = SecureRegionPlatformView(frame: .zero, viewId: 9, messenger: messenger)
        let codec = FlutterStandardMethodCodec.sharedInstance()
        XCTAssertTrue(platformView.secureView.show(pixels: redPixels(8), width: 4, height: 2, pixelRatio: 2))

        // Dart sends the fill color Android needs along with every call.
        let reply = messenger.send(codec.encode(FlutterMethodCall(
            methodName: "clear",
            arguments: ["background": NSNull()]
        )), on: "com.flutterplaza.no_screenshot/secure_region/9")

        XCTAssertNotNil(reply)
        XCTAssertNil(codec.decodeEnvelope(reply!) as? FlutterError)
        XCTAssertNil(platformView.secureView.imageLayer.contents)
    }

    func testImageLeavesTheScreenWhileTheAppIsInTheBackground() {
        let notifications = NotificationCenter()
        let view = SecureRegionView(
            frame: CGRect(x: 0, y: 0, width: 100, height: 100), notifications: notifications
        )
        window.addSubview(view)
        XCTAssertTrue(view.show(pixels: redPixels(100 * 100), width: 100, height: 100, pixelRatio: 1))

        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

        // Gone before Dart has had a chance to react.
        XCTAssertEqual(color(of: onScreen(), at: CGPoint(x: 50, y: 50)), [0, 255, 0, 255])

        notifications.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

        XCTAssertEqual(color(of: onScreen(), at: CGPoint(x: 50, y: 50)), [255, 0, 0, 255])
    }

    func testImageIsBackOnceTheAppIsActiveAgain() {
        let notifications = NotificationCenter()
        let view = SecureRegionView(frame: .zero, notifications: notifications)

        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertTrue(view.imageLayer.isHidden)
        notifications.post(name: UIApplication.didBecomeActiveNotification, object: nil)

        XCTAssertFalse(view.imageLayer.isHidden)
    }

    func testSecureCanvasIsLaidOutLeftToRightInEveryApp() {
        let view = SecureRegionView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

        // The image is placed from the top left corner, so its canvas must
        // not follow the direction of the app (flutter/flutter#175523).
        XCTAssertEqual(view.secureField.semanticContentAttribute, .forceLeftToRight)
        XCTAssertEqual(view.secureField.textAlignment, .left)
    }

    func testUnknownCallsAreNotImplemented() {
        let messenger = RecordingMessenger()
        let platformView = SecureRegionPlatformView(frame: .zero, viewId: 10, messenger: messenger)
        let codec = FlutterStandardMethodCodec.sharedInstance()
        XCTAssertTrue(platformView.secureView.show(pixels: redPixels(8), width: 4, height: 2, pixelRatio: 2))

        let reply = messenger.send(codec.encode(FlutterMethodCall(
            methodName: "reveal",
            arguments: nil
        )), on: "com.flutterplaza.no_screenshot/secure_region/10")

        // No reply data is how a channel says the method does not exist.
        XCTAssertNil(reply)
        XCTAssertNotNil(platformView.secureView.imageLayer.contents)
    }
}

/// A binary messenger that delivers messages straight to the registered
/// handler, standing in for the engine.
private final class RecordingMessenger: NSObject, FlutterBinaryMessenger {
    private var handlers: [String: FlutterBinaryMessageHandler] = [:]

    /// Delivers `message` as if Dart had sent it and returns the reply.
    func send(_ message: Data, on channel: String) -> Data? {
        var reply: Data?
        handlers[channel]?(message) { reply = $0 }
        return reply
    }

    func send(onChannel channel: String, message: Data?) {}

    func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply? = nil) {}

    func setMessageHandlerOnChannel(
        _ channel: String,
        binaryMessageHandler handler: FlutterBinaryMessageHandler? = nil
    ) -> FlutterBinaryMessengerConnection {
        handlers[channel] = handler
        return 0
    }

    func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}
