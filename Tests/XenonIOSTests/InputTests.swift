import XCTest
import simd
@testable import XenonIOS

final class InputTests: XCTestCase {
    func testRadialDeadzone() {
        XCTAssertEqual(StickMath.radial(SIMD2(0.1, 0.1), deadzone: 0.2), .zero, "the corner of the zone is outside a circle")
        XCTAssertEqual(StickMath.radial(SIMD2(1, 0), deadzone: 0.2).x, 1)
        XCTAssertEqual(StickMath.radial(SIMD2(0, -0.6), deadzone: 0.2).y, -0.5, accuracy: 1e-6)
        let diagonal = StickMath.radial(SIMD2(1, 1), deadzone: 0.2)
        XCTAssertEqual(length(diagonal), 1, accuracy: 1e-6)
        XCTAssertEqual(diagonal.x, diagonal.y)
        XCTAssertEqual(StickMath.radial(SIMD2(.nan, 0), deadzone: 0.2), .zero)
        XCTAssertEqual(StickMath.radial(.zero, deadzone: 0), .zero)
        XCTAssertEqual(StickMath.int16(-2), -32767)
    }

    func testAimingSlowsTheRightStickOnly() {
        var settings = XenonSettings()
        settings.leftDeadzone = 0
        settings.rightDeadzone = 0
        settings.adsSensitivity = 0.5
        var pad = GamepadSnapshot()
        pad.leftStick = SIMD2(1, 0)
        pad.rightStick = SIMD2(1, 0)
        XCTAssertEqual(pad.xinput(settings: settings).thumb_rx, 32767)
        pad.leftTrigger = 1
        let aiming = pad.xinput(settings: settings)
        XCTAssertEqual(aiming.thumb_rx, 16384)
        XCTAssertEqual(aiming.thumb_lx, 32767)
        XCTAssertEqual(aiming.left_trigger, 255)
        XCTAssertEqual(pad.xinput(settings: settings, gyro: SIMD2(0, 1)).thumb_ry, StickMath.int16(0.5))
    }

    func testMergedPads() {
        var one = GamepadSnapshot()
        one.buttons = UInt16(XENON_GAMEPAD_A)
        one.leftStick = SIMD2(0.2, 0)
        var two = GamepadSnapshot()
        two.buttons = UInt16(XENON_GAMEPAD_START)
        two.leftStick = SIMD2(0, -0.9)
        two.rightTrigger = 1
        let both = one.merged(with: two)
        XCTAssertEqual(both.buttons, UInt16(XENON_GAMEPAD_A | XENON_GAMEPAD_START))
        XCTAssertEqual(both.leftStick, SIMD2(0, -0.9))
        XCTAssertEqual(both.rightTrigger, 1)
        one.buttons = 0
        XCTAssertFalse(one.isActive, "a stick that drifts")
        XCTAssertTrue(two.isActive)
    }

    func testGyroDirections() {
        var settings = GyroSettings()
        // Turning right is a negative turn around whatever axis points up.
        XCTAssertEqual(GyroMath.aim(rate: SIMD3(0, -1, 0), orientation: .portrait, settings: settings), SIMD2(1, 0))
        XCTAssertEqual(GyroMath.aim(rate: SIMD3(-1, 0, 0), orientation: .landscapeTopLeft, settings: settings), SIMD2(1, 0))
        XCTAssertEqual(GyroMath.aim(rate: SIMD3(1, 0, 0), orientation: .landscapeTopRight, settings: settings), SIMD2(1, 0))
        XCTAssertEqual(GyroMath.aim(rate: SIMD3(0, -1, 0), orientation: .landscapeTopLeft, settings: settings), SIMD2(0, 1))
        settings.sensitivityX = 2
        settings.invertY = true
        XCTAssertEqual(GyroMath.aim(rate: SIMD3(1, -1, 0), orientation: .portrait, settings: settings), SIMD2(2, -1))
    }

