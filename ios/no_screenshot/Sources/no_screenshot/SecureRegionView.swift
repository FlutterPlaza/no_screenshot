import Flutter
import UIKit

let secureRegionViewType = "com.flutterplaza.no_screenshot/secure_region"

/// Creates the native views behind the Dart `SecureRegion` widget.
final class SecureRegionViewFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger

    init(messenger: FlutterBinaryMessenger) {
        self.messenger = messenger
        super.init()
    }

    func create(
        withFrame frame: CGRect,
        viewIdentifier viewId: Int64,
        arguments args: Any?
    ) -> FlutterPlatformView {
        SecureRegionPlatformView(frame: frame, viewId: viewId, messenger: messenger)
    }
}

/// Receives the pixels Dart sends for one `SecureRegion` and shows them in a
/// `SecureRegionView`.
final class SecureRegionPlatformView: NSObject, FlutterPlatformView {
    let secureView: SecureRegionView
    private let channel: FlutterMethodChannel

    convenience init(frame: CGRect, viewId: Int64, messenger: FlutterBinaryMessenger) {
        self.init(secureView: SecureRegionView(frame: frame), viewId: viewId, messenger: messenger)
    }

    init(secureView: SecureRegionView, viewId: Int64, messenger: FlutterBinaryMessenger) {
        self.secureView = secureView
        channel = FlutterMethodChannel(
            name: "\(secureRegionViewType)/\(viewId)",
            binaryMessenger: messenger
        )
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else {
                result(FlutterMethodNotImplemented)
                return
            }
            self.handle(call, result: result)
        }
    }

    deinit {
        channel.setMethodCallHandler(nil)
    }

    func view() -> UIView { secureView }

    private func handle(_ call: FlutterMethodCall, result: FlutterResult) {
        if call.method == "clear" {
            secureView.clear()
            result(nil)
            return
        }
        guard call.method == "update" else {
            result(FlutterMethodNotImplemented)
            return
        }
        // Said out loud: the region would otherwise just stay empty, with
        // nothing to tell why.
        guard secureView.canShowImage else {
            result(FlutterError(
                code: "no_secure_canvas",
                message: "This version of iOS has no secure canvas to show the region in",
                details: nil
            ))
            return
        }
        guard
            let arguments = call.arguments as? [String: Any],
            let width = arguments["width"] as? Int,
            let height = arguments["height"] as? Int,
            let pixelRatio = arguments["pixelRatio"] as? Double,
            let pixels = (arguments["pixels"] as? FlutterStandardTypedData)?.data,
            secureView.show(pixels: pixels, width: width, height: height, pixelRatio: pixelRatio)
        else {
            result(FlutterError(
                code: "invalid_arguments",
                message: "update needs width, height, pixelRatio and RGBA pixels",
                details: nil
            ))
            return
        }
        result(nil)
    }
}

/// Shows an image in a layer that iOS leaves out of screenshots, screen
/// recordings and mirroring, without affecting anything around it.
final class SecureRegionView: UIView {
    /// Largest width or height accepted, in pixels, and largest number of
    /// pixels (64 MiB of RGBA).
    private static let maximumDimension = 16_384
    private static let maximumPixels = 16_777_216

    /// Owns the secure canvas. Only its layer is in the layer tree; the field
    /// is never part of the view hierarchy, where it could attract password
    /// AutoFill.
    let secureField = UITextField()

    /// Displays the pixels. Lives inside the secure canvas when `isProtected`.
    let imageLayer = CALayer()

    /// Whether the image is shown inside a secure canvas.
    private(set) var isProtected = false

    /// Whether the image has a layer to be shown in. It has none when the
    /// secure field came without a canvas.
    var canShowImage: Bool { imageLayer.superlayer != nil }

    private let isCanvas: (CALayer) -> Bool

