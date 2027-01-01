import CoreHaptics
import Foundation
import GameController
import simd

/// Controllers, touch and gyro in, XINPUT_GAMEPAD and rumble out.
@MainActor
public final class XenonGamepadManager {
    public var settings = XenonSettings() {
        didSet { settingsChanged() }
    }

    /// The overlay, for the first player.
    public var touch = GamepadSnapshot() {
        didSet {
            guard touch != oldValue else { return }
            if touch.isActive { isUsingController = false }
            update(user: 0)
        }
    }

    public let gyro = XenonGyroController()
    /// Whether the first player last used a controller, and not the screen. One that is only connected does not count.
    public private(set) var isUsingController = false {
        didSet {
            guard isUsingController != oldValue else { return }
            (isUsingController ? deviceRumble : slots[0]?.rumble)?.silence()
            onInputChanged?()
        }
    }
    /// Called when `isUsingController` changes.
    public var onInputChanged: (() -> Void)?

    @MainActor
    private final class Slot {
        let controller: GCController
        let rumble: RumbleDriver

        init(controller: GCController) {
            self.controller = controller
            rumble = RumbleDriver(controller: controller)
        }
    }

    private let xam: Xam
    private var slots = [Slot?](repeating: nil, count: Int(XENON_USER_COUNT))
    private var observers: [any NSObjectProtocol] = []
    private var deviceRumble: RumbleDriver?

    public init(xam: Xam = .shared) { self.xam = xam }

    /// Connects the first player, who may play by touch, and every controller there is.
    public func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
                nonisolated(unsafe) let controller = note.object as? GCController
                MainActor.assumeIsolated { self?.connect(controller) }
            },
            center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
                nonisolated(unsafe) let controller = note.object as? GCController
                MainActor.assumeIsolated { self?.disconnect(controller) }
            },
        ]
        deviceRumble = RumbleDriver.device()
        gyro.onUpdate = { [weak self] in self?.update(user: 0) }
        for controller in GCController.controllers() {
            connect(controller)
        }
        settingsChanged()
    }

    public func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        gyro.stop()
        for user in slots.indices {
            slots[user]?.controller.extendedGamepad?.valueChangedHandler = nil
            slots[user]?.rumble.stop()
            slots[user] = nil
            xam.setGamepad(nil, user: UInt32(user))
        }
        deviceRumble?.stop()
        deviceRumble = nil
        touch = GamepadSnapshot()
    }

    /// Brings the motors up to date. Call it about 60 times a second.
    public func updateRumble(seconds: Float) {
        for (user, slot) in slots.enumerated() {
            let device = user == 0 && !isUsingController ? deviceRumble : nil
            guard let driver = device ?? slot?.rumble else { continue }
            driver.update(xam.vibration(user: UInt32(user)), intensity: Float(settings.rumble), seconds: seconds)
        }
    }

    private func connect(_ controller: GCController?) {
        guard let controller, let pad = controller.extendedGamepad, !slots.contains(where: { $0?.controller === controller }),
              let user = slots.firstIndex(where: { $0 == nil }) else { return }
        slots[user] = Slot(controller: controller)
        controller.playerIndex = GCControllerPlayerIndex(rawValue: user) ?? .indexUnset
        controller.handlerQueue = .main
        // These would take screenshots or open the system's own menus.
        pad.buttonOptions?.preferredSystemGestureState = .disabled
        pad.buttonMenu.preferredSystemGestureState = .disabled
        pad.valueChangedHandler = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.controllerChanged(user: user) }
        }
        update(user: user)
    }

    private func disconnect(_ controller: GCController?) {
        guard let user = slots.firstIndex(where: { $0 != nil && $0?.controller === controller }) else { return }
        slots[user]?.rumble.stop()
        slots[user] = nil
        if user == 0 {
            isUsingController = false
            update(user: 0)
        } else {
            xam.setGamepad(nil, user: UInt32(user))
        }
    }

    private func controllerChanged(user: Int) {
        if user == 0, let pad = slots[0]?.controller.extendedGamepad, GamepadSnapshot(pad).isActive {
            isUsingController = true
        }
        update(user: user)
    }

    private func settingsChanged() {
        gyro.settings = settings.gyro
        guard !observers.isEmpty else { return }
        if settings.gyro.activation == .off {
            gyro.stop()
        } else {
            gyro.start()
        }
        update(user: 0)
    }

    private func update(user: Int) {
        guard !observers.isEmpty else { return }
        var pad = slots[user]?.controller.extendedGamepad.map(GamepadSnapshot.init) ?? GamepadSnapshot()
        var turn = SIMD2<Float>.zero
        if user == 0 {
            pad = pad.merged(with: touch)
            if settings.gyro.activation == .always || (settings.gyro.activation == .aiming && pad.isAiming) {
                turn = GyroMath.stick(gyro.aim)
            }
        }
        xam.setGamepad(pad.xinput(settings: settings, gyro: turn), user: UInt32(user))
    }
}

