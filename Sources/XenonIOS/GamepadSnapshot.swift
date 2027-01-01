import Foundation
import simd

/// A controller before the player's settings: sticks from -1 to 1, up and right are positive.
public struct GamepadSnapshot: Equatable, Sendable {
    public var buttons: UInt16 = 0
    public var leftTrigger: Float = 0
    public var rightTrigger: Float = 0
    public var leftStick = SIMD2<Float>.zero
    public var rightStick = SIMD2<Float>.zero

    public init() {}

    /// Somebody is using it: more than a stick that does not rest in the middle.
    public var isActive: Bool {
        buttons != 0 || max(leftTrigger, rightTrigger) > 0.2 || max(length(leftStick), length(rightStick)) > 0.3
    }

    /// Both at once: all buttons of either, and the stick that is pushed further.
    public func merged(with other: GamepadSnapshot) -> GamepadSnapshot {
        var merged = self
        merged.buttons |= other.buttons
        merged.leftTrigger = max(leftTrigger, other.leftTrigger)
        merged.rightTrigger = max(rightTrigger, other.rightTrigger)
        if length_squared(other.leftStick) > length_squared(leftStick) {
            merged.leftStick = other.leftStick
        }
        if length_squared(other.rightStick) > length_squared(rightStick) {
            merged.rightStick = other.rightStick
        }
        return merged
    }

    public var isAiming: Bool { leftTrigger * 255 > StickMath.triggerThreshold }

    /// What the title sees. `gyro` is a deflection of the right stick, and is added without a dead zone.
    public func xinput(settings: XenonSettings, gyro: SIMD2<Float> = .zero) -> xenon_gamepad {
        let left = StickMath.radial(leftStick, deadzone: Float(settings.leftDeadzone))
        var right = StickMath.radial(rightStick, deadzone: Float(settings.rightDeadzone)) + gyro
        if isAiming {
            right *= Float(settings.adsSensitivity)
        }
        right = StickMath.limited(right)
        return xenon_gamepad(buttons: buttons, left_trigger: StickMath.uint8(leftTrigger),
                             right_trigger: StickMath.uint8(rightTrigger), thumb_lx: StickMath.int16(left.x),
                             thumb_ly: StickMath.int16(left.y), thumb_rx: StickMath.int16(right.x),
                             thumb_ry: StickMath.int16(right.y))
    }
}

public enum StickMath {
    /// XINPUT_GAMEPAD_TRIGGER_THRESHOLD
    static let triggerThreshold: Float = 30

    /// A round dead zone: nothing inside, and the whole range from its edge to the rim, in the same direction.
    public static func radial(_ stick: SIMD2<Float>, deadzone: Float) -> SIMD2<Float> {
        let pushed = length(stick)
        let deadzone = min(max(deadzone, 0), 0.9)
        guard pushed.isFinite, pushed > deadzone else { return .zero }
        return stick / pushed * min((pushed - deadzone) / (1 - deadzone), 1)
    }

    /// Not further than the rim.
    public static func limited(_ stick: SIMD2<Float>) -> SIMD2<Float> {
        let pushed = length(stick)
        guard pushed.isFinite else { return .zero }
        return pushed > 1 ? stick / pushed : stick
    }

    public static func int16(_ value: Float) -> Int16 { Int16((min(max(value, -1), 1) * 32767).rounded()) }
    public static func uint8(_ value: Float) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }

    /// Eight directions.
    static func dpad(_ offset: SIMD2<Float>) -> UInt16 {
        guard length(offset) > 0.25 else { return 0 }
        let direction = normalize(offset)
        let limit: Float = 0.3827 // sin 22.5°
        var bits = 0
        if direction.y > limit { bits |= XENON_GAMEPAD_DPAD_UP }
        if direction.y < -limit { bits |= XENON_GAMEPAD_DPAD_DOWN }
        if direction.x < -limit { bits |= XENON_GAMEPAD_DPAD_LEFT }
        if direction.x > limit { bits |= XENON_GAMEPAD_DPAD_RIGHT }
        return UInt16(bits)
    }
}
