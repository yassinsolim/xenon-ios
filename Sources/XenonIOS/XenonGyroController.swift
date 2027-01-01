import Foundation
import simd
#if os(iOS)
import CoreMotion
#endif

public enum GyroMath {
    /// Which way up the device is held.
    public enum Orientation: Sendable {
        case portrait, portraitUpsideDown
        /// The top of the device is at the player's left.
        case landscapeTopLeft
        case landscapeTopRight
    }

    /// The turn rate at which the stick is pushed all the way, in radians per second.
    static let fullDeflection: Float = 4

    /// Turning right and up, in radians per second, from the device's own axes: x to the right and y to the top of
    /// the screen in portrait, z towards the player.
    public static func aim(rate: SIMD3<Float>, orientation: Orientation, settings: GyroSettings) -> SIMD2<Float> {
        var aim = switch orientation {
        case .portrait: SIMD2(-rate.y, rate.x)
        case .portraitUpsideDown: SIMD2(rate.y, -rate.x)
        case .landscapeTopLeft: SIMD2(-rate.x, -rate.y)
        case .landscapeTopRight: SIMD2(rate.x, rate.y)
        }
        aim *= SIMD2(Float(settings.invertX ? -settings.sensitivityX : settings.sensitivityX),
                     Float(settings.invertY ? -settings.sensitivityY : settings.sensitivityY))
        return aim
    }

    /// The same as a deflection of the right stick.
    public static func stick(_ aim: SIMD2<Float>) -> SIMD2<Float> { StickMath.limited(aim / fullDeflection) }
}

/// Aiming by turning the device. Does nothing where there is no gyroscope to hold, as on a Mac.
@MainActor
public final class XenonGyroController {
    public var settings = GyroSettings()
    public var orientation = GyroMath.Orientation.landscapeTopLeft
    /// Called on the main thread after each measurement.
    public var onUpdate: (() -> Void)?

    /// The latest turn rate, right and up, in radians per second.
    public private(set) var aim = SIMD2<Float>.zero
    private var turned = SIMD2<Float>.zero

    /// The angle turned since the last call, in radians: for a port that adds it to the camera itself, as with a mouse.
    public func takeDelta() -> SIMD2<Float> {
        defer { turned = .zero }
        return turned
    }

    func add(rate: SIMD3<Float>, seconds: Float) {
        aim = GyroMath.aim(rate: rate, orientation: orientation, settings: settings)
        turned += aim * seconds
        onUpdate?()
    }

    public init() {}

    #if os(iOS)
    private let manager = CMMotionManager()

    public var isAvailable: Bool { manager.isDeviceMotionAvailable }

    public func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        let interval = 1.0 / 100
        manager.deviceMotionUpdateInterval = interval
        // Device motion has the gyroscope's drift taken out.
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let rate = motion?.rotationRate else { return }
            MainActor.assumeIsolated {
                self?.add(rate: SIMD3(Float(rate.x), Float(rate.y), Float(rate.z)), seconds: Float(interval))
            }
        }
    }

    public func stop() {
        manager.stopDeviceMotionUpdates()
        aim = .zero
        turned = .zero
    }
    #else
    public var isAvailable: Bool { false }
    public func start() {}
    public func stop() {}
    #endif
}
