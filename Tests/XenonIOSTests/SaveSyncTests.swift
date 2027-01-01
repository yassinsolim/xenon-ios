import XCTest
@testable import XenonIOS

/// Two devices of one account against the server of the demo.
final class SaveSyncTests: XCTestCase {
    private let title: UInt32 = 0x5845_5042

    private struct Device {
        var sync: SaveSync
        var content: URL

        func save(_ name: String) -> URL { content.appending(path: "Content/58455042/00000001/\(name)") }

        func write(_ text: String, _ path: String, in name: String) throws {
            let file = save(name).appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        func slot() async throws -> SaveSlot {
            let all = try await sync.slots().slots
            XCTAssertEqual(all.count, 1)
            return try XCTUnwrap(all.first)
        }
    }

    private func device(_ server: XenonLiveDemo, _ cipher: SaveCipher) throws -> Device {
        let content = try temporaryFolder()
        let client = XenonLiveClient(url: URL(string: "https://demo.invalid")!, audience: "demo", identity: XenonLiveIdentity(),
                                     transport: server)
        return Device(sync: SaveSync(client: client, cipher: cipher, content: content, records: content.appending(path: "r.json")),
                      content: content)
    }

    func testTwoDevices() async throws {
        let server = XenonLiveDemo(), cipher = SaveCipher()
        let phone = try device(server, cipher), pad = try device(server, cipher)
        try phone.write("one", "save.dat", in: "My Career")
        try phone.write("two", "sub/more.dat", in: "My Career")

        var slot = try await phone.slot()
        XCTAssertEqual(slot.status, .notUploaded)
        try await phone.sync.upload(slot)
        slot = try await phone.slot()
        XCTAssertEqual(slot.status, .synced)
        var check = try await phone.sync.verify(slot)
        XCTAssertEqual(check, .same)

        slot = try await pad.slot()
        XCTAssertEqual(slot.status, .onlyInCloud)
        check = try await pad.sync.verify(slot)
        XCTAssertEqual(check, .intact)
        try await pad.sync.download(slot)
        XCTAssertEqual(try String(contentsOf: pad.save("My Career").appending(path: "sub/more.dat"), encoding: .utf8), "two")

        try pad.write("three", "save.dat", in: "My Career")
        slot = try await pad.slot()
        XCTAssertEqual(slot.status, .changedHere)
        try await pad.sync.upload(slot)
        let stale = slot
        slot = try await phone.slot()
        XCTAssertEqual(slot.status, .changedInCloud)
        try phone.write("four", "save.dat", in: "My Career")
        slot = try await phone.slot()
        XCTAssertEqual(slot.status, .changedInBoth)
        try await phone.sync.download(slot)
        XCTAssertEqual(try String(contentsOf: phone.save("My Career").appending(path: "save.dat"), encoding: .utf8), "three")

        // What the player saw is not what is there anymore.
        do {
            try await pad.sync.upload(stale)
            XCTFail("replaced a version the player did not see")
        } catch let error as XenonLiveError {
            XCTAssertEqual(error.code, "version_conflict")
        }
    }

    func testAnotherKeyCannotRead() async throws {
        let server = XenonLiveDemo()
        let mine = try device(server, SaveCipher()), other = try device(server, SaveCipher())
        try mine.write("one", "save.dat", in: "a")
        try await mine.sync.upload(mine.slot())
        let slot = try await other.slot()
        do {
            try await other.sync.download(slot)
            XCTFail("opened with another key")
        } catch {
            XCTAssertEqual(error as? SaveSync.Failure, .otherKey)
        }
    }

    func testLargeSavesStayHere() async throws {
        let phone = try device(XenonLiveDemo(), SaveCipher())
        try phone.write(String(repeating: "x", count: SaveSync.sizeLimit), "save.dat", in: "a")
        let slot = try await phone.slot()
        XCTAssertEqual(slot.status, .tooLarge)
    }

    func testSlotNames() {
        XCTAssertEqual(SaveSync.slot(for: "slot_1.sav"), "slot_1.sav")
        XCTAssertNotEqual(SaveSync.slot(for: "Career"), SaveSync.slot(for: "career"))
        for name in ["Career", "..", "é/", String(repeating: "a", count: 60)] {
            let slot = SaveSync.slot(for: name)
            XCTAssertNotNil(slot.wholeMatch(of: #/[a-z0-9_-]{1,32}/#), slot)
        }
    }

    func testBundlesStayInTheirFolder() {
        XCTAssertTrue(SaveBundle(name: "a", files: ["b/c": Data()]).isSafe)
        for path in ["../b", "/b", "a//b", "a/..", ""] {
            XCTAssertFalse(SaveBundle(name: "a", files: [path: Data()]).isSafe, path)
        }
        XCTAssertFalse(SaveBundle(name: "..", files: [:]).isSafe)
    }

    func testJoinReachesThePort() async throws {
        let demo = try await XenonLiveDemo.start()
        var lobby = try await demo.client.lobbies()[0]
        let xam = Xam.shared
        xam.reset(unlocked: [])
        XCTAssertTrue(xam.setJoin(lobby))
        var join = xenon_join()
        XCTAssertTrue(xenon_xam_take_join(xam.handle, &join))
        XCTAssertEqual(withUnsafeBytes(of: join.lobby_code) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }, lobby.lobbyCode)
        XCTAssertFalse(xenon_xam_take_join(xam.handle, &join), "it is given once")
        lobby.joinToken = String(repeating: "x", count: 200)
        XCTAssertFalse(xam.setJoin(lobby))
    }
}
