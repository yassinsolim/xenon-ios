import XCTest
@testable import XenonIOS

@MainActor
final class LibraryTests: XCTestCase {
    func testAddsFoldersAndPackages() throws {
        let folder = try temporaryFolder()
        let store = folder.appending(path: "Library")
        let library = GameLibrary(directory: store)
        let disc = folder.appending(path: "My Disc")
        try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
        XCTAssertThrowsError(try library.add(disc)) { XCTAssertEqual($0 as? ImportError, .noExecutable) }
        try Data("MZ".utf8).write(to: disc.appending(path: "default.xex"))
        XCTAssertThrowsError(try library.add(disc)) { XCTAssertEqual($0 as? ImportError, .badExecutable) }
        try Fixtures.executable().write(to: disc.appending(path: "default.xex"))
        let game = try library.add(disc)
        XCTAssertEqual(game.name, "My Disc")
        XCTAssertEqual(game.titleID, Fixtures.titleID)
        XCTAssertThrowsError(try library.add(disc)) { XCTAssertEqual($0 as? ImportError, .alreadyAdded("My Disc")) }

        let package = folder.appending(path: "ABCDEF")
        try Fixtures.package(name: "Example Arcade").write(to: package)
        XCTAssertEqual(try library.add(package).name, "Example Arcade")
        XCTAssertThrowsError(try library.add(disc.appending(path: "default.xex"))) {
            XCTAssertEqual($0 as? ContentPackage.ReadError, .notAPackage)
        }

        try library.update(game.id) { $0.earned = [EarnedAchievement(id: 1, gamerscore: 20, name: "One", unlockedAt: .now)] }
        let again = GameLibrary(directory: store)
        XCTAssertEqual(again.games.map(\.name), ["My Disc", "Example Arcade"])
        XCTAssertEqual(again.games.first?.gamerscore, 20)
        XCTAssertEqual(try GameLibrary.resolve(again.games[0]).lastPathComponent, "My Disc")
        try again.remove(game.id)
        XCTAssertEqual(GameLibrary(directory: store).games.count, 1)
    }

    func testUnpacksAPackage() async throws {
        let folder = try temporaryFolder()
        let content = folder.appending(path: "Documents")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        let store = folder.appending(path: "Library")
        let library = GameLibrary(directory: store, content: content)
        let package = folder.appending(path: "ADDON")
        try Fixtures.packageWithFile("Hello!").write(to: package)
        let game = try library.add(package)
        XCTAssertNil(game.unpackedPath)

        try await library.unpack(game.id)
        let unpacked = content.appending(path: "Content/58455042/00000002/ADDON")
        XCTAssertEqual(try String(contentsOf: unpacked.appending(path: "hello.txt"), encoding: .utf8), "Hello!")
        XCTAssertEqual(GameLibrary(directory: store, content: content).games.first?.unpackedPath, "Content/58455042/00000002/ADDON")

        // Added again after it was removed, it is still unpacked.
        try library.remove(game.id)
        let again = try library.add(package)
        XCTAssertNotNil(again.unpackedPath)
        try library.deleteUnpacked(again.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unpacked.path()))
        XCTAssertNil(library.games.first?.unpackedPath)
    }

    func testRefusesHostilePackages() async throws {
        let folder = try temporaryFolder()
        let library = GameLibrary(directory: folder.appending(path: "Library"), content: folder)
        let package = folder.appending(path: "ADDON")
        try Fixtures.packageWithFile("Hello!", named: "..").write(to: package)
        let game = try library.add(package)
        do {
            try await library.unpack(game.id)
            XCTFail("unpacked a file named ..")
        } catch {
            XCTAssertEqual(error as? ContentPackage.UnpackError, ContentPackage.UnpackError(XENON_PACKAGE_UNSAFE_PATH))
        }
        XCTAssertNil(library.games.first?.unpackedPath)

        let good = folder.appending(path: "GOOD")
        let target = folder.appending(path: "out")
        try Fixtures.packageWithFile("Hello!").write(to: good)
        XCTAssertThrowsError(try ContentPackage.unpack(good, to: target, maxBytes: 5)) {
            XCTAssertEqual($0 as? ContentPackage.UnpackError, ContentPackage.UnpackError(XENON_PACKAGE_TOO_LARGE))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path()))
    }

    func testADamagedListIsKeptAside() throws {
        let folder = try temporaryFolder()
        try Data("{".utf8).write(to: folder.appending(path: "library.json"))
        XCTAssertTrue(GameLibrary(directory: folder).games.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path())
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left[0].hasPrefix("library.json.damaged"))
    }
}
