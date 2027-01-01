import AVFoundation
import SwiftUI
import XCTest
@testable import XenonIOS
@testable import XenonLauncherUI

@MainActor
final class ViewTests: XCTestCase {
    /// Pictures of the overlays. With XENON_SNAPSHOTS set to a directory they are kept there.
    private func snapshot(_ name: String, _ size: CGSize, _ view: some View) throws {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, Int(size.width) * 2)
        guard let directory = ProcessInfo.processInfo.environment["XENON_SNAPSHOTS"] else { return }
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try png.write(to: URL(filePath: directory).appending(path: name + ".png"))
    }

    func testOverlays() throws {
        let phone = CGSize(width: 852, height: 393)
        var performance = PlayModel.Performance()
        performance.frames.framesPerSecond = 59.9
        performance.frames.onePercentLow = 54
        performance.frames.frameMilliseconds = 16.7
        performance.memoryMB = 1210
        var pad = GamepadSnapshot()
        pad.leftStick = SIMD2(0.6, 0.7)
        pad.buttons = UInt16(XENON_GAMEPAD_A)
        for preset in TouchPreset.allCases {
            try snapshot("touch-\(preset.rawValue)", phone, ZStack {
                Color(white: 0.2)
                TouchControls(layout: preset.layout, pad: pad)
                PerformanceHUD(performance: performance)
            })
        }
        let achievement = Achievement(id: 1, gamerscore: 25, name: "First Lap", detail: "")
        try snapshot("toast", CGSize(width: 480, height: 120), ZStack {
            Color(white: 0.2)
            AchievementToast(achievement: achievement, isOpen: true)
        })
        try snapshot("editor", phone, TouchLayoutEditor(layout: .constant(.standard)) {})
        let card = LiveGamerCard(xuid: "1", gamertag: "Player M0X1", friendCode: "7K3Q-M0X1", online: true, status: "online",
                                 avatarId: 90, presence: nil, motto: "Sideways", bio: "", zone: "recreation", createdAt: nil,
                                 gamerscore: 1250, isFriend: false, recentGames: [
                                     .init(titleId: "58455042", titleName: "Example Racer", lastPlayedAt: 0, unlockedCount: 2, gamerscore: 50),
                                 ])
        try snapshot("gamer-card", CGSize(width: 420, height: 190), GamerCard(card: card).foregroundStyle(.white))
    }

    func testPressedControls() {
        var pad = GamepadSnapshot()
        pad.buttons = UInt16(XENON_GAMEPAD_X | XENON_GAMEPAD_DPAD_LEFT)
        pad.rightTrigger = 1
        XCTAssertEqual(TouchControl.allCases.filter { $0.isPressed(in: pad) }, [.dpad, .x, .rightTrigger])
    }

    func testChimeIsASound() throws {
        XCTAssertEqual(try AVAudioPlayer(data: Chime.wave).duration, 0.9, accuracy: 0.01)
    }
}