extension GamepadSnapshot {
    @MainActor
    init(_ pad: GCExtendedGamepad) {
        self.init()
        let pressed: [(GCControllerButtonInput?, Int)] = [
            (pad.dpad.up, XENON_GAMEPAD_DPAD_UP), (pad.dpad.down, XENON_GAMEPAD_DPAD_DOWN),
            (pad.dpad.left, XENON_GAMEPAD_DPAD_LEFT), (pad.dpad.right, XENON_GAMEPAD_DPAD_RIGHT),
            (pad.buttonMenu, XENON_GAMEPAD_START), (pad.buttonOptions, XENON_GAMEPAD_BACK),
            (pad.leftThumbstickButton, XENON_GAMEPAD_LEFT_THUMB), (pad.rightThumbstickButton, XENON_GAMEPAD_RIGHT_THUMB),
            (pad.leftShoulder, XENON_GAMEPAD_LEFT_SHOULDER), (pad.rightShoulder, XENON_GAMEPAD_RIGHT_SHOULDER),
            (pad.buttonHome, XENON_GAMEPAD_GUIDE),
            (pad.buttonA, XENON_GAMEPAD_A), (pad.buttonB, XENON_GAMEPAD_B),
            (pad.buttonX, XENON_GAMEPAD_X), (pad.buttonY, XENON_GAMEPAD_Y),
        ]
        for (button, bit) in pressed where button?.isPressed == true {
            buttons |= UInt16(bit)
        }
        leftTrigger = pad.leftTrigger.value
        rightTrigger = pad.rightTrigger.value
        leftStick = SIMD2(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value)
        rightStick = SIMD2(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value)
    }
}

/// The console's two motors: the heavy one is low and dull, the light one high and sharp.
@MainActor
final class RumbleDriver {
    private let low: RumbleMotor?
    private let high: RumbleMotor?
    private var level = xenon_rumble()

    init(controller: GCController) {
        let haptics = controller.haptics
        func engine(_ locality: GCHapticsLocality) -> CHHapticEngine? {
            haptics?.supportedLocalities.contains(locality) == true ? haptics?.createEngine(withLocality: locality) : nil
        }
        if let left = engine(.leftHandle), let right = engine(.rightHandle) {
            low = RumbleMotor(engine: left, sharpness: 0.1)
            high = RumbleMotor(engine: right, sharpness: 0.9)
        } else {
            let shared = haptics?.createEngine(withLocality: .default)
            low = shared.map { RumbleMotor(engine: $0, sharpness: 0.1) }
            high = shared.map { RumbleMotor(engine: $0, sharpness: 0.9) }
        }
    }

    private init(engine: CHHapticEngine) {
        low = RumbleMotor(engine: engine, sharpness: 0.1)
        high = RumbleMotor(engine: engine, sharpness: 0.9)
    }

    /// The motor of the phone itself.
    static func device() -> RumbleDriver? {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics, let engine = try? CHHapticEngine() else {
            return nil
        }
        engine.playsHapticsOnly = true
        return RumbleDriver(engine: engine)
    }

    func update(_ vibration: xenon_vibration, intensity: Float, seconds: Float) {
        level = xenon_rumble_step(level, vibration, intensity, seconds)
        low?.set(level.low)
        high?.set(level.high)
    }

    func silence() {
        level = xenon_rumble()
        low?.set(0)
        high?.set(0)
    }

    func stop() {
        silence()
        low?.stop()
        high?.stop()
    }
}

/// An endless vibration of which only the strength changes.
@MainActor
private final class RumbleMotor {
    private let engine: CHHapticEngine
    private let sharpness: Float
    private var player: (any CHHapticAdvancedPatternPlayer)?
    private var current: Float = 0

    init(engine: CHHapticEngine, sharpness: Float) {
        self.engine = engine
        self.sharpness = sharpness
    }

    func set(_ strength: Float) {
        guard abs(strength - current) > 0.01 || (strength == 0 && current != 0) else { return }
        do {
            if strength == 0 {
                current = 0
                try player?.stop(atTime: CHHapticTimeImmediate)
                player = nil
                return
            }
            let playing = try player ?? start()
            try playing.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: strength,
                                                                 relativeTime: 0)], atTime: CHHapticTimeImmediate)
            current = strength
        } catch {
            // The system stopped the engine, for example in the background. The next change starts it again.
            player = nil
            current = 0
        }
    }

    func stop() {
        player = nil
        engine.stop()
    }

    private func start() throws -> any CHHapticAdvancedPatternPlayer {
        try engine.start()
        let length: TimeInterval = 10
        let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: 0, duration: length)
        let player = try engine.makeAdvancedPlayer(with: CHHapticPattern(events: [event], parameters: []))
        player.loopEnabled = true
        player.loopEnd = length
        try player.start(atTime: CHHapticTimeImmediate)
        self.player = player
        return player
    }
}