    /// `notifications` is where the app's lifecycle is announced, and
    /// `isCanvas` tells the secure canvas among the layers of a secure field.
    init(
        frame: CGRect,
        notifications: NotificationCenter = .default,
        isCanvas: @escaping (CALayer) -> Bool = SecureRegionView.isSecureCanvas
    ) {
        self.isCanvas = isCanvas
        super.init(frame: frame)
        // Touches belong to the Flutter widget underneath.
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = true
        accessibilityElementsHidden = true
        imageLayer.anchorPoint = .zero
        // Swap images at once instead of cross-fading between them.
        imageLayer.actions = [
            "contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(),
        ]
        attachImageLayer()

        // Dart empties the view when the app leaves the foreground, but only
        // once it has heard about it, which may be after the system has taken
        // its picture for the app switcher. The image comes off the screen
        // here, in time for that picture, and goes back on when the app
        // returns.
        notifications.addObserver(
            self, selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        for name in [
            UIApplication.willEnterForegroundNotification,
            UIApplication.didBecomeActiveNotification,
        ] {
            notifications.addObserver(
                self, selector: #selector(handleWillEnterForeground), name: name, object: nil
            )
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func attachImageLayer() {
        // A secure canvas hides nothing on macOS's UIKit host, where the same
        // technique blanks the whole window (see IOSNoScreenshotPlugin).
        if #available(iOS 14.0, *), ProcessInfo.processInfo.isiOSAppOnMac {
            layer.addSublayer(imageLayer)
            return
        }

        // Left to right whatever the direction of the app, like the field
        // behind whole-window protection, whose canvas iOS 26 moves in a
        // right-to-left app (flutter/flutter#175523). This field has no size,
        // and nothing was seen to move without these two lines, but where the
        // image ends up should not rest on that.
        secureField.semanticContentAttribute = .forceLeftToRight
        secureField.textAlignment = .left
        secureField.isSecureTextEntry = true
        secureField.isUserInteractionEnabled = false
        // The canvas only exists once the field has been laid out in a view.
        addSubview(secureField)
        secureField.layoutIfNeeded()
        secureField.removeFromSuperview()
        // Where the canvas sits among the layers of the field has changed
        // from one version of iOS to the next, and may change again. A layer
        // is only taken for it when it looks like it: in any other layer the
        // image would be shown, and captured with the rest.
        let sublayers = secureField.layer.sublayers ?? []
        let canvas: CALayer?
        if #available(iOS 17.0, *) {
            canvas = sublayers.last(where: isCanvas)
        } else {
            canvas = sublayers.first(where: isCanvas)
        }
        // Without a canvas there is no way to protect the image, so it is not
        // shown at all.
        guard let canvas = canvas else { return }

        secureField.layer.frame = .zero
        layer.addSublayer(secureField.layer)
        canvas.addSublayer(imageLayer)
        isProtected = true
    }

    /// Whether `layer` belongs to the private view a secure field draws its
    /// text in (`_UITextLayoutCanvasView`, or `_UITextFieldCanvasView` before
    /// iOS 15), which is what iOS leaves out of captures.
    static func isSecureCanvas(_ layer: CALayer) -> Bool {
        guard let view = layer.delegate as? UIView else { return false }
        return NSStringFromClass(type(of: view)).contains("CanvasView")
    }

    /// Displays `pixels` (premultiplied RGBA, 8 bits per channel) at their
    /// natural size from the top left corner. Returns false, changing
    /// nothing, when they do not describe a `width` x `height` image.
    @discardableResult
    func show(pixels: Data, width: Int, height: Int, pixelRatio: Double) -> Bool {
        guard
            (1...Self.maximumDimension).contains(width),
            (1...Self.maximumDimension).contains(height),
            width * height <= Self.maximumPixels,
            pixelRatio > 0,
            pixelRatio.isFinite,
            pixels.count >= width * height * 4,
            let provider = CGDataProvider(data: pixels as CFData),
            let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        else { return false }

        imageLayer.contents = image
        imageLayer.frame = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(width) / CGFloat(pixelRatio),
            height: CGFloat(height) / CGFloat(pixelRatio)
        )
        return true
    }

    /// Stops displaying the last image, leaving the view see-through.
    func clear() {
        imageLayer.contents = nil
    }

    @objc func handleDidEnterBackground() {
        imageLayer.isHidden = true
    }

    @objc func handleWillEnterForeground() {
        imageLayer.isHidden = false
    }
}
