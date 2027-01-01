import CoreGraphics

/// How an image is placed on a display.
public struct PresentGeometry: Equatable, Sendable {
    /// The size of the image, as a part of the display.
    public var clipScale = CGSize(width: 1, height: 1)
    /// The part of the image that is shown.
    public var visible = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// `fill` crops what does not fit. The other modes show all of the image, with bars.
    public init(image: CGSize, display: CGSize, mode: AspectMode) {
        guard image.width > 0, image.height > 0, display.width > 0, display.height > 0 else { return }
        let ratio = (image.width / image.height) / (display.width / display.height)
        if mode == .fill {
            visible.size = CGSize(width: min(1 / ratio, 1), height: min(ratio, 1))
            visible.origin = CGPoint(x: (1 - visible.width) / 2, y: (1 - visible.height) / 2)
        } else {
            clipScale = CGSize(width: min(ratio, 1), height: min(1 / ratio, 1))
        }
    }
}

/// The resolution a title should render.
public struct RenderSize: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// How much wider the view is than at 16:9, for the tangent of half its angle: more to see at the sides, the same
    /// above and below.
    public var horizontalFOVScale: Double

    public init(display: CGSize, scale: Double, mode: AspectMode) {
        let standard = 16.0 / 9.0
        var aspect = standard
        if mode == .ultrawide, display.height > 0 {
            aspect = min(max(display.width / display.height, standard), 32.0 / 9.0)
        }
        let lines = 720 * min(max(scale, 0.25), 4)
        height = Int((lines / 8).rounded()) * 8
        width = Int((lines * aspect / 8).rounded()) * 8
        horizontalFOVScale = aspect / standard
    }
}
