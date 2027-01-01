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

    func testLiveScreens() async throws {
        let demo = try await XenonLiveDemo.start()
        let phone = CGSize(width: 760, height: 520)
        func picture(_ name: String, _ view: some View) throws {
            try snapshot(name, phone, view.padding().frame(maxHeight: .infinity, alignment: .top)
                .background(Theme.backdrop).foregroundStyle(.white).tint(Theme.emerald))
        }
        let me = try await demo.client.myCard()
        let table = try await demo.client.leaderboard(title: XenonLiveDemo.racer, board: "lap.harbor")
        try picture("leaderboard", LeaderboardTable(table: table, me: me.xuid))
        let lobbies = try await demo.client.lobbies()
        try picture("lobbies", LobbyList(lobbies: lobbies, obstacle: { $0.hasRoom ? nil : "Full" }, copy: { _ in }, join: { _ in }))
        let players = try await demo.client.recentPlayers()
        try picture("recent-players", RecentPlayerList(players: players, requested: [players[2].xuid], add: { _ in }))
        let saves = try await demo.saves.slots()
        try picture("cloud-saves", SaveList(slots: saves.slots, cloud: saves.cloud, title: { String($0, radix: 16) }, act: { _, _ in }))
    }

    func testDemoModel() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let live = LiveModel(defaults: defaults)
        try await live.startDemo()
        XCTAssertEqual(live.status, .signedIn)
        XCTAssertEqual(live.friends.count, 3)
        XCTAssertEqual(live.boards(of: XenonLiveDemo.racer).count, 3)
        let stranger = try await live.connected().recentPlayers()[0]
        try await live.addFriend(code: stranger.friendCode)
        XCTAssertEqual(live.requested.map(\.xuid), [stranger.xuid])
        await live.endDemo()
        XCTAssertEqual(live.status, .notSetUp)
        XCTAssertNil(live.card)
        XCTAssertTrue(live.requested.isEmpty)
    }

    func testAsksBeforeProgressIsLost() {
        var slot = SaveSlot(titleID: 1, slot: "a", name: "a", local: .init(size: 1, modifiedAt: .now),
                            cloud: LiveSave(titleId: "00000001", titleName: nil, slot: "a", version: 1, size: 1, updatedAt: 0,
                                            nonce: "", sha256: ""), status: .changedHere)
        XCTAssertFalse(slot.canLoseProgress(.upload))
        XCTAssertTrue(slot.canLoseProgress(.download))
        slot.status = .changedInCloud
        XCTAssertTrue(slot.canLoseProgress(.upload))
        XCTAssertFalse(slot.canLoseProgress(.download))
        slot.status = .unverified
        XCTAssertTrue(slot.canLoseProgress(.upload))
        XCTAssertTrue(slot.canLoseProgress(.download))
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