    @MainActor
    func testGyroDeltaAddsUp() {
        let gyro = XenonGyroController()
        gyro.orientation = .portrait
        gyro.add(rate: SIMD3(0, -1, 0), seconds: 0.25)
        gyro.add(rate: SIMD3(0, -1, 0), seconds: 0.25)
        XCTAssertEqual(gyro.takeDelta().x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(gyro.takeDelta(), .zero)
    }

    // MARK: Touch

    private let phone = CGSize(width: 852, height: 393)
    private let tablet = CGSize(width: 1180, height: 820)

    func testControlsStayOnTheScreen() throws {
        for screen in [phone, tablet] {
            let bounds = CGRect(origin: .zero, size: screen).insetBy(dx: -0.01, dy: -0.01)
            for preset in TouchPreset.allCases {
                for control in TouchControl.allCases {
                    let frame = try XCTUnwrap(preset.layout.frame(of: control, in: screen))
                    XCTAssertTrue(bounds.contains(frame), "\(control) of \(preset.title)")
                }
            }
            var layout = TouchLayout.standard
            layout.move(.a, to: CGPoint(x: -500, y: 9999), in: screen)
            layout.resize(.a, to: 40, in: screen)
            XCTAssertTrue(bounds.contains(try XCTUnwrap(layout.frame(of: .a, in: screen))))
            XCTAssertEqual(layout.placements[.a]?.size, TouchPlacement.sizes.upperBound)
            layout.resize(.a, to: .nan, in: screen)
            XCTAssertTrue(bounds.contains(try XCTUnwrap(layout.frame(of: .a, in: screen))))
        }
    }

    func testPresetControlsDoNotCoverEachOther() throws {
        for preset in TouchPreset.allCases {
            let frames = try TouchControl.allCases.map { ($0, try XCTUnwrap(preset.layout.frame(of: $0, in: phone))) }
            for (i, one) in frames.enumerated() {
                for two in frames[(i + 1)...] {
                    let distance = hypot(one.1.midX - two.1.midX, one.1.midY - two.1.midY)
                    XCTAssertGreaterThanOrEqual(distance, (one.1.width + two.1.width) / 2 * 0.95,
                                                "\(one.0) and \(two.0) of \(preset.title)")
                }
            }
        }
    }

    func testFourFingers() throws {
        let layout = TouchLayout.claw
        func middle(_ control: TouchControl) throws -> CGPoint {
            let frame = try XCTUnwrap(layout.frame(of: control, in: phone))
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        var tracker = TouchTracker<Int>()
        let stick = try middle(.leftStick)
        XCTAssertTrue(tracker.began(1, at: stick, layout: layout, screen: phone))
        tracker.moved(1, to: CGPoint(x: stick.x, y: stick.y - 2000), layout: layout, screen: phone)
        tracker.began(2, at: try middle(.leftTrigger), layout: layout, screen: phone)
        tracker.began(3, at: try middle(.rightTrigger), layout: layout, screen: phone)
        tracker.began(4, at: try middle(.x), layout: layout, screen: phone)
        XCTAssertFalse(tracker.began(5, at: CGPoint(x: phone.width / 2, y: phone.height / 2), layout: layout, screen: phone))

        var pad = tracker.gamepad(layout: layout, screen: phone)
        XCTAssertEqual(pad.leftStick, SIMD2(0, 1), "up, and not past the rim")
        XCTAssertEqual([pad.leftTrigger, pad.rightTrigger], [1, 1])
        XCTAssertEqual(pad.buttons, UInt16(XENON_GAMEPAD_X))

        tracker.moved(4, to: try middle(.y), layout: layout, screen: phone)
        tracker.ended(2)
        pad = tracker.gamepad(layout: layout, screen: phone)
        XCTAssertEqual(pad.buttons, UInt16(XENON_GAMEPAD_Y), "slid to the next button")
        XCTAssertEqual(pad.leftTrigger, 0)
        tracker.endAll()
        XCTAssertEqual(tracker.gamepad(layout: layout, screen: phone), GamepadSnapshot())
    }

    func testDpadDiagonal() {
        XCTAssertEqual(StickMath.dpad(SIMD2(0.5, 0.5)), UInt16(XENON_GAMEPAD_DPAD_UP | XENON_GAMEPAD_DPAD_RIGHT))
        XCTAssertEqual(StickMath.dpad(SIMD2(-0.8, 0.1)), UInt16(XENON_GAMEPAD_DPAD_LEFT))
        XCTAssertEqual(StickMath.dpad(SIMD2(0.1, 0.1)), 0)
    }

    @MainActor
    func testSettingsAreKept() throws {
        let name = "xenon-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults)
        store.settings.touchLayout = .claw
        store.settings.powerMode = .cool
        XCTAssertEqual(SettingsStore(defaults: defaults).settings, store.settings)
    }
}
