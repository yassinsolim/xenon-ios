import XCTest
@testable import XenonIOS

final class CoreTests: XCTestCase {
    func testTiledOffsets() {
        // x, y, width, bytes per block, block offset; worked out by hand from the address layout.
        let vectors: [(UInt32, UInt32, UInt32, UInt32, UInt32)] = [
            (0, 0, 32, 4, 0), (0, 1, 32, 4, 4), (4, 0, 32, 4, 8), (8, 0, 32, 4, 16), (0, 8, 32, 4, 288),
            (0, 16, 32, 4, 512), (32, 0, 64, 4, 1024), (31, 31, 32, 4, 991),
        ]
        for (x, y, width, bytes, offset) in vectors {
            XCTAssertEqual(xenon_tiled_offset_2d(x, y, width, bytes), offset, "(\(x), \(y))")
            var (backX, backY): (UInt32, UInt32) = (0, 0)
            xenon_tiled_position_2d(offset, width, bytes, &backX, &backY)
            XCTAssertEqual([backX, backY], [x, y])
        }
    }

    func testGuestMemoryIsBigEndian() throws {
        let memory = try XCTUnwrap(GuestMemory())
        XCTAssertEqual(memory.pageSize % 16384, 0)
        XCTAssertNil(memory.readUInt32(0x8200_0000), "nothing is committed yet")
        XCTAssertTrue(memory.commit(0x8200_0000, size: 8))
        XCTAssertTrue(memory.write(UInt32(0x1122_3344), to: 0x8200_0002))
        XCTAssertEqual(memory.base[0x8200_0002], 0x11)
        XCTAssertEqual(memory.readUInt16(0x8200_0004), 0x3344)
    }

    func testAchievementToasts() {
        let xam = Xam()
        xenon_xam_register_achievement(xam.handle, 7, 25, "First Lap", "Finish a lap.")
        xam.setGamepad(xenon_gamepad(), user: 0)
        let ids: [UInt32] = [7, 7, 300]
        XCTAssertEqual(xenon_xam_write_achievements(xam.handle, 0, ids, 3), 0)
        XCTAssertEqual(xam.nextToast(), Achievement(id: 7, gamerscore: 25, name: "First Lap", detail: "Finish a lap."))
        XCTAssertEqual(xam.nextToast()?.id, 300)
        XCTAssertNil(xam.nextToast())

        xam.reset(unlocked: [7])
        xenon_xam_write_achievements(xam.handle, 0, ids, 1)
        XCTAssertNil(xam.nextToast(), "earned in an earlier session")
    }

    func testRumbleRisesAndFalls() {
        let full = xenon_vibration(left_motor: 65535, right_motor: 65535)
        var level = xenon_rumble_step(xenon_rumble(), full, 1, 0.01)
        XCTAssertGreaterThan(level.high, level.low, "the light motor is faster")
        for _ in 0..<100 { level = xenon_rumble_step(level, full, 0.5, 0.01) }
        XCTAssertEqual(level.low, 0.5, accuracy: 0.001)
        for _ in 0..<100 { level = xenon_rumble_step(level, xenon_vibration(), 0.5, 0.01) }
        XCTAssertEqual(level.low, 0)
    }

    func testPackageHeader() throws {
        var file = Fixtures.package(name: "Café 🎮")
        let package = try ContentPackage(header: file, fileSize: UInt64(file.count))
        XCTAssertEqual(package.titleID, Fixtures.titleID)
        XCTAssertEqual(package.displayName, "Café 🎮")
        XCTAssertEqual(package.contentTypeName, "Arcade Title")
        XCTAssertNil(package.thumbnail)

        XCTAssertThrowsError(try ContentPackage(header: file, fileSize: UInt64(file.count) - 1)) {
            XCTAssertEqual($0 as? ContentPackage.ReadError, .incomplete)
        }
        XCTAssertThrowsError(try ContentPackage(header: file.prefix(100), fileSize: 100)) {
            XCTAssertEqual($0 as? ContentPackage.ReadError, .truncatedHeader)
        }
        XCTAssertThrowsError(try ContentPackage(header: Data(), fileSize: 0)) {
            XCTAssertEqual($0 as? ContentPackage.ReadError, .notAPackage)
        }
        file[0] = UInt8(ascii: "X")
        XCTAssertThrowsError(try ContentPackage(header: file, fileSize: UInt64(file.count)))
    }
}

/// Headers made here, without anything of a real game.
enum Fixtures {
    static let titleID: UInt32 = 0x5845_5042

    static func put(_ value: UInt32, at offset: Int, in data: inout Data) {
        withUnsafeBytes(of: value.bigEndian) { data.replaceSubrange(offset..<offset + 4, with: $0) }
    }

    static func package(name: String) -> Data {
        var file = Data(count: 0xB000 + 2 * 0x1000)
        file.replaceSubrange(0..<4, with: Data("LIVE".utf8))
        put(0xAD0E, at: 0x340, in: &file)
        put(0xD0000, at: 0x344, in: &file)
        put(2, at: 0x348, in: &file)
        put(titleID, at: 0x360, in: &file)
        file[0x379] = 0x24
        put(2, at: 0x379 + 0x1C, in: &file)
        let text = name.data(using: .utf16BigEndian)!
        file.replaceSubrange(0x411..<0x411 + text.count, with: text)
        return file
    }

    /// An add-on with "hello.txt" in it: a hash table, the file table and one block of data.
    static func packageWithFile(_ text: String, named path: String = "hello.txt") -> Data {
        var file = package(name: "Example Add-on")
        file.append(Data(count: 0xE000 - file.count))
        put(2, at: 0x344, in: &file)
        file[0x37B] = 1 // one copy of each table
        file[0x37C] = 1 // blocks of the file table
        put(0x80FF_FFFF, at: 0xB000 + 0x14, in: &file)
        put(0x80FF_FFFF, at: 0xB018 + 0x14, in: &file)
        file.replaceSubrange(0xC000..<0xC000 + path.utf8.count, with: Data(path.utf8))
        file[0xC028] = UInt8(path.utf8.count)
        file[0xC029] = 1 // blocks with data
        file[0xC02C] = 1 // blocks it has
        file[0xC02F] = 1 // the first
        file[0xC032] = 0xFF // in no directory
        file[0xC033] = 0xFF
        put(UInt32(text.utf8.count), at: 0xC034, in: &file)
        file.replaceSubrange(0xD000..<0xD000 + text.utf8.count, with: Data(text.utf8))
        return file
    }

    static func executable(titleID: UInt32 = titleID) -> Data {
        var file = Data(count: 0x80)
        file.replaceSubrange(0..<4, with: Data("XEX2".utf8))
        put(1, at: 0x14, in: &file)
        put(0x0004_0006, at: 0x18, in: &file)
        put(0x40, at: 0x1C, in: &file)
        put(titleID, at: 0x4C, in: &file)
        return file
    }
}
