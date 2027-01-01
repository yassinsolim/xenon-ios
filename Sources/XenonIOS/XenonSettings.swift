import Foundation
import Observation

public enum PowerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case cool, whisper, balanced, proMotion

    public var id: Self { self }

    public var title: String {
        switch self {
        case .cool: "Cool 40"
        case .whisper: "Whisper 60"
        case .balanced: "Balanced"
        case .proMotion: "ProMotion 120"
        }
    }

    public var detail: String {
        switch self {
        case .cool: "40 frames per second on a 120 Hz display, 30 on others."
        case .whisper: "60 frames per second at three quarters of the resolution."
        case .balanced: "60 frames per second."
        case .proMotion: "Up to 120 frames per second, if the display and the title can."
        }
    }

    var rate: Int {
        switch self {
        case .cool: 40
        case .whisper, .balanced: 60
        case .proMotion: 120
        }
    }

    var renderScale: Double { self == .whisper ? 0.75 : 1 }
}

/// The highest frame rate to aim for, and the part of the chosen resolution to render.
public struct FrameTarget: Equatable, Sendable {
    public var rate: Int
    public var renderScale: Double

    /// The power mode, held back when the device is hot. The rate always divides that of the display, so that every
    /// frame is shown for the same time.
    public init(mode: PowerMode, thermalState: ProcessInfo.ThermalState, displayRate: Int) {
        var wanted = mode.rate
        renderScale = mode.renderScale
        switch thermalState {
        case .serious:
            wanted = wanted > 60 ? 60 : 40
        case .critical:
            wanted = 30
            renderScale = min(renderScale, 0.75)
        default:
            break
        }
        let display = max(displayRate, 30)
        rate = [120, 60, 40, 30].first { $0 <= wanted && display % $0 == 0 } ?? min(wanted, display)
    }
}

public enum AspectMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fit, fill, ultrawide

    public var id: Self { self }

    public var title: String {
        switch self {
        case .fit: "Fit"
        case .fill: "Fill"
        case .ultrawide: "Ultrawide"
        }
    }
}

public struct XenonSettings: Codable, Equatable, Sendable {
    public var powerMode = PowerMode.balanced
    /// 1 is the console's 1280x720.
    public var resolutionScale = 1.5
    public var aspectMode = AspectMode.fit
    public var hdr = true
    public var sharpness = 0.0
    public var crt = 0.0

    public var leftDeadzone = 0.12
    public var rightDeadzone = 0.12
    /// How fast the right stick and the gyro turn while the left trigger is held.
    public var adsSensitivity = 0.7
    public var gyro = GyroSettings()
    /// 0 turns rumble off.
    public var rumble = 1.0

    public var showsHUD = true
    /// The middle of the performance display, as a part of the screen.
    public var hudPosition = CGPoint(x: 0.5, y: 0.06)
    public var touchLayout = TouchLayout.standard

    public init() {}
}

public struct GyroSettings: Codable, Equatable, Sendable {
    public enum Activation: String, Codable, CaseIterable, Identifiable, Sendable {
        case off, aiming, always

        public var id: Self { self }

        public var title: String {
            switch self {
            case .off: "Off"
            case .aiming: "While aiming"
            case .always: "Always"
            }
        }
    }

    public var activation = Activation.off
    public var sensitivityX = 1.0
    public var sensitivityY = 1.0
    public var invertX = false
    public var invertY = false

    public init() {}
}

/// Keeps the settings in the user defaults.
@MainActor @Observable
public final class SettingsStore {
    private static let key = "xenon.settings"
    @ObservationIgnored private let defaults: UserDefaults

    public var settings: XenonSettings {
        didSet {
            if settings != oldValue {
                defaults.set(try? JSONEncoder().encode(settings), forKey: Self.key)
            }
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(XenonSettings.self, from: $0) }
            ?? XenonSettings()
    }
}
