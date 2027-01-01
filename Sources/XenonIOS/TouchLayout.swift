import CoreGraphics

public enum TouchControl: String, Codable, CodingKeyRepresentable, CaseIterable, Identifiable, Sendable {
    case leftStick, rightStick, dpad
    case a, b, x, y
    case leftTrigger, rightTrigger, leftShoulder, rightShoulder
    case leftThumb, rightThumb, back, start

    public var id: Self { self }

    public var isStick: Bool { self == .leftStick || self == .rightStick }

    /// Zero for sticks, triggers and the D-pad.
    public var button: UInt16 {
        let bit = switch self {
        case .a: XENON_GAMEPAD_A
        case .b: XENON_GAMEPAD_B
        case .x: XENON_GAMEPAD_X
        case .y: XENON_GAMEPAD_Y
        case .leftShoulder: XENON_GAMEPAD_LEFT_SHOULDER
        case .rightShoulder: XENON_GAMEPAD_RIGHT_SHOULDER
        case .leftThumb: XENON_GAMEPAD_LEFT_THUMB
        case .rightThumb: XENON_GAMEPAD_RIGHT_THUMB
        case .back: XENON_GAMEPAD_BACK
        case .start: XENON_GAMEPAD_START
        default: 0
        }
        return UInt16(bit)
    }
}

public struct TouchPlacement: Codable, Equatable, Sendable {
    /// The middle, as a part of the screen.
    public var x: Double
    public var y: Double
    /// The diameter, as a part of the screen's height.
    public var size: Double

    public init(_ x: Double, _ y: Double, _ size: Double) {
        self.x = x
        self.y = y
        self.size = size
    }

    public static let sizes = 0.08...0.5

    /// Inside a screen of this width to height.
    public func clamped(aspect: Double) -> TouchPlacement {
        func part(_ value: Double, _ half: Double) -> Double {
            half >= 0.5 || !value.isFinite ? 0.5 : min(max(value, half), 1 - half)
        }
        let size = size.isFinite ? min(max(size, Self.sizes.lowerBound), Self.sizes.upperBound) : 0.15
        return TouchPlacement(part(x, size / 2 / max(aspect, 0.1)), part(y, size / 2), size)
    }

    public func frame(in screen: CGSize) -> CGRect {
        let side = size * screen.height
        return CGRect(x: x * screen.width - side / 2, y: y * screen.height - side / 2, width: side, height: side)
    }
}

public enum TouchPreset: String, CaseIterable, Identifiable, Sendable {
    case standard, compact, claw

    public var id: Self { self }

    public var title: String {
        switch self {
        case .standard: "Default"
        case .compact: "Compact"
        case .claw: "4-Finger Claw"
        }
    }

    public var layout: TouchLayout {
        switch self {
        case .standard: .standard
        case .compact: .compact
        case .claw: .claw
        }
    }
}

public struct TouchLayout: Codable, Equatable, Sendable {
    /// A control that is not here is hidden.
    public var placements: [TouchControl: TouchPlacement]
    public var opacity = 0.55

    public init(_ placements: [TouchControl: TouchPlacement]) { self.placements = placements }

    public func frame(of control: TouchControl, in screen: CGSize) -> CGRect? {
        guard let placement = placements[control], screen.height > 0 else { return nil }
        return placement.clamped(aspect: screen.width / screen.height).frame(in: screen)
    }

    public mutating func move(_ control: TouchControl, to point: CGPoint, in screen: CGSize) {
        guard var placement = placements[control], screen.width > 0, screen.height > 0 else { return }
        placement.x = point.x / screen.width
        placement.y = point.y / screen.height
        placements[control] = placement.clamped(aspect: screen.width / screen.height)
    }

    public mutating func resize(_ control: TouchControl, to size: Double, in screen: CGSize) {
        guard var placement = placements[control], screen.width > 0, screen.height > 0 else { return }
        placement.size = size
        placements[control] = placement.clamped(aspect: screen.width / screen.height)
    }

    public static let standard = TouchLayout([
        .leftStick: .init(0.14, 0.68, 0.34), .rightStick: .init(0.74, 0.76, 0.30), .dpad: .init(0.29, 0.84, 0.24),
        .a: .init(0.90, 0.72, 0.13), .b: .init(0.955, 0.58, 0.13), .x: .init(0.845, 0.58, 0.13),
        .y: .init(0.90, 0.44, 0.13),
        .leftTrigger: .init(0.07, 0.14, 0.15), .leftShoulder: .init(0.16, 0.14, 0.13),
        .rightTrigger: .init(0.93, 0.14, 0.15), .rightShoulder: .init(0.84, 0.14, 0.13),
        .leftThumb: .init(0.06, 0.38, 0.10), .rightThumb: .init(0.62, 0.90, 0.10),
        .back: .init(0.43, 0.92, 0.09), .start: .init(0.52, 0.92, 0.09),
    ])

