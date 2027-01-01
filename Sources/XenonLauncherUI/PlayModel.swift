import AVFoundation
import Foundation
import MetalKit
import Observation
import XenonIOS

/// One title while it runs.
@MainActor @Observable
final class PlayModel {
    struct Performance: Equatable {
        var frames = FrameStatistics.Summary()
        var memoryMB = 0
        var thermalState = ProcessInfo.ThermalState.nominal
        var targetRate = 60
    }

    let game: Game
    let lobby: LiveLobby?
    let session = PortSession()
    private(set) var performance = Performance()
    private(set) var toast: Achievement?
    private(set) var isUsingController = false
    private(set) var failure: String?
    var isPausedMenuShown = false

    @ObservationIgnored let renderer: XenonMetalRenderer
    @ObservationIgnored let gamepads = XenonGamepadManager()
    @ObservationIgnored private let library: GameLibrary
    @ObservationIgnored private let live: LiveModel
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var toastEnds = Date.distantPast
    @ObservationIgnored private var chime: AVAudioPlayer?

    init(game: Game, joining lobby: LiveLobby? = nil, library: GameLibrary, live: LiveModel, settings: XenonSettings) throws {
        self.game = game
        self.lobby = lobby
        self.library = library
        self.live = live
        renderer = try XenonMetalRenderer()
        apply(settings)
    }

    func apply(_ settings: XenonSettings) {
        renderer.settings = settings
        gamepads.settings = settings
    }

    /// Starts the title when its view is on the screen.
    func start(view: MTKView) {
        guard session.phase == .idle, failure == nil else { return }
        let titleDraws = (game.port?.flags ?? 0) & UInt32(XENON_PORT_OWNS_LAYER) != 0
        renderer.onTargetChanged = { [weak self] in
            guard let self else { return }
            session.setRate(renderer.target.rate)
        }
        renderer.attach(to: view, titleDraws: titleDraws)
        gamepads.onInputChanged = { [weak self] in
            guard let self else { return }
            isUsingController = gamepads.isUsingController
        }
        gamepads.start()
        do {
            try session.start(game, joining: lobby, layer: view.layer as? CAMetalLayer, renderer: renderer,
                              display: view.drawableSize)
            try library.update(game.id) { $0.lastPlayedAt = Date() }
        } catch {
            failure = error.localizedDescription
        }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func close() {
        timer?.invalidate()
        timer = nil
        gamepads.stop()
        session.requestStop()
    }

    private func tick() {
        gamepads.updateRumble(seconds: 1.0 / 60)
        let now = Date()
        if toast != nil, now >= toastEnds {
            toast = nil
        } else if toast == nil, now >= toastEnds.addingTimeInterval(0.4), let next = Xam.shared.nextToast() {
            show(next, until: now.addingTimeInterval(4.5))
        }
        ticks += 1
        if ticks % 30 == 0 {
            let new = Performance(frames: renderer.mailbox.summary, memoryMB: Int((memoryFootprint() ?? 0) >> 20),
                                  thermalState: renderer.thermalState, targetRate: renderer.target.rate)
            if new != performance {
                performance = new
            }
        }
    }

    private func show(_ achievement: Achievement, until end: Date) {
        toast = achievement
        toastEnds = end
        chime = try? AVAudioPlayer(data: Chime.wave)
        chime?.play()
        try? library.update(game.id) {
            $0.earned.append(EarnedAchievement(id: achievement.id, gamerscore: achievement.gamerscore,
                                               name: achievement.name, unlockedAt: Date()))
        }
        Task { await live.sync(library) }
    }
}

/// The sound of an achievement: two soft bell tones, made here.
enum Chime {
    static let wave: Data = {
        let rate = 44_100
        let count = rate * 9 / 10
        var samples = [Int16](repeating: 0, count: count)
        for at in 0..<count {
            let time = Double(at) / Double(rate)
            var value = 0.0
            for (start, pitch) in [(0.0, 783.99), (0.13, 1174.66)] where time >= start {
                let t = time - start
                let tone = sin(2 * .pi * pitch * t) + 0.3 * sin(2 * .pi * pitch * 2.76 * t) * exp(-9 * t)
                value += tone * exp(-5.5 * t) * min(t / 0.004, 1)
            }
            samples[at] = Int16(value * 0.22 * 32767)
        }
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append(UInt32(36 + count * 2))
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(Data("data".utf8))
        append(UInt32(count * 2))
        samples.forEach { append($0) }
        return data
    }()
}