    public static let compact = TouchLayout([
        .leftStick: .init(0.11, 0.76, 0.27), .rightStick: .init(0.79, 0.84, 0.23), .dpad: .init(0.24, 0.87, 0.19),
        .a: .init(0.925, 0.80, 0.11), .b: .init(0.965, 0.69, 0.11), .x: .init(0.885, 0.69, 0.11),
        .y: .init(0.925, 0.58, 0.11),
        .leftTrigger: .init(0.05, 0.42, 0.12), .leftShoulder: .init(0.12, 0.42, 0.10),
        .rightTrigger: .init(0.95, 0.40, 0.12), .rightShoulder: .init(0.88, 0.40, 0.10),
        .leftThumb: .init(0.04, 0.58, 0.085), .rightThumb: .init(0.70, 0.93, 0.085),
        .back: .init(0.45, 0.94, 0.08), .start: .init(0.52, 0.94, 0.08),
    ])

    /// Thumbs on the sticks, index fingers on the triggers and the buttons at the top.
    public static let claw = TouchLayout([
        .leftStick: .init(0.14, 0.72, 0.34), .rightStick: .init(0.84, 0.74, 0.34), .dpad: .init(0.30, 0.85, 0.22),
        .a: .init(0.70, 0.60, 0.13), .b: .init(0.70, 0.90, 0.12), .x: .init(0.77, 0.34, 0.14),
        .y: .init(0.68, 0.16, 0.14),
        .leftTrigger: .init(0.09, 0.16, 0.20), .leftShoulder: .init(0.21, 0.14, 0.15),
        .rightTrigger: .init(0.91, 0.16, 0.20), .rightShoulder: .init(0.79, 0.13, 0.15),
        .leftThumb: .init(0.28, 0.48, 0.12), .rightThumb: .init(0.93, 0.42, 0.12),
        .back: .init(0.45, 0.93, 0.08), .start: .init(0.52, 0.93, 0.08),
    ])
}

/// Turns fingers on the overlay into a gamepad.
public struct TouchTracker<Finger: Hashable> {
    private struct Touch {
        var control: TouchControl
        var point: CGPoint
    }

    private var touches: [Finger: Touch] = [:]

    public init() {}

    /// The control nearest to a point that is on it, or just next to it.
    public static func control(at point: CGPoint, layout: TouchLayout, screen: CGSize) -> TouchControl? {
        var best: (control: TouchControl, distance: CGFloat)?
        for control in layout.placements.keys {
            guard let frame = layout.frame(of: control, in: screen) else { continue }
            let distance = hypot(point.x - frame.midX, point.y - frame.midY) / (frame.width / 2)
            if distance <= 1.15, distance < best?.distance ?? .infinity {
                best = (control, distance)
            }
        }
        return best?.control
    }

    /// False if the finger is not on a control.
    @discardableResult
    public mutating func began(_ finger: Finger, at point: CGPoint, layout: TouchLayout, screen: CGSize) -> Bool {
        guard let control = Self.control(at: point, layout: layout, screen: screen) else { return false }
        touches[finger] = Touch(control: control, point: point)
        return true
    }

    /// A finger stays on its stick or D-pad wherever it goes, and slides from one button to the next.
    public mutating func moved(_ finger: Finger, to point: CGPoint, layout: TouchLayout, screen: CGSize) {
        guard var touch = touches[finger] else { return }
        touch.point = point
        if !touch.control.isStick, touch.control != .dpad,
           let control = Self.control(at: point, layout: layout, screen: screen), !control.isStick, control != .dpad {
            touch.control = control
        }
        touches[finger] = touch
    }

    public mutating func ended(_ finger: Finger) { touches[finger] = nil }
    public mutating func endAll() { touches.removeAll() }

    public func gamepad(layout: TouchLayout, screen: CGSize) -> GamepadSnapshot {
        var pad = GamepadSnapshot()
        for touch in touches.values {
            guard let frame = layout.frame(of: touch.control, in: screen) else { continue }
            let offset = SIMD2(Float((touch.point.x - frame.midX) / (frame.width / 2)),
                               Float((frame.midY - touch.point.y) / (frame.height / 2)))
            switch touch.control {
            case .leftStick: pad.leftStick = StickMath.limited(offset)
            case .rightStick: pad.rightStick = StickMath.limited(offset)
            case .leftTrigger: pad.leftTrigger = 1
            case .rightTrigger: pad.rightTrigger = 1
            case .dpad: pad.buttons |= StickMath.dpad(offset)
            default: pad.buttons |= touch.control.button
            }
        }
        return pad
    }
}
